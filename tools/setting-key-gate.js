// 设置键静态闸门：模块包装层 Setting("字面键") / GetSetting("key") / Shared("key")
// 必须在 Core.lua 的 DEFAULTS 对应 scope 里真有这条叶子。
//
// 背景（docs/ANALYSIS-CODE-ARCH-2026-12-09.md §3 C1）：ns:Setting(scope, key) 是动态键，
// 读不到就回落到 DEFAULTS 的 nil —— 拼错一个字母 → 设置永远是默认值、面板照常显示，
// 全程零报错。本闸门把这类错误变成离线硬失败（退出码 1），dev 期 ns:Setting 另有运行时兜底。
//
// 与 tools/bind-path-gate.js 同型：解析 Core.lua 的 DEFAULTS 块，复用其花括号配平思路。
// 但这里审的是"模块包装层的字面键"，不是面板 Bind 路径 —— 两套键集合来自同一张 DEFAULTS 树。
//
// Run: node tools/setting-key-gate.js
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');

/** 从 `{` 起做花括号配平（跳过字符串与 -- 行注释），返回配对 `}` 的下标。 */
function matchBrace(text, openIndex) {
  let depth = 0, quote = null;
  for (let i = openIndex; i < text.length; i++) {
    const c = text[i];
    if (quote) {
      if (c === '\\') { i++; continue; }
      if (c === quote) quote = null;
      continue;
    }
    if (c === '"' || c === "'") { quote = c; continue; }
    if (c === '-' && text[i + 1] === '-') {
      const nl = text.indexOf('\n', i);
      if (nl === -1) return text.length - 1;
      i = nl; continue;
    }
    if (c === '{') depth++;
    else if (c === '}') { depth--; if (depth === 0) return i; }
  }
  return text.length - 1;
}

// ---------------------------------------------------------------------------
// 1) DEFAULTS 的 scope → keys 集合（与 bind-path-gate 同一套路，但保留 scope 粒度）
// ---------------------------------------------------------------------------
const core = read('Core.lua');
const at = core.search(/local DEFAULTS\s*=\s*\{/);
if (at === -1) { console.error('setting-key-gate: 读不出 Core.lua 的 DEFAULTS'); process.exit(1); }
const open = core.indexOf('{', at);
const block = core.slice(open, matchBrace(core, open) + 1);

const scopes = new Map();   // scope -> Set(keys)
const nested = new Map();   // scope -> Set(subtable names)  （unitFrames.player 等）
for (const m of block.matchAll(/\n    ([A-Za-z_]\w*)\s*=\s*\{/g)) {
  const relOpen = m.index + m[0].lastIndexOf('{');
  const sub = block.slice(relOpen, matchBrace(block, relOpen) + 1);
  const keys = new Set();
  const subs = new Set();
  for (const km of sub.matchAll(/^\s{8}([A-Za-z_]\w*)\s*=/gm)) {
    const key = km[1];
    // 子表名本身也是合法可读键（Setting("anchor") 整张子表读出，如 Bags 的 anchor）。
    keys.add(key);
    const lineEnd = sub.indexOf('\n', km.index);
    const line = sub.slice(km.index, lineEnd === -1 ? sub.length : lineEnd);
    if (/=\s*\{/.test(line)) subs.add(key);
  }
  scopes.set(m[1], keys);
  nested.set(m[1], subs);
}
// 顶层标量（enabled / numberFormat）也算一个伪 scope。
const scalars = new Set();
for (const m of block.matchAll(/\n    ([A-Za-z_]\w*)\s*=\s*(?!\{)/g)) scalars.add(m[1]);

// modules 在 Core.lua 里是空表，运行时由 Utils/ModuleDefs.lua 投影（bind-path-gate 同款处理）。
{
  const defs = read('Utils/ModuleDefs.lua');
  const keys = new Set();
  for (const m of defs.matchAll(/^\s*\{\s*key\s*=\s*"([A-Za-z_]\w*)"/gm)) keys.add(m[1]);
  scopes.set('modules', keys);
  nested.set('modules', new Set());
}

// ---------------------------------------------------------------------------
// 2) 找出包装层函数 → scope 的映射
//    形如 local function Setting(key) return ns:Setting("bags", key) end
//    或 function M:GetSetting(key) return ns.DEFAULTS.tooltip[key] end
// ---------------------------------------------------------------------------
const luaFiles = [];
(function walk(dir) {
  for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    if (!e.isDirectory() && e.name.endsWith('.lua')) luaFiles.push(dir + '/' + e.name);
    else if (e.isDirectory()) walk(dir + '/' + e.name);
  }
})('Modules');

const WRAPPER_RE = /(?:local function\s+(\w+)|function\s+M[.:](\w+))\s*\(([^)]*)\)/g;
const wrappers = [];  // { fn, file, scope, twoArg, subKeys }
for (const rel of luaFiles) {
  const text = read(rel);
  for (const wm of text.matchAll(WRAPPER_RE)) {
    const fn = wm[1] || wm[2];
    if (!/^(Setting|GetSetting|Shared)$/.test(fn)) continue;
    const params = wm[3].split(',').map(s => s.trim());
    // 只认 pkg 里这几个命名包装；函数体取到下一个 end（简单缩进块足够，不羽量解析）。
    const after = text.slice(wm.index + wm[0].length, wm.index + wm[0].length + 600);
    let scope = null;
    let directDefaults = false;
    const nsCall = after.match(/ns:Setting\(\s*"([A-Za-z_]\w*)"/);
    if (nsCall) scope = nsCall[1];
    const defCall = after.match(/ns\.DEFAULTS\.([A-Za-z_]\w*)\s*\[/);
    if (defCall) { scope = defCall[1]; directDefaults = true; }
    if (!scope) continue;
    wrappers.push({ fn, file: rel, scope, twoArg: params.length >= 2, directDefaults });
  }
}

// ---------------------------------------------------------------------------
// 3) 检查每个包装层的字面键调用
// ---------------------------------------------------------------------------
const hard = [], soft = [];
let checked = 0;
const readerByKey = new Set();  // scope.key 有字面读者（反向检查用）

for (const w of wrappers) {
  const text = read(w.file);
  // 找出这个包装函数的所有调用点。两参数形态 Setting(unit, "key") 的第二参才是键。
  const re = w.twoArg
    ? new RegExp('\\b' + w.fn + '\\s*\\([^,]+,\\s*"([A-Za-z_]\\w*)"', 'g')
    : new RegExp('\\b' + w.fn + '\\s*\\(\\s*"([A-Za-z_]\\w*)"', 'g');
  for (const m of text.matchAll(re)) {
    const key = m[1];
    // 单参包装体里 ns:Setting("scope", key) 的 "scope" 会被上面正则命中，但它后面跟着逗号
    // （是 ns:Setting 的第二参入口，不是业务键调用）。真正的业务调用后面是 ) 或 , 但无第二参数。
    if (!w.twoArg) {
      const after = text.slice(m.index + m[0].length, m.index + m[0].length + 2);
      // m[0] 形如 Setting("bags"，若再跟 "," 说明是 ns:Setting("bags", key) 的第一参。
      if (/^\s*,/.test(after)) continue;
    }
    const line = text.slice(0, m.index).split('\n').length;
    const where = `${w.file}:${line}`;
    const keys = scopes.get(w.scope);
    if (!keys) { hard.push(`${where} ${w.fn}("${key}") → 未知 scope "${w.scope}"`); continue; }
    checked++;
    const perUnit = w.twoArg && nested.get(w.scope) && [...nested.get(w.scope)].some(u => (keys.has(key) || false));
    // twoArg 的 key 只需在共享键或任一子表键里存在（Setting 先查 unit 子表再回落共享）。
    let ok = keys.has(key);
    if (!ok && w.twoArg) {
      for (const sub of (nested.get(w.scope) || [])) {
        // 子表键从 DEFAULTS 块再抠一次（scope.sub 下的 12 空格缩进键）。
        const subKeys = subtableKeys(w.scope, sub);
        if (subKeys.has(key)) { ok = true; break; }
      }
    }
    if (!ok) hard.push(`${where} ${w.fn}("${key}") → "${w.scope}" 的 DEFAULTS 里没有这个键`);
    else readerByKey.add(w.scope + '.' + key);
  }
}

/** 取 DEFAULTS.<scope>.<sub> 子表的键集合。 */
function subtableKeys(scope, sub) {
  const out = new Set();
  const sm = block.match(new RegExp('\\n    ' + scope + '\\s*=\\s*\\{'));
  if (!sm) return out;
  const relOpen = sm.index + sm[0].lastIndexOf('{');
  const body = block.slice(relOpen, matchBrace(block, relOpen) + 1);
  const target = body.match(new RegExp('\\n\\s{8}' + sub + '\\s*=\\s*\\{'));
  if (!target) return out;
  const subOpen = target.index + target[0].lastIndexOf('{');
  const inner = body.slice(subOpen, matchBrace(body, subOpen) + 1);
  for (const im of inner.matchAll(/^\s{12}([A-Za-z_]\w*)\s*=/gm)) out.add(im[1]);
  return out;
}

// ---------------------------------------------------------------------------
// 4) 反向检查：DEFAULTS 里有、但全仓没有字面读者的键 → 警告
//    （抓"改了默认没人读"；表驱动读取与 Bind 路径读取不在本闸门的字面集合里，
//      所以这里只警告、不硬失败，且排除模块/子表/被 Bind 读的键）
// ---------------------------------------------------------------------------
// 除了 Bind 路径，任何"scope.key"形式的字面出现（模块自己读 ns:DB()[scope][key]、
// table-driven 的 KEYS 列表、面板 get/set 里的直接索引）都算读者 —— 这样警告才不会
// 布满"表驱动读取"的误报。真正没人读的键才值得提示。
const allSources = luaFiles.map(read).concat(
  ['Config', 'Config/Pages'].flatMap(d => fs.readdirSync(path.join(root, d))
    .filter(f => f.endsWith('.lua'))
    .map(f => read(d + '/' + f)))
).join('\n');
for (const m of allSources.matchAll(/Bind\(\s*"([^"]+)"/g)) readerByKey.add(m[1]);

const orphans = [];
for (const [scope, keys] of scopes) {
  if (scope === 'modules') continue;  // 模块开关另有 module-config-parity 闸门
  for (const key of keys) {
    const full = scope + '.' + key;
    if (readerByKey.has(full)) continue;
    // 代码里任何 "scope.key" 字面出现（点路径或 ["scope"]["key"] 形态）都算读者。
    const dotted = new RegExp('\\b' + scope + '\\.' + key + '\\b');
    if (dotted.test(allSources)) { readerByKey.add(full); continue; }
    orphans.push(full);
  }
}

console.log(`setting-key-gate: DEFAULTS scope ${scopes.size} · 包装层 ${wrappers.length} · 字面键调用 ${checked}`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
if (orphans.length) console.log(`  INFO ${orphans.length} 个默认键没有静态字面读者（表驱动/动态路径读取，仅作提示）`);
console.log('\nresult: no hard finding.');
