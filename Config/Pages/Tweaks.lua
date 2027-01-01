-- Config/Pages/Tweaks.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "tweaks", title = "控制台优化", build = function()
    local ctx = ns.Config.UI
    local T, Bind, Widget, Media, Color = ctx.T, ctx.Bind, ctx.Widget, ctx.Media, ctx.Color
    local Group, Hint, HLine = ctx.Group, ctx.Hint, ctx.HLine
    local MakeCheckbox, MakeDropdown, MakeButton = ctx.MakeCheckbox, ctx.MakeDropdown, ctx.MakeButton
    local BeginPage, EndPage, LayoutCursor = ctx.BeginPage, ctx.EndPage, ctx.LayoutCursor
    local RefreshUnitFrames, RefreshActionBars, RefreshActionBarsLayout = ctx.RefreshUnitFrames, ctx.RefreshActionBars, ctx.RefreshActionBarsLayout
    local RefreshGroups, RefreshNameplates = ctx.RefreshGroups, ctx.RefreshNameplates
    local UnitSetting = ctx.UnitSetting
    local MODULE_GROUPS, MODULE_LABEL, ZoneNameOf = ctx.MODULE_GROUPS, ctx.MODULE_LABEL, ctx.ZoneNameOf
    local moduleCheckboxes = ctx.moduleCheckboxes
    local SetRefreshStatus, GetRefreshStatus = ctx.SetRefreshStatus, ctx.GetRefreshStatus
    local SetRefreshZonePreview = ctx.SetRefreshZonePreview
    local content, row, sec
    local tweaks = ns:GetModule("Tweaks")
    if tweaks then
        sec, content, row = BeginPage("tweaks", "控制台优化")

        Group(content, row, "画面与行为")

        local list = tweaks:Tweaks()
        for i = 1, #list do
            local t = list[i]
            MakeCheckbox(content, t.label, row(T.rowH),
                function() return tweaks:IsOn(t.key) end,
                function(value)
                    tweaks:Settings()[t.key] = value and true or false
                    tweaks:Apply(t.key)
                end)
        end

        Hint(content, row, "默认只在全新存档首次初始化时给一套；之后登录、/reload、切地图都不再自动写回。"
            .. "拨某条勾只写/还原这一条；你在游戏「选项→图形」里改的值归你所有。拒写或不存在的项见 /mui tweaks status。")

        Group(content, row, "默认画面快照（仅手动套用）")
        local btnY = row(T.ctrlH + 6)
        MakeButton(content, T.padX, btnY, 230, "套用画面快照（默认 4 项）", function()
            tweaks:HandleCommand("defaults apply")
        end)
        MakeButton(content, T.padX + 242, btnY, 170, "把当前画面存为快照", function()
            tweaks:HandleCommand("snapshot")
        end)
        Hint(content, row, "快照只管没有开关的伽马、亮度、对比度、泛光；默认 gamma 1 / brightness 55 / contrast 65 / ffxGlow 1（取自当前 Config.wtf）。"
            .. "只有点上面按钮（或敲 /mui tweaks defaults apply）才写一次，之后绝不再自动覆盖。")
        EndPage()
    end
    end })