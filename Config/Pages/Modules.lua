-- Config/Pages/Modules.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "modules", title = "模块管理", build = function()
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
    sec, content, row = BeginPage("modules", "模块管理")

    Hint(content, row, "开关自动保存；部分布局、容器或安全框体变更会在战斗等受限窗口结束后生效。")

    local function moduleGetter(name)
        return function() return ns:IsModuleEnabled(name) end
    end
    local function moduleSetter(name)
        return function(value)
            ns:SetModuleEnabled(name, value)
            local refreshStatus = GetRefreshStatus()
            if refreshStatus then refreshStatus() end
        end
    end

    for _, group in ipairs(MODULE_GROUPS) do
        Group(content, row, group.caption)
        for _, name in ipairs(group.names) do
            moduleCheckboxes[name] = MakeCheckbox(content, MODULE_LABEL[name] or name, row(T.rowH),
                moduleGetter(name), moduleSetter(name))
        end
        row(T.gapS)
    end

        EndPage()
    end })