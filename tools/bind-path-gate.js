// 配置绑定路径闸门：Config/SimpleConfig.lua 里每个 Bind("section.key") 必须在
// Core.lua 的 DEFAULTS 里真有这条叶子，否则构建期只在屏幕上 warn 一次、面板却显示假值。
//
// Run: node tools/bind-path-gate.js
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');

/** 从 `{` 起做花括号配平（跳过字符串和 -- 行注释），返回配对 `}` 的下标。 */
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

const core = read('Core.lua');
const at = core.search(/local DEFAULTS\s*=\s*\{/);
if (at === -1) { console.error('bind-path-gate: 读不出 Core.lua 的 DEFAULTS'); process.exit(1); }
const open = core.indexOf('{', at);
const block = core.slice(open, matchBrace(core, open) + 1);

// 已知的完整路径集合：顶层标量 / section.key / section.sub.key。
const known = new Set();
const scalars = new Set();
for (const m of block.matchAll(/\n    ([A-Za-z_]\w*)\s*=\s*(?!\{)/g)) {
  scalars.add(m[1]); known.add(m[1]);
}
const sections = new Map();
for (const m of block.matchAll(/\n    ([A-Za-z_]\w*)\s*=\s*\{/g)) {
  const relOpen = m.index + m[0].lastIndexOf('{');
  const sub = block.slice(relOpen, matchBrace(block, relOpen) + 1);
  const keys = new Set();
  for (const km of sub.matchAll(/^\s{8}([A-Za-z_]\w*)\s*=/gm)) {
    keys.add(km[1]); known.add(m[1] + '.' + km[1]);
  }
  // 嵌套子表（groupFrames.party / groupFrames.raid 等）的叶子键。
  for (const sm of sub.matchAll(/\n\s{8}([A-Za-z_]\w*)\s*=\s*\{/g)) {
    const subOpen = sm.index + sm[0].lastIndexOf('{');
    const inner = sub.slice(subOpen, matchBrace(sub, subOpen) + 1);
    // 同一行可以写多个键（`showDebuffs = true, debuffSize = 12, debuffCount = 3,`），
    // 不能只按行首缩进匹配；先把更深层子表挖掉，避免把 fallback 的键算成本层叶子。
    let flat = inner.slice(1, -1);
    for (let n = 0; n < 4; n++) flat = flat.replace(/\{[^{}]*\}/g, '{}');
    for (const im of flat.matchAll(/(?:^|[,{\n])\s*([A-Za-z_]\w*)\s*=\s*(?!\{)/g)) {
      known.add(m[1] + '.' + sm[1] + '.' + im[1]);
    }
  }
  sections.set(m[1], keys);
}

// DEFAULTS.modules 在 Core.lua 里是空表，运行时从 Utils/ModuleDefs.lua 投影 ——
// 静态闸门要跟着去那里取键，否则 Bind("modules.Chat") 会被误判成死路径。
{
  const defs = read('Utils/ModuleDefs.lua');
  const keys = new Set();
  for (const m of defs.matchAll(/^\s*\{\s*key\s*=\s*"([A-Za-z_]\w*)"/gm)) {
    keys.add(m[1]); known.add('modules.' + m[1]);
  }
  sections.set('modules', keys);
}

// P3.3 起页面会拆到 Config/Pages/*.lua：闸门看的是全部 Config 源码，不是单文件。
const cfg = ['Config', 'Config/Pages']
  .flatMap(d => fs.readdirSync(path.join(root, d))
    .filter(f => f.endsWith('.lua') && !(d === 'Config' && f === 'Widgets.lua')) // 工厂注释示例不是调用点
    .map(f => read(d + '/' + f)))
  .join('\n');
const widgets = read('Config/Widgets.lua');
const xml = read('Config/Config.xml');
const hard = [];

if (!/ns\.ConfigWidgets\s*=/.test(widgets)
    || !/ns\.DEFAULTS/.test(widgets)
    || !/warned\[/.test(widgets)) {
  hard.push('Config/Widgets.lua 没有构建期 DEFAULTS 校验 / 一次性告警实现');
}
const wAt = xml.indexOf('<Script file="Widgets.lua"'), sAt = xml.indexOf('<Script file="SimpleConfig.lua"');
if (wAt === -1 || sAt === -1 || wAt > sAt) {
  hard.push('Config.xml 必须先在 SimpleConfig.lua 之前加载 Widgets.lua');
}
if (!/ns\.ConfigWidgets\.Bind/.test(cfg)) hard.push('SimpleConfig.lua 没有接上 ConfigWidgets.Bind');

const used = new Set();
for (const m of cfg.matchAll(/Bind\(\s*"([^"]+)"/g)) {
  const p = m[1];
  // 运行期拼出来的路径（minimap:ButtonList() 枚举的 hide* 键）静态无从校验；
  // Bind 自己在构建期校验，未知键会一次性 warn 且控件只读。
  const after = cfg.slice(m.index + m[0].length, m.index + m[0].length + 5);
  if (/^\s*\.\./.test(after)) { console.log('  SKIP dynamic Bind path: ' + p); continue; }
  used.add(p);
  const parts = p.split('.');
  if (parts.length < 1 || parts.length > 3
      || !parts.every(x => /^[A-Za-z_]\w*$/.test(x))) {
    hard.push(`Bind("${p}") 不是 scalar / section.key / section.sub.key 形式`);
    continue;
  }
  if (!known.has(p)) hard.push(`Bind("${p}") 的路径不在 DEFAULTS 里（顶层标量 / 两级 / 三级）`);
}

console.log(`bind-path-gate: DEFAULTS 分区 ${sections.size} · Bind 路径 ${used.size}`);
console.log('  ' + [...used].join(', '));
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');
