// Static checks for the skin layer that the game cannot tell us about offline.
//
// Everything here reads the Lua source and asserts a property that must hold. It exists because the
// defects it catches (a nil-method call that only fires on first use, a reversed gradient, a slider
// that never strips its trough) are all invisible until the player meets them in-game, and the game is
// not always online.
//
// Run: node tools/test-skin-lua.js
const fs = require('fs');
const path = require('path');

const linesOf = (p) => fs.readFileSync(path.join(__dirname, '..', p), 'utf8').split(/\r?\n/);
const srcOf = (p) => linesOf(p).join('\n');
const skin = srcOf('Utils/Skin.lua');
const widget = srcOf('Utils/Widget.lua');
const widgetLines = linesOf('Utils/Widget.lua');
const eventBus = srcOf('Utils/EventBus.lua');

// The skin *panel* files, concatenated: section 10 asserts the gap windows are actually wired up,
// and that means reading the per-window files, not just the dispatcher.
const skinPanelFiles = fs.readdirSync(path.join(__dirname, '..', 'Modules', 'Skins'))
  .filter(f => f.endsWith('.lua'));
const skinsFilesSrc = skinPanelFiles
  .map(f => srcOf(path.join('Modules', 'Skins', f)))
  .join('\n');
const skins = srcOf('Modules/Skins/Skins.lua');
const skinTemplates = srcOf('Utils/SkinTemplates.lua');

let bad = 0;
function check(label, ok, detail) {
  if (!ok) bad++;
  console.log(`  ${ok ? '[OK]  ' : '[FAIL]'} ${label}${detail ? '  —— ' + detail : ''}`);
}
function has(src, re, label) {
  const ok = re.test(src);
  check(label, ok, ok ? '' : '源码里找不到：' + re);
  return ok;
}
const lineOf = (src, re) => src.split('\n').findIndex(l => re.test(l)) + 1;

console.log('=== 皮肤层静态检查（离线可跑，代替等游戏上线）===\n');

// ---------------------------------------------------------------- 1
console.log('[1] 方法调用必须真有定义');
// Widget:Hairline 曾经调用 self:Track(tex)，而 Track 只定义在 Skin 上 —— 每次调用必崩。
// self:Hide / self:Show 等是 WoW API 的 Frame 方法，不是本文件的，排除掉。
const engine = new Set(['Hide', 'Show', 'SetScript', 'HookScript', 'GetObjectType', 'IsObjectType']);

// 只扫代码，不扫注释：注释里出现的 self:X 是解释性文字（比如"这里以前写的是 self:Track"），
// 当成调用会让这一节永远红。
const codeOnly = (src) => src.split('\n')
  .filter(l => !/^\s*--/.test(l))
  .join('\n');

function undefinedSelfCalls(src, methods) {
  const calls = [...codeOnly(src).matchAll(/\bself:(\w+)\(/g)].map(m => m[1]);
  return [...new Set(calls)].filter(n => !methods.includes(n) && !engine.has(n));
}
const widgetMethods = [...widget.matchAll(/function Widget:(\w+)\(/g)].map(m => m[1]);
const skinMethods = [...skin.matchAll(/function Skin:(\w+)\(/g)].map(m => m[1]);

const missingWidget = undefinedSelfCalls(widget, widgetMethods);
const missingSkin = undefinedSelfCalls(skin, skinMethods);
check(`Widget 的 self:X 全部有定义（缺失: ${missingWidget.join(',') || '无'}）`, missingWidget.length === 0);
check(`Skin 的 self:X 全部有定义（缺失: ${missingSkin.join(',') || '无'}）`, missingSkin.length === 0);
has(skin, /function Skin:ControlState\(/, '新加的 Skin:ControlState 已定义');
has(skin, /function Skin:UpdateTabState\(/, '新加的 Skin:UpdateTabState 已定义');
has(skins, /function M:Apply\b/, 'M:Apply 仍在（ControlState / RefreshThemes 依赖它）');
// 回归断言：注释里可以解释这段历史，但代码里不能再调用它。
check('Widget.lua 代码里没有 self:Track（只剩注释里解释这段历史）',
      !widgetLines.some(l => /self:Track\(/.test(l) && !/^\s*--/.test(l)));

// 1b: 主题回调 / Track 名册只增不减会让反复开关皮肤越来越慢（tinters 每次 RefreshThemes 都跑）。
console.log('\n[1b] 主题回调与 Track 名册的注销句柄');
check('Track 按对象去重', /if frame and self\.recording and not trackedFrames\[frame\]/.test(skin));
check('Skin:Untrack 已定义（Rollback 可销账）', /function Skin:Untrack\(frame\)/.test(skin));
check('Skin:OnTheme 接受 owner 并返回 Cancel 句柄',
      /function Skin:OnTheme\(fn, owner\)/.test(skin) && /Cancel = function\(\)/.test(skin));
check('Skin:ClearTintersFor 已定义', /function Skin:ClearTintersFor\(owner\)/.test(skin));
check('轮询键表按版本号缓存（登记 / 注销时重建）',
      /if c and c\.version == keyVersion then return c\.list end/.test(widget)
      && (widget.match(/BumpKeys\(\)/g) || []).length >= 3);
check('hover / show 两路共用可见性缓存（WatchVisibility：挂事件通道的框直接吃 pollVis）',
      /local function WatchVisibility\(st, frame, now\)/.test(widget)
      && /visHooked\[frame\] and pollVis\[frame\]/.test(widget)
      && (widget.match(/WatchVisibility\(st, frame, now\)/g) || []).length >= 2);
const onThemeCalls = (skin.match(/self:OnTheme\(/g) || []).length;
const ownedTints = (skin.match(/self:Record\(function\(\) self:ClearTintersFor\(/g) || []).length;
check('Skin.lua 每一处 OnTheme 都有 owner 销账', onThemeCalls === ownedTints,
      'OnTheme=' + onThemeCalls + ' 销账=' + ownedTints);
const system = srcOf('Modules/Skins/System.lua');
check('System.lua 四处 owner 主题回调都在 undo 里销账',
      (system.match(/Skin:ClearTintersFor\(/g) || []).length >= 4,
      '找到 ' + (system.match(/Skin:ClearTintersFor\(/g) || []).length + ' 处');

// ---------------------------------------------------------------- 2
console.log('\n[2] 阴影渐变方向：贴近边框的一端必须是实色');
// SetGradient 的 minC 在 VERTICAL 底 / HORIZONTAL 左。四条 strip 里，贴近边框的端各在哪个位置，
// 决定了参数顺序。原来的 top/bot 传反了：阴影从边框处的 0 alpha 渐变到空中的 0.55 —— 变成光晕。
const stripCall = (name) => {
  const m = new RegExp(`local ${name} = Strip\\("(\\w+)", (\\w+), (\\w+)`).exec(widget);
  return m ? { orient: m[1], min: m[2], max: m[3] } : null;
};
const nearEnd = { top: 'min', bot: 'max', lef: 'max', rig: 'min' };
const expectOrient = { top: 'VERTICAL', bot: 'VERTICAL', lef: 'HORIZONTAL', rig: 'HORIZONTAL' };
for (const name of ['top', 'bot', 'lef', 'rig']) {
  const s = stripCall(name);
  if (!s) { check(`${name} strip 找得到`, false, 'Shadow 里没有这条 Strip 调用'); continue; }
  const got = s.min === 'near' ? 'min' : 'max';
  check(`${name}：贴近边框的一端是 near（当前 min=${s.min} max=${s.max}）`,
        got === nearEnd[name] && s.orient === expectOrient[name],
        `期望 ${expectOrient[name]}，near 落在 ${nearEnd[name]}`);
}

// ---------------------------------------------------------------- 3
console.log('\n[3] 控件皮肤必须剥掉暴雪原画');
// Skin:Slider 曾经是唯一不调 Strip 的控件 helper，暴雪蓝色滑轨整条留在 Monet 板下面。
const sliderBody = /function Skin:Slider\(([^)]*)\)([\s\S]*?)\nend/.exec(skin);
check('找得到 Skin:Slider', !!sliderBody);
if (sliderBody) {
  const body = sliderBody[0];
  check('Skin:Slider 调用了 Strip', /self:Strip\(/.test(body));
  check('thumb 在 Strip 之前取出（否则会被 Strip 一起淡掉）',
        body.indexOf('GetThumbTexture') > -1 && body.indexOf('GetThumbTexture') < body.indexOf('self:Strip('),
        `thumb@${body.indexOf('GetThumbTexture')} Strip@${body.indexOf('self:Strip(')}`);
  check('Strip 用 keepTexture 保住了 thumb', /keepTexture\s*=\s*thumb/.test(body));
  check('贴图切换走 SwapArt（可回滚），不是裸 SetTexture',
        /self:SwapArt\(thumb/.test(body) && !/pcall\(thumb\.SetTexture/.test(body));
}

// ---------------------------------------------------------------- 4
console.log('\n[4] Tab 必须表达选中态');
// Strip 会淡掉 SelectedTexture，所以下划线是唯一的状态载体，必须跟着 IsSelected 走。
has(skin, /IsSelected/, '读 tab:IsSelected()');
has(skin, /PanelTemplates_SelectTab/, '挂了 PanelTemplates_SelectTab / DeselectTab');
has(skin, /Media:SnapUnit\(2\)/, '下划线高度走 SnapUnit（裸 2 单位在 0.71 缩放下变 1.42px，会发虚）');
const tabBody = /function Skin:Tab\(([^)]*)\)([\s\S]*?)\nend/.exec(skin);
check('Skin:Tab 每次应用都刷新状态', tabBody && /self:UpdateTabState\(tab\)/.test(tabBody[0]));

// ---------------------------------------------------------------- 5
console.log('\n[5] RadioButton 不能被当成 CheckButton');
// GetObjectType 对 radio 返回 "RadioButton"；不单独分支的话每个单选钮都会拿到勾号。
has(skin, /function Skin:RadioButton\(/, 'Skin:RadioButton 已定义');
has(skins, /Skin:RadioButton\(button/, 'M:Buttons 分派 RadioButton');
// 2026-10-30 起 SkinButtonsIn 走 pcall 点号调用（forbidden 对象上冒号调用会把 self 传错）
has(skins, /pcall\(Skin\.RadioButton, Skin, child, opts\)/, 'M:SkinButtonsIn 分派 RadioButton');
has(skin, /SwapArt\(checked, "monet_radio"\)/, '用的是 monet_radio（monet_check 会画成勾）');
// 2026-12-16 起 check/radio 走零材质顶点形状：SwapArt 把这两个键映射成 Widget:Shape 菱形（不再读 BLP）。
has(skin, /monet_radio\s*=\s*\{\s*kind\s*=\s*"diamond"/, 'monet_radio 映射到零材质顶点菱形');
has(skin, /monet_check\s*=\s*\{\s*kind\s*=\s*"diamond"/, 'monet_check 映射到零材质顶点菱形');

// ---------------------------------------------------------------- 6
console.log('\n[6] 缩放变化必须重建边框几何');
// edgeSize / inset 全部由 Media:Mult()（读 uiScale CVar）推导，之前没有任何地方监听 UI_SCALE_CHANGED。
has(widget, /function Widget:ApplyBackdrop\(/, 'ApplyBackdrop 已从 Theme 里拆出');
has(widget, /ApplyBackdrop\(frame, opts\)/, 'ApplyBackdrop 至少被 Theme 调一次');
has(widget, /function Widget:RefreshThemes\(rescale\)/, 'RefreshThemes 接受 rescale');
has(skins, /"UI_SCALE_CHANGED"/, 'Skins 监听 UI_SCALE_CHANGED');
has(skins, /Widget:RefreshThemes\(true\)/, '缩放变化带着 rescale=true 重建边框');
check('Theme 不再自己算 edgeSize（已移交 ApplyBackdrop）',
      !/function Widget:Theme[\s\S]*?edgeSize = opts\.thickness/.test(widget));

// ---------------------------------------------------------------- 7
console.log('\n[7] 失败只报一次，不刷屏');
has(eventBus, /local reported\s*=\s*\{\}/, 'EventBus 有 reported 表');
has(eventBus, /if n == 1 then/, 'EventBus 只在首次失败时 print');
check('EventBus 的 print 在首次判断之内', /if n == 1 then[\s\S]{0,200}print\(/.test(eventBus));
has(skins, /__applyFailed/, 'M:Apply 记住已失败的面板');
check('失败 print 在 __applyFailed 判断之内', /if not entry\.__applyFailed then[\s\S]{0,240}Print\(/.test(skins));

// ---------------------------------------------------------------- 8
console.log('\n[8] 按下 / 禁用态必须有表现（轮询，不写暴雪框的脚本槽）');
// 2026-10-30 起 HookScript / hooksecurefunc 全面停用（AGENTS：往暴雪框的脚本/方法槽写东西=污染，
// 法术书图标 OnIconEnter → ClearOnBarHighlightMarks 就是这么被带脏的）。按下/悬停改由
// Widget:HoverWatch 轮询、enabled 改由 Widget:PollWatch 每 0.2 秒比一次 —— 断言这条路径在，
// 且旧的挂钩写法没有悄悄回来。
has(skin, /Widget:HoverWatch\(control, apply, apply, function\(\)\s*\n\s*pressed = true/,
    'OnDown 走 HoverWatch 轮询（不再 HookScript）');
has(skin, /pressed = false; apply\(\)\s*\n\s*end\)/, 'OnUp 走 HoverWatch 轮询');
check('不再往暴雪控件挂 OnDown/OnUp 脚本', !/HookScript\("OnDown"|HookScript\("OnUp"/.test(skin));
check('不再在 Skin.lua 里直接 hooksecurefunc', !/hooksecurefunc\(/.test(codeOnly(skin)));
has(skin, /Widget:PollWatch\(control, checkState\)/,
    'enabled 兜底仍走 PollWatch（自建控件改走 StateHooks，暴雪控件只能比状态）');
// 2026-11-12 校准：Skin:Button 的 self:ControlState 在 L1287，函数头在 L1251，
// 旧的 1200 字符窗已经量不到（CheckButton 那条用 2500 一直过）。按函数体实际长度给。
check('ControlState 从不在 Skin:Button 里被跳过',
      /function Skin:Button[\s\S]{0,2500}self:ControlState\(/.test(skin));
check('ControlState 从不在 Skin:CheckButton 里被跳过',
      /function Skin:CheckButton[\s\S]{0,2500}self:ControlState\(/.test(skin));

// ---------------------------------------------------------------- 9
console.log('\n[9] 控件尺寸一律走 SnapUnit');
// Widget.lua 自己的注释：所有交给引擎的尺寸都走 Size/Width/Height，裸尺寸就是漏出像素网格的尺寸。
// 唯一的例外是阴影的四条 strip：reach 是"离边框多远"，由 opts.reach（物理像素）推导，
// 它不是控件尺寸，跟着缩放走反而会把阴影范围改变。这四条单独放行，且理由写在这里。
const shadowReachLines = new Set();
widgetLines.forEach((l, i) => {
  if (/^\s*(top|bot|lef|rig):Set(Height|Width)\(reach\)/.test(l)) shadowReachLines.add(i);
});
check('阴影四条 strip 仍然是 reach（D9 的唯一例外）', shadowReachLines.size === 4,
      `找到 ${shadowReachLines.size} 条`);

const offenders = [];
widgetLines.forEach((l, i) => {
  const m = /(\w+):Set(Size|Width|Height)\(([^)]*)\)/.exec(l);
  if (!m) return;
  if (/^\s*--/.test(l)) return;                       // 注释
  if (shadowReachLines.has(i)) return;               // 阴影 reach，见上
  const [, obj, , args] = m;
  if (obj === 'frame') return;                       // Size/Width/Height 的本体
  // 扫整行而不是参数：`(opts.height or 9) * Media:Mult()` 的参数在第一个 ')' 就断了，
  // 只看 args 会漏掉这个已经按物理像素换算过的写法。
  if (/SnapUnit|Media:Mult/.test(l)) return;
  if (args === 'pixel, pixel') return;               // pixel glow 的点，定义见下一条校验
  offenders.push(`L${i + 1} ${l.trim()}`);
});
check(`Widget.lua 的 SetSize/Width/Height 都已吸附（发现: ${offenders.join(' ; ') || '无'}）`,
      offenders.length === 0);
// 上面放行的 `tex:SetSize(pixel, pixel)`（pixel glow 点阵）依赖 pixel 是物理像素换算值：
// `local pixel = (opts.pixel or 2) * mult / scale`。定义一旦不再是这个形状，放行就不成立。
const pixelDef = widgetLines.find(l => /local pixel\s*=/.test(l));
check('pixel glow 的 pixel 定义仍是物理像素换算（* mult / scale）',
      !!pixelDef && /mult\s*\/\s*scale/.test(pixelDef),
      pixelDef ? pixelDef.trim() : '没找到 local pixel 定义');

// ---------------------------------------------------------------- 10
console.log('\n[10] 缺口窗口必须真的接上了');
// 这几个窗口此前完全没有 handler：ItemRefTooltip / TradeFrame / EditModeManager / ChatFrame /
// SpellBook / ObjectiveTracker。名字进了 frames 名单不等于皮肤碰了它，所以断言有实际取用路径。
const registered = [...skinsFilesSrc.matchAll(/M:Panel\("(\w+)"/g)].map(m => m[1]);
// 名单以实机真名为准：Trade.lua 注释记过 —— 12.1.5 上判定/取消是 TradeFrameTradeButton /
// TradeFrameCancelButton，AcceptTradeButton / CancelTradeButton 这对旧名根本不存在。
const required = {
  trade:          ['TradeFrame', 'TradeFrameTradeButton', 'TradeFrameCancelButton'],
  editmode:       ['EditModeManagerFrame', 'EditModeSystemSettingsDialog'],
  // 2026-11-12 按 §8.104 死名定案校准：1.60 频道 UI 真身 ChannelFrame / CreateChannelPopup，
  // 技能书真身 PlayerSpellsFrame。旧的 ChatChannelManagerPopup / SpellBookFrame /
  // PlayerSpellsTab1 在 1.60 全不存在，名单里已摘掉，别再拿它们当正确性依据。
  chat:           ['ChatFrame1', 'ChatFrame1EditBox', 'CreateChannelPopup'],
  playerspells:   ['PlayerSpellsFrame', 'PlayerSpellsFrameCloseButton', 'HeroTalentsSelectionDialog'],
  objectivetracker: ['ObjectiveTrackerFrame', 'ObjectiveTrackerHeader'],
  tooltip:        ['ItemRefTooltip'],
};
for (const [key, names] of Object.entries(required)) {
  check(`面板 ${key} 已注册`, registered.includes(key),
        registered.includes(key) ? '' : '已注册的有: ' + registered.join(', '));
  const missing = names.filter(n => !skinsFilesSrc.includes(`"${n}"`));
  check(`面板 ${key} 引用了 ${names.length} 个窗口（缺: ${missing.join(',') || '无'}）`, missing.length === 0);
}
// 邮件滚动框曾经把子窗口 InboxFrame 直接当滚动框传进 Skin:ScrollFrame —— 拿不到 ScrollBar 成员，
// 函数静默返回，邮件列表的滚动条从来没被换过。现在走 Skin:Need 点路径（错名会在账本里留 ✗）。
// 2026-11-12 校准：11-05 实机确认三种 …MailListScrollFrame 拼法在 1.60 都没有实名，
// 收件箱滚动区是 ScrollBox + MinimalScrollBar，点名整组摘掉、由 MAIL_FRAMES 的 deep 接住。
// 断言改成「主框仍走点路径」+「死名不许回来」，不再拿不存在的名字当正确性依据。
has(skinsFilesSrc, /Skin:Need\("MailFrame"\)/, '邮箱主框走 Skin:Need 点路径');
check('收件箱不再点名 ...MailListScrollFrame 死名',
      !/Skin:Need\("[^"]*MailListScrollFrame"\)/.test(skinsFilesSrc));
check('Skin:ScrollFrame 不再直接收 frame.InboxFrame（那是子窗口不是滚动框）',
      !/Skin:ScrollFrame\(frame\.InboxFrame\s+or/.test(skinsFilesSrc));

// ---------------------------------------------------------------- 11
console.log('\n[11] IsMouseOver 必须走守卫');
// 客户端把 IsMouseOver 的返回值标为 SecretWhenAnchoringSecret：锚定机密时返回**机密布尔**，
// 而 `not secret` / `secret and x` 都会报错。pcall 救不了 —— 调用成功、只是结果机密。
// 所以全项目只允许 Widget:IsMouseOver 一个入口。
has(widget, /function Widget:IsMouseOver\(/, 'Widget:IsMouseOver 已定义');
check('守卫先测机密、后做比较（顺序反了 value == nil 自己就会报错）',
      /issecretvalue\(value\)[\s\S]{0,160}value == nil/.test(widget));
const bareMouseOver = [];
for (const f of ['Utils/Widget.lua', 'Utils/Skin.lua', 'Modules/UnitFrames/UnitFrames.lua']) {
  linesOf(f).forEach((l, i) => {
    if (/^\s*--/.test(l)) return;
    if (/(?<![\w:.])[\w.]+:IsMouseOver\(/.test(l) && !/Widget:IsMouseOver/.test(l)) {
      bareMouseOver.push(`${f}:${i + 1} ${l.trim()}`);
    }
  });
}
check(`没有裸 IsMouseOver 调用（发现: ${bareMouseOver.join(' ; ') || '无'}）`, bareMouseOver.length === 0);

// ---------------------------------------------------------------- 12
console.log('\n[12] 发丝线必须做纹素吸附');
// 单行不透明贴图,放在半纹素位置就只是糊。动画填充相反（吸附会让进度条一像素一像素地跳），
// 所以这是逐贴图设置,不是全局开关。
const hairBody = /function Widget:Hairline[\s\S]*?\nend/.exec(widget);
check('Widget:Hairline 打开了 SetSnapToPixelGrid', hairBody && /SetSnapToPixelGrid, tex, true/.test(hairBody[0]));

// ---------------------------------------------------------------- 13
console.log('\n[13] 目标光环走 B 方案（原生 AuraContainer），A 方案必须可回滚');
// A 方案（借 TargetFrame 的光环子帧）超的是一整段代码，回滚就是「删掉块注释的两个标记」，
// 所以这里守的不变量是：A 段完整躺在注释里、注释外没有活引用、B 段的硬约束都还在。
// 2026-10-26 拆文件（fbf7bd4）后这套整体搬进 Auras.lua，UnitFrames.lua 只剩 M.auras.* 调用 ——
// 断言跟着文件走（旧版盯 UnitFrames.lua，拆完就全红了）。
const aurLines = linesOf('Modules/UnitFrames/Auras.lua');
const uf = srcOf('Modules/UnitFrames/UnitFrames.lua');
const openAt = aurLines.findIndex(l => l.trim() === '--[==[');
const closeAt = aurLines.findIndex(l => l.trim() === ']==]');

check('A 方案的块注释成对', openAt >= 0 && closeAt > openAt, `open=${openAt + 1} close=${closeAt + 1}`);
check('块注释内没有提前出现 ]==]',
      openAt >= 0 && closeAt > openAt && aurLines.slice(openAt + 1, closeAt).every(l => !l.includes(']==]')));

// A 段的每一根骨头都还在注释范围内
for (const marker of ['TARGET_AURA_CHILDREN', 'local function AuraChild', 'local function StackTargetAuras',
                      'local function BorrowTargetAuras', 'function RestoreTargetAuras', 'local function HookAuraRelayout']) {
  const at = aurLines.findIndex(l => l.includes(marker));
  check(`A 的 ${marker} 完整保留在注释里`, at > openAt && at < closeAt, `L${at + 1}`);
}

// 注释之外不许再有活引用，否则删注释回滚会立刻撞上重复定义 / 未定义
const liveRefs = [];
aurLines.forEach((l, i) => {
  if (i > openAt && i < closeAt) return;
  if (/^\s*--/.test(l)) return;
  for (const name of ['BorrowTargetAuras', 'RestoreTargetAuras', 'StackTargetAuras',
                      'HookAuraRelayout', 'blizzardAuras', 'TARGET_AURA_CHILDREN', 'AuraChild']) {
    if (new RegExp(`\\b${name}\\b`).test(l)) liveRefs.push(`L${i + 1} ${name}`);
  }
});
check(`A 的函数在注释外零引用（发现: ${liveRefs.join(', ') || '无'}）`, liveRefs.length === 0);
check('RefreshUnit 调的是 M.auras.EnsureTargetAuras（拆文件后经模块表）',
      /if unit == "target" and M\.auras then M\.auras\.EnsureTargetAuras\(frame\) end/.test(uf));

// B 方案的硬约束（每一条都是 EllesmereUI 在同一个客户端上踩出来的）
const liveUf = aurLines.filter((_, i) => !(i > openAt && i < closeAt)).join('\n');
for (const [label, re] of Object.entries({
  // 2026-11 起统一走 Compat 漏斗（里面才调 LoadAddOn）；两种写法都认。
  '先加载 Blizzard_AuraContainer': /(?:LoadAddOn[\s\S]{0,40}Blizzard_AuraContainer|Compat:EnsureAddOnLoaded\("Blizzard_AuraContainer"\))/,
  'CreateFrame AuraContainer + CustomAuraContainerTemplate': /CreateFrame, "AuraContainer", nil, parent, "CustomAuraContainerTemplate"/,
  // 冒号写法与 pcall 写法等价；2026-11 收口后全仓统一走 pcall，两种都认。
  '建容器先给可渲染矩形 SetSize(1,1)': /(?:container:SetSize\(1, 1\)|pcall\(container\.SetSize, container, 1, 1\))/,
  'AddAuraGroup 传 initializeFrame': /AddAuraGroup, container, key, filterString, opts/,
  // 两条之间隔着 SetEnabled(true) 这一道门（失败要 Discard，不能进 UpdateAll），
  // 所以只判**先后**：SetUnit → … → UpdateAllAuras，不卡行距。
  'SetUnit + UpdateAllAuras': /(?:pcall\(container\.SetUnit, container, "target"\)|SetUnit, container, "target")[\s\S]{0,400}UpdateAllAuras, container/,
  '关掉引擎按钮的点击（否则吃掉换目标）': /SetMouseClickEnabled, button, false/,
  // 字体先建好（EnsureAuraTexts 内部 SetFont）再 SetApplicationCount。拆函数后两步隔几百行，
  // 断言**调用顺序**而不是行距。
  'EnsureAuraTexts 在 SetApplicationCount 之前': /pcall\(EnsureAuraTexts, button, cd, spec\)[\s\S]{0,400}pcall\(button\.SetApplicationCount/,
  '两代 Flow/AuraLayout setter 兜底': /FlowCall\(container, "SetFlowLayoutAnchorPoint", "SetAuraLayoutAnchorPoint"/,
})) check(label, re.test(liveUf));

// 主题变化：2026-10-25 判例 —— **绝不重建容器**（重建后那批按钮被我们碰过，引擎在战斗里再写
// 它们就被记成 MonetUI → 连环 ADDON_ACTION_BLOCKED UNKNOWN() ×11，只有 /reload 能清）。
// 处理器只许重涂（Apply / UpdateAll），不许出现 Rebuild / CreateAuraContainer。
// 2026-11-15（§8.125）追加：必须走 M:Apply()（Apply 末尾自带 UpdateAll）—— 只 UpdateAll 会漏掉
// 血条填充 / 空槽 / 能量条这类"建框时一次涂、之后没人重涂"的颜色，实机表现＝换地图配色不变。
// 处理器体可能超过 400 字（含多段判例注释），所以按"下一个 EventBus:Register"截断，不卡长度。
const themeAt = uf.indexOf('EventBus:Register("MONETUI_THEME_CHANGED"');
const nextRegAt = themeAt < 0 ? -1 : uf.indexOf('EventBus:Register(', themeAt + 1);
const themeHandler = themeAt < 0 ? null : uf.slice(themeAt, nextRegAt > 0 ? nextRegAt : themeAt + 1600);
check('MONETUI_THEME_CHANGED 处理器存在', !!themeHandler);
check('主题变化只重涂、不重建容器（2026-10-25 判例）',
      !!themeHandler && /M:(?:Apply|UpdateAll)\(\)/.test(themeHandler)
      && !/Rebuild|CreateAuraContainer/.test(themeHandler));

// ---------------------------------------------------------------- 14
console.log('\n[14] 姓名板不给减益换皮（2026-10-28 玩家拍板：维持现状）');
// 曾经的 B1（借 Blizzard AurasFrame 打补丁，DressDebuff* 一族 + borderSource 记账）已整段移除。
// 现在的口径是"暴雪画的一律压掉"：HideBlizzardPlate 把 base 的全部子框（含动态再建的
// BuffListFrame 一族）alpha 压 0，只留我们自绘的牌（2026-10-28 HANDOFF 3.28）。
// 这里守两件事：换皮代码不悄悄长回来、压制路径保持完整。
const np = srcOf('Modules/Nameplates/Nameplates.lua');
check('减益换皮代码不在了（DressDebuff* / AnchorDebuffs / borderSource）',
      !/DressDebuff|AnchorDebuffs|borderSource/.test(np));
check('不给暴雪光环按钮挂 OnShow 钩子', !/HookScript,\s*child,\s*"OnShow"/.test(np));
// 2026-11 重写：兄弟子框压制从"一次扫平铺"改成**节点级账本**（fadedNodes / pendingRestores）——
// 每块暴雪牌的全部子框（含引擎动态再建的 BuffListFrame 一族）逐节点记账，还原时按节点自己
// 的 alpha 归还，跨牌换单位也跟着节点走。断言跟着新结构走，判据一条不松：
//   · 取子框只有一个漏斗 ChildrenOf（多返回值包表）；
//   · 压制只用 SetAlpha(0)，绝不 Hide（C++ 点击区锚在血条/名字上）；
//   · 还原按记录的原 alpha 回写，失败进 pendingRestores 重试，不清账。
has(np, /local function ChildrenOf\(frame\)/, '取子框只有 ChildrenOf 一个漏斗');
// 断言**代码**，不是注释。2026-11-03 的 71085819 把取子框改成 `local kids = base:GetChildren()`
// + `for i = 1, #kids`：GetChildren 返回的是多返回值，kids 于是是**第一个子框**（userdata），
// `#kids` 直接抛 —— 兄弟子框压暗整段从那天起就没跑过。而旧断言
// `/ipairs\(\{ base:GetChildren\(\) \}\)/` 当时**是绿的**：它匹配到的是描述旧写法的那句注释。
// 所以这里先把注释剥掉再判（全仓同款形状另由 tools/audit-multireturn.js 兜）。
const bodyOf = (src, sig) => {
    const re = new RegExp(sig.replace(/[()]/g, '\\$&') + '[\\s\\S]*?\\r?\\nend\\r?\\n');
    const m = src.match(re);
    if (!m) return '';
    return m[0].split(/\r?\n/)
        .filter((l) => !l.trim().startsWith('--'))
        .map((l) => l.replace(/\s--.*$/, ''))
        .join('\n');
};
const stripComments = (src) => src.split(/\r?\n/)
    .filter((l) => !l.trim().startsWith('--'))
    .map((l) => l.replace(/\s--.*$/, ''))
    .join('\n');
const npCode = stripComments(np);
// 2026-11-27：包表动作下沉到 Widget:ChildrenOf（全仓唯一漏斗），本地 helper 改为委托；
// 两种写法都承认，但必须能证明多返回值被整组收进表（不能是裸 GetChildren）。
const npChildrenBody = bodyOf(np, 'local function ChildrenOf(frame)');
check('ChildrenOf 把 GetChildren 的多返回值包成表（内联或委托 Widget:ChildrenOf）',
      /return \{ *frame:GetChildren\(\) *\}/.test(npChildrenBody) ||
      (/ns\.Widget:ChildrenOf\(frame\)/.test(npChildrenBody) &&
       /return kids/.test(npChildrenBody)));
check('代码里没有裸调 GetChildren 的多返回值（剥注释后判代码）',
      !/= *frame:GetChildren\(\)/.test(npCode) && !/ipairs\(frame:GetChildren\(\)\)/.test(npCode));
has(np, /local function FadeNativeNode\(obj, base, plate, deep\)/, '节点级压制 FadeNativeNode 已定义');
check('节点压 alpha 0（不是 Hide，保住 C++ 点击区）',
      /pcall\(obj\.SetAlpha, obj, 0\)/.test(bodyOf(np, 'local function FadeNativeNode(obj, base, plate, deep)')));
has(np, /local function RestoreNativeBase\(base\)/, '有还原创（模块关掉原样归还）');
check('还原按节点记录的原 alpha 回写（不是统一顶 1）',
      /rec\.alpha/.test(bodyOf(np, 'local function RestoreNativeBase(base)')));
has(np, /pendingRestores\[base\] = true/, '还原失败进重试账本，不当成已归还');
has(np, /local function HideBlizzardPlate\(base, plate\)[\s\S]*?FadeBlizzardTree\(base, plate\)/, 'HideBlizzardPlate 里真的调了');
has(np, /for i = 1, #plate\.fastFaded/, '逐帧复查已知快节点（alpha 被顶回来会再压）');
check('绝不在暴雪框上写字段的纪律注释还在', /绝不往暴雪的框体[\s\S]{0,80}上写字段/.test(np));

// ---------------------------------------------------------------- 15
console.log('\n[15] 默认配色 = 河林（2026-11-12 作者拍板：很喜欢，拿它当默认）');
// 两层都要在：① 引擎层——认不出的地图经 SetFallbackEnv 落到河林环境
// （mapID 2548，MonetColorMapData 实测行 h=137.6 s=0.305 l=0.269）；
// ② MonetUI 层——引擎缺失/关闭时的 FALLBACK 表 = 引擎对河林环境的实机派生值。
// 数值不是手调的：LMC.ComputeEdgeColor / ComputeAmbientTint / ComputeHighlightWash /
// ComputeNeutral + GetRules 实机算出的逐位结果；引擎规则改版后应重跑再同步
// （与 Color.lua FALLBACK 头注释同源）。
const colorSrc = srcOf('Utils/Color.lua');
has(colorSrc, /pcall\(LMC\.SetFallbackEnv,\s*LMC,\s*137\.6,\s*0\.305,\s*0\.269\)/,
    '引擎 fallbackEnv 走 SetFallbackEnv 官方通道喂河林环境');
has(colorSrc, /edge\s*=\s*\{\s*r = 0\.809,\s*g = 0\.653,\s*b = 0\.763,\s*a = 0\.800\s*\}/,
    'FALLBACK.edge = 河林派生值（引擎实测）');
has(colorSrc, /ambient\s*=\s*\{\s*r = 0\.261,\s*g = 0\.248,\s*b = 0\.290,\s*a = 0\.253\s*\}/,
    'FALLBACK.ambient = 河林派生值（引擎实测）');
has(colorSrc, /highlight\s*=\s*\{\s*r = 0\.497,\s*g = 0\.541,\s*b = 0\.532,\s*a = 0\.50\s*\}/,
    'FALLBACK.highlight = 河林派生值（RGB 引擎实测，alpha 沿用原值）');
has(colorSrc, /neutral\s*=\s*\{\s*r = 0\.726,\s*g = 0\.736,\s*b = 0\.729,\s*a = 0\.85\s*\}/,
    'FALLBACK.neutral = 河林派生值（RGB 引擎实测，alpha 沿用原值）');
has(colorSrc, /primary\s*=\s*\{\s*r = 0\.809,\s*g = 0\.653,\s*b = 0\.763,\s*a = 1\.00\s*\}/,
    'FALLBACK.primary = 河林 edge RGB');
// 功能色不跟着环境换（文件头设计口径：never Monetised）—— 河林化不许顺手改这三行。
has(colorSrc, /health\s*=\s*\{\s*r = 0\.24,\s*g = 0\.90,\s*b = 0\.28,\s*a = 1\.00\s*\}/,
    'FALLBACK.health 功能色不 Monet 化（不跟环境换）');

// ---------------------------------------------------------------- 16
console.log('\n[16] 窗口件「压过又回来 / 登录那拍还没出生」（2026-11-13 §8.112 实机判例）');
// 两条实机缺陷：① 世界地图 / 试衣间的 ↗↙ 在登录那拍是 0x0（窗口藏着，模板没给尺寸），
// 尺寸门判 nil，而容器没有显示轮询 ⇒ 永远是暴雪红钮（实测 atlas 仍 RedButton-Expand/Condense）；
// ② close 外面那层 8 条 1px 装饰框被暴雪抬回 α0.80（hidden=Y 而 α≠0），而 CloseButtonByArt
// 换过图之后跟着 atlas 签名一起早退 ⇒ 全局补扫永不复检。
const mmFrameBody = /function Skin:MaximizeMinimizeFrame\(host\)([\s\S]*?)\nend/.exec(skin);
check('MaximizeMinimizeFrame 已定义', !!mmFrameBody);
check('方向钮容器登记显示轮询（0x0 的钮等显示那拍尺寸落地再认）',
      !!mmFrameBody && /Marked\(host, "mmFrameWatch"\)/.test(mmFrameBody[1])
        && /Widget:ShowWatch\(host, MaximizeMinimizeFrameOnShow\)/.test(mmFrameBody[1]));
has(skin, /local function MaximizeMinimizeFrameOnShow\(host\)/,
    '显示回调是稳定引用（ShowWatch 按函数身份去重）');

const closeByArt = /function Skin:CloseButtonByArt\(button\)([\s\S]*?)\nend/.exec(skin);
check('CloseButtonByArt 已定义', !!closeByArt);
if (closeByArt) {
  const b = closeByArt[1];
  const iMark = b.indexOf('Marked(button, "closeArt")');
  const iAtlas = b.indexOf('GetNormalTexture');
  check('已换皮的 close 每趟补压装饰框，且排在 atlas 判据之前',
        iMark >= 0 && iAtlas >= 0 && iMark < iAtlas && /FadeChildBoxArt\(button\)/.test(b));
}
const closeBody = /function Skin:CloseButton\(button\)([\s\S]*?)\nend/.exec(skin);
check('CloseButton 已定义', !!closeBody);
if (closeBody) {
  const b = closeBody[1];
  check('装饰框压在最前（换过图后签名判据必然落空）',
        b.indexOf('FadeChildBoxArt(button)') >= 0
          && b.indexOf('FadeChildBoxArt(button)') < b.indexOf('self:Fade('));
  check('换皮后记 closeArt 标记（补扫靠它认钮）', /Mark\(button, "closeArt", true\)/.test(b));
}
// 肖像一律剥（作者口径「各个界面的 portrait 都要剥除掉」），三种放法都认；
// 按钮身上的小 Portrait（微菜单的脸）不许误伤。
has(skins, /if opts\.portrait ~= false then Skin:HidePortraits\(frame\) end/,
    'SkinWindow 默认剥肖像（不再逐窗口 opt-in）');
has(skin, /local PORTRAIT_FIELDS = \{ "Portrait", "PortraitContainer", "PortraitOverlay" \}/,
    '肖像三种放法都认');
has(skin, /key == "Portrait" and IsButtonObject\(host\)/,
    '按钮身上的 Portrait 不算窗口肖像（CharacterMicroButton 判例）');
// LoD 包：显示那一拍补齐滚动条 / 肖像 / 方向钮，且 Blizzard_* 包加载后重扫匿名美术。
has(skins, /local function WindowShowPass\(frame\)/, 'WindowShowPass 已定义');
has(skins, /Widget:ShowWatch\(frame, WindowShowPass\)/, 'SkinWindow 登记显示期补扫');
has(skins, /addonName:sub\(1, 9\) == "Blizzard_"/, 'Blizzard_* 包加载后重扫匿名美术');

// ---------------------------------------------------------------- 17
console.log('\n[17] 形状认件的宽度门槛不许塌（2026-11-13 §8.112 实机判例）');
// 社区窗名册：EachWideButton 以前每层递归都拿**当前节点**重算门槛 —— 一进 8px 宽的滚动轨，
// 门槛塌成 7.2，轨里的把手（8×23）与两颗步进钮（17×11）全被当成名册行（实测 cfRow=Y cfPlate=Y）。
// 同族第二条：宿主宽 0（还没排版）时门槛塌成 0，FadeWideArt 会把 16×16 职业图标一起压掉。
const social = srcOf('Modules/Skins/Social.lua');
const eachBody = /local function EachWideButton\(root, depth, minH, maxH, fn, floor\)([\s\S]*?)\nend/.exec(social);
check('EachWideButton 把门槛当参数传（不再每层重算）', !!eachBody);
if (eachBody) {
  const b = eachBody[1];
  check('递归原样传 floor', /EachWideButton\(child, depth \+ 1, minH, maxH, fn, floor\)/.test(b));
  check('只在顶层算一次门槛', /if not floor then/.test(b) && !/local floor = \(w0 or 0\)/.test(b));
  check('根宽 0 / 读不出时这一趟不认件', /if not w0 or w0 <= 0 then return 0 end/.test(b));
}
const fadeWide = /local function FadeWideArt\(host, ratio\)([\s\S]*?)\nend/.exec(social);
check('FadeWideArt 已定义', !!fadeWide);
check('FadeWideArt 宿主宽 0 时不压（保住职业图标 / 公会旗）',
      !!fadeWide && /if not w0 or w0 <= 0 then return 0 end/.test(fadeWide[1]));
check('FadeWideArt 仍跳过我们自己的美术（art 标记）',
      !!fadeWide && /not Marked\(reg, "art"\)/.test(fadeWide[1]));

console.log('\n[18] 表头发丝线按位置取两端（2026-11-13 §8.112 实机判例）');
// 六颗排序钮的**创建序 ≠ 视觉序**（实测视觉左起 3,5,2,1,6）。以前拿 cells[1] / cells[#cells]
// 当两端 ⇒ 线只盖住右半段（实测 183px，应 362px）。同族第二条：cfHeader 标记落在函数开头，
// 那一拍读不到位置就早退、标记却已落下 ⇒ 线永远补不回来。
check('Social 引入 Secrets（位置比较前要过 CanRead）', /local Secrets = ns\.Secrets/.test(social));
const edgeOf = /local function EdgeOf\(obj\)([\s\S]*?)\nend/.exec(social);
check('EdgeOf 已定义', !!edgeOf);
if (edgeOf) {
  const b = edgeOf[1];
  check('EdgeOf 读 GetLeft/GetRight 各自 pcall', /pcall\(obj\.GetLeft, obj\)/.test(b) && /pcall\(obj\.GetRight, obj\)/.test(b));
  check('EdgeOf 比较前过 Secrets.CanRead（机密数字 type 也是 number）',
        /Secrets\.CanRead\(l\)/.test(b) && /Secrets\.CanRead\(r\)/.test(b));
  check('EdgeOf 读不出来返回 nil（不返回 0 假装读到）', /return nil/.test(b));
}
const hdrFn = /local function SkinRosterHeader\(header\)([\s\S]*?)\nend/.exec(social);
check('SkinRosterHeader 已定义', !!hdrFn);
if (hdrFn) {
  const b = hdrFn[1];
  check('不再拿创建序首尾当两端', !/local left, right = cells\[1\], cells\[#cells\]/.test(b));
  check('按 EdgeOf 取最左 / 最右', /local l, r = EdgeOf\(cell\)/.test(b)
        && /l < minL/.test(b) && /r > maxR/.test(b));
  check('两端读不到时这一趟不画线', /if not left or not right then return end/.test(b));
  check('守卫要求线也落地（cfRule），否则下一趟重试',
        /if Marked\(header, "cfHeader"\) and Marked\(header, "cfRule"\) then return end/.test(b));
  check('线仍锚在两端按钮上（列宽变化跟着走）',
        /tex:SetPoint\("TOPLEFT", left, "BOTTOMLEFT", 0, -1\)/.test(b)
        && /tex:SetPoint\("TOPRIGHT", right, "BOTTOMRIGHT", 0, -1\)/.test(b));
}
// 回归护栏：本轮一次误编辑把 IsButton 的 nil 守卫删掉了（KindOf 自己挡 nil，
// 但紧随其后的 type(obj.IsObjectType) 不挡）。静态闸门当时全绿，只有实机才抛。
const isBtn = /local function IsButton\(obj\)([\s\S]*?)\nend/.exec(social);
check('IsButton 的 nil 守卫在位', !!isBtn && /if not obj then return false end/.test(isBtn[1]));

// ---------------------------------------------------------------- 19
console.log('\n[19] LoD 图标裁切不许失效（2026-11-13 作者报「特别是 lod 类型的图标裁切会失效」）');
// 四条根因，前三条都是「标记 / 一次性动作落在门之前」那一类：
// ① IconWidgetsIn 先落 iconFlat 再判方形门 —— LoD 包登录那拍格子还没排版（w/h=0），
//    门判 false 而标记已落 ⇒ 这个格子被永久排除，之后补扫进来只读到 iconFlat=Y；
// ② Skin:Icon 先落 icon 再判 atlas 门 —— 占位 atlas / 还没贴图的那拍同样永久排除；
// ③ 非 deep+lazy 的窗口登录后**再没有图标补扫路径**（WindowShowPass 只补滚动条/肖像/方向钮）；
// ④ 裁切驱动用 stripped[icon] 只摘一次遮罩，与它自己的注释相反 —— 模板把遮罩挂回来后
//    SetTexCoord 被客户端拒（"Cannot set tex coords when texture has mask"），裁剪永久失效。
// 2026-12-04：单钮那一段从 `IconWidgetsIn` 的循环里抽成了 `SkinIconButton`（合并深扫也要用同一份，
// 复制一份两份早晚会漂）。断言对象随之改成那一个函数；四条根因的判据一个字没变。
const iconWidgets = /SkinIconButton = function\(child, withInfo\)([\s\S]*?)\nend/.exec(skins);
check('物品格单钮皮肤 SkinIconButton 已定义（IconWidgetsIn 的共用实现）', !!iconWidgets);
if (iconWidgets) {
  const b = iconWidgets[1];
  const iGuard = b.indexOf('if not Marked(child, "iconFlat") then');
  const iMark = b.indexOf('Mark(child, "iconFlat", true)');
  const iSized = b.indexOf('local sized');
  check('iconFlat 标记不再紧跟守卫（落在门之后）',
        iGuard >= 0 && iMark > iGuard && iSized > iGuard && iMark > iSized);
  check('尺寸落地与方形判定分开记（sized / isSlot）',
        /local sized = /.test(b) && /local isSlot = false/.test(b) && /if sized then/.test(b));
  check('宽高比较前过 Secrets.CanRead（机密数字 type 也是 number）',
        /Secrets\.CanRead\(w\)/.test(b) && /Secrets\.CanRead\(h\)/.test(b));
  // 2026-11-16 追加 `not contentInNormal`（外观页部位导航钮的图标挂在 NormalTexture 上，
  // 属于功能图标，必须整钮跳过）。判据不变：只有真做事那一档才落 iconFlat。
  check('做事的那一档才落标记',
        /if sized and isSlot and not hasAtlas(?: and not contentInNormal)? then\s*\n\s*Mark\(child, "iconFlat", true\)/.test(b));
  check('按设计跳过（非方形 / atlas）也落标记，免每趟重复读',
        /elseif sized then[\s\S]{0,200}?Mark\(child, "iconFlat", true\)/.test(b));
  check('尺寸没落地的那一档不落标记（留给显示期补扫）',
        !/if not sized then[\s\S]{0,120}?Mark\(child, "iconFlat", true\)/.test(b));
}
const skinIcon = /function Skin:Icon\(icon, border\)([\s\S]*?)\nend/.exec(skin);
check('Skin:Icon 已定义', !!skinIcon);
if (skinIcon) {
  const b = skinIcon[1];
  const iAtlas = b.indexOf('GetAtlas');
  const iMark = b.indexOf('Mark(icon, "icon", true)');
  check('icon 标记落在 atlas 门之后', iAtlas >= 0 && iMark > iAtlas);
  check('atlas 门没过就早退且不落标记', /if okAtlas and type\(atlas\) == "string" then return icon end/.test(b));
}
// ③ 显示期补扫：一个稳定引用，ShowWatch 与 PollWatch 共用。
const iconPass = /local function IconPass\(frame\)([\s\S]*?)\nend/.exec(skins);
check('IconPass 是模块级稳定引用（轮询按函数身份去重）', !!iconPass);
if (iconPass) {
  check('IconPass 透传本档 slotInfo', /fd\.iconInfo/.test(iconPass[1])
        && /M\.IconWidgetsIn, M, frame, nil, fd\.iconInfo/.test(iconPass[1]));
}
const winShow = /local function WindowShowPass\(frame\)([\s\S]*?)\nend/.exec(skins);
check('WindowShowPass 也补图标', !!winShow && /IconPass\(frame\)/.test(winShow[1]));
has(skins, /fd\.iconPass = true/, 'Dress 登记本档要图标补扫');
has(skins, /Widget:PollWatch\(frame, IconPass, 3\)/, 'Dress 登记可见期补扫（LoD 格子开窗后才出生；12-04 起 3 秒档）');
has(skins, /Widget:Readable\(frame\)/, '补扫登记前先过 Readable（forbidden 框不挂轮询）');
// ④ 遮罩每拍补摘，且回滚清单累积（共用一个入口）。
check('stripped 一次性旁表已删（它就是把补摘变成只摘一次的那道门）',
      !/local stripped = setmetatable/.test(codeOnly(skin)) && !/stripped\[icon\]/.test(codeOnly(skin)));
const masksOff = /local function CropMasksOff\(icon\)([\s\S]*?)\nend/.exec(skin);
check('CropMasksOff 已定义（CropIcon 与驱动共用）', !!masksOff);
if (masksOff) {
  const b = masksOff[1];
  check('已有清单就追加（回滚才还得起后来摘的那批）',
        /local list = Marked\(icon, "cropMasks"\)/.test(b) && /list\[#list \+ 1\] = removed\[i\]/.test(b));
  check('undo 只登记一次', /Skin:Record\(function\(\)/.test(b) && /Mark\(icon, "cropMasks", nil\)/.test(b));
}
const cropDriver = /local function EnsureCropDriver\(\)([\s\S]*?)\nend/.exec(skin);
check('EnsureCropDriver 已定义', !!cropDriver);
check('裁切坐标比较用稳定函数（每次调用不现造闭包）',
      /local function CropCoordSame\(/.test(skin) && /pcall\(CropCoordSame,/.test(skin));
check('品质驱动的等级/冷却复用当拍已解析的 itemKey',
      /UpdateSlotInfo\(btn, entry, key\)/.test(skin)
      && !/function UpdateSlotInfo\(btn, entry\)\s*\r?\n\s*local key = ResolveItemKey/.test(skin));
if (cropDriver) {
  const b = cropDriver[1];
  check('每拍读遮罩数，>0 就补摘（不再只摘第一次）',
        /GetNumMaskTextures/.test(b) && /n > 0 then\s*\n?\s*CropMasksOff\(icon\)/.test(b)
        || /n > 0 then CropMasksOff\(icon\)/.test(b));
  check('补摘排在 SetTexCoord 之前', b.indexOf('CropMasksOff(icon)') < b.indexOf('icon.SetTexCoord, icon, c[1]'));
  check('遮罩数量也过 Secrets.Number（机密数不能直接比较）',
        /local n = Secrets\.Number\(rawN\)/.test(b) && /if n and n > 0 then/.test(b));
  // 12-04：隐藏图标跳过 + 稳定退避（实机「皮肤:裁切」4067 次 / 7.45s）。
  check('隐藏图标早退（IsShown 机密布尔走 Secrets.Bool）',
        /pcall\(icon\.IsShown, icon\)/.test(b) && /shown = Secrets\.Bool\(raw, true\)/.test(b)
        && /if not shown then/.test(b) && /CROP_HIDDEN_TICKS/.test(b));
  check('退避计数放弱键旁表（绝不写暴雪贴图字段）',
        /local cropIdle = setmetatable\(\{\}, \{ __mode = "k" \}\)/.test(skin));
  check('遮罩回流 / 坐标漂移立即回 0.5s 复查',
        /st\.stable, st\.next = 0, cropTick \+ 1/.test(b)
        && /if masked or drifted then/.test(b));
  check('稳定后按拍退避（周期 1 秒，稳定 2 拍 / 退避 4 拍）',
        /CROP_STABLE_TICKS = 2/.test(skin) && /CROP_IDLE_TICKS = 4/.test(skin)
        && /st\.next = cropTick \+ \(st\.stable >= CROP_STABLE_TICKS and CROP_IDLE_TICKS or 1\)/.test(b));
check('物品按钮走 KeepIconCrop：裁一次 + 挂钩子 + 退出兜底账本',
        /function Skin:KeepIconCrop\(btn, icon\)/.test(skin)
        && /hooksecurefunc, btn, "SetItemButtonTexture", ReapplyCrop/.test(skin)
        && /cropped\[icon\]   = nil/.test(skin)
        && /Scheduler:Every\(1000, function\(\)/.test(skin));
check('钩子回调只对登记过的那颗贴图读一次坐标、必要时重写',
        /local function ReapplyCrop\(btn\)/.test(skin)
        && /local ok, l, _, _, _, r = pcall\(icon\.GetTexCoord, icon\)/.test(skin)
        && /if ok and not \(l == 0 and r == 1\) then return end/.test(skin));
check('物品格调用点走 KeepIconCrop（不再裸调 Skin.Icon）',
        /pcall\(Skin\.KeepIconCrop, Skin, target, tex\)/.test(srcOf('Modules/Skins/Skins.lua')));
}
const cropIcon = /function Skin:CropIcon\(icon, x0, x1, y0, y1\)([\s\S]*?)\nend/.exec(skin);
check('CropIcon 走同一个摘遮罩入口', !!cropIcon && /CropMasksOff\(icon\)/.test(cropIcon[1])
      && !/Skin:StripMasks\(icon\)/.test(cropIcon[1]));

// 12-04：EUI 覆盖策略只给自建控件用，暴雪控件仍轮询。
const stateHooks = /function Widget:StateHooks\(frame, fn\)([\s\S]*?)\nend/.exec(widget);
check('Widget:StateHooks 已定义（自建控件的三入口覆盖）', !!stateHooks);
if (stateHooks) {
  const b = stateHooks[1];
  check('钩 Enable / Disable / SetEnabled 三个入口（Disable/Enable 不走 SetEnabled）',
        /"Enable", "Disable", "SetEnabled"/.test(b) && /hooksecurefunc, frame, name, onState/.test(b));
  check('幂等：同 fn 不重复钩，异 fn 不抢',
        /if installed == fn then return true end/.test(b) && /if installed and installed ~= fn then return false end/.test(b));
  check('全部入口 pcall 成功才装成（失败停旗并让调用方留轮询兜底）',
        /local okAll = true/.test(b) && /if not ok then okAll = false end/.test(b)
        && /if not okAll then/.test(b) && /active = false/.test(b));
  check('回滚只停旗标（安全钩不可卸载）',
        /local active = true/.test(b) && /if active then fn\(\) end/.test(b)
        && /SkinRecord\(function\(\) active = false/.test(b));
}
const controlState = /function Skin:ControlState\(control, opts\)([\s\S]*?)\nend/.exec(skin);
check('ControlState 默认仍轮询（只有 opts.stateHooks 才改钩）',
      !!controlState && /if not \(opts\.stateHooks and Widget:StateHooks\(control, checkState\)\) then\s*\n\s*Widget:PollWatch\(control, checkState\)/.test(controlState[1]));
check('自建配置勾 / 信息栏勾启用 StateHooks',
      /Skin:CheckButton\(cb, \{ stateHooks = true \}\)/.test(srcOf('Config/SimpleConfig.lua'))
      && /CheckButton, ns\.Skin, check, \{ stateHooks = true \}/.test(srcOf('Modules/InfoBar/Currency.lua')));

// 12-04：dev 轮询回调归因（发布版零开销）。
console.log('\n[27] dev 回调归因探针');
const pollWatch = /function Widget:PollWatch\(frame, fn, interval\)([\s\S]*?)\nend/.exec(widget);
check('PollWatch 已定义', !!pollWatch);
if (pollWatch) {
  const b = pollWatch[1];
  check('登记点取一行 debugstack，按文件:行聚合',
        /local function CallbackSite\(\)/.test(widget) && /debugstack, 4, 1, 1/.test(widget)
        && /at:gsub\("\[\\r\\n\]\.\*\$", ""\)/.test(widget)
        && /local site = CallbackSite\(\)/.test(b));
  check('只在 dev 且有 Profile 时套计时壳',
        /if ns\.dev and type\(Scheduler\.Profile\) == "function" then/.test(b)
        && /entry\.profiled = Scheduler:Profile\(/.test(b));
  check('entry.fn 留原函数身份（Unwatch 不失效）',
        /local entry = \{ fn = fn,/.test(b) && /pcall\(cb\.profiled or cb\.fn, f\)/.test(widget));
}
check('发布版不进 debugstack / Profile 路径', /if not ns\.dev or type\(_G\.debugstack\)/.test(widget));
check('poll 可见性读有自己的（更长）TTL 缓存，受限换边不清它（避免全量真读尖峰）',
      /local pollVis = setmetatable\(\{\}, \{ __mode = "k" \}\)/.test(widget)
      && !/for frame in pairs\(pollVis\) do pollVis\[frame\] = nil end/.test(widget)
      && /local hooked = visHooked\[f\]/.test(widget)
      && /ttl = hooked and POLL_VIS_TTL_HOOKED or POLL_VIS_TTL/.test(widget)
      && /vis\.shown, vis\.readable, vis\.untilTime = shown, readable, now \+ ttl/.test(widget)
      && /local POLL_VIS_TTL = 2\.0/.test(widget)
      && /local HOVER_VIS_TTL = 0\.5/.test(widget));
check('显隐事件通道：按形状放行，poll 直接写值不置过期（避免批量 Show 风暴）', (function () {
  return /local function PollMarkShown\(frame, shown\)/.test(widget)
    && /local function VisOnShow\(frame\)/.test(widget)
    && /local function VisOnHide\(frame\)/.test(widget)
    && /local function HookAllowed\(frame\)/.test(widget)
    && /if Widget:IsOwnFrame\(frame\) then return true end/.test(widget)
    && /local okP, prot = pcall\(frame\.IsProtected, frame\)/.test(widget)
    && /local HOOK_DENY = \{/.test(widget)
    && /if not HookAllowed\(frame\) then return false end/.test(widget)
    && /pcall\(frame\.HookScript, frame, "OnShow", VisOnShow\)/.test(widget)
    && /pcall\(frame\.HookScript, frame, "OnHide", VisOnHide\)/.test(widget)
    && /function Widget:IsOwnFrame\(frame\)/.test(widget);
})());
check('三处 Watch 登记点都调用 InstallVisHook', (widget.match(/InstallVisHook\(frame\)/g) || []).length >= 3);
check('poll 快照表复用（每拍不再新建表）',
      /local pollSnap = \{\}/.test(widget) && /for i = 1, #cbs do pollSnap\[i\] = cbs\[i\] end/.test(widget)
      && /local snap = pollSnap/.test(widget));

// 11-27：人物面板装备格的耐久百分比（品质边框已由 ItemQualityBorder 统一画）。
console.log('\n[20] 角色装备格：品质边 + 耐久');
const character = srcOf('Modules/Skins/Character.lua');
check('耐久字体在左下角，不挡等级数字 / 叠堆数',
      /function Skin:SlotDurabilityFont\(btn\)/.test(skin)
      && /"BOTTOMLEFT", btn, "BOTTOMLEFT"/.test(skin));
check('opts.dura 才建耐久字体（商人 / 邮件不受影响）',
      /if opts and opts\.dura and not entry\.dura then/.test(skin)
      && /entry\.dura = Skin:SlotDurabilityFont\(btn\)/.test(skin));
check('耐久走 Durability 模块的守卫读数（不另抄槽位表）',
      /ns\.Durability:ReadSlot\(slot\)/.test(skin)
      && /pcall\(btn\.GetID, btn\)/.test(skin));
check('人物面板点名 dura / inventory / enchant，品质驱动才会更新耐久 / 附魔与颜色',
      /slotInfo = \{ ilvl = true, cd = true, dura = true, inventory = true, enchant = true \}/.test(character)
      && /entry\.ilvl or entry\.cd or entry\.dura or entry\.enchant/.test(skin));
check('附魔角标：右上角 + 绿 / 缺附魔红，链接第二字段先过 CanRead 再 match',
      /function Skin:SlotEnchantFont\(btn\)/.test(skin)
      && /"TOPRIGHT", btn, "TOPRIGHT"/.test(skin)
      && /if opts and opts\.enchant and not entry\.enchant then/.test(skin)
      && /Secrets\.CanRead\(key\) then return "" end/.test(skin)
      && /key:match\("item:%d\+:\(%d\+\)"\)/.test(skin));
check('装备槽从 GetID + GetInventoryItemLink 解析品质 / 物品键',
      /local function InventorySlotOf/.test(skin)
      && /GetInventoryItemLink, "player", slot/.test(skin)
      && /ResolveQuality\(btn, entry\.inventory\)/.test(skin)
      && /ResolveItemKey\(btn, entry\.inventory\)/.test(skin));
check('已标 iconFlat 的格子也补 withInfo（不被早先的 deep 扫描挡住）',
      (skins.match(/pcall\(Skin\.ItemQualityBorder, Skin, target, withInfo\)/g) || []).length >= 2);
check('诊断代码已清理', !/DIAG-REMOVE|__qTick|__qShown|__qUpdate|__qDura|__qKeys|__qArgs/.test(skin));
check('等级数字取 GetItemInfo 第 4 返回（itemLevel），不是第 3 的 quality',
      /local ok, _, _, _, lv = pcall\(info, key\)/.test(skin));

// 12-01：窗体的材质/线条/对比三项口径。
console.log('\n[21] 玻璃边：1 物理像素 + 主题色 + 边框合成口径');
const color = srcOf('Utils/Color.lua');
const sheen = /function Skin:PanelSheen\(bg\)([\s\S]*?)\nend/.exec(skin);
check('玻璃边线宽走 SnapUnit(1)，不再写裸 1px',
      !!sheen && /Media:SnapUnit\(1\)/.test(sheen[1])
      && /top:SetHeight\(px\)/.test(sheen[1]) && /bot:SetHeight\(px\)/.test(sheen[1]));
check('玻璃边和 HeaderRule/Hairline 一样吸附 texel',
      !!sheen && /if top\.SetSnapToPixelGrid/.test(sheen[1]) && /if bot\.SetSnapToPixelGrid/.test(sheen[1])
      && /if top\.SetTexelSnappingBias/.test(sheen[1]) && /if bot\.SetTexelSnappingBias/.test(sheen[1]));
check('玻璃边颜色来自 edge / panel 档，不写死白黑',
      /local function PaintSheen\(/.test(skin) && /Color:GetEdge\(\)/.test(skin)
      && /Color:GetSurface\("panel"\)/.test(skin)
      && /PaintSheen\(bg, top, bot\)/.test(skin));
check('主题切换会重涂玻璃边',
      /function Skin:RefreshSheens\(\)/.test(skin)
      && /Skin:RefreshThemes\(\)\s*\n\s*Skin:RefreshSheens\(\)/.test(skin));
check('表面系数只有 Color.lua 一份真相，Widget 只读不定义',
      /Color\.SURFACE_FILL = \{/.test(color) && /Color\.SURFACE_BORDER =/.test(color)
      && /local SURFACE_FILL = Color\.SURFACE_FILL/.test(widget)
      && /local SURFACE_BORDER = Color\.SURFACE_BORDER/.test(widget));
check('边框对比判在合成后的窗底上，不再拿不透明 panel 糊弄',
      /local windowPlate = env and composite\(s\.panel/.test(color)
      && /crOf\(edge, windowPlate\) < CR_EDGE/.test(color)
      && /s\.cr\.edgePanel\s+= windowPlate and/.test(color));

// 12-01：窗体织纹默认档（零新增材质，挂在自己的背板上）。
console.log('\n[22] 窗体织纹：大板 0.05 / 内容区 0.06 / 显式值优先');
check('窗口大板走默认织纹档且不写回共享参数表',
      /local WINDOW_WEAVE_ALPHA = 0\.05/.test(skins)
      && /function M:SkinWindow\(frame, opts\)/.test(skins)
      && /local panelOpts = opts\.panel/.test(skins)
      && /elseif panelOpts\.weave == nil then/.test(skins)
      && /for k, v in pairs\(panelOpts\) do copy\[k\] = v end/.test(skins)
      && /Skin:Panel\(frame, panelOpts\)/.test(skins));
check('内容区织纹默认档只作用于 Well，不碰小控件',
      /local WELL_WEAVE_ALPHA = 0\.06/.test(skin)
      && /function Skin:Well\(frame, region, opts\)/.test(skin)
      && /weave\s+= opts\.weave == nil and WELL_WEAVE_ALPHA or opts\.weave/.test(skin));
check('复用既有斜纹贴图，没有新增材质文件',
      /Media\.texture\["monet_stripe_weave"\]/.test(widget)
      && !/monet_panel_weave|monet_window_weave/.test(widget + skin + skins));
check('已有显式 weave 的调用点未被默认档覆盖',
      (srcOf('Modules/Skins/Collections.lua').match(/weave = 0\.08/g) || []).length >= 3
      && /weave = 0\.14/.test(srcOf('Modules/Skins/Trade.lua'))
      && /weave = 0\.10/.test(srcOf('Modules/Skins/Quest.lua')));
check('织纹尺寸走安全数值门：机密尺寸不写 texcoord（12-01 Backdrop taint 判例）',
      /function Widget:BarWeave\(bar, opts\)/.test(widget)
      && /Secrets\.Number\(rawW\)/.test(widget)
      && /Secrets\.Number\(rawH\)/.test(widget)
      && /if width and height then/.test(widget)
      && !/local width = opts\.width or \(bar:GetWidth\(\) or 1\)/.test(widget));
check('九宫格尺寸门问 CanRead 而非只问 issecretvalue（同一判例的漏网路径）',
      /function Widget:ApplyBackdrop\(frame, opts\)/.test(widget)
      && /Secrets\.Number\(w\) ~= nil and Secrets\.Number\(h\) ~= nil/.test(widget)
      && !/if not \(okW and okH\) or isSecret\(w\) or isSecret\(h\) then/.test(widget));
const menuPlateBody = (/local function MenuPlate\(menu, s\)([\s\S]*?)\nend/.exec(system) || [])[1] || '';
const dressMenuBody = (/local function DressMenu\(menu\)([\s\S]*?)\nend/.exec(system) || [])[1] || '';
check('池化菜单底板不用 BackdropTemplate，避免机密尺寸进入九宫格回调',
      /CreateFrame\("Frame", nil, menu\)/.test(menuPlateBody)
      && /CreateTexture/.test(menuPlateBody)
      && !/BackdropTemplate|SetBackdrop|Widget:Theme/.test(menuPlateBody));
check('池化菜单底板只重涂自有贴图，并在 UI 缩放变化时重排固定边宽',
      /PaintMenuPlate\(s\)/.test(dressMenuBody)
      && /LayoutMenuPlate\(s\)/.test(dressMenuBody)
      && /local function PaintMenuPlate\(s\)/.test(system)
      && /local function LayoutMenuPlate\(s\)/.test(system)
      && !/Widget:Refresh\(plate\)/.test(dressMenuBody));

// [23] 2026-12-01 层次感加强：发丝线层级 + 阶梯收窄 + 玻璃边均衡
const wellRule = (/function Skin:WellInsetRule\(bg\)([\s\S]*?)\nend/.exec(skin) || [])[1] || '';
check('凹槽内沿发丝线：两点锚定，绝不读尺寸（12-01 Backdrop taint 判例）',
      /function Skin:WellInsetRule\(bg\)/.test(skin)
      && /Media:SnapUnit\(1\)/.test(wellRule)
      && /tex:SetPoint\(s\[1\], bg, s\[1\]/.test(wellRule)
      && /Mark\(tex, "art", true\)/.test(wellRule)
      && !/GetWidth|GetHeight|SetTexCoord/.test(wellRule));
check('凹槽内沿发丝线随主题重涂，且只挂在 Well 背板上',
      /function Skin:RefreshWellRules\(\)/.test(skin)
      && /Skin:RefreshWellRules\(\)/.test(skin)
      && /if bg then self:WellInsetRule\(bg\) end/.test(skin)
      && /wellRules\[bg\] = lines/.test(skin));
check('hover 层级靠 L* 而非拉齐 alpha（12-01 实测：拉齐反而更糊）',
      /hover = 16,/.test(color)
      && /Color\.SURFACE_FILL = \{ panel = 0\.60, lost = 0\.42, hover = 0\.55 \}/.test(color));
check('lost 档从 28 收窄到 23，与 hover 断层 15→10 L*',
      /lost  = 23,/.test(color) && !/lost  = 28,/.test(color));
check('玻璃边 2027-01-01 简洁化精修：上沿 0.10 / 下沿 0.20，仍不写死 0.16 旧档',
      (skin.match(/0\.20/g) || []).length >= 2
      && /top\.SetVertexColor, top, r, g, b, 0\.10/.test(skin)
      && !/SetColorTexture\(0, 0, 0, 0\.16\)/.test(skin)
      && !/bot, r, g, b, 0\.16/.test(skin));

// [24] 2026-12-01 凹槽织纹可见度：面板装饰走 ADD，血条保持 BLEND。
const barWeave = (/function Widget:BarWeave\(bar, opts\)([\s\S]*?)\nend/.exec(widget) || [])[1] || '';
const panelFn = (/function Skin:Panel\(frame, opts\)([\s\S]*?)\nend/.exec(skin) || [])[1] || '';
console.log('\n[24] 织纹混合模式：面板 ADD / 血条 BLEND，且主题重涂不回退');
check('BarWeave 支持 blend 选项并写进 mark，重涂不回退默认 BLEND',
      /local blend = opts\.blend or Marked\(bar, "weaveBlend"\) or "BLEND"/.test(barWeave)
      && /weave:SetBlendMode\(blend\)/.test(barWeave)
      && /Mark\(bar, "weaveBlend", blend\)/.test(barWeave));
check('窗口大板与凹槽织纹都显式走 ADD（血条路径没传 blend）',
      /blend = "ADD"/.test(panelFn)
      && (skin.match(/blend = "ADD"/g) || []).length >= 2
      && /Widget:BarWeave\(frame, \{ alpha = opts\.weaveAlpha \}\)/.test(widget));
check('面板织纹 ADD 混合不新增材质/层，只写我们自己的 texture',
      /weave:SetBlendMode\(blend\)/.test(barWeave)
      && !/SetBlendMode\("ADD"\)/.test(barWeave.replace(/weave:SetBlendMode\(blend\)/g, '')));

// [25] 2026-12-01 槽位织纹：统一主题 weave 色 + 机密尺寸门 + 独立重涂表。
const materialFn = (/function Widget:ButtonMaterial\(frame, opts\)([\s\S]*?)\nend/.exec(widget) || [])[1] || '';
console.log('\n[25] 槽位织纹：主题色 + 尺寸安全门 + 独立重涂');
check('槽位织纹每次重涂都重取主题 weave 档（显式 r/g/b 仍优先），不写死白色也不缓存旧色',
      /if opts\.r ~= nil then/.test(materialFn)
      && /cr, cg, cb = Color:GetSurface\("weave"\)/.test(materialFn)
      && /weave:SetVertexColor\(cr or 1, cg or 1, cb or 1, weaveAlpha\)/.test(materialFn)
      && !/local wr, wg, wb = opts\.r, opts\.g, opts\.b/.test(widget)
      && !/weave:SetVertexColor\(opts\.r or 1, opts\.g or 1, opts\.b or 1, opts\.weaveAlpha or 0\.25\)/.test(widget));
check('FitWeave 与 PollWatch 尺寸比较都过 Secrets.Number（12-01 taint 判例）',
      (materialFn.match(/Secrets\.Number\(raw[WH]\)/g) || []).length >= 4
      && /if not fw or not fh then return end/.test(materialFn)
      && /if w and h and \(w ~= lastW or h ~= lastH\) then/.test(materialFn)
      && !/local w, h = frame:GetWidth\(\), frame:GetHeight\(\)/.test(materialFn));
check('槽位重涂走独立弱表，不覆盖 themed[frame] 的边框/底色条目',
      /local slotPaints = setmetatable\(\{\}, \{ __mode = "k" \}\)/.test(widget)
      && /slotPaints\[frame\] = PaintWeave/.test(materialFn)
      && !/themed\[frame\] = \{ kind = "slotweave"/.test(widget)
      && /for frame, paint in pairs\(slotPaints\) do/.test(widget)
      && /function Widget:RefreshThemes\(rescale\)/.test(widget));
check('槽位织纹不新增材质/层，仍复用 monet_stripe_weave + ADD',
      /weave:SetTexture\(Media\.texture\["monet_stripe_weave"\], "REPEAT", "REPEAT"\)/.test(materialFn)
      && /weave:SetBlendMode\("ADD"\)/.test(materialFn));

// [26] 2026-12-01 执行级抽样抓到的回归：重涂必须覆盖面板 / 凹槽织纹，且不能缓存旧主题色。
const refreshFn = (/function Widget:Refresh\(frame, opts\)([\s\S]*?)\nend/.exec(widget) || [])[1] || '';
console.log('\n[26] 主题重涂覆盖面板 / 凹槽织纹（执行级抽样回归）');
check('Widget:Refresh 的 frame 分支在挂过织纹时补一次 BarWeave',
      /if opts\.weave and opts\.weaveAlpha ~= nil then/.test(refreshFn)
      && /Widget:BarWeave\(frame, \{ alpha = opts\.weaveAlpha \}\)/.test(refreshFn)
      && /不传 blend/.test(refreshFn));
check('槽位画笔不缓存主题色（换地图不会停在旧色）',
      !/if wr == nil then wr, wg, wb = Color:GetSurface/.test(widget)
      && /slotPaints\[frame\] = PaintWeave/.test(widget));

// [27] 2026-12-04 单趟合并深扫 + 子树豁免 + 帧归属（Ellesmere `ExemptWalk` / `IsForeignFrame` 的机制）。
// 三条都是"少走节点"：合并把同一棵子树走四遍变成走一遍，豁免把内容子树（模型 / 场景）整棵摘掉，
// 归属判定把别家插件挂进窗口的框摘掉（**只读** issecurevariable，不写对象字段）。
const sweepTree = (/local function SweepTree\(root, controlOpts, withInfo, btnDepth\)([\s\S]*?)\nend/.exec(skins) || [])[1] || '';
console.log('\n[27] 合并深扫 / 子树豁免 / 帧归属');
check('SweepTree 已定义并挂在 ns 上（诊断 / 对账入口）',
      !!sweepTree && /ns\.SweepTree = SweepTree/.test(skins));
check('深扫走单趟（不再串行调四条补扫）',
      /pcall\(SweepTree, frame, controlOpts, withInfo, rowDepth\)/.test(skins)
      && !/M:SkinButtonsIn\(frame, controlOpts, rowDepth\)/.test(skins));
check('合并遍历进入节点前判豁免与归属（各一次，整棵跳过）',
      /not ns\.Widget:IsWalkExempt\(child\) and not ns\.Widget:IsForeignFrame\(child\)/.test(sweepTree));
check('合并遍历按各自深度档分派（按钮 btnDepth / 滚动条 3 / 图标 4 / 滑块 1）',
      /depth <= btnDepth/.test(skins) && /depth <= SCROLL_MAX_DEPTH/.test(skins)
      && /depth <= ICON_MAX_DEPTH/.test(skins) && /depth == 1 and kind == "Slider"/.test(skins));
check('四条补扫 + 模板层都加了豁免门（点名补扫不会被豁免树带进来）',
      ['M:SkinButtonsIn', 'M:SkinScrollsIn', 'M:SkinSlidersIn', 'M:IconWidgetsIn']
        .every(fn => new RegExp('function ' + fn.replace(':', '\\:') + '\\([\\s\\S]*?IsWalkExempt\\(frame\\)').test(skins))
      && /IsWalkExempt\(frame\)/.test(skinTemplates));
check('Widget:ExemptWalk / FrameOwner / Own 三个入口已定义，归属判定只读 issecurevariable',
      /function Widget:ExemptWalk\(frame\)/.test(widget)
      && /function Widget:FrameOwner\(frame, deep\)/.test(widget)
      && /function Widget:Own\(frame\)/.test(widget)
      && /issecurevariable/.test(widget)
      && !/widgetExempt.*=.*frame\.[A-Za-z]/i.test(widget));
check('归属判定有缓存（foreign / blizzard / unknown 都不逐拍重问）',
      /local frameOwner = setmetatable\(\{\}, \{ __mode = "k" \}\)/.test(widget)
      && /if known then return known end/.test(widget));
check('自建框在 CreateFrame 之后立刻登记（否则自己的底衬会被判 foreign）',
      /Widget:Own\(frame\)/.test(skin));
check('画面类子树按类型豁免（先验直接子件里没有可换肤控件）',
      /CONTENT_TYPES = \{/.test(widget)
      && /function M:ExemptContent\(root, depth\)/.test(skins)
      && /if not M:HasSkinnableControl\(child\) then/.test(skins));
check('WalkChildren 两个计数器都返回（visited / skipped 可离线对账）',
      /return visited, skipped/.test(widget));

// [28] 2026-12-04 专业窗装饰件缓存化（Ellesmere「发现一次 + 重刷已知件」）。
// 原来每 2 秒跑五趟全树递归（实机单次 22.5ms）；现在首扫收集命中件、每拍只重刷那几件。
// 三条关键性质：三个共享原语必须能把命中件交出来；Trade 必须真的分成"收集"和"重放"；
// 失效必须挂在专业窗自己的事件上，否则换专业后缓存停在旧集合。
const trade = srcOf('Modules/Skins/Trade.lua');
console.log('\n[28] 专业窗装饰件缓存化（发现一次 + 重刷）');
check('三个共享原语都接受 collect 表（第 6/5/3 参）',
      /function Skin:StyleAtlasBackdrop\(frame, fadePatterns, swapPatterns, tintPatterns, depth, collect\)/.test(skin)
      && /function Skin:FadeAtlasBackdrop\(frame, patterns, depth, alpha, collect\)/.test(skin)
      && /function Skin:SideTabArt\(frame, depth, collect\)/.test(skin));
check('collect 照常执行（首扫即完整效果，不是只记不画）',
      /if collect then collect\[#collect \+ 1\] = \{ reg = reg, kind = "swap" \} end/.test(skin)
      && /self:Fade\(reg\)\n\s+if collect then collect\[#collect \+ 1\] = \{ reg = reg, kind = "fade0" \} end/.test(skin));
check('Trade 分成 Collect / Replay 两段，轮询只走 Replay（不再每拍递归）',
      /local function CollectProfArt\(f\)/.test(trade)
      && /local function ReplayProfArt\(c\)/.test(trade)
      && /ReplayProfArt\(PROF_ART\)/.test(trade)
      && !/Skin:StyleAtlasBackdrop\(f, \{\}, SWAP_PROF_ATLAS, TINT_PROF_ATLAS\)\s*\n\s*Skin:FadeAtlasBackdrop/.test(trade));
check('五件事全部进缓存（两趟 atlas + 页签 + 凹槽 + 配方行不再各自遍历）',
      /c\.wells  = ScanProfWells\(f\)/.test(trade)
      && /c\.weaves = ScanRecipeRows\(f\)/.test(trade)
      && !/DressProfessionsWells\(\)\s*\n\s*DressRecipeRows\(\)/.test(trade));
check('失效挂在专业窗事件 + 窗口对象变化 + 30 秒兜底',
      /TRADE_SKILL_SHOW/.test(trade)
      && /TRADE_SKILL_DATA_SOURCE_CHANGED/.test(trade)
      && /TRADE_SKILL_LIST_UPDATE/.test(trade)
      && /PROF_ART\.frame ~= f/.test(trade)
      && /now >= profArtNextScan/.test(trade));

// [29] 2026-12-04 法术书三路轮询（全量账本：Darken 32.5ms/次、Tabs 12.6ms/次、Dropdowns 7.4ms/次）。
// 慢档改成事件立即 + 2 秒兜底；下拉保持 0.2 秒节拍但只重刷缓存下来的那几颗（深度 8 的扫描不再每拍跑）。
const collections = srcOf('Modules/Skins/Collections.lua');
console.log('\n[29] 法术书轮询：事件驱动 + 下拉缓存化');
check('DropdownsIn 接受 collect 表', /local collect = opts\.collect/.test(skin)
      && /if collect then collect\[#collect \+ 1\] = frame end/.test(skin));
check('下拉命中集合被缓存，重放只碰这几颗（不再每拍走深度 8）',
      /local SPELL_DROPDOWNS = nil/.test(collections)
      && /for i = 1, #list do\s*\n\s*pcall\(Skin\.DropdownButtonArt, Skin, list\[i\]/.test(collections)
      && /Skin:DropdownsIn\(psf, \{ depth = 8, collect = hits \}\)/.test(collections));
check('慢档走事件置脏 + 4 秒兜底（不再是两路 0.5 秒独立全树扫）',
      /local function SpellArtSlow\(\)/.test(collections)
      && /SPELL_ART_FALLBACK = 4/.test(collections)
      && ['SPELLS_CHANGED', 'PLAYER_TALENT_UPDATE', 'TRAIT_CONFIG_UPDATED', 'PLAYER_SPECIALIZATION_CHANGED']
          .every(e => new RegExp('M:OnEvent\\("' + e + '", InvalidateSpellArt\\)').test(collections)));
check('HookShow 回调是模块级稳定引用（不现造闭包）',
      /local function SpellShowRepaint\(\)/.test(collections)
      && /local function DropdownShowRepaint\(\)/.test(collections)
      && /M:HookShow\(frame, SpellShowRepaint\)/.test(collections)
      && /M:HookShow\(frame, DropdownShowRepaint\)/.test(collections));

// [30] 2026-12-04 实机判例：拾取窗（LootFrame）登录时藏着 ⇒ 档只挂 ShowWatch；第一次开窗触发的那趟
// 又被 IsShown 挡回去，而 `__appliedOnce` 已经先置位 ⇒ 该档永久裸（手动 Dress 立刻正常）。
const skinsEngine = srcOf('Modules/Skins/Skins.lua');
console.log('\n[30] ShowWatch 首应用不可被"不可见"门二次挡回');
check('Apply 接受 fromShow（被 Show 叫来的这一趟）', /function M:Apply\(entry, fromShow\)/.test(skinsEngine));
check('可见性门只在非 fromShow 分支里', /if not fromShow then[\s\S]{0,700}?local anyVisible = false/.test(skinsEngine));
check('showApply 调 Apply(entry, true) 且不自行置 __appliedOnce',
      /M:Apply\(entry, true\)/.test(skinsEngine)
      && !/entry\.__appliedOnce = true\s*\n\s*M:Apply\(entry\)/.test(skinsEngine));
check('__appliedOnce 只在 apply 成功后写', /if ok then\s*\n\s*entry\.__appliedOnce = true/.test(skinsEngine));

// [31] 2026-12-08 声望面板条 / 材质：ColoredBarDetail 与窗口侧动态行补扫。
// 判据盯三件：①材质档有独立幂等键（不能被 ExtrasIn 的无参 ColoredBar 吃掉）；
// ②只换 Fill 的贴图、保留 Mask/顶点色/texcoord；③滚动行走可见期稳定轮询而不是一次性扫。
const characterPanel = srcOf('Modules/Skins/Character.lua');
console.log('\n[31] 声望面板条材质与动态行补扫');
check('ColoredBarDetail 独立定义且独立幂等键（不复用 coloredBar 标记）',
      /function Skin:ColoredBarDetail\(frame, opts\)/.test(skinTemplates)
      && /if fd\.coloredBarDetail then return frame end/.test(skinTemplates)
      && !/function Skin:ColoredBar\(frame, opts\)/.test(skinTemplates));
check('Fill 换成 monet_barfill_gradient（默认键，且没有覆盖 Mask / SetTexCoord / 顶点色）',
      /opts\.fillKey or "monet_barfill_gradient"/.test(skinTemplates)
      && /(?:pcall|fillDone = pcall)\(fill\.SetTexture, fill, path\)/.test(skinTemplates)
      && !/fill\.SetTexCoord|fill\.SetVertexColor|frame\.Mask/.test(
           (skinTemplates.match(/function Skin:ColoredBarDetail[\s\S]*?\nend/) || [])[0] || ''));
check('ColoredBarDetail 首拍部分成功不永久关重试',
      /if fd\.coloredBarDetail then return frame end/.test(skinTemplates)
      && /if fillDone and weaveDone then fd\.coloredBarDetail = true end/.test(skinTemplates));
check('槽底织纹走 ADD 且标 art（不被 SweepDeep 压 α0）',
      /blend = "ADD"/.test(skinTemplates)
      && /if ok and weave then[\s\S]*?Mark\(weave, "art", true\)[\s\S]*?end/.test(skinTemplates));
check('声望面板用可见期稳定轮询补动态行（不是一次性 Dress）',
      /local function StyleReputationRows\(\)/.test(character)
      && /Widget:PollWatch\(rf, StyleReputationRows, 1\)/.test(character)
      && /pcall\(box\.ForEachFrame, box, StyleReputationRow\)/.test(characterPanel));
check('滚动行条与详情条分别走 caption / body 字号档',
      /isStanding and "body" or "caption"/.test(characterPanel));

// [32] 2026-12-08 角色各 tab / 世界地图任务栏的折叠展开与选择按钮。
// 判据：①折叠钮只改我们自己的板与顶点色，绝不动暴雪运行期 SetAtlas 的 +/- 语义；
// ②两条懒建路径（角色 ScrollBox 行 / 任务行池 Contents）都走可见期补扫；
// ③追踪勾选框保住暴雪 SetShown 的显隐，只染 CheckMark、压 ticksquare。
const worldMapPanel = srcOf('Modules/Skins/WorldMap.lua');
const disclosureFn = (skin.match(/function Skin:DisclosureButton\(button, opts\)[\s\S]*?\nend/) || [])[0] || '';
console.log('\n[32] 折叠展开与选择按钮');
check('DisclosureButton 原语存在，只压装饰 / 染图标；换向靠受控 post-hook，不改 atlas 或脚本',
      /function Skin:DisclosureButton\(button, opts\)/.test(skin)
      && /self:FadeHold\(tex\)/.test(disclosureFn)
      && /pcall\(tex\.SetVertexColor, tex, r, g, b, 1\)/.test(disclosureFn)
      && /Widget\.HookAppearance/.test(disclosureFn)
      && !/tex\.SetAtlas\(|SetScript|hooksecurefunc/.test(disclosureFn));
check('方向图标按 atlas / file 认脸（campaign / plus-minus / spellbook 箭头）',
      /campaign%-headericon/.test(skin) && /common%-button%-list%-plus/.test(skin)
      && /common%-button%-list%-minus/.test(skin) && /ui%-spellbookicon/.test(skin));
check('角色窗补扫覆盖三组折叠钮 + 选择钮，并挂可见期轮询',
      /local function StyleDisclosureRows\(\)/.test(characterPanel)
      && /row\.ToggleCollapseButton/.test(characterPanel)
      && /row\.StateIcon/.test(characterPanel)
      && /cf\.RightPaneToggleButton/.test(characterPanel)
      && /pcall\(Skin\.CheckButton, Skin, frame/.test(characterPanel)
      && /pcall\(Skin\.RadioButton, Skin, frame/.test(characterPanel)
      && /Widget:PollWatch\(cf, StyleDisclosureRows, 2\)/.test(characterPanel));
check('世界地图任务行池按字段补折叠钮与追踪框，勾选显隐仍归暴雪',
      /local function StyleQuestCheckbox\(box\)/.test(worldMapPanel)
      && /Skin:FadeAtlasBackdrop\(box, QUEST_CHECK_ART, 0, 0\)/.test(worldMapPanel)
      && /pcall\(mark\.SetVertexColor, mark, r, g, b, 1\)/.test(worldMapPanel)
      && /row\.CollapseButton/.test(worldMapPanel)
      && /ns\.Widget:ChildrenOf\(contents\)/.test(worldMapPanel)
      && !/Checkbox:SetShown|CheckMark:SetShown/.test(worldMapPanel));
check('详情页选择钮（目的地 / 路径点）走 Skin:Button 且保留内容图标',
      /DestinationMapButton/.test(worldMapPanel)
      && /WaypointMapButton/.test(worldMapPanel)
      && /pcall\(Skin\.Button, Skin, btn/.test(worldMapPanel));

// [33] 2026-12-08 放行非保护暴雪框后的统一 post-hook 入口与三处 P1 改造。
const utilsWidget = srcOf('Utils/Widget.lua');
const tradePanel = srcOf('Modules/Skins/Trade.lua');
console.log('\n[33] 受控 post-hook 放行');
check('Widget:HookAppearance 是唯一入口，准入 / 受限 / 脱钩栈 / 防递归 / pcall 齐全',
      /function Widget:HookAppearance\(obj, methods, fn\)/.test(utilsWidget)
      && /HookAllowed\(obj\)/.test(utilsWidget)
      && /ns:IsRestricted\(\)/.test(utilsWidget)
      && /C_Timer\.After\(0/.test(utilsWidget)
      && /hookApplying\[obj\]/.test(utilsWidget)
      && /pcall\(e\.fn, obj\)/.test(utilsWidget)
      && !/hooksecurefunc\(obj, name, fn\)/.test(utilsWidget));
check('邮箱四张信纸改 Hide()，无贴图 post-hook；轮询保留 3s 兜懒建待两轮验收后摘',
      /local function HideStationery\(tex\)/.test(tradePanel)
      && /pcall\(tex\.Hide, tex\)/.test(tradePanel)
      && !/RepaintStationery/.test(tradePanel)
      && !/HookAppearance, Widget, t/.test(tradePanel)
      && !/stationeryTex/.test(tradePanel)
      && /Widget:PollWatch\(mf, FadeStationery, 3\)/.test(tradePanel));
check('世界地图边框 region 改 Hide()，无 SetAlpha 钩子；下拉箭头钩子与轮询保留',
      /local function HideBorderRegion\(reg\)/.test(worldMapPanel)
      && /pcall\(reg\.Hide, reg\)/.test(worldMapPanel)
      && !/RepaintBorderTexture/.test(worldMapPanel)
      && !/HookAppearance, ns\.Widget, reg/.test(worldMapPanel)
      && /RestyleBorderFrame, 2\)/.test(worldMapPanel)
      && /StyleMapDropdowns, 1\)/.test(worldMapPanel)
      && /local function HookDropdownArrow\(tex\)/.test(skin)
      && /HookAppearance, Widget, tex, \{ "SetAlpha", "SetAtlas" \}/.test(skin));
check('AGENTS 口径已放行非保护暴雪框，但仍限定形状门与唯一入口',
      /非保护暴雪框也可放行/.test(srcOf('AGENTS.md'))
      && /Widget:HookAppearance\(obj, methods, fn\)` 是唯一入口/.test(srcOf('AGENTS.md')));

console.log('\n[34] NDui 机制迁移：Hide 纠回 + 官方 acquired 回调');
check('声望/技能滚动行用 ScrollUtil.AddAcquiredFrameCallback 穿皮，旁表去重、下一拍重涂',
      /ScrollUtil\.AddAcquiredFrameCallback/.test(characterPanel)
      && /ns:Mark\(box, "disclosureAcquired", true\)/.test(characterPanel)
      && /local function StyleDisclosureRow\(row\)/.test(characterPanel)
      && /pcall\(after, 0, function\(\) StyleDisclosureRow\(row\) end\)/.test(characterPanel)
      && !/pcall\(box\.ForEachFrame, box, function\(row\)/.test(characterPanel));
check('折叠轮询退化为发现新 ScrollBox + 补非滚动控件（暂不摘，等两轮实机）',
      /Widget:PollWatch\(cf, StyleDisclosureRows, 2\)/.test(characterPanel)
      && /if panel then InstallDisclosureAcquired\(panel\) end/.test(characterPanel));
check('信纸与地图边框统一 Hide()：不读 alpha、不挂 SetAlpha/SetTexture 纠回钩',
      /pcall\(tex\.Hide, tex\)/.test(tradePanel)
      && !/RepaintStationery/.test(tradePanel)
      && /HideBorderRegion/.test(worldMapPanel)
      && !/RepaintBorderTexture/.test(worldMapPanel));
check('任务列表保留轮询：framePool 无官方 acquired 回调，摘除时机另定',
      /Widget:PollWatch\(qm, StyleQuestPane, 2\)/.test(worldMapPanel));

// [35] 折叠 / 展开没换皮的两个根因防回归
const disclosureFn35 = skin.match(/function Skin:DisclosureButton\(button, opts\)[\s\S]*?\n--- §8\.90/);
const acquiredFn35 = characterPanel.match(/local function InstallDisclosureAcquired[\s\S]*?\nlocal function StyleDisclosureRows/);
check('[35] 折叠头行匿名 collapseExpand 底图按 atlas 压回，方向图标豁免',
      skin.includes('function Skin:DisclosureButton(button, opts)')
      && /button:GetRegions\(\)/.test(disclosureFn35 ? disclosureFn35[0] : '')
      && /common%-button%-list%-collapseexpand/.test(disclosureFn35 ? disclosureFn35[0] : '')
      && !IsDisclosureIcon35(disclosureFn35 ? disclosureFn35[0] : ''));
function IsDisclosureIcon35(src) { return /FadeHold\(reg\)/.test(src) && !/not IsDisclosureIcon\(reg\)/.test(src); }
check('[35] acquired 回调按 a==box 区分两种签名（owner 也是 script object，不能用 GetObjectType 择参）',
      /local row = \(a == box\) and b or a/.test(acquiredFn35 ? acquiredFn35[0] : '')
      && /type\(row\.GetObjectType\) ~= "function"/.test(acquiredFn35 ? acquiredFn35[0] : '')
      && /AddAcquiredFrameCallback\(box, OnRow, box, true\)/.test(acquiredFn35 ? acquiredFn35[0] : ''));
check('[35] 任务行字段访问 pcall 包裹，怪模板不中断整轮扫描',
      /pcall\(function\(\) return row\.CollapseButton end\)/.test(worldMapPanel)
      && /pcall\(function\(\) return row\.Checkbox end\)/.test(worldMapPanel));

console.log('\n' + (bad === 0 ? '全部通过' : bad + ' 项未通过'));
process.exit(bad === 0 ? 0 : 1);