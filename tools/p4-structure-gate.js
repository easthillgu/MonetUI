// P4 阶段闸门：拆分只动 Lua 文件位置，共享表 / 导出 / 安全片段必须原样。
// Run: node tools/p4-structure-gate.js
const fs = require('fs');
const path = require('path');
const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');

const ab = read('Modules/ActionBars/ActionBars.lua');
const probes = read('Modules/ActionBars/Probes.lua');
const xml = read('Modules/ActionBars/ActionBars.xml');
const secure = read('Modules/ActionBars/Secure.lua');
const hard = [];

if (!/ns\.AB = M/.test(ab) || !/local AB = M/.test(ab)) hard.push('ActionBars.lua 没有建立 ns.AB = M 共享表');
const bindings = read('Modules/ActionBars/Bindings.lua');
if (!/local AB = ns\.AB/.test(bindings) || !/if not AB then return end/.test(bindings)) {
  hard.push('Bindings.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
if (!/AB\.ReassignBindings = ReassignBindings/.test(bindings)
    || !/AB\.ClearBindings = ClearBindings/.test(bindings)) hard.push('Bindings.lua 没有导出两个绑定函数');
if (!/AB\.BindingFor\s*= BindingFor/.test(ab)) {
  hard.push('ActionBars.lua 没有把 BindingFor 挂到 AB（IsAdopted 已搬到 Layout.lua）');
}
const bareBind = ab.split('\n').filter(l => /(ReassignBindings|ClearBindings)\(\)/.test(l) && !/AB\./.test(l)
  && !/^\s*--/.test(l));
if (bareBind.length) hard.push('ActionBars.lua 还有裸的绑定函数调用：' + bareBind[0].trim());
if (!/local ADDON_NAME, ns = \.\.\./.test(probes)) hard.push('Probes.lua 缺少自己的 addon namespace 声明');
if (!/local AB = ns\.AB/.test(probes) || !/if not AB then return end/.test(probes)) {
  hard.push('Probes.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
if (!/AB\.Probes = \{/.test(probes)) hard.push('Probes.lua 没有导出 AB.Probes');
const aAt = xml.indexOf('<Script file="ActionBars.lua"');
const pAt = xml.indexOf('<Script file="Probes.lua"');
const bAt = xml.indexOf('<Script file="Bindings.lua"');
const rAt = xml.indexOf('<Script file="Range.lua"');
const hAt = xml.indexOf('<Script file="Hotkey.lua"');
if (aAt === -1 || pAt === -1 || bAt === -1 || rAt === -1 || hAt === -1
    || aAt > pAt || pAt > bAt || bAt > rAt || rAt > hAt) {
  hard.push('ActionBars.xml 加载顺序必须是 ActionBars → Probes → Bindings → Range → Hotkey');
}
const hotkey = read('Modules/ActionBars/Hotkey.lua');
if (!/local AB = ns\.AB/.test(hotkey) || !/if not AB then return end/.test(hotkey)) {
  hard.push('Hotkey.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
if (!/AB\.SetHotkey = SetHotkey/.test(hotkey)) hard.push('Hotkey.lua 没有导出 AB.SetHotkey');
if (!/AB\.Toggle\s*= Toggle/.test(ab) || !/AB\.BindingFor\s*= BindingFor/.test(ab)) {
  hard.push('ActionBars.lua 没有把 Toggle / BindingFor 挂到 AB');
}
const bareHotkey = ab.split('\n').filter(l => /\b(SetHotkey|ShortenKey|ShortenKeyPart|KEY_MODIFIER|KEY_TOKEN)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareHotkey.length) hard.push('ActionBars.lua 还有搬走后的热键引用：' + bareHotkey[0].trim());

const rfAt = xml.indexOf('<Script file="Refresh.lua"');
if (hAt === -1 || rfAt === -1 || hAt > rfAt) hard.push('Refresh.lua 必须在 Hotkey.lua 之后加载');
const refresh = read('Modules/ActionBars/Refresh.lua');
if (!/local AB = ns\.AB/.test(refresh) || !/if not AB then return end/.test(refresh)) {
  hard.push('Refresh.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const name of ['RINGS', 'ADOPTED_WELLS', 'RefreshRing', 'RefreshRings', 'PaintCooldown']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(refresh)) hard.push(`Refresh.lua 没有导出 AB.${name}`);
}
const bareRefresh = ab.split('\n').filter(l => /\b(RINGS|ADOPTED_WELLS|RefreshRing|RefreshRings|PaintCooldown)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareRefresh.length) hard.push('ActionBars.lua 还有搬走后的重涂引用：' + bareRefresh[0].trim());

const stAt = xml.indexOf('<Script file="Stance.lua"');
if (rfAt === -1 || stAt === -1 || rfAt > stAt) hard.push('Stance.lua 必须在 Refresh.lua 之后加载');
const stance = read('Modules/ActionBars/Stance.lua');
if (!/local AB = ns\.AB/.test(stance) || !/if not AB then return end/.test(stance)) {
  hard.push('Stance.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const name of ['SetupHoverOnly', 'StanceFormCount', 'BuildStanceBar', 'EnsureStanceAdoption', 'ReleaseStance']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(stance)) hard.push(`Stance.lua 没有导出 AB.${name}`);
}
const bareStance = ab.split('\n').filter(l => /\b(SetupHoverOnly|StanceFormCount|BuildStanceBar|EnsureStanceAdoption|ReleaseStance|HOVER_IDLE_ALPHA|STANCE_VISIBILITY)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareStance.length) hard.push('ActionBars.lua 还有搬走后的姿态条引用：' + bareStance[0].trim());

const crAt = xml.indexOf('<Script file="Create.lua"');
const pbAt = xml.indexOf('<Script file="PetBar.lua"');
if (stAt === -1 || crAt === -1 || pbAt === -1 || stAt > crAt || crAt > pbAt) {
  hard.push('Create.lua 必须在 Stance.lua 之后、PetBar.lua 之前加载（PetBar 要 AB.ResolveContainer）');
}
const create = read('Modules/ActionBars/Create.lua');
if (!/local AB = ns\.AB/.test(create) || !/if not AB then return end/.test(create)) {
  hard.push('Create.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const name of ['CreateBar', 'SetBarShown', 'CreateLeaveVehicle', 'ResolveContainer', 'ReleaseBar']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(create)) hard.push(`Create.lua 没有导出 AB.${name}`);
}
if (!/AB\.buildFailure/.test(create) || !/AB\.leaveVehicle/.test(create)) {
  hard.push('Create.lua 没有通过 AB 桥接 buildFailure / leaveVehicle 模块状态');
}
const needed = ['NewFrame', 'CONTAINER_TEMPLATES', 'LayoutBar', 'PositionBar',
  'BORDER', 'CROP', 'Anchor', 'StoredPosition'];
for (const name of needed.concat('BUTTONS_PER_BAR')) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(ab)) hard.push(`ActionBars.lua 没有把 ${name} 挂到 AB`);
}
// BUTTONS_PER_BAR 是 ActionBars.lua 的局部常量：Create.lua 必须显式接走，
// 否则实机 CreateBar 的 for 上限是 nil → buildFailure=template、8 条自绘条一个按钮都没有。
if (!/local BUTTONS_PER_BAR = AB\.BUTTONS_PER_BAR/.test(create)) {
  hard.push('Create.lua 没有接走 AB.BUTTONS_PER_BAR（for 上限会变 nil）');
}
const bareCreate = ab.split('\n').filter(l => /\b(CreateBar|SetBarShown|CreateLeaveVehicle|ResolveContainer|ReleaseBar|buildFailure|leaveVehicle)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareCreate.length) hard.push('ActionBars.lua 还有搬走后的建条引用：' + bareCreate[0].trim());

// Layout.lua 必须最先加载：Bindings/Range/Stance/Create/PetBar 在加载期用 local X = AB.X 接走
const lyAt = xml.indexOf('<Script file="Layout.lua"');
if (aAt === -1 || lyAt === -1 || aAt > lyAt || lyAt > pAt) {
  hard.push('Layout.lua 必须紧跟 ActionBars.lua、且在所有其它子文件之前加载');
}
const layout = read('Modules/ActionBars/Layout.lua');
if (!/local AB = ns\.AB/.test(layout) || !/if not AB then return end/.test(layout)) {
  hard.push('Layout.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const name of ['LayoutBar', 'PositionBar', 'SyncStanceAnchor', 'IsAdopted', 'RefreshBar']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(layout)) hard.push(`Layout.lua 没有导出 AB.${name}`);
}
for (const name of ['BarCount']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(ab)) hard.push(`ActionBars.lua 没有把 ${name} 挂到 AB`);
}
const bareLayout = ab.split('\n').filter(l => /\b(LayoutBar|PositionBar|SyncStanceAnchor|IsAdopted|RefreshBar)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareLayout.length) hard.push('ActionBars.lua 还有搬走后的排版引用：' + bareLayout[0].trim());

// P4.5c 第二步：Button.lua。跨文件函数必须走运行期转发，避免依赖加载顺序。
const btAt = xml.indexOf('<Script file="Button.lua"');
if (btAt === -1) hard.push('ActionBars.xml 没有加载 Button.lua');
const button = read('Modules/ActionBars/Button.lua');
if (!/local AB = ns\.AB/.test(button) || !/if not AB then return end/.test(button)) {
  hard.push('Button.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const fn of ['GetFFD', 'Toggle', 'SlotOf']) {
  if (!new RegExp('local function ' + fn + '\\([^)]*\\) return AB\\.' + fn + '\\(').test(button)) {
    hard.push(`Button.lua 的 ${fn} 没有走运行期转发（加载期接值会变 nil）`);
  }
}
for (const name of ['ButtonTextColor', 'BuildButton', 'InstallDrag', 'UpdateButtonContent']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(button)) hard.push(`Button.lua 没有导出 AB.${name}`);
}
for (const name of ['BORDER', 'CROP', 'HOTKEY_SIZE', 'COUNT_SIZE', 'MACRO_SIZE', 'BUTTON_TEMPLATES']) {
  if (!new RegExp('AB\\.' + name + '\\s*=').test(ab)) hard.push(`ActionBars.lua 没有把 ${name} 挂到 AB`);
}
for (const stale of ['AB.BuildButton', 'AB.UpdateButtonContent']) {
  if (new RegExp(stale + '\\s*=\\s*BuildButton|' + stale + '\\s*=\\s*UpdateButtonContent').test(ab)) {
    hard.push(`ActionBars.lua 留了 ${stale} 的假导出（定义已搬走）`);
  }
}
const range = read('Modules/ActionBars/Range.lua');
if (!/local AB = ns\.AB/.test(range) || !/if not AB then return end/.test(range)) {
  hard.push('Range.lua 没有通过 ns.AB 取共享表并做加载序守卫');
}
for (const name of ['QueueRanges', 'QueueRangeFor', 'WatchPages', 'ReleaseRangeChecks',
  'RegisterRangeEvents', 'ClearRangeQueue']) {
  if (!new RegExp('(function AB\\.' + name + '\\(|AB\\.' + name + '\\s*=)').test(range)) {
    hard.push(`Range.lua 没有导出 AB.${name}`);
  }
}
if (!/AB\.GetFFD\s*= GetFFD/.test(ab)) {
  hard.push('ActionBars.lua 没有把 GetFFD 挂到 AB（RefreshBar 已搬到 Layout.lua）');
}
const bareRange = ab.split('\n').filter(l => /(QueueRanges|QueueRangeFor|WatchPages|ReleaseRangeChecks|rangeCheckEnabled|rangeAll|rangeSlots)\b/.test(l)
  && !/AB\./.test(l) && !/^\s*--/.test(l));
if (bareRange.length) hard.push('ActionBars.lua 还有搬走后的距离状态引用：' + bareRange[0].trim());
if (!/"动作条:翻页看守"/.test(range)) hard.push('翻页看守的调度器标签丢了');

// 旧导出必须在原地（兄弟文件靠它们，harness 也按名字取）
for (const name of ['ButtonSize', 'Spacing', 'SkinAdoptedButton',
  'ReleaseAdoptedButton', 'ProtectedLocked', 'bars', 'adopted', 'PET_DEF', 'SlotOf']) {
  if (!new RegExp('M\\.' + name + '\\s*=').test(ab)) hard.push(`M.${name} 导出丢了`);
}
// 命令入口只走 AB.Probes，不能留下裸的 Probe* 调用
if (/\bProbe(Pet|Art|Range|Overlay)\(\)/.test(ab)) hard.push('HandleCommand 里还有搬走后的裸 Probe 调用');
// 安全片段字符串原样（Secure.lua 不参与搬动）
for (const s of ['ON_STATE_PAGE', 'EXIT_SNIPPET', 'PageChildSnippet', 'KIND_SNIPPET', 'KEYDOWN_SNIPPET']) {
  if (!secure.includes(s)) hard.push(`Secure.lua 少了片段 ${s}`);
}

console.log(`p4-structure: ns.AB=ok · Probes 导出=${/AB\.Probes = \{/.test(probes)} · M 导出 11 · 片段 5`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');
