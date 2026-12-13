-- Config/Pages/Theme.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文；只写"换了说法也要找得到"的行。
SimpleConfig:SetKeywords("theme", {
    ["使用 MonetColor 动态主题"] = "配色 颜色 主题色 动态 变色 引擎",
    ["边框颜色"] = "描边 边框 颜色 线条",
    ["最小对比度"] = "对比度 对比 可读性 分明 阶梯 血条 contrast",
    ["UI 缩放（重载生效）"] = "缩放 界面大小 分辨率 大小 ui",
    ["锁定所有可移动框（默认开）"] = "锁定 解锁 移动 拖拽 位置",
})

SimpleConfig:AddPage({ key = "theme", title = "外观与布局", build = function()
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
    local refreshStatus, refreshZonePreview
    sec, content, row = BeginPage("theme", "外观与布局")

    Group(content, row, "主题配色")

    MakeCheckbox(content, "使用 MonetColor 动态主题", row(T.rowH),
        Bind("theme.useMonetColor", { apply = function()
            ns.RefreshTheme("config")
            if refreshStatus then refreshStatus() end
        end }))

    local statusText = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    statusText:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX + 22, row(T.subH))
    statusText:SetWidth(T.contentW - 22)
    statusText:SetJustifyH("LEFT")

    refreshStatus = function()
        local source, profile = Color:GetSource()
        local colorText
        if source == "monet" then
            colorText = string.format("引擎输出 · 配置 %s", tostring(profile or "默认"))
        else
            colorText = ns:HasMonetColor() and "内置调色板（引擎已关闭）" or "内置调色板（未找到 LibMonetColor）"
        end
        -- 这行从 2026-09 起就只占位不写字（空着一行、玩家看不出引擎到底有没有接管），现在补上读数。
        statusText:SetText(colorText)
        -- MonetColor 开关变化后同步刷新区域配色预览。
        if refreshZonePreview then refreshZonePreview() end
    end
    refreshStatus()
    SetRefreshStatus(refreshStatus)

    -- 区域配色预览：显示当前区域与四档表面色，缺数据时单独提示。
    local yZone = row(T.subH)
    local zoneCaption = Widget:Font(content, 10, "pixel", "neutral", "LEFT")
    local SkinOwn = ctx.SkinOwn
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(zoneCaption, "caption") end end) -- caption 档（10/neutral）
    zoneCaption:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, yZone - 4)
    zoneCaption:SetWidth(96)
    zoneCaption:SetWordWrap(false)
    zoneCaption:SetText("区域配色")

    -- 四档表面色对应面板、悬停、损失与填充层级。
    -- 色块使用不透明 RGB，与下拉预览色保持一致。
    local ZONE_STEPS = { "panel", "hover", "lost", "fill" }
    local zoneChips, zoneFills = {}, {}
    for i = #ZONE_STEPS, 1, -1 do
        local chip = Widget:CreateFrame(nil, content, T.swatch, T.swatch)
        Widget:Theme(chip, { thickness = 1, bgAlpha = 1 })
        if i == #ZONE_STEPS then
            chip:SetPoint("TOPRIGHT", content, "TOPRIGHT", -T.padX, yZone)
        else
            chip:SetPoint("RIGHT", zoneChips[i + 1], "LEFT", -6, 0)
        end
        pcall(chip.EnableMouse, chip, false)
        local fill = chip:CreateTexture(nil, "ARTWORK")
        fill:SetAllPoints()
        zoneChips[i] = chip
        zoneFills[i] = fill
    end

    local zoneText = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    zoneText:SetPoint("LEFT", zoneCaption, "RIGHT", 8, 0)
    zoneText:SetPoint("RIGHT", zoneChips[1], "LEFT", -8, 0)
    zoneText:SetWordWrap(false)

    -- 状态文字右边缘跟随图例，避免固定宽度造成重叠。
    local yMark = row(T.hintLine)
    local zoneLegend = Widget:Font(content, 10, "pixel", "neutral", "RIGHT")
    zoneLegend:SetPoint("TOPRIGHT", content, "TOPRIGHT", -T.padX, yMark - 2)
    zoneLegend:SetWordWrap(false)
    zoneLegend:SetText("面板 · 悬停 · 空槽 · 填充")

    local zoneMark = Widget:Font(content, 10, "pixel", "edge", "LEFT")
    zoneMark:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, yMark - 2)
    zoneMark:SetPoint("RIGHT", zoneLegend, "LEFT", -8, 0)
    zoneMark:SetWordWrap(false)
    zoneMark:SetText("")

    refreshZonePreview = function()
        local mapID, engineName, source = Color:GetZoneInfo()
        if not Color:HasMonetColor() then
            zoneText:SetText("引擎未接入 · 内置调色板")
            zoneMark:SetText("")
        elseif not mapID then
            zoneText:SetText("区域未知")
            zoneMark:SetText("读不到当前地图 ID（受限窗口），配色退回兜底灰")
        elseif source == "fallback" then
            zoneText:SetText(ZoneNameOf(mapID, engineName))
            zoneMark:SetText("这个区域没有环境色记录 · 四档走兜底灰")
        else
            -- 继承或派生配色明确标注其来源区域。
            local inherited = source == "override"
                or (type(source) == "string" and string.find(source, "^parent:") ~= nil)
            zoneMark:SetText(inherited and type(engineName) == "string" and engineName ~= ""
                and ("环境色取自 " .. engineName) or "")
        end
        for i = 1, #ZONE_STEPS do
            local r, g, b = Color:GetSurface(ZONE_STEPS[i])
            zoneFills[i]:SetColorTexture(r, g, b, 1)
        end
    end
    refreshZonePreview()
    SetRefreshZonePreview(refreshZonePreview)
    -- 区域或主题变化时刷新预览。
    ns.EventBus:Register("MONETUI_THEME_CHANGED", function()
        if refreshZonePreview then refreshZonePreview() end
    end)

    -- 边框色是全局主题色，统一作用于所有主题背板。
    local BORDER_ITEMS = {
        { value = "edge",      text = "边缘色（Monet 签名）" },
        { value = "ambient",   text = "环境色" },
        { value = "highlight", text = "高亮色" },
        { value = "neutral",   text = "中性灰" },
    }
    MakeDropdown(content, row(T.dropH), "边框颜色", BORDER_ITEMS,
        Bind("theme.borderKey", {
            get = function() return Color:GetBorderKey() end,
            apply = function() ns.RefreshTheme("config") end,
        }))

    -- 最小对比度（Color:MinContrast）：只调"血条填充 ↔ 背景（世界 / 空槽）"的 CR 目标，
    -- 正文 4.5 / 边框 3.0 是固定可读线，不跟着这条滑。改完当场重算阶梯并重涂，四档色块跟着变。
    local CONTRAST_ITEMS = {
        { value = 1.4, text = "1.4（默认，最柔和）" },
        { value = 1.6, text = "1.6" },
        { value = 1.8, text = "1.8" },
        { value = 2.0, text = "2.0" },
        { value = 2.4, text = "2.4（最分明）" },
    }
    MakeDropdown(content, row(T.dropH), "最小对比度", CONTRAST_ITEMS,
        Bind("theme.minContrast", { apply = function()
            ns.RefreshTheme("config")
            if refreshStatus then refreshStatus() end
        end }))

    Hint(content, row, "只作用于「血条填充 ↔ 背景（世界 / 空槽）」；正文与边框的对比度是固定可读线，不跟着这条滑。")

    Group(content, row, "界面布局")

    -- 界面缩放决定控件是否对齐物理像素；自动模式按分辨率选择。
    local SCALE_ITEMS = {
        { value = "auto", text = "自动（按分辨率固定）" },
        { value = "game", text = "跟随游戏设置" },
    }
    MakeDropdown(content, row(T.dropH), "UI 缩放（重载生效）", SCALE_ITEMS,
        Bind("theme.uiScaleMode", { apply = function(value)
            if value == "auto" then ns:DB().theme.uiScaleApplied = nil end
            ns:Print("UI 缩放模式：" .. (value == "auto" and "自动（下次 /reload 生效）" or "跟随游戏设置") .. "。")
        end }))

    MakeCheckbox(content, "锁定所有可移动框（默认开）", row(T.rowH),
        Bind("mover.locked"))

        EndPage()
    end })