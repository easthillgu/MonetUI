-- Config/Pages/Cooldown.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "cooldown", title = "冷却计时", build = function()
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
    sec, content, row = BeginPage("cooldown", "冷却计时")

    --- 立即刷新全部冷却倒计时的颜色、大小与单位。
    local function CooldownRefresh()
        local cooldowns = ns:GetModule("Cooldown")
        if cooldowns and cooldowns.ApplyDisplay then cooldowns:ApplyDisplay() end
    end

    Group(content, row, "时间格式")

    MakeCheckbox(content, "单位自动缩放（秒 → 分钟 → 小时 → 天）", row(T.rowH),
        Bind("cooldown.scale", { apply = CooldownRefresh }))

    Group(content, row, "紧迫提醒")

    MakeCheckbox(content, "剩余时间紧张时变红 + 放大字体", row(T.rowH),
        Bind("cooldown.alert", { apply = CooldownRefresh }))

    local ALERT_ITEMS = {
        { value = 3,  text = "3 秒" },
        { value = 5,  text = "5 秒" },
        { value = 8,  text = "8 秒" },
        { value = 10, text = "10 秒" },
    }
    MakeDropdown(content, row(T.dropH), "紧张阈值（秒）", ALERT_ITEMS,
        Bind("cooldown.alertSeconds", { apply = CooldownRefresh }))

    -- 低于该秒数时显示一位小数。
    local TENTH_ITEMS = {
        { value = 0,  text = "关闭" },
        { value = 3,  text = "3 秒" },
        { value = 5,  text = "5 秒" },
        { value = 10, text = "10 秒" },
        { value = 20, text = "20 秒" },
    }
    MakeDropdown(content, row(T.dropH), "小数秒阈值（低于则显示 0.1s）", TENTH_ITEMS,
        Bind("cooldown.tenthsTH", { apply = CooldownRefresh }))

    -- 达到该秒数后改用 mm:ss 格式。
    local MMSS_ITEMS = {
        { value = 0,   text = "关闭（用 1m / 1h）" },
        { value = 30,  text = "30 秒" },
        { value = 60,  text = "60 秒" },
        { value = 120, text = "120 秒" },
    }
    MakeDropdown(content, row(T.dropH), "m:ss 阈值（达到则显示 1:05）", MMSS_ITEMS,
        Bind("cooldown.mmssTH", { apply = CooldownRefresh }))

        EndPage()
    end })