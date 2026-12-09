-- Config/Pages/Chat.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("chat", {
    ["启用聊天条"] = "聊天 聊天条 输入框 频道 开关",
})

SimpleConfig:AddPage({ key = "chat", title = "聊天", build = function()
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
    sec, content, row = BeginPage("chat", "聊天")

    Group(content, row, "独立聊天条")

    MakeCheckbox(content, "启用聊天条", row(T.rowH),
        Bind("modules.Chat", {
            get = function() return ns:IsModuleEnabled("Chat") end,
            set = function(value) ns:SetModuleEnabled("Chat", value) end,
        }))

    Hint(content, row, "点击频道只切换目标；Tab / Shift+Tab 正向或反向切换，Enter 发送，Escape 清空并退出输入。")
    Hint(content, row, "密语可输入「名字 内容」，也可用 /w 名字 内容；自定义频道会列出已加入的频道。")
    Hint(content, row, "聊天条可拖动；先用 /mui unlock 解锁，摆好后用 /mui lock 重新锁定。")

        EndPage()
    end })