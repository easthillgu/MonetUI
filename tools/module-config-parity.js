// 模块三张表的一致性闸门：`ns:Register`（真正注册的模块）↔ `DEFAULTS.modules`（默认开关）
// ↔ 配置面板的 `MODULE_GROUPS` / `MODULE_LABEL`。
//
// 为什么要有它：`ns:SetModuleEnabled(name, value)` 在 `modules[name]` 为空时**直接 return**，
// 所以面板上列了一个没注册的名字 = 玩家点了开关、存档里写了值、界面一动不动，而且一条报错都没有。
// 反过来注册了却没进面板 = 玩家没入口关掉它（默认值那条 `IsModuleEnabled` 会把 nil 当 true，
// 这类模块实际上是"永远开着且不可关"）。
//
// 三张表都是手写的不同文件，加一个模块要改三处 —— 少改一处以前只能靠人眼发现，现在是红。
//
// Run: node tools/module-config-parity.js
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');

function read(rel) {
  return fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');
}

/** 从 `{` 的位置开始做花括号配平（跳过字符串与行注释），返回最外层 `}` 的下标。 */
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
      i = nl;
      continue;
    }
    if (c === '{') depth++;
    else if (c === '}') {
      depth--;
      if (depth === 0) return i;
    }
  }
  return text.length - 1;
}

/** `local NAME = { ... }` 的整块文本；找不到返回 null。 */
function tableBlock(text, symbol) {
  const at = text.search(new RegExp('local ' + symbol + '\\s*=\\s*\\{'));
  if (at === -1) return null;
  const open = text.indexOf('{', at);
  return text.slice(open, matchBrace(text, open) + 1);
}

const SHIPPED = [
  'Core.lua', 'Config/SimpleConfig.lua',
];

// ---- 1) 注册的模块（`ns:Register("Name", M)`，Modules 下每个文件一处） ----
const registered = new Map(); // name -> "file:line"
(function scan(dir) {
  for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    const rel = path.posix.join(dir, e.name);
    if (e.isDirectory()) { scan(rel); continue; }
    if (!/\.lua$/.test(e.name)) continue;
    const lines = read(rel).split('\n');
    lines.forEach((line, i) => {
      const m = line.match(/ns:Register\(\s*["']([A-Za-z_]\w*)["']/);
      if (m && !registered.has(m[1])) registered.set(m[1], `${rel}:${i + 1}`);
    });
  }
})('Modules');

// ---- 2) DEFAULTS.modules 的键 ----
const core = read('Core.lua');
const defaultsAt = core.search(/local DEFAULTS\s*=\s*\{/);
const defaultsOpen = core.indexOf('{', defaultsAt);
const defaultsBlock = core.slice(defaultsOpen, matchBrace(core, defaultsOpen) + 1);
const modulesAt = defaultsBlock.search(/\n\s*modules\s*=\s*\{/);
if (defaultsAt === -1 || modulesAt === -1) {
  console.error('module-config-parity: 读不出 Core.lua 的 DEFAULTS.modules'); process.exit(1);
}
const modulesOpen = defaultsBlock.indexOf('{', modulesAt);
const defaultsModules = new Map();
{
  const block = defaultsBlock.slice(modulesOpen, matchBrace(defaultsBlock, modulesOpen) + 1);
  block.split('\n').forEach((line, i) => {
    const m = line.match(/^\s*([A-Za-z_]\w*)\s*=\s*(true|false)/);
    if (m) defaultsModules.set(m[1], m[2] === 'true' ? true : false);
  });
}

// ---- 3) 配置面板：MODULE_GROUPS 的 names 与 MODULE_LABEL 的键 ----
const cfg = read('Config/SimpleConfig.lua');
const groupsBlock = tableBlock(cfg, 'MODULE_GROUPS');
const labelsBlock = tableBlock(cfg, 'MODULE_LABEL');
if (!groupsBlock || !labelsBlock) {
  console.error('module-config-parity: 读不出 Config/SimpleConfig.lua 的 MODULE_GROUPS / MODULE_LABEL');
  process.exit(1);
}
const panelGroups = [];   // [{caption, names:[...], line}]
for (const line of groupsBlock.split('\n')) {
  const m = line.match(/caption\s*=\s*"([^"]*)"\s*,\s*names\s*=\s*\{([^}]*)\}/);
  if (!m) continue;
  const names = [...m[2].matchAll(/"([A-Za-z_]\w*)"/g)].map(x => x[1]);
  panelGroups.push({ caption: m[1], names });
}
const panelNames = new Map();  // name -> caption
for (const g of panelGroups) for (const n of g.names) panelNames.set(n, g.caption);
const labels = new Set([...labelsBlock.matchAll(/(?:^|\n)\s*([A-Za-z_]\w*)\s*=\s*"/g)].map(m => m[1]));

// ---- 有意不进面板的模块：写清理由，别让"漏改"混进来 ----
const NOT_IN_PANEL = new Map(Object.entries({
  DevTools:  '仅开发版（strip-dev 发版时摘掉）：perf / skins closes 这类探针命令，玩家不需要开关',
  Report:    '仅开发版：/mui report 诊断包，没有玩家可关的行为',
  DevProbe:  '仅开发版：/mui dev 元素探测面板',
}));

// ---- 面板里有开关、但走的是模块自己的设置键（不是 ns:SetModuleEnabled 的通用开关） ----
// 这三条也要能被证伪：闸门会去配置面板源码里找 `ns:DB().<section>`，找不到就算硬问题 ——
// 免得哪天设置搬家了、这张表还替它背书。
const OWN_TOGGLE = new Map([
  ['BossFrames',  { section: 'bossFrames',
    why: '面板「小队与团队 → 启用首领框架」写 db.bossFrames.enabled，BossFrames:Apply 自己判它' }],
  ['GroupFrames', { section: 'groupFrames',
    why: '面板「小队与团队」的小队/团队复选框写 db.groupFrames.party|raid.enabled；/mui GroupFrames on|off 也是这个模块' }],
]);

// ---- 4) 判定 ----
const hard = [];
const warn = [];
const info = [];

for (const name of panelNames.keys()) {
  if (!registered.has(name)) {
    hard.push(`面板列了未注册的模块 "${name}"（${panelNames.get(name)} 页）—— ns:SetModuleEnabled 会静默 return，开关点了没反应`);
  }
  if (!labels.has(name)) warn.push(`模块 "${name}" 没有 MODULE_LABEL，面板会直接显示英文名`);
}
for (const name of registered.keys()) {
  if (panelNames.has(name)) continue;
  if (NOT_IN_PANEL.has(name)) continue;
  const own = OWN_TOGGLE.get(name);
  if (own) {
    // 专属开关也要能被证伪：配置面板必须真的还在读写这个 section。
    if (!cfg.includes(own.section)) {
      hard.push(`模块 "${name}" 被登记为"面板上有专属开关"，但 SimpleConfig.lua 里找不到 "${own.section}" —— 这条登记已经过期`);
    } else {
      info.push(`模块 "${name}"：面板专属开关（${own.why}）`);
    }
    continue;
  }
  hard.push(`模块 "${name}"（${registered.get(name)}）注册了但不在配置面板 —— 玩家没有关掉它的入口，而 IsModuleEnabled 会把缺失的默认值当 true`);
}
for (const name of labels) {
  if (!panelNames.has(name)) warn.push(`MODULE_LABEL 里的 "${name}" 不在任何分组（死标签）`);
}
for (const [name, def] of defaultsModules) {
  if (!registered.has(name)) warn.push(`DEFAULTS.modules 里的 "${name}" 从来没注册过（死默认值，${def ? 'true' : 'false'}）`);
}
for (const name of registered.keys()) {
  if (defaultsModules.has(name)) continue;
  if (NOT_IN_PANEL.has(name) || OWN_TOGGLE.has(name)) continue;
  info.push(`模块 "${name}" 没写进 DEFAULTS.modules（IsModuleEnabled 会按 nil≠false 当作默认开）`);
}

// ---- 5) 报告 ----
const line = (tag, text) => console.log(`  ${tag} ${text}`);
console.log(`module-config-parity: 注册 ${registered.size} · 面板 ${panelNames.size} · MODULE_LABEL ${labels.size} · DEFAULTS.modules ${defaultsModules.size}`);
for (const g of panelGroups) {
  console.log(`  [${g.caption}] ${g.names.map(n => n + (registered.has(n) ? '' : ' ✗')).join(', ')}`);
}
if (NOT_IN_PANEL.size) {
  console.log(`  不进面板（有意，${NOT_IN_PANEL.size} 项）:`);
  for (const [name, why] of NOT_IN_PANEL) console.log(`    - ${name}: ${why}`);
}
for (const w of warn) line('WARN', w);
for (const i of info) line('INFO', i);
for (const h of hard) line('HARD', h);

if (hard.length) {
  console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`);
  process.exit(1);
}
console.log('\nresult: no hard finding.');
