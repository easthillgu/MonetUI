-- Config/Pages/ActionBars.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("actionBars", {
    ["启用 MonetUI 动作条"] = "动作条 技能栏 快捷键栏 开关",
    ["隐藏暴雪默认动作条"] = "暴雪 原生 默认 动作条 隐藏",
    ["隐藏暴雪默认背包条"] = "背包条 暴雪 原生 隐藏",
    ["按钮尺寸"] = "大小 尺寸 图标 大小 按钮",
    ["按钮间距"] = "间距 间隔 空隙",
    ["显示动作条数量"] = "条数 数量 几排 排数",
    ["显示快捷键"] = "快捷键 键位 热键 绑定",
    ["显示堆叠数量"] = "堆叠 数量 计数",
    ["显示宏名"] = "宏 宏名",
})

SimpleConfig:AddPage({ key = "actionBars", title = "动作条", build = function()
    local ctx = ns.Config.UI
    local T, Bind, Widget, Media, Color = ctx.T, ctx.Bind, ctx.Widget, ctx.Media, ctx.Color
    local Group, Hint, HLine = ctx.Group, ctx.Hint, ctx.HLine
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local BeginPage, EndPage, LayoutCursor = ctx.BeginPage, ctx.EndPage, ctx.LayoutCursor
    local RefreshUnitFrames, RefreshActionBars, RefreshActionBarsLayout = ctx.RefreshUnitFrames, ctx.RefreshActionBars, ctx.RefreshActionBarsLayout
    local RefreshGroups, RefreshNameplates = ctx.RefreshGroups, ctx.RefreshNameplates
    local UnitSetting = ctx.UnitSetting
    local MODULE_GROUPS, MODULE_LABEL, ZoneNameOf = ctx.MODULE_GROUPS, ctx.MODULE_LABEL, ctx.ZoneNameOf
    local moduleCheckboxes = ctx.moduleCheckboxes
    local SetRefreshStatus, GetRefreshStatus = ctx.SetRefreshStatus, ctx.GetRefreshStatus
    local SetRefreshZonePreview = ctx.SetRefreshZonePreview
    local content, row, sec
    sec, content, row = BeginPage("actionBars", "动作条")

    Group(content, row, "动作条与布局")

    MakeCheckbox(content, "启用 MonetUI 动作条", row(T.rowH),
        Bind("actionBars.ownBars", { apply = RefreshActionBars }))

    MakeCheckbox(content, "隐藏暴雪默认动作条", row(T.rowH),
        Bind("actionBars.hideBlizzard", { apply = RefreshActionBars }))

    MakeCheckbox(content, "隐藏暴雪默认背包条", row(T.rowH),
        Bind("actionBars.hideBagBar", { apply = RefreshActionBars }))

    Hint(content, row, "关闭 MonetUI 动作条时，请同时关闭“隐藏暴雪默认动作条”；战斗等受限期间，创建或收养会延后到限制解除。")

    local SIZE_ITEMS = {}
    for _, size in ipairs({ 20, 24, 28, 32, 34, 36 }) do
        SIZE_ITEMS[#SIZE_ITEMS + 1] = { value = size, text = size .. " px" }
    end

    local SPACING_ITEMS = {}
    for _, gap in ipairs({ 0, 2, 3, 4, 6 }) do
        SPACING_ITEMS[#SPACING_ITEMS + 1] = { value = gap, text = gap .. " px" }
    end

    local COUNT_ITEMS = {}
    for count = 1, 8 do
        COUNT_ITEMS[#COUNT_ITEMS + 1] = { value = count, text = count .. " 组" }
    end

    -- 下面这些只对"MonetUI 自己的动作条"有意义：关掉 ownBars 后它们一律降亮、不可点，
    -- 免得玩家以为改了尺寸/快捷键还有效果（真正生效的是暴雪那套条）。
    local OwnBars = ctx.Requires("actionBars", "ownBars")

    MakeDropdown(content, row(T.dropH), "按钮尺寸", SIZE_ITEMS,
        Bind("actionBars.buttonSize", { apply = RefreshActionBarsLayout, depends = OwnBars }))

    MakeDropdown(content, row(T.dropH), "按钮间距", SPACING_ITEMS,
        Bind("actionBars.spacing", { apply = RefreshActionBarsLayout, depends = OwnBars }))

    MakeDropdown(content, row(T.dropH), "显示动作条数量", COUNT_ITEMS,
        Bind("actionBars.barCount", { apply = RefreshActionBarsLayout, depends = OwnBars }))

    MakeCheckbox(content, "显示快捷键", row(T.rowH),
        Bind("actionBars.showHotkey", { apply = RefreshActionBars, depends = OwnBars }))

    MakeCheckbox(content, "显示堆叠数量", row(T.rowH),
        Bind("actionBars.showCount", { apply = RefreshActionBars, depends = OwnBars }))

    MakeCheckbox(content, "显示宏名", row(T.rowH),
        Bind("actionBars.showMacro", { apply = RefreshActionBars, depends = OwnBars }))

    Group(content, row, "宠物与姿态")

    MakeCheckbox(content, "宠物动作条悬停高亮（平时 30%）", row(T.rowH),
        Bind("actionBars.petHover", { apply = RefreshActionBars, depends = OwnBars }))

    MakeCheckbox(content, "姿态条悬停高亮（平时 30%）", row(T.rowH),
        Bind("actionBars.stanceHover", { apply = RefreshActionBars, depends = OwnBars }))

        EndPage()
    end })