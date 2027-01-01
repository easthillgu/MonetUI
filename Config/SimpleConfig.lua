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

-- 主菜单：pages 按建页顺序排列，一页 = 一个条目 + 一块正文。
local pages, tabButtons = {}, {}
-- 页内分段的主题重绘表：段签文字色不在 tinted（那管贴图）里，换主题时要单独重画一遍。
local subTabPaints = {}
local selected = 1
local rail             -- 左侧分类栏容器（分类标题 + 页条目，Build 里搭）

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

    subTabH  = 22,    -- 页内分段按钮高（比主菜单矮一档：它是第二层）
    subTabGap = 6,    -- 页内分段间距

    titleH   = 40,    -- 标题行
    bottomH  = 66,    -- 底部提示 + 重载按钮带
    panelH   = 620,   -- 面板固定高：切页不缩放，title / 分类栏钉在左边，内容多的页靠滚动

    railW    = 150,   -- 左侧分类栏宽
    railGap  = 16,    -- 分类栏与正文的间距（分隔线画在正中）
    railHeadH = 30,   -- 分类标题行高（含上方空隙）
    railItemH = 24,   -- 分类下的页条目行高
    railIndent = 10,  -- 页条目文字缩进（分类标题不缩进 ⇒ 层级一眼可辨）
    pageHeadH = 30,   -- 正文顶部的页名行
}
-- 440 → 600：左边腾出 150 给分类栏，正文视图净宽 386。
-- 各行控件从 content 内的 T.padX 起点摆放，右侧还要让开滚动条槽 ⇒ 行可用宽 386 - 24 - 18 = 344；
-- 之前直接拿视图净宽 386 当行宽，导致长标签 / 说明文字右端超出视图边缘 24px+，被窗口边与滚动条遮字。
T.panelW   = 600
T.viewW    = T.panelW - T.padX * 2 - T.railW - T.railGap   -- 正文视图净宽（386）
T.contentW = T.viewW - T.padX - 18                          -- 行可用宽（344，扣左内缩与右侧滚动条槽）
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
    tex:SetColorTexture(1, 1, 1, 1)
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
-- 只收 group+label 齐全的条目：没有这两样的是专属开关模块（GroupFrames）或
-- 开发版探针（DevTools/Report），它们不进通用开关页。顺序 = ModuleDefs 里的顺序。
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

-- ── 子项依赖（2026-12-13）──────────────────────────────────────────────────────
-- 有些行只对"父级开关打开"才有意义（阈值 / 位置 / 尺寸 / 子模式）。以前它们一律可点，
-- 玩家把父项关掉后再调这些值，界面上没有任何反馈 —— 看起来像"改了没用"。
-- 做法：父项关掉时把这一行**降亮 + 封鼠标**，不 Hide、不改行距（藏掉会让下面每行整体上移，版面跳一下）。
-- 依赖写在 Bind 的 opts.depends 里（Config/Widgets.lua 收进 meta），工厂经 Meta(setter) 取回，
-- 所以页面文件的调用形状不变，也不会漏登记。
local dependents = {}   -- { control = Frame, texts = { FontString... }, fn = function }
local function ApplyDependent(entry)
    -- 依赖读数是页面自己写的闭包：出错就当"开"放行，别让一条坏依赖把整页所有行一起锁死。
    local ok, on = pcall(entry.fn)
    if not ok then on = true end
    on = on and true or false
    local control = entry.control
    if control then
        control:SetAlpha(on and 1 or 0.5)
        -- 只关鼠标，不改 enabled 语义（SetEnabled 不拦点击，还会把勾染色成暴雪那套灰）。
        if control.EnableMouse then pcall(control.EnableMouse, control, on) end
    end
    local texts = entry.texts
    for i = 1, #texts do
        local fs = texts[i]
        if fs and fs.SetAlpha then fs:SetAlpha(on and 1 or 0.42) end
    end
end

local function AddDependent(control, texts, fn)
    if type(fn) ~= "function" then return end
    local entry = { control = control, texts = texts, fn = fn }
    dependents[#dependents + 1] = entry
    ApplyDependent(entry)   -- 建行时就摆对状态，别等第一次改设置
end

local function RefreshDependents()
    for i = 1, #dependents do ApplyDependent(dependents[i]) end
end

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
    ns.EventBus:Register("MONETUI_SETTING_CHANGED", function()
        RefreshChangedDots()
        RefreshDependents()
    end)
    -- 模块开关走 ns:SetModuleEnabled（不经过 Bind.set）：子项依赖也可能挂在模块状态上。
    ns.EventBus:Register("MONETUI_MODULE_STATE_CHANGED", function() RefreshDependents() end)
end

-- ── C2 跨页设置搜索的索引 ───────────────────────────────────────────────────────
-- 行工厂在**建页时**顺手登记一条（页 / 分区 / 标签 / 行 y / 控件类型 / 设置路径）：
-- 不解析、不重复录入，页面文件只给需要别名的行写一张表（SetKeywords）。
-- 惰性建页（C3）之后索引只含"已经建过的页"，所以搜索前必须先 EnsureAllPages() ——
-- 搜索是玩家的显式动作，一次把 14 页建满可以接受；平时仍然只建当前页。
local searchRows = {}
local searchPageOf = {}   -- 正文框 → 页占位：工厂按 parent 反查自己在哪一页
local paneOffset = {}     -- 页内分段的容器 → { seg, index, dy }：行 y 要折算成正文绝对偏移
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
    -- 页内分段：段容器比正文顶低 dy，行 y 是段内偏移，折算成正文绝对偏移才滚得准；
    -- 同时记下所属段，搜索跳行前要先把那一段切出来（否则滚到的是被隐藏的段）。
    local info = paneOffset[parent]
    local yy = y or 0
    if info then yy = info.dy + yy end
    searchRows[#searchRows + 1] = {
        kind = kind, page = page.key, pageCaption = page.caption, pageIndex = page.index,
        section = currentSection, label = label, y = yy, path = path,
        seg = info and info.seg or nil, segIndex = info and info.index or nil,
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
        if ns.Skin and ns.Skin.SyncCheckGlyph then ns.Skin:SyncCheckGlyph(self) end
    end)
    -- 别处改过配置（/mui 命令、模块开关、reset）后，打开面板要重读一次，不能只信建面板那一刻的值。
    checkBoxRefreshers[#checkBoxRefreshers + 1] = function()
        cb:SetChecked(getter() and true or false)
        if ns.Skin and ns.Skin.SyncCheckGlyph then ns.Skin:SyncCheckGlyph(cb) end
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

    local meta = ns.ConfigWidgets.Meta(setter)
    if meta and meta.depends then AddDependent(cb, { text }, meta.depends) end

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
    -- 2027-01-01 简洁化精修：分区头左侧补 2px 强调竖条（edge 色，随主题 Tint 重涂）。
    -- 只加这一笔：标题 / 分区 / 正文三层在灰平板上立刻分出视觉锚点，不引入新材质新层。
    local tick = parent:CreateTexture(nil, "ARTWORK")
    tick:SetColorTexture(1, 1, 1, 1)
    tick:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX - 8, y - 5)
    tick:SetSize(Media:SnapUnit(2), Media:SnapUnit(11))
    if tick.SetSnapToPixelGrid then pcall(tick.SetSnapToPixelGrid, tick, true) end
    Tint(tick, "edge", 0.95)
    HLine(parent, { y = y - T.capH + 5, alpha = 0.45 })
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
    Widget:ButtonMaterial(button, { alpha = 0.06, weaveAlpha = 0.10 })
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

    -- 下拉箭头改零材质顶点三角（Widget:Shape），不再取 monet_chevron_up 贴图；Tint 照旧按主题染色。
    local chevron = button:CreateTexture(nil, "ARTWORK", nil, 2)
    chevron:SetSize(8, 8)
    chevron:SetPoint("RIGHT", button, "RIGHT", -6, 0)
    Widget:Shape(chevron, "down", { span = 0.9 })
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
        Widget:ButtonMaterial(row, { alpha = 0.05, weaveAlpha = 0.07 })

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

    local meta = ns.ConfigWidgets.Meta(setter)
    if meta and meta.depends then AddDependent(button, { label, chip }, meta.depends) end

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
    Widget:ButtonMaterial(btn, { alpha = 0.06, weaveAlpha = 0.10 })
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
    -- 走 Widget:SetFont 漏斗：EditBox 同样支持阴影方法，字体 / 描边 / 阴影和其余控件同一口径。
    Widget:SetFont(eb, 12, "pixel")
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

--- 子项依赖的布尔父项读数：`Requires("groupFrames.party", "enabled")`。
--- 缺省当开（nil ≠ false，与模块开关同一口径）；下拉类父项（如 currencyMode）各自写闭包。
local function Requires(scope, key)
    local parts = {}
    for seg in string.gmatch(scope, "[^%.]+") do parts[#parts + 1] = seg end
    return function()
        local node = ns:DB()
        for i = 1, #parts do
            if type(node) ~= "table" then return true end
            node = node[parts[i]]
        end
        if type(node) ~= "table" then return true end
        return node[key] ~= false
    end
end

function SimpleConfig:Build()
    if panel then return panel end

    -- 首开耗时必须用官方高精度时钟 GetTimePreciseSec（ns.Math:NowMs）：客户端 GetTime() 是
    -- 「本帧开始时刻」，同一帧内两次读值恒等 —— 用它算出来永远是 0.0 ms（2026-12-09 实机判例）。
    local buildStart = ns.Math:NowMs() or ((GetTime and GetTime() or 0) * 1000)
    -- 页面在加载期就注册好了（Config/Pages/*.lua），这里只清面板自己的登记。
    pages, tabButtons, tinted = {}, {}, {}
    subTabPaints = {}
    -- C2：正文框 → 页 的映射跟着面板重建清空（页面别名表是加载期注册的，不动）。
    searchRows, searchPageOf, paneOffset = {}, {}, {}
    selected = 1
    -- C3 惰性建页：先按注册序摆占位（key / 标题 / builder），页签只读 caption，顺序与数量都不变；
    -- 正文由 EnsurePage(i) 在首次进入该页时才建 —— 首开不再一口气造 600–900 个对象。
    for _, def in ipairs(pageDefs) do
        pages[def.index] = { index = def.index, key = def.key, caption = def.title, build = def.build }
    end

    panel = Widget:CreateFrame("MonetUIConfigFrame", UIParent, T.panelW, T.panelH)
    -- 面板使用直角主题背板。设置页是阅读密集界面：0.96 × SURFACE_FILL.panel(0.60) 只有 0.576 实底，
    -- 浅色游戏场景会透上来压掉说明文字。这里用 fillFull 跳过折扣、bgAlpha 0.90 保留 10% 通透，
    -- 可读性与全窗口通透口径兼顾（不改全局 SURFACE_FILL）。
    Widget:Theme(panel, { thickness = 2, bgAlpha = 0.90, fillFull = true, borderAlpha = 1 })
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

    -- 左侧分类栏：14 个页签平铺要占 3 行高度，还挤掉了正文；改成「分类 → 页」两级树
    -- （布局逻辑参考 Andromeda 的设置面板：左边固定一棵分类树，右边只放当前页正文）。
    -- 全部手绘，不引 Ace3 —— 本面板的控件一律走 Config/Widgets.lua 的工厂。
    rail = CreateFrame("Frame", nil, panel)
    rail:SetPoint("TOPLEFT", panel, "TOPLEFT", T.padX, -(T.titleH + 6))
    rail:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", T.padX, T.bottomH + 8)
    Widget:Width(rail, T.railW)

    -- 分类栏与正文之间一条 1px 竖线（同 HLine 发丝线口径：纯色贴图 + edge 色 0.45）。
    local railEdge = panel:CreateTexture(nil, "ARTWORK")
    railEdge:SetColorTexture(1, 1, 1, 1)
    railEdge:SetPoint("TOPLEFT", rail, "TOPRIGHT", Media:SnapUnit(T.railGap / 2), 0)
    railEdge:SetPoint("BOTTOMLEFT", rail, "BOTTOMRIGHT", Media:SnapUnit(T.railGap / 2), 0)
    Widget:Width(railEdge, 1)
    if railEdge.SetSnapToPixelGrid then pcall(railEdge.SetSnapToPixelGrid, railEdge, true) end
    if railEdge.SetTexelSnappingBias then pcall(railEdge.SetTexelSnappingBias, railEdge, 0) end
    Tint(railEdge, "edge", 0.45)

    -- 正文顶部页名：分类树只给层级，当前页叫什么仍要在正文里写明。
    -- 走 TextTier 的 title 档（13px 覆盖，色 edge=结构线色），与主标题 / 分区头同族，不用 bright 孤档。
    local pageTitle = Widget:Font(panel, 13, "pixel", "edge", "LEFT")
    SkinOwn(function() if ns.Skin then ns.Skin:TextTier(pageTitle, "title", 13) end end)
    pageTitle:SetPoint("TOPLEFT", panel, "TOPLEFT", T.padX + T.railW + T.railGap, -(T.titleH + 7))
    pageTitle:SetWordWrap(false)

    -- 正文裁剪区域：只留当前页参与滚动，页名行固定在它上方。
    view = CreateFrame("Frame", nil, panel)
    view:SetPoint("TOPLEFT", panel, "TOPLEFT", T.padX + T.railW + T.railGap, -(T.titleH + T.pageHeadH))
    view:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -T.padX, T.bottomH)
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

    -- 页内分段：一页里的行按「段」切开，顶部一排等宽小页签，下面只放当前段。
    -- 为什么不在切段时重建：行、改动小点、checkBoxRefreshers、搜索索引都是建页时登记的，
    -- 重建等于把这些登记全部作废（还会把下拉框的父级指针悬空）。所以所有段一次建好，
    -- 切换只做 Show/Hide 与量高。
    -- 用法（页面文件里）：
    --   local tabs = ctx.SubTabs(content, row, { { label = "单位" }, { label = "内容" } })
    --   content, row = tabs:Enter(1)   -- 之后整段原有代码不用改：parent 与光标都换成这一段的
    --   ...
    --   content, row = tabs:Enter(2)
    --   ...
    --   tabs:Done()                    -- 页面光标前进到"最高的一段"，EndPage 照旧结算高度
    local function SubTabs(parent, cursor, items)
        local page = sec
        local n = #items
        if not page or n == 0 then return nil end
        local gap = T.subTabGap
        -- 一排放不下就折行（界面美化的 8 个分组名一排只有 43px，字会被切）。
        -- 每排最多 4 个，再按总段数均分，排数变化时段宽自动重算。
        local rows = math.max(1, math.ceil(n / 4))
        local perRow = math.max(1, math.ceil(n / rows))
        local w = Media:SnapUnit((T.contentW - (perRow - 1) * gap) / perRow)
        local barH = rows * T.subTabH + (rows - 1) * gap
        local barY = cursor(0)          -- 只取位置，高度在 Done 里整块推进
        local paneTop = barY - barH - gap
        local panes, cursors, heights = {}, {}, {}
        local chips = {}
        local ctl = { current = 1, page = page }

        local function Paint()
            local hr, hg, hb = Color:GetHighlight()
            for i = 1, n do
                local chip = chips[i]
                if chip then
                    local on = (i == ctl.current)
                    if on then
                        Widget:SetBorderState(chip.frame, hr, hg, hb, 1)
                        chip.mark:SetColorTexture(hr, hg, hb, 1)
                        chip.mark:Show()
                    else
                        Widget:SetBorderState(chip.frame, nil)
                        chip.mark:Hide()
                    end
                    Widget:ColorText(chip.text, on and "bright" or "neutral")
                end
            end
        end

        -- 切段后页面高度跟着这一段走：短段不许在下面留一屏空白。
        local function Resize()
            local h = barH + gap + (heights[ctl.current] or 0) + T.hintPad
            page.bodyHeight = h
            if page.body and page.index == selected then
                Widget:Height(page.body, h)
                Widget:Height(root, h)
                if setOffset then setOffset(scrollOffset) end
            end
        end

        function ctl:Activate(i)
            if not i or not items[i] then return end
            ctl.current = i
            for j = 1, n do
                if panes[j] then panes[j]:SetShown(j == i) end
            end
            Paint()
            Resize()
        end

        -- 取第 i 段的容器与光标（首次调用时建容器）。
        function ctl:Enter(i)
            local pane = panes[i]
            if not pane then
                pane = CreateFrame("Frame", nil, parent)
                pane:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, paneTop)
                pane:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, paneTop)
                pane:SetHeight(1)
                pane:Hide()
                panes[i] = pane
                cursors[i] = LayoutCursor(0)
                -- 段顶相对正文顶的偏移：IndexRow 折算 y 用，Search:Go 切段用。
                paneOffset[pane] = { seg = ctl, index = i, dy = paneTop }
            end
            ctl.current = i
            return pane, cursors[i]
        end

        function ctl:Done()
            local maxH = 0
            for i = 1, n do
                local c = cursors[i]
                heights[i] = c and (-c.y + T.hintPad) or 0
                if heights[i] > maxH then maxH = heights[i] end
            end
            for i = 1, n do
                if panes[i] then Widget:Height(panes[i], math.max(1, heights[i])) end
            end
            -- 页签条（含折行）+ 间距 + 最高的一段。
            cursor(barH + gap + maxH)
            for i = 1, n do
                if panes[i] then panes[i]:SetShown(i == ctl.current) end
            end
            Paint()
        end

        -- 小页签：与分类栏同款（无边框底 + 选中高亮边 + 底部指示线），只是横向等分。
        subTabPaints[#subTabPaints + 1] = Paint
        for i = 1, n do
            local r = math.floor((i - 1) / perRow)
            local c = (i - 1) % perRow
            local chip = CreateFrame("Button", nil, parent, "BackdropTemplate")
            chip:SetPoint("TOPLEFT", parent, "TOPLEFT", T.padX + c * (w + gap), barY - r * (T.subTabH + gap))
            Widget:Width(chip, w)
            Widget:Height(chip, T.subTabH)
            -- 无常驻白框：与分类栏同款「色阶底 + 选中高亮边 / 指示线」，未选中只靠底色分层。
            Widget:Theme(chip, { thickness = 1, bgAlpha = 0.45, borderAlpha = 0 })
            chip:EnableMouse(true)
            local fs = Widget:Font(chip, 12, "pixel", "neutral", "CENTER")
            fs:SetPoint("CENTER", chip, "CENTER", 0, 1)
            fs:SetWordWrap(false)
            fs:SetText(items[i].label)
            local mark = HLine(chip, { side = "bottom", inset = 2, h = 2, key = "highlight", alpha = 1 })
            mark:Hide()
            chip:SetScript("OnClick", function() ctl:Activate(i) end)
            chip:SetScript("OnEnter", function(self) Widget:SetHoverLift(self, true) end)
            chip:SetScript("OnLeave", function(self) Widget:SetHoverLift(self, false) end)
            chips[i] = { frame = chip, text = fs, mark = mark }
        end
        return ctl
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

    -- 绘制分类条目的常态、悬停与选中：无边框，只用「底色 + 左侧高亮竖条 + 文字档位」三件套，
    -- 这样一列 14 行不会有 14 个框，视觉上比平铺页签干净（Andromeda 的列表观感）。
    local function PaintTab(i)
        local item = tabButtons[i]
        if not item then return end
        local on = (i == selected)
        local nr, ng, nb = Color:GetNeutral()
        local er, eg, eb = Color:GetEdge()
        local hr, hg, hb = Color:GetHighlight()
        if on then
            item.bg:SetColorTexture(er, eg, eb, 0.20)
            item.text:SetTextColor(hr, hg, hb)
            item.mark:SetColorTexture(hr, hg, hb, 1)
            item.mark:Show()
        elseif item.hover then
            item.bg:SetColorTexture(nr, ng, nb, 0.10)
            Widget:ColorText(item.text, "bright")
            item.mark:Hide()
        else
            item.bg:SetColorTexture(nr, ng, nb, 0)
            Widget:ColorText(item.text, "neutral")
            item.mark:Hide()
        end
    end

    --- 切换页面，并同步正文高度与滚动范围。
    --- 标题栏和分类栏保持固定。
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
        pageTitle:SetText(page.caption)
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
        railEdge:SetColorTexture(nr, ng, nb, 0.20)
    end
    RepaintScrollbar()

    -- 面板内所有主题颜色通过同一个出口刷新。
    ns.EventBus:Register("MONETUI_THEME_CHANGED", function()
        if not panel then return end
        RepaintTinted()
        RepaintScrollbar()
        for i = 1, #tabButtons do PaintTab(i) end
        for i = 1, #subTabPaints do subTabPaints[i]() end
    end)

    -- ctx 把原来 Build 的局部变量借给页面文件：正文仍用 content/row/sec，只是来源换成 ctx。
    ns.Config.UI = {
        T = T, Bind = Bind, Widget = Widget, Media = Media, Color = Color, SkinOwn = SkinOwn,
        Group = Group, Hint = Hint, HLine = HLine,
        MakeCheckbox = MakeCheckbox, MakeDropdown = MakeDropdown,
        MakeButton = MakeButton, MakeEdit = MakeEdit,
        SelectPage = SelectPage,
        LayoutCursor = LayoutCursor, EndPage = EndPage,
        SubTabs = SubTabs,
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
        Requires = Requires,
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
        scrollOffset = math.clamp(value, 0, MaxOffset())
        -- 同时移动两个锚点，避免固定锚点拉扯内容尺寸。
        root:ClearAllPoints()
        root:SetPoint("TOPLEFT", view, "TOPLEFT", 0, scrollOffset)
        root:SetPoint("TOPRIGHT", view, "TOPRIGHT", 0, scrollOffset)
        UpdateThumb()
    end
    setOffset = SetOffset

    -- 分类树：分类标题 → 该分类下的页 key。顺序 = Config.xml 的加载序（p33 闸门认这个），
    -- 分类只决定"摆在哪一栏"，不改 pages 的索引与页名。
    -- 归属按「玩家找设置时脑子里的问题」分，不按文件或模块名分：
    --   外观与聊天（长什么样）/ 单位与动作（框和条）/ 战斗提示（打起来看什么）
    --   / 信息显示（不打架时看什么）/ 系统（开关、控制台、CVar）
    local RAIL_GROUPS = {
        { "外观与聊天", { "theme", "skins", "chat" } },
        { "单位与动作", { "unitFrames", "groups", "actionBars" } },
        { "战斗提示",   { "nameplates", "cooldown", "notify" } },
        { "信息显示",   { "minimap", "infoBar" } },
        { "系统",       { "tweaks", "modules", "cvar" } },
    }

    -- 分类树的页条目：一列无边框文字行，靠缩进与字色区分两级。
    local function BuildRail()
        local indexOf = {}
        for i = 1, #pages do indexOf[pages[i].key] = i end

        local y = 0
        local function Head(text)
            local fs = Widget:Font(rail, 11, "pixel", "bright", "LEFT")
            fs:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, y - 8)
            fs:SetWordWrap(false)
            fs:SetText(text)
            y = y - T.railHeadH
        end

        local function Item(i)
            local page = pages[i]
            local btn = CreateFrame("Button", nil, rail)
            btn:SetPoint("TOPLEFT", rail, "TOPLEFT", 0, y)
            btn:SetPoint("TOPRIGHT", rail, "TOPRIGHT", 0, y)
            Widget:Height(btn, T.railItemH)
            btn:EnableMouse(true)

            local bg = btn:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints()

            local mark = btn:CreateTexture(nil, "ARTWORK")
            Widget:Width(mark, 2)
            Widget:Height(mark, 14)
            mark:SetPoint("LEFT", btn, "LEFT", 0, 0)

            local fs = Widget:Font(btn, 12, "pixel", "neutral", "LEFT")
            fs:SetPoint("LEFT", btn, "LEFT", T.railIndent, 0)
            fs:SetWordWrap(false)
            fs:SetText(page.caption)

            btn:SetScript("OnClick", function() SelectPage(i) end)
            -- 悬停只重画自己这一行，不做整体刷新。
            btn:SetScript("OnEnter", function(self) self.hover = true; PaintTab(i) end)
            btn:SetScript("OnLeave", function(self) self.hover = false; PaintTab(i) end)

            tabButtons[i] = { frame = btn, text = fs, mark = mark, bg = bg }
            y = y - T.railItemH
        end

        local placed = {}
        for _, group in ipairs(RAIL_GROUPS) do
            local any = false
            for _, key in ipairs(group[2]) do
                if indexOf[key] then any = true break end
            end
            if any then
                Head(group[1])
                for _, key in ipairs(group[2]) do
                    local i = indexOf[key]
                    if i and not placed[i] then
                        Item(i)
                        placed[i] = true
                    end
                end
            end
        end
        -- 兜底：以后新增的页没写进分类表，也得能点到（否则页签存在却无处可进）。
        for i = 1, #pages do
            if not placed[i] then
                if not placed.extra then Head("其他") placed.extra = true end
                Item(i)
                placed[i] = true
            end
        end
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

    BuildRail()
    SelectPage(1)
    -- 首开读数（C3）：/mui config stats 与离线 harness 读同一份。
    firstBuildMs = (ns.Math:NowMs() or ((GetTime and GetTime() or 0) * 1000)) - buildStart

    -- 底部操作区：命令提示与重载按钮。
    HLine(panel, { side = "bottom", y = T.bottomH - 8, inset = 14, alpha = 0.45 })

    local hint = Widget:Font(panel, 12, "pixel", "neutral", "LEFT")
    hint:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", T.padX, 36)
    -- 面板加宽后右下角留给「搜索 / 重载界面」两个按钮：提示段落限宽到按钮左侧，
    -- 否则长句会被按钮压住（SetWidth 后 FontString 会折行，不会裁字）。
    hint:SetWidth(T.panelW - T.padX * 2 - 210)
    hint:SetJustifyH("LEFT")
    hint:SetText("设置自动保存；/mui status 看状态，/mui reset 还原。")

    -- 重载按钮与下拉按钮共用主题材质。
    local reload = Widget:CreateFrame("MonetUIConfigReload", panel, 120, T.ctrlH, "BackdropTemplate", "Button")
    Widget:Theme(reload, { thickness = 1, bgAlpha = 0.9 })
    Widget:ButtonMaterial(reload, { alpha = 0.06, weaveAlpha = 0.10 })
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
    Widget:ButtonMaterial(find, { alpha = 0.06, weaveAlpha = 0.10 })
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
        RefreshDependents()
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
    RefreshDependents()
    if setOffset then setOffset(0) end
    panel:Show()
end

function SimpleConfig:Hide()
    if panel then panel:Hide() end
end
