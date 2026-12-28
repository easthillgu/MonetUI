// 模块清单唯一来源闸门：Utils/ModuleDefs.lua ↔ 真正注册的 ns:Register
// ↔ Core.lua 的 DEFAULTS.modules 投影 ↔ 配置面板的分组 / 中文名生成。
//
// 为什么要有它：过去模块名写在四张手写的表里（ns:Register / DEFAULTS.modules /
// MODULE_GROUPS / MODULE_LABEL），少改一处就静默失效 ——
//   面板列了没注册的模块 ⇒ ns:SetModuleEnabled 直接 return，开关点了没反应；
//   注册了没进面板 ⇒ 玩家没有关掉它的入口，而 IsModuleEnabled 的 nil 当开。
// 现在只写一张表，闸门专门证明其余三处确实是**从它生成**的，而不是新抄了一份。
//
// Run: node tools/module-config-parity.js
const fs = require('fs');
const path = require('path');

const root = path.join(__dirname, '..');

function read(rel) {
  return fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');
}

// ---- 1) 唯一来源：Utils/ModuleDefs.lua ----
const defSrc = read('Utils/ModuleDefs.lua');
const defs = [];
for (const line of defSrc.split('\n')) {
  const m = line.match(/^\s*\{\s*key\s*=\s*"([A-Za-z_]\w*)"([^}]*)\},?\s*$/);
  if (!m) continue;
  const rest = m[2];
  const grab = (re) => { const x = rest.match(re); return x ? x[1] : null; };
  const def = {
    key: m[1],
    label: grab(/\blabel\s*=\s*"([^"]*)"/),
    group: grab(/\bgroup\s*=\s*"([^"]*)"/),
    hasDefault: /\bdefault\s*=\s*(?:true|false)\b/.test(rest),
    default: /\bdefault\s*=\s*true\b/.test(rest),
    dev: /\bdev\s*=\s*true\b/.test(rest),
    line: defs.length + 1,
  };
  defs.push(def);
}
const defMap = new Map();
for (const d of defs) if (!defMap.has(d.key)) defMap.set(d.key, d);

// ---- 2) 注册的模块（ns:Register("Name", M)，Modules 下每个文件一处） ----
const registered = new Map();
(function scan(dir) {
  for (const e of fs.readdirSync(path.join(root, dir), { withFileTypes: true })) {
    const rel = path.posix.join(dir, e.name);
    if (e.isDirectory()) { scan(rel); continue; }
    if (!/\.lua$/.test(e.name)) continue;
    read(rel).split('\n').forEach((line, i) => {
      const m = line.match(/ns:Register\(\s*["']([A-Za-z_]\w*)["']/);
      if (m && !registered.has(m[1])) registered.set(m[1], `${rel}:${i + 1}`);
    });
  }
})('Modules');

// ---- 3) 三处消费者确实“从唯一来源生成”，而不是另抄一份 ----
const core = read('Core.lua');
// P3.3 起页面拆到 Config/Pages/*.lua：专属开关的可证伪判断要看全部 Config 源码。
const cfg = ['Config', 'Config/Pages']
  .flatMap(d => fs.readdirSync(path.join(root, d))
    .filter(f => f.endsWith('.lua'))
    .map(f => read(d + '/' + f)))
  .join('\n');
const coreProjection = /for\s+_,\s*def\s+in\s+ipairs\(ns\.MODULES\b/.test(core)
  && /DEFAULTS\.modules\[def\.key\]\s*=\s*def\.default/.test(core);
const coreIsModuleEnabled = /function ns:IsModuleEnabled/.test(core)
  && /ns\.MODULE_BY_KEY/.test(core);
const cfgGenerated = /for\s+_,\s*def\s+in\s+ipairs\(ns\.MODULES\b/.test(cfg);
const cfgHardcoded = /local\s+MODULE_GROUPS\s*=\s*\{|local\s+MODULE_LABEL\s*=\s*\{/.test(cfg);

// 面板上有专属开关、不进通用模块页的两项：字符串必须仍能在面板源码里找到（可被证伪）。
const OWN_TOGGLE = new Map([
  ['GroupFrames', 'groupFrames'],
]);

// ---- 4) 判定 ----
const hard = [];
const warn = [];
const info = [];
const panelGroups = [];
const seenPanelGroups = new Map();
const panelDefs = [];

if (!defs.length) hard.push('读不出 Utils/ModuleDefs.lua 的模块定义（每行 { key = ... }）');
if (!coreProjection) hard.push('Core.lua 没有从 ns.MODULES 投影 DEFAULTS.modules —— 默认值又抄了一份');
if (!coreIsModuleEnabled) hard.push('ns:IsModuleEnabled 没有读 ns.MODULE_BY_KEY —— 缺省语义没接到唯一来源');
if (!cfgGenerated) hard.push('SimpleConfig.lua 没有从 ns.MODULES 生成分组 / 中文名');
if (cfgHardcoded) hard.push('SimpleConfig.lua 里又有手写的 local MODULE_GROUPS / MODULE_LABEL —— 两份名单会漂移');

for (const d of defs) {
  if (d.key === undefined) continue;
  const seen = defs.filter(x => x.key === d.key);
  if (seen.length > 1) hard.push(`ModuleDefs 里 "${d.key}" 出现 ${seen.length} 次（键重复）`);
  if (!d.hasDefault) hard.push(`"${d.key}" 没写显式 default（会退回 nil 当开的旧语义）`);
  if ((d.group && !d.label) || (!d.group && d.label)) {
    hard.push(`"${d.key}" 的 group / label 只写了一半（面板会漏行或显示 nil）`);
  }
  if (d.group && d.label) {
    panelDefs.push(d.key);
    if (!registered.has(d.key)) hard.push(`面板列了未注册的模块 "${d.key}" —— ns:SetModuleEnabled 会静默 return`);
    let g = seenPanelGroups.get(d.group);
    if (!g) { g = { caption: d.group, names: [] }; seenPanelGroups.set(d.group, g); panelGroups.push(g); }
    g.names.push(d.key);
  } else if (d.dev) {
    info.push(`"${d.key}"：仅开发版，不进面板`);
  } else if (OWN_TOGGLE.has(d.key)) {
    const section = OWN_TOGGLE.get(d.key);
    if (!cfg.includes(section)) hard.push(`"${d.key}" 被登记为面板专属开关，但 SimpleConfig.lua 里找不到 "${section}" —— 登记已过期`);
    else info.push(`"${d.key}"：面板专属开关（db.${section}）`);
  } else {
    warn.push(`"${d.key}" 既不进面板、也不是 dev / 专属开关 —— 玩家没有入口关掉它，写清理由`);
  }
}

for (const name of registered.keys()) {
  if (!defMap.has(name)) hard.push(`模块 "${name}"（${registered.get(name)}）注册了但 ModuleDefs 里没有 —— 它永远按 nil 默认开，且面板无入口`);
}

// dev 模块在 release 包里被 strip-dev 摘掉注册，仓库（dev）里必须仍在表里。
for (const name of ['DevTools', 'Report']) {
  if (defMap.has(name)) continue;
  warn.push(`开发版模块 "${name}" 不在 ModuleDefs 里（strip-dev 的放行表需要它）`);
}

// ---- 5) 迁移回归夹具：P3.1 之前的手写三张表长这样 ----
// 这是**测试夹具**，不是运行时来源（运行时只认 ModuleDefs）；下次有意调整面板顺序 /
// 中文名时同步改这里，除此之外它保证"收成单一来源"这一步行为零变化。
const EXPECTED_PANEL = [
  { caption: '外观与交互', names: ['Chat', 'Skins', 'Tooltip', 'Cursor', 'Motion'] },
  { caption: '战斗与动作', names: ['UnitFrames', 'ActionBars', 'Nameplates', 'Cooldown', 'BuffFrame'] },
  { caption: '地图与信息', names: ['Minimap', 'MinimapDrawer', 'InfoBar', 'Bags', 'QuestTracker', 'Map'] },
  { caption: '提醒与系统', names: ['Toast', 'Durability', 'Tweaks', 'WhatsNew', 'KeyFeeder', 'Merchant', 'Uprank', 'DialogKeys', 'LevelUp', 'RaidIcons', 'KnownItems'] },
];
const EXPECTED_LABEL = {
  UnitFrames: '单位框架', Cooldown: '冷却计时', BuffFrame: '增益光环', Minimap: '小地图',
  Bags: '分类背包', QuestTracker: '任务追踪', ActionBars: '动作条', Nameplates: '姓名板',
  Skins: '界面美化', InfoBar: '信息栏', Tooltip: '鼠标提示', Chat: '聊天条', Cursor: '光标效果',
  Motion: '动效',
  Toast: '通知横幅', Durability: '耐久警告', Tweaks: '控制台优化', WhatsNew: '更新提示',
  KeyFeeder: '按键反馈', MinimapDrawer: '插件图标抽屉', Map: '世界地图增强', Merchant: '商人助手',
  Uprank: '自动升阶', DialogKeys: '任务键盘', LevelUp: '升级提示', RaidIcons: '团队技能图标',
  KnownItems: '商人已有标记',
};
const expectedGroupJson = JSON.stringify(EXPECTED_PANEL);
const actualGroupJson = JSON.stringify(panelGroups.map(g => ({ caption: g.caption, names: g.names })));
if (expectedGroupJson !== actualGroupJson) {
  hard.push('面板分组 / 顺序与迁移前不一致（夹具见本文件 §5）');
}
for (const [key, label] of Object.entries(EXPECTED_LABEL)) {
  const def = defMap.get(key);
  if (!def || def.label !== label) hard.push(`"${key}" 的中文名与迁移前不一致（夹具：${label}）`);
}
// 迁移前 DEFAULTS.modules 19 项显式 true + 其余 5 项靠 "nil ≠ false" 隐式当开 ⇒ 投影后 23 项全 true；
// 后续新增 MinimapDrawer / Map / Merchant / Uprank / DialogKeys / Motion / LevelUp / RaidIcons / KnownItems（均 default true）；
// 删除 BossFrames / DevProbe 后剩 30 项全 true。
// 老存档 / 新装的 IsModuleEnabled 读数逐位不变（新增项默认开，与旧 nil 当开语义一致）。
if (defs.length !== 30 || defs.some(d => !d.default)) {
  hard.push(`默认开关投影与夹具不一致（预期 30 项全 true，实得 ${defs.length} 项 / true ${defs.filter(d => d.default).length}）`);
}

// ---- 6) 报告 ----
const line = (tag, text) => console.log(`  ${tag} ${text}`);
console.log(`module-config-parity: 定义 ${defs.length} · 注册 ${registered.size} · 面板 ${panelDefs.length} · Core 投影 ${coreProjection ? 'ok' : '✗'} · 面板生成 ${cfgGenerated ? 'ok' : '✗'}`);
for (const g of panelGroups) {
  console.log(`  [${g.caption}] ${g.names.map(n => n + (registered.has(n) ? '' : ' ✗')).join(', ')}`);
}
for (const w of warn) line('WARN', w);
for (const i of info) line('INFO', i);
for (const h of hard) line('HARD', h);

if (hard.length) {
  console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`);
  process.exit(1);
}
console.log('\nresult: no hard finding.');
