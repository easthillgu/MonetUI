// 皮肤覆盖度豁免台账 —— 由 tools/skin-coverage-gate.js 读取。
//
// 口径：MonetUI 的 camelot 顶层窗口清单（framexml-source 里 camelot 真加载 XML 的
// 顶层 Frame/Button/CheckButton/Slider/DropDownButton/ScrollFrame/EditBox，判据见
// gate 的 collectWindows）必须 100% 落在三档里：
//   1. 皮肤层引用（Modules/Skins 或 Utils 的字符串字面量）
//   2. 其它模块接管（Modules 其它子目录的字符串字面量）
//   3. 本台账的登记豁免（必须带 category + 理由）
// 任何落不进三档的窗口 = 遗漏 → gate 报错并拒绝发布。
//
// 维护约定：
//   - 台账只收「确实不该/不必单独换肤」的窗口，不收偷懒没做的；
//   - 客户端升级后若窗口消失/改名，gate 会打「台账过期」WARN（不拦截发布），
//     届时删掉对应条目即可；窗口若从 virtual 变成真实例，会自动重新进入校验。
//   - 新增豁免必须写清为什么，例：'现代光环元数据，1.60 不触发'。
'use strict';

const CATEGORIES = {
  handled: '已由其它模块接管（不归皮肤层）',
  anchor: '锚点帧（无可见界面）',
  mobile: '移动端 / 手柄 / 观战等非 PC 界面',
  debug: '调试 / 本地化辅助窗口',
  expac: '旧资料片或现代功能残留（1.60 客户端不触发）',
  glue: '登录 / 选角界面字体（游戏内不渲染）',
};

// name -> [category, reason]
const EXEMPT = {
  // ---- 已由其它模块接管 ----
  ContainerFrameCombinedBags: ['handled', 'Bags.lua 把合并背包停车不在构建，不单独换肤'],

  // ---- 锚点帧 ----
  PrivateRaidBossEmoteFrameAnchor: ['anchor', 'C_UnitAuras.SetPrivateWarningTextAnchor 的定位锚点，无可见界面'],

  // ---- 移动端 / 手柄 / 观战等非 PC 界面 ----
  MovePadFrame: ['mobile', '随身移动/移动端虚拟摇杆，PC 键鼠不可达'],
  GamepadPersistentInputLegend: ['mobile', '手柄常驻按键提示，仅手柄输入时出现'],
  GamepadRadial: ['mobile', '手柄轮盘菜单，仅手柄输入时出现'],
  GamepadReticle: ['mobile', '手柄准星，仅手柄输入时出现'],
  GamepadActionBarEditFrame: ['mobile', '手柄动作条编辑页，仅手柄输入时出现'],
  Commentator: ['mobile', '解说/观战界面，1.60 无解说模式入口'],

  // ---- 调试 / 本地化辅助窗口 ----
  EventTrace: ['debug', '事件追踪调试窗，仅调试命令打开'],
  BehavioralMessagingDetails: ['debug', '行为提示详情调试窗，客户端正常流程不打开'],
  DeclensionFrame: ['debug', '仅俄语等屈折语言的文法辅助窗，简中不触发'],

  // ---- 旧资料片 / 现代功能残留（1.60 不触发） ----
  AlliedRacesFrame: ['expac', '同盟种族（8.x）界面，1.60 无对应系统'],
  AnimaDiversionFrame: ['expac', '心能导流（9.x）界面'],
  ArchaeologyFrame: ['expac', '考古学（4.x）界面，1.60 无考古'],
  ArtifactFrame: ['expac', '神器（7.x）界面'],
  AzeriteEssenceLearnAnimFrame: ['expac', '艾泽里特精华（8.x）学习动画层'],
  AzeriteEssenceUI: ['expac', '艾泽里特精华（8.x）界面'],
  AzeriteRespecFrame: ['expac', '艾泽里特重铸（8.x）界面'],
  BlackMarketFrame: ['expac', '黑市（5.x）界面，1.60 无黑市'],
  ChromieTimeFrame: ['expac', '时光漫游选线（9.x）界面'],
  ContributionCollectionFrame: ['expac', '贡献收集（8.x）界面'],
  CovenantPreviewFrame: ['expac', '盟约预览（9.x）界面'],
  CovenantRenownFrame: ['expac', '盟约名望（9.x）界面'],
  CovenantSanctumFrame: ['expac', '盟约圣所（9.x）界面'],
  DeadlyDebuffFrame: ['expac', '现代光环元数据驱动的致命 debuff 提示，1.60 不触发'],
  DelvesCompanionAbilityListFrame: ['expac', '地下堡伙伴技能列表（11.x）'],
  DelvesCompanionConfigurationFrame: ['expac', '地下堡伙伴配置（11.x）'],
  ExternalDefensivesFrame: ['expac', '依赖现代光环元数据与 CVar externalDefensivesEnabled，1.60 不触发'],
  GarrisonFollowerPlacerFrame: ['expac', '要塞随从放置（6.x）界面'],
  GenericTraitFrame: ['expac', '通用天赋树（10.x）界面'],
  IslandsQueueFrame: ['expac', '海岛探险排队（8.x）界面'],
  ObliterumForgeFrame: ['expac', '抑魔金熔炉（7.x）界面'],
  OrderHallTalentFrame: ['expac', '职业大厅天赋（7.x）界面'],
  RuneforgeFrame: ['expac', '符文熔炉（9.x）界面'],
  ScrappingMachineFrame: ['expac', '拆解机（8.x）界面'],
  SoulbindViewer: ['expac', '魂契查看（9.x）界面'],
  WeeklyRewardsFrame: ['expac', '每周宝库（8.x+）界面'],
};

// 字体对象豁免台账：Blizzard_Fonts_Shared 真加载共享字体里，登记为"确实不必在游戏内换肤"的条目。
// name -> [category, reason]
const FONT_EXEMPT = {
  // ---- 登录 / 选角界面字体（glue）----
  GlueFontNormal: ['glue', '登录界面正文，游戏内不渲染'],
  GlueFontNormalExtraSmall: ['glue', '登录界面小字，游戏内不渲染'],
  GlueFontNormalLarge: ['glue', '登录界面大字，游戏内不渲染'],
  GlueFontHighlight: ['glue', '登录界面高亮字，游戏内不渲染'],
  GlueFontHighlightExtraSmall: ['glue', '登录界面高亮小字，游戏内不渲染'],
  GlueFontHighlightLarge: ['glue', '登录界面高亮大字，游戏内不渲染'],
  GlueFontDisable: ['glue', '登录界面禁用字，游戏内不渲染'],
  GlueFontDisableExtraSmall: ['glue', '登录界面禁用小字，游戏内不渲染'],
  GlueFontDisableLarge: ['glue', '登录界面禁用大字，游戏内不渲染'],
  UserScaledFontGlueNormal: ['glue', '用户缩放开关注释：登录界面正文，游戏内不渲染'],
  UserScaledFontGlueNormalExtraSmall: ['glue', '用户缩放开关注释：登录界面小字，游戏内不渲染'],
  UserScaledFontGlueNormalLarge: ['glue', '用户缩放开关注释：登录界面大字，游戏内不渲染'],
  UserScaledFontGlueHighlight: ['glue', '用户缩放开关注释：登录界面高亮字，游戏内不渲染'],
  UserScaledFontGlueDisable: ['glue', '用户缩放开关注释：登录界面禁用字，游戏内不渲染'],
  CharacterCreateTooltipFont: ['glue', '选角界面提示字，游戏内不渲染'],
};

module.exports = { CATEGORIES, EXEMPT, FONT_EXEMPT };
