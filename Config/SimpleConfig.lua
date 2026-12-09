-- 轻量主题设置面板：保存设置，并标注需要重载界面的选项。

local ADDON_NAME, ns = ...


-- 自定义标记统一走 Core 的旁表，避免写入暴雪对象。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
-- 模块私有守卫使用独立弱表。
local FFD, GetFFD = ns:NewFrameData()
local Widget = ns.Widget
local Bind   = ns.ConfigWidgets.Bind
local Color = ns.Color
local Media = ns.Media
local Secrets = ns.Secrets   -- Utils/Secrets.lua 在 Config 组之前加载（Utils.xml）

local SimpleConfig = {}
ns.Config = SimpleConfig

-- 配置面板自己造的控件：换肤不能进 Skins 的 undo/added。Skins 启用期间 recording 一直是 true，
-- 否则关掉美化模块会把我们自己的勾贴图 / 底衬 / 字体一起 Rollback 掉。
local function SkinOwn(fn)
    if ns.Skin and ns.Skin.WithoutRecording then ns.Skin:WithoutRecording(fn) else fn() end
end

-- 页面注册表：页面文件在加载期按 Config.xml 顺序登记（注册序 = 页签序）。
local pageDefs = {}
function SimpleConfig:AddPage(spec)
    -- index 就是注册序：Build 按它摆占位、建页签（C3 惰性建页后也靠它定位 builder）。
    spec.index = #pageDefs + 1
    pageDefs[spec.index] = spec
end

local panel
local moduleCheckboxes = {}
local refreshStatus
local refreshZonePreview   -- 区域色预览行（"主题"组里建，开面板 / 主题刷新时各更新一次）

-- 仅显示当前页；正文在固定高度的滚动区域内单独计算滚动范围。
local root, view, scrollThumb, scrollTrack   -- root = 滚动内容根框；各**页**（主菜单一项一页）挂在它下面
local scrollOffset = 0
local setOffset        -- Build 里定义，Show/Toggle 打开面板时归零
local selectPageRef    -- Build 里赋值；按序号切页（诊断 / 按 key 跳转共用）
local ensurePageRef    -- Build 里赋值；C2 搜索要"先建页再滚"
local firstBuildMs     -- 首开耗时（毫秒），Stats() 读

-- 主菜单：pages 按建页顺序排列，一页 = 一个按钮 + 一块正文。
local pages, tabButtons = {}, {}
local selected = 1
local tabBar           -- 按钮容器（建面板时就挂好，走到 Build 末尾才知道最终有几页）

-- 面板布局令牌：统一行高、宽度、间距与提示区尺寸。
local T = {
    padX     = 24,    -- 内容左右留白，也是所有行的原点（唯一一次缩进）
    capH     = 22,    -- 组名行
    rowH     = 26,    -- 复选框行
    dropH    = 28,    -- 下拉行
    subH     = 20,    -- 副注行（挂在主行下面的一行小字 / 一行状态）
    gapS     = 4,     -- 行尾小留白（光标只前进、不取位置）

    ctrlW    = 190,   -- 下拉控件宽
    ctrlH    = 22,    -- 下拉控件高
    labelW   = 132,   -- 下拉左列标签宽
    swatch   = 12,    -- 配色方块边长
    listRowH = 20,    -- 下拉列表行高

    hintLine = 17,    -- 提示段落行距（12px 像素字不压字的最小值）
    hintPad  = 8,     -- 提示段落上下留白

    tabH     = 26,    -- 主菜单按钮高
    tabGap   = 6,     -- 主菜单间距（横竖同值 ⇒ 网格是方的）
    tabPerRow = 5,    -- 每行最多几个，总行数再按页数均分

    titleH   = 40,    -- 标题行
    bottomH  = 66,    -- 底部提示 + 重载按钮带
    panelH   = 620,   -- 面板固定高：切页不缩放，title / 主菜单钉在顶上，内容多的页靠滚动
}
T.panelW   = 440                      -- 面板宽（400 → 440：长标签不再被切）
T.contentW = T.panelW - T.padX * 2    -- 正文可用宽（392）
T.textW    = T.contentW - 30          -- 复选框标签限宽（框体本身占掉那一截）

--- 按 UTF-8 字节估算提示段落的显示行数。
local function HintLines(text)
    local bytes = string.len(text)
    local ascii = select(2, string.gsub(text, "[\1-\127]", ""))
    local cjk = (bytes - ascii) / 3
    local width = cjk * 12.6 + ascii * 7
    return math.max(1, math.ceil(width / (T.contentW - 12)))
end

--- 计算一段提示占用的总高度。
local function HintH(text)
    return HintLines(text) * T.hintLine + T.hintPad
end

-- 手绘装饰统一登记，换主题时只重绘颜色，不重建对象。
local tinted = {}

local function Tint(tex, colorKey, alpha)
    tinted[#tinted + 1] = { tex = tex, key = colorKey, alpha = alpha }
    local r, g, b = Widget:PaletteColor(colorKey)
    if r and tex.SetVertexColor then tex:SetVertexColor(r, g, b, alpha) end
    return tex
end

local function RepaintTinted()
    for i = 1, #tinted do
        local e = tinted[i]
        local r, g, b = Widget:PaletteColor(e.key)
        if r and e.tex.SetVertexColor then e.tex:SetVertexColor(r, g, b, e.alpha) end
    end
end

--- 本面板所有横细线的唯一画法（monet_hairline 横向撑满 parent 减 inset）。
--- @param opts { inset = T.padX, y = 0, alpha = 0.45, key = "edge", h = 1, side = "top"|"bottom" }
local function HLine(parent, opts)
    opts = opts or {}
    local tex = parent:CreateTexture(nil, "ARTWORK")
    tex:SetTexture(Media:Texture("monet_hairline"))
    local inset, y = opts.inset or T.padX, opts.y or 0
    if opts.side == "bottom" then
        tex:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", inset, y)
        tex:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -inset, y)
    else
        tex:SetPoint("TOPLEFT", parent, "TOPLEFT", inset, y)
        tex:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -inset, y)
    end
    tex:SetHeight(Media:SnapUnit(opts.h or 1))
    -- 单行不透明图：任何亚像素落点都是糊，所以这里确定该贴像素格（同 Widget:Hairline 的理由）。
    if tex.SetSnapToPixelGrid then pcall(tex.SetSnapToPixelGrid, tex, true) end
    if tex.SetTexelSnappingBias then pcall(tex.SetTexelSnappingBias, tex, 0) end
    return Tint(tex, opts.key or "edge", opts.alpha or 0.45)
end

-- 模块管理页的分组与中文名从 Utils/ModuleDefs.lua 生成（Core 的默认开关也是那张表投影的）。
-- 只收 group+label 齐全的条目：没有这两样的是专属开关模块（BossFrames/GroupFrames）或
-- 开发版探针（DevTools/Report/DevProbe），它们不进通用开关页。顺序 = ModuleDefs 里的顺序。
local MODULE_GROUPS, MODULE_LABEL = {}, {}
do
    local byCaption = {}
    for _, def in ipairs(ns.MODULES or {}) do
        if def.group and def.label then
            local group = byCaption[def.group]
            if not group then
                group = { caption = def.group, names = {} }
                byCaption[def.group] = group
                MODULE_GROUPS[#MODULE_GROUPS + 1] = group
            end
            group.names[#group.names + 1] = def.key
            MODULE_LABEL[def.key] = def.label
        end
    end
end

--- 获取区域显示名；名称用于文本拼接，读取前先检查机密值。
--- 客户端名称不可用时回退到配色引擎的区域名。
local function ZoneNameOf(mapID, engineName)
    if type(mapID) == "number" and type(_G.C_Map) == "table" and _G.C_Map.GetMapInfo then
        local ok, info = pcall(_G.C_Map.GetMapInfo, mapID)
        local nm = ok and type(info) == "table" and info.name
        if type(nm) == "string" and nm ~= "" and Secrets and Secrets.CanRead(nm) then
            return nm
        end
    end
    if type(engineName) == "string" and engineName ~= "" then return engineName end
    return "未知区域"
end

local checkBoxRefreshers = {}   -- 必须声明在 MakeCheckbox 之前（Lua 5.1 前向名字会变全局 nil）

-- C5 改动标记：行尾小点 + 右键还原。点放在行原点左侧 14px（面板留白里），不改任何行的布局。
-- setter 上的 path/isChanged/reset 由 ConfigWidgets.Bind 挂上（我们自己的函数，不是暴雪对象）。
local changedDots = {}   -- { dot = FontString, isChanged = fn, get = fn }
local function RefreshChangedDots()
    for i = 1, #changedDots do
        local e = changedDots[i]
        local dot = e.dot
        if dot and dot.SetText then
            local changed = e.isChanged()
            dot:SetText(changed and "•" or "")
            local r, g, b = Widget:PaletteColor(changed and "edge" or "neutral")
            if r then dot:SetTextColor(r, g, b, 1) end
        end
    end
end

local function TrackChanged(parent, y, setter, get, onReset)
    local meta = ns.ConfigWidgets.Meta(setter)
    if not meta or type(meta.path) ~= "string" or type(meta.reset) ~= "function" then return end
    local dot = Widget:Font(parent, 12, "pixel", "edge", "CENTER")
    dot:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX - 14, y - 4)
    dot:SetWidth(12)
    dot:SetText("")
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(dot, "caption") end end)
    changedDots[#changedDots + 1] = { dot = dot, isChanged = meta.isChanged, get = get }
    -- 右键这一行（控件本体 + 标签）还原到默认值；Bind.set 内部会 Fire 事件，小点随之消失。
    local reset = function()
        meta.reset()
        if onReset then onReset() end
        RefreshChangedDots()
    end
    return dot, reset
end

-- 设置被改后即时刷新小点（Bind.set 里 Fire；这里只订一次，稳定引用）。
if ns.EventBus and ns.EventBus.Register then
    ns.EventBus:Register("MONETUI_SETTING_CHANGED", function() RefreshChangedDots() end)
end

-- ── C2 跨页设置搜索的索引 ───────────────────────────────────────────────────────
-- 行工厂在**建页时**顺手登记一条（页 / 分区 / 标签 / 行 y / 控件类型 / 设置路径）：
-- 不解析、不重复录入，页面文件只给需要别名的行写一张表（SetKeywords）。
-- 惰性建页（C3）之后索引只含"已经建过的页"，所以搜索前必须先 EnsureAllPages() ——
-- 搜索是玩家的显式动作，一次把 14 页建满可以接受；平时仍然只建当前页。
local searchRows = {}
local searchPageOf = {}   -- 正文框 → 页占位：工厂按 parent 反查自己在哪一页
local buildingPage        -- EnsurePage 期间指向正在构建的页（parent 反查不到时的兜底）
local currentSection      -- Group() 记下的当前分区标题（下一行寄存器自动带上）
local pageKeywords = {}   -- key → { [行标签] = "别名 别名" }

local function PathOf(setter)
    local meta = setter and ns.ConfigWidgets.Meta(setter)
    return meta and meta.path or nil
end

local function IndexRow(kind, parent, label, y, path)
    local page = searchPageOf[parent] or buildingPage
    if not page or type(label) ~= "string" or label == "" then return end
    searchRows[#searchRows + 1] = {
        kind = kind, page = page.key, pageCaption = page.caption, pageIndex = page.index,
        section = currentSection, label = label, y = y or 0, path = path,
    }
end

local function MakeCheckbox(parent, label, yOffset, getter, setter)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX, yOffset)
    cb:SetChecked(getter() and true or false)
    cb:SetScript("OnClick", function(self)
        local v = self:GetChecked() and true or false
        setter(v)
        RefreshChangedDots()
    end)
    -- 别处改过配置（/mui 命令、模块开关、reset）后，打开面板要重读一次，不能只信建面板那一刻的值。
    checkBoxRefreshers[#checkBoxRefreshers + 1] = function()
        cb:SetChecked(getter() and true or false)
    end
    -- 自建复选框不加入 MonetUI 的回滚清单。
    SkinOwn(function() if ns.Skin then ns.Skin:CheckButton(cb, { stateHooks = true }) end end)

    local text = Widget:Font(parent, 12, "pixel", "neutral", "LEFT")
    text:SetPoint("LEFT", cb, "RIGHT", 6, 0)
    -- 长标签限制为单行，避免与下一行重叠。
    text:SetWidth(T.textW)
    text:SetWordWrap(false)
    text:SetText(label)

    local _, reset = TrackChanged(parent, yOffset, setter, getter)
    if reset then
        cb:SetScript("OnMouseDown", function(self, button)
            if button == "RightButton" then reset() end
        end)
    end

    IndexRow("check", parent, label, yOffset, PathOf(setter))
    return cb, text
end

--- 绘制页内分区标题、分隔线，并消费一个组名行高。
local function Group(parent, cursor, caption)
    local y = cursor(T.capH)
    currentSection = caption
    IndexRow("section", parent, caption, y)
    local fs = Widget:Font(parent, 12, "pixel", "edge", "LEFT")
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(fs, "section") end end) -- section 档（12/edge）：组名 = 分区头
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX, y - 4)
    fs:SetText(caption)
    HLine(parent, { y = y - T.capH + 5, alpha = 0.3 })
    return y
end

--- 创建说明文字，按文本行数自动让出布局空间。
local function Hint(parent, cursor, text)
    local fs = Widget:Font(parent, 12, "pixel", "neutral", "LEFT")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX, cursor(HintH(text)) - 4)
    fs:SetWidth(T.contentW)
    fs:SetJustifyH("LEFT")
    fs:SetText(text)
    return fs
end

-- 使用自绘列表，避免依赖不同客户端版本的暴雪下拉菜单框架。

local dropdowns = {}   -- list of refreshers, run when the panel is shown
local openList         -- the list currently on screen, if any
local catcher          -- the click-anywhere-else closer

local function CloseDropdown()
    if openList then openList:Hide() end
    openList = nil
    if catcher then catcher:Hide() end
end

--- 创建覆盖屏幕的下拉列表点击层，用于点击外部关闭。
local function Catcher()
    if catcher then return catcher end
    catcher = CreateFrame("Frame", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    catcher:SetFrameStrata("FULLSCREEN")
    catcher:EnableMouse(true)
    catcher:SetScript("OnMouseDown", CloseDropdown)
    catcher:Hide()
    return catcher
end

local function RefreshDropdowns()
    for i = 1, #dropdowns do
        dropdowns[i]()
    end
end

local function RefreshCheckboxes()
    for i = 1, #checkBoxRefreshers do
        checkBoxRefreshers[i]()
    end
end

--- 创建主题样式设置行。
-- swatch 可在当前选项旁显示对应的预览色。
local function MakeDropdown(parent, y, caption, items, getter, setter, swatch)
    local label = Widget:Font(parent, 12, "pixel", "neutral", "LEFT")
    label:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX, y - 4)
    -- 同 1)：描述限宽到控件左侧，超出的部分切掉而不是钻到下拉框下面
    label:SetWidth(T.labelW)
    label:SetWordWrap(false)
    label:SetText(caption)

    local button = Widget:CreateFrame(nil, parent, T.ctrlW, T.ctrlH)
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.9 })
    -- 织纹底（ADD 混合，和动作条按钮一致）：垫在 Theme 的深色底板之上、文字之下。
    Widget:ButtonMaterial(button, { alpha = 0, weaveAlpha = 0.25 })
    button:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -T.padX, y)
    button:EnableMouse(true)

    local chip, chipFill
    if swatch then
        chip = Widget:CreateFrame(nil, parent, T.swatch, T.swatch)
        Widget:Theme(chip, { thickness = 1, bgAlpha = 1 })
        chip:SetPoint("RIGHT", button, "LEFT", -8, 0)
        pcall(chip.EnableMouse, chip, false)
        chipFill = chip:CreateTexture(nil, "ARTWORK")
        chipFill:SetAllPoints()
    end

    local value = Widget:Font(button, 12, "pixel", "edge", "LEFT")
    value:SetPoint("LEFT", button, "LEFT", 7, 0)
    value:SetPoint("RIGHT", button, "RIGHT", -16, 0)
    -- 长选项保持单行，超宽时在按钮内裁切。
    value:SetWordWrap(false)

    -- 下拉箭头使用主题材质，并登记换肤重绘。
    local chevron = button:CreateTexture(nil, "ARTWORK", nil, 2)
    chevron:SetSize(8, 8)
    chevron:SetPoint("RIGHT", button, "RIGHT", -6, 0)
    chevron:SetTexture(Media:Texture("monet_chevron_up"))
    Widget:Arrow(chevron, "down")
    Tint(chevron, "neutral", 1)

    -- 列表挂在 UIParent 下，避免被面板裁剪。
    local list = Widget:CreateFrame(nil, UIParent, T.ctrlW, #items * T.listRowH + 4)
    Widget:Theme(list, { thickness = 1, bgAlpha = 0.98 })
    list:SetFrameStrata("FULLSCREEN_DIALOG")
    list:SetPoint("TOPRIGHT", button, "BOTTOMRIGHT", 0, -2)
    list:EnableMouse(true)
    list:SetClampedToScreen(true)
    list:Hide()

    local function Selected()
        local wanted = getter()
        for _, item in ipairs(items) do
            if item.value == wanted then return item end
        end
        return items[1]
    end

    local function Refresh()
        local item = Selected()
        value:SetText(item and item.text or "?")
        if chipFill then
            local ok, r, g, b = pcall(swatch, item and item.value)
            if ok and type(r) == "number" then
                chipFill:SetColorTexture(r, g, b or 0, 1)
            end
        end
    end

    for index, item in ipairs(items) do
        local row = CreateFrame("Button", nil, list)
        row:SetPoint("TOPLEFT", list, "TOPLEFT", 2, -2 - (index - 1) * T.listRowH)
        row:SetSize(T.ctrlW - 4, T.listRowH)
        -- 行的底色比按钮更淡（列表本身已有深色底），只留一层织纹。
        Widget:ButtonMaterial(row, { alpha = 0, weaveAlpha = 0.15 })

        local hover = row:CreateTexture(nil, "HIGHLIGHT")
        hover:SetAllPoints()
        -- 悬停高亮在使用时读取主题色。
        row:SetScript("OnEnter", function()
            local hr, hg, hb = Color:GetHighlight()
            hover:SetColorTexture(hr, hg, hb, 0.3)
        end)

        local rowText = Widget:Font(row, 12, "pixel", "neutral", "LEFT")
        rowText:SetPoint("LEFT", row, "LEFT", 6, 0)
        rowText:SetText(item.text)

        row:SetScript("OnClick", function()
            setter(item.value)
            CloseDropdown()
            RefreshDropdowns()
            RefreshChangedDots()
        end)
    end

    local _, reset = TrackChanged(parent, y, setter, nil, RefreshDropdowns)
    button:SetScript("OnMouseDown", function(self, mouseButton)
        if mouseButton == "RightButton" then
            if reset then reset() end
            return
        end
        if openList == list then
            CloseDropdown()
            return
        end
        CloseDropdown()
        Refresh()
        Catcher():Show()
        list:Show()
        openList = list
    end)

    local fd = GetFFD(parent)
    if not fd.hideHook then
        fd.hideHook = true
        parent:HookScript("OnHide", CloseDropdown) -- TAINT-OK: parent 是自建设置面板（Widget:CreateFrame），上方有 Marked 幂等守卫
    end

    dropdowns[#dropdowns + 1] = Refresh
    Refresh()
    IndexRow("drop", parent, caption, y, PathOf(setter))
    return button
end

--- 页面共用按钮：主题底衬 + 居中像素字 + 悬停抬升。
--- 页面文件不要再手搓一套（配置档 / CVar 两页都用它）。
local function MakeButton(parent, x, y, width, label, onClick)
    local btn = Widget:CreateFrame(nil, parent, width, T.ctrlH, "BackdropTemplate", "Button")
    Widget:Theme(btn, { thickness = 1, bgAlpha = 0.9 })
    Widget:ButtonMaterial(btn, { alpha = 0, weaveAlpha = 0.25 })
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    btn:EnableMouse(true)
    local fs = Widget:Font(btn, 12, "pixel", "edge", "CENTER")
    fs:SetPoint("CENTER", btn, "CENTER", 0, 1)
    fs:SetWordWrap(false)
    fs:SetText(label)
    btn:SetScript("OnClick", onClick)
    btn:SetScript("OnEnter", function() Widget:SetHoverLift(btn, true) end)
    btn:SetScript("OnLeave", function() Widget:SetHoverLift(btn, false) end)
    IndexRow("button", parent, label, y)
    return btn
end

--- 页面共用输入框：主题底衬 + 像素字 + Esc 取消焦点。multiline 不加滚动条。
local function MakeEdit(parent, x, y, width, height, multiline)
    local eb = Widget:CreateFrame(nil, parent, width, height, "BackdropTemplate", "EditBox")
    Widget:Theme(eb, { thickness = 1, bgAlpha = 0.92 })
    eb:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(0)
    eb:SetMultiLine(multiline and true or false)
    if multiline then
        eb:SetTextInsets(6, 6, 4, 4)
    else
        eb:SetTextInsets(6, 6, 0, 0)
    end
    eb:SetFont(Media:FontFor("pixel", 12), 12, Media:EffectiveFlags(nil, 12))
    local r, g, b = Widget:PaletteColor("neutral")
    if r then eb:SetTextColor(r, g, b) end
    eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return eb
end

local function RefreshUnitFrames()
    local unitFrames = ns:GetModule("UnitFrames")
    if not unitFrames then return end
    -- 优先通过 Apply 同时重涂颜色与数值。
    if unitFrames.Apply then
        unitFrames:Apply()
    elseif unitFrames.UpdateAll then
        unitFrames:UpdateAll()
    end
end

--- 通过 Apply 重排动作条并刷新可见性。
local function RefreshActionBars()
    local actionBars = ns:GetModule("ActionBars")
    if actionBars and actionBars.Apply then actionBars:Apply() end
end

--- 按钮尺寸 / 间距 / 条数改过之后必须连排布一起重做：Apply 在 built=true 之后
--- 只刷内容，自绘按钮的 SetSize/SetPoint 只有 RefreshLayout 会重排。旧版只有姿态条
--- 跟手，就是因为 Apply 每次都会顺带 EnsureStanceAdoption 重摆收养按钮。
--- RefreshLayout 自己有 Locked 门，战斗中排队到脱战，不碰受保护按钮。
local function RefreshActionBarsLayout()
    RefreshActionBars()
    local actionBars = ns:GetModule("ActionBars")
    if actionBars and actionBars.RefreshLayout then actionBars:RefreshLayout() end
end

--- 通过 Apply 刷新小队与团队框架；受限时由模块自动延后。
local function RefreshGroups()
    local groups = ns:GetModule("GroupFrames")
    if groups and groups.Apply then groups:Apply() end
end

--- 通过 Apply 同步姓名板设置与当前显示。
local function RefreshNameplates()
    local nameplates = ns:GetModule("Nameplates")
    if nameplates and nameplates.Apply then nameplates:Apply() end
end

--- 生成一组单位共用的设置读写函数。
local function UnitSetting(units, key, default)
    local function get()
        local unitFrames = ns:DB().unitFrames or {}
        for _, unit in ipairs(units) do
            local stored = unitFrames[unit]
            local value = stored and stored[key]
            if value ~= nil then return value end   -- a stored false is a real choice
        end
        return default
    end

    local function set(value)
        local unitFrames = ns:DB().unitFrames
        for _, unit in ipairs(units) do
            unitFrames[unit] = unitFrames[unit] or {}
            unitFrames[unit][key] = value
        end
        RefreshUnitFrames()
    end

    return get, set
end

function SimpleConfig:Build()
    if panel then return panel end

    -- 首开耗时必须用 debugprofilestop：客户端 GetTime() 是「本帧开始时刻」，同一帧内
    -- 两次读值恒等 —— 用它算出来永远是 0.0 ms（2026-12-09 实机判例，/mui config stats 一直 0.0）。
    local profiler = _G.debugprofilestop
    local buildStart = profiler and profiler() or GetTime() * 1000
    -- 页面在加载期就注册好了（Config/Pages/*.lua），这里只清面板自己的登记。
    pages, tabButtons, tinted = {}, {}, {}
    -- C2：正文框 → 页 的映射跟着面板重建清空（页面别名表是加载期注册的，不动）。
    searchRows, searchPageOf = {}, {}
    selected = 1
    -- C3 惰性建页：先按注册序摆占位（key / 标题 / builder），页签只读 caption，顺序与数量都不变；
    -- 正文由 EnsurePage(i) 在首次进入该页时才建 —— 首开不再一口气造 600–900 个对象。
    for _, def in ipairs(pageDefs) do
        pages[def.index] = { index = def.index, key = def.key, caption = def.title, build = def.build }
    end

    panel = Widget:CreateFrame("MonetUIConfigFrame", UIParent, T.panelW, T.panelH)
    -- 面板使用直角主题背板。
    Widget:Theme(panel, { thickness = 2, bgAlpha = 0.96, borderAlpha = 1 })
    panel:SetPoint("CENTER")
    panel:SetFrameStrata("DIALOG")
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    panel:SetScript("OnDragStart", panel.StartMoving)
    panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
    panel:SetClampedToScreen(true)
    panel:Hide()

    -- 标题行：左侧标识与名称，右侧版本信息和关闭按钮。
    local titleBar = CreateFrame("Frame", nil, panel)
    titleBar:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
    titleBar:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)
    Widget:Height(titleBar, T.titleH)

    -- 标识贴图保留原始色彩，只调整透明度。
    local logo = titleBar:CreateTexture(nil, "ARTWORK")
    logo:SetTexture(Media:Texture("monet_addon_icon"))
    Widget:Size(logo, 22, 22)
    logo:SetPoint("LEFT", titleBar, "LEFT", T.padX, 0)

    local title = Widget:Font(titleBar, 15, "pixel", "edge", "LEFT")
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(title, "title") end end) -- title 档（15/edge）：主标题原 20 是禁档
    title:SetPoint("LEFT", logo, "RIGHT", Media:SnapUnit(10), 0)
    title:SetText("MonetUI")

    local subtitle = Widget:Font(titleBar, 10, "pixel", "neutral", "RIGHT")
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(subtitle, "caption") end end) -- caption 档（10/neutral）：副标题是小字
    subtitle:SetPoint("RIGHT", titleBar, "RIGHT", -(T.padX + 22), 0)
    subtitle:SetWordWrap(false)
    subtitle:SetText("v" .. ns.version .. " · 印象派自适应界面" .. (ns.dev and " |cffffa940[DEV]|r" or ""))

    -- 关闭按钮由工厂统一完成主题化。
    local close = Widget:CloseButton(panel)
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, -6)

    -- 添加阴影与角落笔触，右上角留给关闭按钮。
    Widget:Shadow(panel, { size = 7, alpha = 0.5 })
    Widget:Corners(panel, { omit = { "TOPRIGHT" } })

    -- 标题下方添加主题笔触。
    Widget:Rule(titleBar, title, { alpha = 0.9 })

    -- 主菜单：点击页签只切换对应正文。
    tabBar = CreateFrame("Frame", nil, panel)
    tabBar:SetPoint("TOPLEFT", panel, "TOPLEFT", T.padX, -T.titleH)
    tabBar:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -T.padX, -T.titleH)
    Widget:Height(tabBar, T.tabH)

    -- 正文裁剪区域固定标题栏和页签栏，仅当前页参与滚动。
    view = CreateFrame("Frame", nil, panel)
    view:SetPoint("TOPLEFT", tabBar, "BOTTOMLEFT", 0, -T.tabGap)
    view:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, T.bottomH)
    view:SetClipsChildren(true)

    root = CreateFrame("Frame", nil, view)
    root:SetPoint("TOPLEFT", view, "TOPLEFT", 0, 0)
    root:SetPoint("TOPRIGHT", view, "TOPRIGHT", 0, 0)
    root:SetHeight(100)

    local content, row, sec   -- row = 行布局光标（每页 LayoutCursor(0) 重新赋值）
    -- 每页正文高度统一在这里结算，替代原来 13 行手写 sec.bodyHeight。
    local function EndPage(page)
        (page or sec).bodyHeight = -row.y + T.hintPad
    end

    -- 垂直布局光标：取当前行位置并自动向下推进。
    -- row.y 只读当前页已消费的高度。
    local function LayoutCursor(yStart)
        return setmetatable({ y = yStart }, {
            __call = function(self, step)
                local at = self.y
                self.y = self.y - step
                return at
            end,
        })
    end

    --- 填充一页的正文。C3 惰性建页：pageDefs 在 Build 时只登记占位（key / caption），
    --- 正文到 EnsurePage(i) 首次进入时才由页面的 build() 调本函数创建。
    local function BeginPage(key, caption)
        local entry
        for i = 1, #pages do
            if pages[i].key == key then entry = pages[i] break end
        end
        if not entry then return nil end
        if entry.body then return entry end   -- 幂等：Notify 页本地惰性再调一次不重建
        local body = CreateFrame("Frame", nil, root)
        body:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
        body:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
        body:SetHeight(1)
        body:Hide()
        entry.body = body
        entry.bodyHeight = 1
        -- C2：工厂按 parent 反查页号；分区标题从这一页的第一个 Group 重新算。
        searchPageOf[body] = entry
        currentSection = nil
        return entry
    end
    --- C3：首次进入某页才跑它的 builder。builder 内部经 ctx.BeginPage 建正文、EndPage 结算高度。
    --- 失败只让这一页变空页（pcall + 一次 print），不能把整个面板拖掉。
    local function EnsurePage(index)
        local page = pages[index]
        if not page or page.built then return page end
        page.built = true
        buildingPage = page   -- C2：页面的 builder 在跑，工厂登记的索引都算在这一页
        currentSection = nil
        local ok, err = pcall(page.build)
        buildingPage = nil
        if not ok then
            ns:Print("配置页「" .. tostring(page.caption) .. "」构建失败：" .. tostring(err))
        end
        -- builder 因模块缺失一次都没调 BeginPage 时补一个空正文，后面的 SetShown / 量高不落空。
        if not page.body then
            local body = CreateFrame("Frame", nil, root)
            body:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
            body:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
            body:SetHeight(1)
            body:Hide()
            page.body, page.bodyHeight = body, 1
            searchPageOf[body] = page
        end
        return page
    end
    ensurePageRef = EnsurePage

    -- 绘制页签常态、悬停与选中状态。
    local function PaintTab(i)
        local tab = tabButtons[i]
        if not tab then return end
        local on = (i == selected)
        if on then
            local r, g, b = Color:GetHighlight()
            Widget:SetBorderState(tab.frame, r, g, b, 1)
        else
            Widget:SetBorderState(tab.frame, nil)
        end
        Widget:ColorText(tab.text, on and "bright" or "neutral")
        if on then tab.mark:Show() else tab.mark:Hide() end
    end

    --- 切换页面，并同步正文高度与滚动范围。
    --- 标题栏和页签栏保持固定。
    local function SelectPage(index)
        local page = pages[index]
        if not page then return end
        selected = index
        CloseDropdown()
        EnsurePage(index)   -- C3：先建后量 —— bodyHeight / MaxOffset 都依赖这一步
        for i = 1, #pages do
            -- 未建过的页没有 body：惰性建页后这里不能再裸取。
            if pages[i].body then pages[i].body:SetShown(i == index) end
        end
        for i = 1, #tabButtons do PaintTab(i) end
        local bodyH = page.bodyHeight
        -- 页面高度在建页时统一结算，切页时只写入框体。
        Widget:Height(page.body, bodyH)
        Widget:Height(root, bodyH)
        if setOffset then setOffset(0) end
    end
    selectPageRef = SelectPage

    -- 自绘滚动条贴合正文区域，标题栏或页签栏变高时自动让位。
    scrollTrack = panel:CreateTexture(nil, "ARTWORK")
    scrollTrack:SetPoint("TOPRIGHT", view, "TOPRIGHT", -Media:SnapUnit(10), 0)
    scrollTrack:SetPoint("BOTTOMRIGHT", view, "BOTTOMRIGHT", -Media:SnapUnit(10), 0)
    Widget:Width(scrollTrack, 4)

    scrollThumb = CreateFrame("Button", nil, panel)
    scrollThumb:SetPoint("TOPLEFT", scrollTrack, "TOPLEFT", 0, 0)
    Widget:Width(scrollThumb, 4)
    scrollThumb:SetHeight(40)
    scrollThumb:EnableMouse(true)
    local thumbTex = scrollThumb:CreateTexture(nil, "BACKGROUND")
    thumbTex:SetAllPoints()

    -- 纯色块重绘颜色，贴图装饰统一走主题重绘。
    local function RepaintScrollbar()
        local nr, ng, nb = Color:GetNeutral()
        scrollTrack:SetColorTexture(nr, ng, nb, 0.25)
        local er, eg, eb = Color:GetEdge()
        thumbTex:SetColorTexture(er, eg, eb, 0.8)
    end
    RepaintScrollbar()

    -- 面板内所有主题颜色通过同一个出口刷新。
    ns.EventBus:Register("MONETUI_THEME_CHANGED", function()
        if not panel then return end
        RepaintTinted()
        RepaintScrollbar()
        for i = 1, #tabButtons do PaintTab(i) end
    end)

    -- ctx 把原来 Build 的局部变量借给页面文件：正文仍用 content/row/sec，只是来源换成 ctx。
    ns.Config.UI = {
        T = T, Bind = Bind, Widget = Widget, Media = Media, Color = Color, SkinOwn = SkinOwn,
        Group = Group, Hint = Hint, HLine = HLine,
        MakeCheckbox = MakeCheckbox, MakeDropdown = MakeDropdown,
        MakeButton = MakeButton, MakeEdit = MakeEdit,
        SelectPage = SelectPage,
        LayoutCursor = LayoutCursor, EndPage = EndPage,
        BeginPage = function(key, caption)
            local page = BeginPage(key, caption)
            -- EndPage 读的是 Build 的 sec/row upvalue；原来靠调用点 `sec = BeginPage(...)` 赋值，
            -- 拆文件后页面写自己的局部 sec，所以必须在这里把 Build 的 upvalue 同步上。
            sec = page
            row = LayoutCursor(0)
            return page, page.body, row
        end,
        RefreshUnitFrames = RefreshUnitFrames, RefreshActionBars = RefreshActionBars,
        RefreshActionBarsLayout = RefreshActionBarsLayout, RefreshGroups = RefreshGroups,
        RefreshNameplates = RefreshNameplates, UnitSetting = UnitSetting,
        MODULE_GROUPS = MODULE_GROUPS, MODULE_LABEL = MODULE_LABEL, ZoneNameOf = ZoneNameOf,
        moduleCheckboxes = moduleCheckboxes,
        SetRefreshStatus = function(fn) refreshStatus = fn end,
        GetRefreshStatus = function() return refreshStatus end,
        SetRefreshZonePreview = function(fn) refreshZonePreview = fn end,
        -- C5：页面可在页尾调用 ResetPage(paths) 做"本页还原"。
        ResetPath = function(path)
            local _, set = Bind(path)
            local meta = ns.ConfigWidgets.Meta(set)
            if meta and type(meta.reset) == "function" then
                meta.reset()
                RefreshChangedDots()
            end
        end,
        IsChanged = function(path)
            local get = Bind(path)
            return ns.ConfigWidgets.IsChanged(path, get)
        end,
    }
    -- C3：不再在这里一次性跑完 14 个 builder（占位已在 Build 开头登记）。
    -- 正文由 SelectPage → EnsurePage 按"首次进入"建，页签只依赖 caption。

    -- 标题、页签与底部操作区固定，每页正文独立结算高度并滚动。

    -- 滚轮移动正文，滚动条滑块显示并拖动当前位置。
    -- scrollOffset 表示内容相对顶部向上移动的非负距离。
    local function ContentHeight()
        return root:GetHeight() or 0
    end

    local function MaxOffset()
        return math.max(0, ContentHeight() - (view:GetHeight() or 0))
    end

    local function UpdateThumb()
        local viewH = view:GetHeight() or 0
        local maxOffset = MaxOffset()
        if maxOffset <= 0 then
            scrollThumb:Hide()
            return
        end
        scrollThumb:Show()
        local contentH = ContentHeight()
        local thumbH = math.max(24, viewH * (viewH / (contentH > 0 and contentH or viewH)))
        scrollThumb:SetHeight(thumbH)
        -- 0 位于轨道顶端，1 位于轨道底端。
        local t = scrollOffset / maxOffset
        scrollThumb:ClearAllPoints()
        scrollThumb:SetPoint("TOPLEFT", scrollTrack, "TOPLEFT", 0, -t * (viewH - thumbH))
    end

    local function SetOffset(value)
        scrollOffset = math.max(0, math.min(MaxOffset(), value))
        -- 同时移动两个锚点，避免固定锚点拉扯内容尺寸。
        root:ClearAllPoints()
        root:SetPoint("TOPLEFT", view, "TOPLEFT", 0, scrollOffset)
        root:SetPoint("TOPRIGHT", view, "TOPRIGHT", 0, scrollOffset)
        UpdateThumb()
    end
    setOffset = SetOffset

    -- 按实际页数均分页签网格，模块缺失不会破坏排列。
    local function BuildTabs()
        local n = #pages
        local rows = math.max(1, math.ceil(n / T.tabPerRow))
        local perRow = math.max(1, math.ceil(n / rows))
        local w = Media:SnapUnit((T.contentW - (perRow - 1) * T.tabGap) / perRow)

        for i, page in ipairs(pages) do
            local r = math.floor((i - 1) / perRow)
            local c = (i - 1) % perRow
            -- MonetUI 前缀按钮由材质工厂自动维护悬停效果。
            local tab = Widget:CreateFrame("MonetUIConfigTab" .. i, tabBar, w, T.tabH,
                "BackdropTemplate", "Button")
            tab:SetPoint("TOPLEFT", tabBar, "TOPLEFT", c * (w + T.tabGap), -r * (T.tabH + T.tabGap))
            Widget:Theme(tab, { thickness = 1, bgAlpha = 0.55, borderAlpha = 1 })
            Widget:ButtonMaterial(tab, { alpha = 0, weaveAlpha = 0.18 })
            tab:EnableMouse(true)

            local fs = Widget:Font(tab, 12, "pixel", "neutral", "CENTER")
            fs:SetPoint("CENTER", tab, "CENTER", 0, 1)
            fs:SetWordWrap(false)
            fs:SetText(page.caption)

            -- 选中指示线使用与边框相同的主题高亮色。
            local mark = HLine(tab, { side = "bottom", inset = 2, h = 2, key = "highlight", alpha = 1 })
            mark:Hide()

            tab:SetScript("OnClick", function() SelectPage(i) end)
            -- 自建按钮直接使用脚本槽，不占用暴雪对象轮询。
            tab:SetScript("OnEnter", function() Widget:SetHoverLift(tab, true) end)
            tab:SetScript("OnLeave", function() Widget:SetHoverLift(tab, false) end)

            tabButtons[#tabButtons + 1] = { frame = tab, text = fs, mark = mark }
        end

        local barH = rows * T.tabH + (rows - 1) * T.tabGap
        Widget:Height(tabBar, barH)
        -- 页签栏与正文之间绘制分隔线。
        HLine(panel, { y = -(T.titleH + barH + T.tabGap + 1), inset = 14, alpha = 0.45 })
    end

    -- 面板统一处理滚轮事件，每次移动固定步长。
    panel:SetScript("OnMouseWheel", function(_, delta)
        -- 客户端向下滚动 delta 为正，对应偏移增大。
        SetOffset(scrollOffset + delta * 48)
    end)

    local dragging, dragStartY, dragStartOffset
    -- 拖动期间逐帧读取光标位置，松手后立即停止更新。
    local function Drag()
        if not dragging then
            scrollThumb:SetScript("OnUpdate", nil)
            return
        end
        local _, my = GetCursorPosition()
        -- 光标纵坐标向上，向下拖动对应偏移增大。
        SetOffset(dragStartOffset - (my - dragStartY) * Media:Mult())
    end

    -- 拖动回调只在工作期间登记到性能账本。
    local DragTracked = ns.Scheduler and ns.Scheduler:Profile("config:scroll", "配置滚动条拖动", Drag) or Drag

    scrollThumb:SetScript("OnMouseDown", function()
        -- 光标坐标是物理像素，位移需换算为界面单位。
        local _, my = GetCursorPosition()
        dragging, dragStartY, dragStartOffset = true, my, scrollOffset
        scrollThumb:SetScript("OnUpdate", DragTracked)
    end)
    scrollThumb:SetScript("OnMouseUp", function()
        dragging = false
        scrollThumb:SetScript("OnUpdate", nil)
    end)
    scrollThumb:SetScript("OnHide", function()
        dragging = false
        scrollThumb:SetScript("OnUpdate", nil)
    end)

    BuildTabs()
    SelectPage(1)
    -- 首开读数（C3）：/mui config stats 与离线 harness 读同一份。
    firstBuildMs = (profiler and profiler() or GetTime() * 1000) - buildStart

    -- 底部操作区：命令提示与重载按钮。
    HLine(panel, { side = "bottom", y = T.bottomH - 8, inset = 14, alpha = 0.45 })

    local hint = Widget:Font(panel, 12, "pixel", "neutral", "LEFT")
    hint:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", T.padX, 36)
    hint:SetWidth(T.contentW)
    hint:SetJustifyH("LEFT")
    hint:SetText("设置自动保存；/mui status 查状态，/mui reset 恢复默认。")

    -- 重载按钮与下拉按钮共用主题材质。
    local reload = Widget:CreateFrame("MonetUIConfigReload", panel, 120, T.ctrlH, "BackdropTemplate", "Button")
    Widget:Theme(reload, { thickness = 1, bgAlpha = 0.9 })
    Widget:ButtonMaterial(reload, { alpha = 0, weaveAlpha = 0.25 })
    reload:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -T.padX, 12)
    reload:EnableMouse(true)
    local reloadText = Widget:Font(reload, 12, "pixel", "edge", "CENTER")
    reloadText:SetPoint("CENTER", reload, "CENTER", 0, 1)
    reloadText:SetText("重载界面")
    reload:SetScript("OnClick", function()
        if _G.ReloadUI then _G.ReloadUI() end
    end)

    -- C2 搜索入口：与 `/mui find` 打开同一个浮层。放在底部操作区，不挤标题行。
    local find = Widget:CreateFrame("MonetUIConfigFind", panel, 76, T.ctrlH, "BackdropTemplate", "Button")
    Widget:Theme(find, { thickness = 1, bgAlpha = 0.9 })
    Widget:ButtonMaterial(find, { alpha = 0, weaveAlpha = 0.25 })
    find:SetPoint("RIGHT", reload, "LEFT", -8, 0)
    find:EnableMouse(true)
    local findText = Widget:Font(find, 12, "pixel", "edge", "CENTER")
    findText:SetPoint("CENTER", find, "CENTER", 0, 1)
    findText:SetText("搜索")
    find:SetScript("OnClick", function()
        if ns.ConfigSearch then ns.ConfigSearch:Open() end
    end)

    return panel
end

--- C3 诊断读数：页数 / 已建正文数 / 首开耗时。`/mui config stats` 与离线 harness 共用同一份。
function SimpleConfig:Stats()
    local built = 0
    for i = 1, #pages do
        if pages[i].body then built = built + 1 end
    end
    return { pages = #pages, built = built, firstBuildMs = firstBuildMs or 0 }
end

--- 注册序的页面 key（诊断 / 逐页自检；C2 搜索也按这批 key 跳页）。
function SimpleConfig:PageKeys()
    local out = {}
    for i = 1, #pages do out[i] = pages[i].key end
    return out
end

--- 按 key 打开某页；首次进入会建它的正文。找不到这个 key 返回 false。
function SimpleConfig:SelectPageByKey(key)
    self:Build()
    for i = 1, #pages do
        if pages[i].key == key then
            if selectPageRef then selectPageRef(i) end
            return true
        end
    end
    return false
end

--- 面板框体（C2 搜索浮层挂在它上面）；没建过返回 nil。
function SimpleConfig:GetFrame()
    return panel
end

--- 当前页的 key（诊断 / harness 判"点搜索结果真的切过去了"）。
function SimpleConfig:CurrentPage()
    local page = pages[selected]
    return page and page.key or nil
end

--- 把全部页面建出来（搜索前必须做：索引只收录"建过"的页）。
--- 返回已建页数；平时开面板仍然只建当前页。
function SimpleConfig:EnsureAllPages()
    self:Build()
    if not ensurePageRef then return 0 end
    local built = 0
    for i = 1, #pages do
        ensurePageRef(i)
        if pages[i].body then built = built + 1 end
    end
    return built
end

--- 索引只读视图（Search.lua 用）：rows = 行登记列表，keywords = 页面别名表。
function SimpleConfig:SearchIndex()
    return searchRows, pageKeywords
end

--- 页面文件给自己的行登记别名（C2）：
--- `SimpleConfig:SetKeywords("modules", { ["模块开关"] = "启用 关闭" })`。
--- 只给需要别名的行写，别给 121 行都编一份。
function SimpleConfig:SetKeywords(key, map)
    if type(key) == "string" and type(map) == "table" then pageKeywords[key] = map end
end

--- 把当前页滚到某一行。入参 y 是行顶相对正文顶的 WoW 锚点偏移（TOPLEFT 锚点，向下为负）；
--- 这里先换算成自上而下的距离再交给 setOffset，否则负偏移会被钳到 0、停在页首而非目标行。
function SimpleConfig:ScrollTo(y)
    self:Build()
    local yv = tonumber(y) or 0
    local topDown = yv < 0 and -yv or yv  -- 已是自上而下正数的调用方不反转
    if setOffset then setOffset(math.max(0, topDown - 12)) end
end

function SimpleConfig:Toggle()
    local frame = self:Build()
    if frame:IsShown() then
        CloseDropdown()
        frame:Hide()
    else
        if refreshStatus then refreshStatus() end
        RefreshCheckboxes()
        RefreshDropdowns()
        RefreshChangedDots()
        if setOffset then setOffset(0) end
        frame:Show()
    end
end

function SimpleConfig:Show()
    self:Build()
    if refreshStatus then refreshStatus() end
    RefreshCheckboxes()
    RefreshDropdowns()
    RefreshChangedDots()
    if setOffset then setOffset(0) end
    panel:Show()
end

function SimpleConfig:Hide()
    if panel then panel:Hide() end
end
