-- Config/Pages/Skins.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("skins", {
    ["统一字体"] = "字体 字形 中文 像素字",
    ["聊天页签悬停才显示"] = "聊天 页签 标签 悬停",
    ["输入框平时状态"] = "输入框 聊天框 状态 透明",
    ["输入框位置（常显 / 渐隐时）"] = "输入框 位置 常显 渐隐",
    ["页签淡入时长"] = "页签 淡入 时长 动画",
    ["页签色·未选中"] = "页签 颜色 未选中",
    ["页签色·选中"] = "页签 颜色 选中",
    ["页签色·未读"] = "页签 颜色 未读 新消息",
})

SimpleConfig:AddPage({ key = "skins", title = "界面美化", build = function()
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
    local skins = ns:GetModule("Skins")
    -- 聊天页签/输入行的即时刷新（七个 Bind 共用一个入口）。
    local function RefreshChatTabHover()
        if ns.Skins and ns.Skins.RefreshChatTabHover then ns.Skins:RefreshChatTabHover() end
    end
    if skins then
        sec, content, row = BeginPage("skins", "界面美化")

        Group(content, row, "字体与聊天")

        local FONT_ITEMS = {
            { value = "off",   text = "关闭（原生字体）" },
            { value = "pixel", text = "像素字体（推荐）" },
        }
        -- 旧字体值统一规范化为当前支持的选项。
        MakeDropdown(content, row(T.dropH), "统一字体", FONT_ITEMS,
            Bind("skins.font", {
                get = function() return skins:GetFontKey() or "off" end,
                apply = function()
                    if skins.active then
                        skins:ApplyFont()
                        ns:Print("切换字体：重启界面可完全恢复原生字体。")
                    end
                end,
            }))

        Hint(content, row, "替换暴雪共享字体与 MonetUI 文字，不改字号；关闭后需重载才能完全恢复。")

        -- 聊天页签的悬停显示无需重载。
        MakeCheckbox(content, "聊天页签悬停才显示", row(T.rowH),
            Bind("skins.hoverChatTabs", { apply = RefreshChatTabHover }))

        -- 输入框渐隐行为受 ChatEditFade 插件聊天输入框渐隐函数启发。
        -- 状态切换在下一拍生效，无需重载。
        MakeDropdown(content, row(T.dropH), "输入框平时状态", {
            { value = "fade", text = "渐隐（失焦 3 秒后变淡）" },
            { value = "hide", text = "全隐（仅聚焦才出现）" },
            { value = "show", text = "常显" },
        },
            Bind("skins.chatEditBoxMode", { apply = RefreshChatTabHover }))

        -- 仅在渐隐或常显模式下显示位置设置。
        MakeDropdown(content, row(T.dropH), "输入框位置（常显 / 渐隐时）", {
            { value = "top",    text = "框内顶部（推荐）" },
            { value = "bottom", text = "框底（原生位置）" },
        },
            Bind("skins.chatEditBoxPos", { apply = RefreshChatTabHover }))

        -- 聊天页签三态色与淡入时长由主题驱动实时刷新。
        local function HexToRGB(hex)
            return ns.Math:HexToRGB(hex)
        end
        local function TabColorSwatch(hex)
            local r, g, b = HexToRGB(hex)
            if r then return r, g, b end
            return 1, 1, 1
        end
        local TAB_COLOR_ITEMS = {
            { value = "9a9a9a", text = "中性灰" },
            { value = "ffffff", text = "白" },
            { value = "ff6b6b", text = "警示红" },
            { value = "5bd6a0", text = "绿（公会）" },
            { value = "6db3ff", text = "蓝（说 / 密）" },
            { value = "ffd479", text = "金" },
            { value = "c08bff", text = "紫" },
        }
        MakeDropdown(content, row(T.dropH), "页签淡入时长", {
            { value = 0.1,  text = "0.1 秒" },
            { value = 0.18, text = "0.18 秒（默认）" },
            { value = 0.3,  text = "0.3 秒" },
            { value = 0.5,  text = "0.5 秒" },
        }, Bind("skins.tabFade", { apply = RefreshChatTabHover }))

        MakeDropdown(content, row(T.dropH), "页签色·未选中", TAB_COLOR_ITEMS,
            Bind("skins.tabColorNormal", { apply = RefreshChatTabHover }), TabColorSwatch)
        MakeDropdown(content, row(T.dropH), "页签色·选中", TAB_COLOR_ITEMS,
            Bind("skins.tabColorSelected", { apply = RefreshChatTabHover }), TabColorSwatch)
        MakeDropdown(content, row(T.dropH), "页签色·未读", TAB_COLOR_ITEMS,
            Bind("skins.tabColorFlash", { apply = RefreshChatTabHover }), TabColorSwatch)

        -- 按注册顺序分组显示窗口美化开关。
        local groups, seen = {}, {}
        for _, entry in ipairs(skins.registry) do
            if not seen[entry.group] then
                seen[entry.group] = true
                groups[#groups + 1] = entry.group
            end
        end

        for _, group in ipairs(groups) do
            Group(content, row, group)

            for _, entry in ipairs(skins.registry) do
                if entry.group == group then
                    MakeCheckbox(content, entry.label, row(T.rowH),
                        function() return skins:IsEnabled(entry.key) end,
                        function(value) skins:SetPanelEnabled(entry.key, value) end)
                end
            end
        end

        row(T.gapS)                -- 行尾留白：纯前进，不取位置
        EndPage(notifyPage)
    end
    end })