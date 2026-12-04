-- Config/Pages/Nameplates.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "nameplates", title = "姓名板", build = function()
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
    sec, content, row = BeginPage("nameplates", "姓名板")

    Group(content, row, "显示单位")

    -- 姓名板显示开关由客户端 CVar 驱动。
    MakeCheckbox(content, "显示敌方姓名板", row(T.rowH),
        Bind("nameplates.showEnemy", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示友方玩家姓名板", row(T.rowH),
        Bind("nameplates.showFriendly", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示友方 NPC 姓名板", row(T.rowH),
        Bind("nameplates.showNPC", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示低等级（minus）敌人", row(T.rowH),
        Bind("nameplates.showMinor", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示图腾", row(T.rowH),
        Bind("nameplates.showTotems", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示自己的姓名板", row(T.rowH),
        Bind("nameplates.showSelf", { apply = RefreshNameplates }))
    MakeCheckbox(content, "过滤小动物", row(T.rowH),
        Bind("nameplates.hideCritters", { apply = RefreshNameplates }))
    MakeCheckbox(content, "过滤死亡单位", row(T.rowH),
        Bind("nameplates.hideDead", { apply = RefreshNameplates }))

    Group(content, row, "姓名板内容")

    MakeCheckbox(content, "显示名称", row(T.rowH),
        Bind("nameplates.showName", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示等级 / 精英标记", row(T.rowH),
        Bind("nameplates.showLevel", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示血量百分比", row(T.rowH),
        Bind("nameplates.showPercent", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示吸收盾", row(T.rowH),
        Bind("nameplates.showAbsorbs", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示暴雪团队标记", row(T.rowH),
        Bind("nameplates.showRaidIcon", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示施法条", row(T.rowH),
        Bind("nameplates.showCast", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示减益光环（仅自己施放）", row(T.rowH),
        Bind("nameplates.showAuras", { apply = RefreshNameplates }))
    MakeCheckbox(content, "职业 / 阵营着色", row(T.rowH),
        Bind("nameplates.classColor", { apply = RefreshNameplates }))
    MakeCheckbox(content, "仇恨描边", row(T.rowH),
        Bind("nameplates.showThreat", { apply = RefreshNameplates }))
    MakeCheckbox(content, "坦克模式（拉住绿 / 被抢黄 / 丢失红）", row(T.rowH),
        Bind("nameplates.tankMode", { apply = RefreshNameplates }))
    MakeCheckbox(content, "当前目标：金色描边 + 放大 1.1 倍", row(T.rowH),
        Bind("nameplates.highlightTarget", { apply = RefreshNameplates }))
    MakeCheckbox(content, "数值平滑过渡", row(T.rowH),
        Bind("nameplates.smooth", { apply = RefreshNameplates }))
    MakeCheckbox(content, "同步暴雪点击区域", row(T.rowH),
        Bind("nameplates.forcePlateSize", { apply = RefreshNameplates }))

    Group(content, row, "尺寸与距离")

    local NP_WIDTH = {}
    for _, w in ipairs({ 90, 100, 110, 120, 130, 140, 160 }) do
        NP_WIDTH[#NP_WIDTH + 1] = { value = w, text = w .. " px" }
    end
    local NP_HEIGHT = {}
    for _, h in ipairs({ 8, 10, 12, 14, 16 }) do
        NP_HEIGHT[#NP_HEIGHT + 1] = { value = h, text = h .. " px" }
    end
    local NP_CAST = {}
    for _, h in ipairs({ 11, 12, 13, 14, 16 }) do
        NP_CAST[#NP_CAST + 1] = { value = h, text = h .. " px" }
    end
    local NP_LENGTH = {}
    for _, n in ipairs({ 8, 12, 16, 20, 24 }) do
        NP_LENGTH[#NP_LENGTH + 1] = { value = n, text = n .. " 字" }
    end
    local NP_DISTANCE = {}
    for _, d in ipairs({ 20, 30, 40, 50, 60, 80, 100 }) do
        NP_DISTANCE[#NP_DISTANCE + 1] = { value = d, text = d .. " 码" }
    end

    MakeDropdown(content, row(T.dropH), "姓名板宽度", NP_WIDTH,
        Bind("nameplates.width", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "姓名板高度", NP_HEIGHT,
        Bind("nameplates.height", { apply = RefreshNameplates }))
    -- 姓名与等级字号固定在像素网格上，不提供无效尺寸选项。
    MakeDropdown(content, row(T.dropH), "施法条高度", NP_CAST,
        Bind("nameplates.castHeight", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "名称截断长度", NP_LENGTH,
        Bind("nameplates.nameLength", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "最大显示距离", NP_DISTANCE,
        Bind("nameplates.viewDistance", { apply = RefreshNameplates }))

        EndPage()
    end })