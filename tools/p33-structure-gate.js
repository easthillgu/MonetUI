// P3.3 阶段闸门：页面文件必须都注册、Config.xml 加载顺序必须等于面板页签顺序。
// 静态检查，不建面板（harness 不跑 Config:Build）。
// Run: node tools/p33-structure-gate.js
const fs = require('fs');
const path = require('path');
const root = path.join(__dirname, '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8').replace(/\r?\n/g, '\n');

const EXPECT = [
  'theme', 'chat', 'skins', 'unitFrames', 'groups', 'actionBars', 'nameplates',
  'cooldown', 'minimap', 'infoBar', 'notify', 'tweaks', 'share', 'modules', 'cvar',
];
const hard = [];

// 每个 Pages 文件只能注册一个 key，且 key 必须与文件名一一对应
const pagesDir = path.join(root, 'Config/Pages');
const byKey = new Map();
for (const f of fs.readdirSync(pagesDir).filter(x => x.endsWith('.lua'))) {
  const src = read('Config/Pages/' + f);
  const m = src.match(/SimpleConfig:AddPage\(\{\s*key\s*=\s*"(\w+)"/);
  if (!m) { hard.push(`${f} 没有 AddPage 注册`); continue; }
  if (byKey.has(m[1])) hard.push(`key "${m[1]}" 被 ${f} 和 ${byKey.get(m[1])} 重复注册`);
  byKey.set(m[1], f);
}
for (const key of EXPECT) if (!byKey.has(key)) hard.push(`缺少页面文件：${key}`);

// Config.xml 的 Pages 脚本顺序 = 面板页签顺序
const xml = read('Config/Config.xml');
const ordered = [...xml.matchAll(/<Script file="Pages\/(\w+)\.lua"\/>/g)].map(m => m[1]);
const orderedKeys = ordered.map(f => {
  for (const [k, v] of byKey) if (v.replace(/\.lua$/, '') === f) return k;
  return '?' + f;
});
if (JSON.stringify(orderedKeys) !== JSON.stringify(EXPECT)) {
  hard.push(`Config.xml 页面顺序不符：期望 ${EXPECT.join(',')} 实得 ${orderedKeys.join(',')}`);
}

// 高度收口：除 EndPage 实现本身，不许再有手写 bodyHeight 结算
const all = ['Config/SimpleConfig.lua', ...[...byKey.values()].map(f => 'Config/Pages/' + f)]
  .map(read).join('\n');
const endCalls = all.split('\n').filter(l => /\bEndPage\(/.test(l) && !/function EndPage\(/.test(l)).length;
if (endCalls !== EXPECT.length) hard.push(`EndPage 调用 ${endCalls} 处，期望 ${EXPECT.length}`);
// EndPage 只认 Build 里那个 sec（或显式传 page）；传别的名字 = 读了未定义的全局（恒 nil，静默回落当前页）。
// 2026-12-09：Skins.lua 的 `EndPage(notifyPage)` 就是这么一条 —— notifyPage 只是 Notify.lua builder 里的局部，
// 这里永远拿到 nil，wuxian check 把它记成 unresolved 才被看见。
const badEndArgs = all.split('\n').filter(l =>
  /EndPage\(\s*[A-Za-z_]/.test(l) && !/EndPage\((page|sec)\)/.test(l));
if (badEndArgs.length) hard.push(`EndPage 传了非 sec/page 的名字（未定义全局）：${badEndArgs[0].trim()}`);
if (!/local pageDefs = \{\}/.test(all)) hard.push('模块级 pageDefs 注册表缺失');
// 拆文件后 EndPage 仍读 Build 的 sec/row upvalue：ctx.BeginPage 必须同步两者，
// 否则实机报 "attempt to perform indexed assignment on a nil value"（Theme.lua:EndPage）。
const ctxBlock = (all.match(/BeginPage = function\(key, caption\)[\s\S]*?\n        end,/) || [''])[0];
if (!/sec = page/.test(ctxBlock) || !/row = LayoutCursor\(0\)/.test(ctxBlock)) {
  hard.push('ctx.BeginPage 没有同步 Build 的 sec/row upvalue，EndPage 会写 nil');
}
if (/\n    pageDefs = \{\}/.test(all)) hard.push('Build 里还有 pageDefs = {}，会清掉加载期注册的页面');
const cfgSrc = read('Config/SimpleConfig.lua');
// C3 惰性建页（2026-12-09）：Build 只摆占位 + 页签，正文由 EnsurePage 在首次进入时建。
// 反过来说：这里必须**没有**"一口气跑完所有 builder"的循环，且 SelectPage 不许裸取未建页的 body。
if (/for _, def in ipairs\(pageDefs\) do def\.build\(\) end/.test(all)) {
  hard.push('Build 里还有"一次性跑完所有 builder"的循环（C3 惰性建页已撤掉它）');
}
if (!/pages\[def\.index\] = \{ index = def\.index, key = def\.key, caption = def\.title, build = def\.build \}/.test(cfgSrc)) {
  hard.push('Build 没有按注册序摆页面占位（C3）');
}
if (!/local function EnsurePage\(index\)/.test(cfgSrc)) hard.push('EnsurePage 不存在（C3 惰性建页）');
if (!/EnsurePage\(index\)/.test(cfgSrc)) hard.push('SelectPage 没有调 EnsurePage（先建后量）');
if (!/if pages\[i\]\.body then pages\[i\]\.body:SetShown/.test(cfgSrc)) {
  hard.push('SelectPage 裸取未建页的 body（惰性化后实机就是打开面板空白）');
}
if (!/function SimpleConfig:SelectPageByKey/.test(cfgSrc)) {
  hard.push('SelectPageByKey 缺失（按 key 跳页；C2 搜索也要用它）');
}
if (!/function SimpleConfig:Stats/.test(cfgSrc)) hard.push('Stats 缺失（首开读数 / harness 判据）');
// 首开耗时只能用高精度时钟（ns.Math:NowMs → GetTimePreciseSec / debugprofilestop）：
// 客户端 GetTime() 是"本帧开始时刻"，同一帧内两次读值恒等，
// 用它算出来永远 0.0 ms（2026-12-09 实机判例）。这里同时禁掉旧写法，免得又退回去。
if (!/debugprofilestop|ns\.Math:NowMs\(/.test(cfgSrc)) {
  hard.push('首开耗时没用高精度时钟（应走 ns.Math:NowMs / debugprofilestop；GetTime 在一帧内不前进）');
}
if (/\(GetTime\(\) - buildStart\) \* 1000/.test(cfgSrc)) {
  hard.push('首开耗时还在用 GetTime() 差值（一帧内恒 0.0 ms）');
}
// 配置面板自己的控件换肤必须走 SkinOwn（不进 Skins 的 undo/added），
// 否则关掉「界面美化」会把勾贴图 / 底衬 / 字体一起还原掉。
const skinSrc = read('Utils/Skin.lua');
if (!/function Skin:WithoutRecording/.test(skinSrc)) hard.push('Skin:WithoutRecording 不存在');
// P3.4：每个 checkbox 都要登记 refresher，Toggle / Show 打开面板时统一重读
if (!/checkBoxRefreshers\[#checkBoxRefreshers \+ 1\] = function\(\)/.test(cfgSrc)) {
  hard.push('MakeCheckbox 没有登记 refresher');
}
const declAt = cfgSrc.indexOf('local checkBoxRefreshers = {}');
const makeAt = cfgSrc.indexOf('local function MakeCheckbox');
if (declAt === -1 || declAt > makeAt) {
  hard.push('checkBoxRefreshers 的 local 声明必须在 MakeCheckbox 之前，否则运行时是全局 nil');
}
if (!/local function RefreshCheckboxes\(\)/.test(cfgSrc)) hard.push('RefreshCheckboxes 不存在');
const toggleShow = cfgSrc.slice(cfgSrc.indexOf('function SimpleConfig:Toggle()'));
const refreshCalls = (toggleShow.match(/RefreshCheckboxes\(\)/g) || []).length;
if (refreshCalls < 2) hard.push(`Toggle / Show 没有都调用 RefreshCheckboxes（实得 ${refreshCalls} 处）`);
const bareSkin = all.split('\n').filter(l =>
  /ns\.Skin:(CheckButton|TextTier)\(/.test(l) && !/SkinOwn|WithoutRecording/.test(l));
if (bareSkin.length) hard.push(`有 ${bareSkin.length} 处配置面板换肤没走 SkinOwn：${bareSkin[0].trim()}`);

const bodyLines = all.split('\n').filter(l => /\.bodyHeight\s*=\s*-row\.y/.test(l));
if (bodyLines.length !== 1 || !bodyLines[0].includes('(page or sec)')) {
  hard.push(`还有 ${bodyLines.length} 处手写 bodyHeight 结算（应只剩 EndPage 内一处）`);
}

console.log(`p33-structure: 页面文件 ${byKey.size} · Config.xml ${orderedKeys.length} · EndPage ${endCalls} · 手写高度 ${bodyLines.length}`);
for (const h of hard) console.log('  HARD ' + h);
if (hard.length) { console.log(`\nresult: ${hard.length} 处硬问题（退出码 1）`); process.exit(1); }
console.log('\nresult: no hard finding.');
