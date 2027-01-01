-- Config/Pages/InfoBar.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("infoBar", {
    ["贴边"] = "位置 贴边 上 下",
    ["高度"] = "高度 粗细 高低",
    ["悬停淡入（系统信息格常显）"] = "悬停 淡入 透明",
    ["战斗时边缘呼吸闪烁"] = "战斗 呼吸 闪烁 边缘",
    ["底部经验线（悬停三角看数值）"] = "经验 经验条 底部 线",
    ["满级后这条线改显示声望"] = "满级 声望 经验线",
    ["货币来源"] = "货币 来源 金币 点券",
    ["0 值货币"] = "零值 0 货币 隐藏",
    ["背包标题行：货币用图标（省位置，名称悬停可见）"] = "背包 货币 图标 标题",
})

SimpleConfig:AddPage({ key = "infoBar", title = "信息栏", build = function()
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
    local infobar = ns:GetModule("InfoBar")
    if infobar then
        sec, content, row = BeginPage("infoBar", "信息栏")

        -- 四段：位置与外观 / 经验与声望 / 货币显示 / 信息格。原来一条长列表要滚两屏，
        -- 而且「信息格」12 个开关和「贴边 / 高度」挤在同一屏里，很容易点错。
        local tabs = ctx.SubTabs(content, row, {
            { label = "位置与外观" }, { label = "经验与声望" },
            { label = "货币显示" }, { label = "信息格" },
        })

        content, row = tabs:Enter(1)

        -- 设置变化只重新锚定和测量，不重建信息栏。
        local function ApplyBar()
            if infobar.Reapply then infobar.Reapply()
            else infobar:ApplyLayout() end
        end

        MakeDropdown(content, row(T.dropH), "贴边", {
            { value = true,  text = "顶边" },
            { value = false, text = "底边" },
        }, Bind("infobar.anchorTop", { apply = ApplyBar }))

        MakeDropdown(content, row(T.dropH), "高度", {
            { value = 12, text = "12 px" },
            { value = 14, text = "14 px" },
            { value = 16, text = "16 px" },
            { value = 18, text = "18 px" },
        }, Bind("infobar.height", { apply = ApplyBar }))

        MakeCheckbox(content, "悬停淡入（系统信息格常显）", row(T.rowH),
            Bind("infobar.mouseover", { apply = ApplyBar }))

        MakeCheckbox(content, "战斗时边缘呼吸闪烁", row(T.rowH),
            Bind("infobar.combatPulse", { apply = function()
                if infobar.RefreshPulse then infobar.RefreshPulse() end
            end }))

        content, row = tabs:Enter(2)

        MakeCheckbox(content, "底部经验线（悬停三角看数值）", row(T.rowH),
            Bind("infobar.xp", { apply = ApplyBar }))

        MakeCheckbox(content, "满级后这条线改显示声望", row(T.rowH),
            Bind("infobar.xpFaction", { apply = ApplyBar,
                depends = ctx.Requires("infobar", "xp") }))

        -- 货币格仅提供模式、上限和零值设置；动态监控清单在货币格右键面板中。
        content, row = tabs:Enter(3)

        local currency = infobar.Currency
        if currency then
            -- 三项都走 Bind：改了小点会出现、右键能还原，搜索也能按路径定位
            -- （以前是裸 getter/setter，改了看不出、还原不了）。
            MakeDropdown(content, row(T.dropH), "货币来源", {
                { value = "backpack", text = "跟随背包显示" },
                { value = "custom",   text = "自定义监控清单" },
                { value = "all",      text = "全部已发现货币" },
            },
                Bind("infobar.currencyMode", {
                    get = function() return currency:Mode() end,
                    set = function(value) currency:SetMode(value) end,
                    apply = ApplyBar,
                }))

            local maxItems = {}
            for i = 1, 8 do maxItems[i] = { value = i, text = i .. " 项" } end
            MakeDropdown(content, row(T.dropH), "条上最多", maxItems,
                Bind("infobar.currencyMax", {
                    get = function() return currency:MaxOnBar() end,
                    set = function(value) currency:SetMax(value) end,
                    apply = ApplyBar,
                }))

            MakeDropdown(content, row(T.dropH), "0 值货币", {
                { value = true,  text = "显示" },
                { value = false, text = "隐藏" },
            },
                Bind("infobar.currencyShowZero", {
                    get = function() return currency:ShowZero() end,
                    set = function(value) currency:SetShowZero(value) end,
                    apply = ApplyBar,
                }))

        -- 图标模式在标题行显示图标与短数量，完整信息放入悬停提示。
            MakeCheckbox(content, "背包标题行：货币用图标（省位置，名称悬停可见）", row(T.rowH),
                Bind("bags.currencyIcons", { apply = function()
                    local bags = ns:GetModule("Bags")
                    if bags and bags.RefreshCurrencyTitles then bags:RefreshCurrencyTitles() end
                end }))

            -- 自建按钮统一使用主题背板与织纹底。
            local picker = Widget:CreateFrame("MonetUIConfigCurrencyPicker", content, 150, T.ctrlH,
                "BackdropTemplate", "Button")
            Widget:Theme(picker, { thickness = 1, bgAlpha = 0.9 })
            Widget:ButtonMaterial(picker, { alpha = 0.06, weaveAlpha = 0.10 })
            picker:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.dropH) - 3)
            picker:EnableMouse(true)
            local pickerText = Widget:Font(picker, 12, "pixel", "edge", "CENTER")
            pickerText:SetPoint("CENTER", picker, "CENTER", 0, 1)
            pickerText:SetText("编辑监控清单")
            picker:SetScript("OnClick", function() currency:TogglePanel() end)

            Hint(content, row, "金币始终显示。跟随背包会读取客户端的背包显示标记；自定义清单跨角色保存，切换时继承当前显示项；全部已发现包含当前货币页项目。")
            Hint(content, row, "条上上限只折叠多余项，提示框仍列全；0 值默认隐藏。清单为空时先打开角色面板 → 货币加载数据。")
        else
            -- 分段页签已建好第 3 段：模块没给 Currency 时留一句说明，别让这一段空着。
            Hint(content, row, "货币格由信息栏模块提供，当前不可用（模块未启用或版本不支持）。")
        end

        content, row = tabs:Enter(4)

        -- 信息格开关按注册顺序显示。路径走 DEFAULTS 的 infobar.blocks.<key>：
        -- 关掉一格现在会亮小点、右键可还原（以前裸 getter/setter 两样都没有）。
        for _, block in ipairs(infobar.blocks) do
            MakeCheckbox(content, block.label, row(T.rowH),
                Bind("infobar.blocks." .. block.key, {
                    get = function() return infobar:BlockEnabled(block.key) end,
                    set = function(value)
                        local settings = infobar:Settings()
                        if type(settings.blocks) ~= "table" then settings.blocks = {} end
                        settings.blocks[block.key] = value and true or false
                    end,
                    apply = ApplyBar,
                }))
        end

        tabs:Done()
        EndPage()
    end
    end })