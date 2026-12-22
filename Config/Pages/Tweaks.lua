-- Config/Pages/Tweaks.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "tweaks", title = "控制台优化", build = function()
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
                    tweaks:Apply()
                end)
        end

        Hint(content, row, "打开写入预设值；关闭时恢复插件记录的原值，你中途改过的值不会被覆盖。新存档默认开启；不存在或拒写的项见 /mui tweaks status。")

        -- 清雾不是一条静态 CVar（静态写 volumeFogLevel 清不掉已经长出来的雾，得靠抖动），
        -- 所以不在上面那张 TWEAKS 表里；这里给一个开关，档位用命令调。
        Group(content, row, "雾效")
        MakeCheckbox(content, "清地形雾（雾区不再长出来，远处更通透）", row(T.rowH),
            function() return tweaks:FogPulse() > 0 end,
            function(value) tweaks:SetFogPulse(value and 2 or 0) end)
        Hint(content, row, "机制：每隔几帧翻转一次 volumeFogLevel，让客户端不断丢弃已积累的雾；读图后 3 秒才起表。档位：/mui tweaks fog 1|2|4（1 最彻底、4 最省），关：/mui tweaks fog 0")
        EndPage()
    end
    end })