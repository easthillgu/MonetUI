-- tools/test-minimap-drawer.lua
-- 小地图「插件收纳」收录逻辑的离线自测（纯 Lua 5.1，不需要游戏）：
--   1) 小地图直接子框里的按钮（Questie 那类）要收到；
--   2) **嵌在容器里两三层**的按钮要收到（老版只走一层，这类全漏）；
--   3) 自绘成 Frame、只写 OnMouseUp 的图标要收到（老版必须 Button + OnClick）；
--   4) 挂在 UIParent 上、只用锚点指着小地图的图标要收到（老版结构扫描根本看不到）；
--   5) 暴雪自带（区域文字 / 排队状态 / 无名子件）、LibDBIcon 那批、我们自己的、超大面板、
--      没有贴图的框都要**排除**；
--   6) 收进来的框被压成 alpha 0 且关掉鼠标命中，`miss` 诊断不再报"疑似漏收"。
--
-- 跑法： lua tools/test-minimap-drawer.lua

local passed, failed = 0, 0

--- 本机 lua 可能不是 5.1（`unpack` 在 5.2 起挪进 table）。
local unpack = table.unpack or unpack

local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print(string.format("  ok   %s", name))
    else
        failed = failed + 1
        print(string.format("  FAIL %s%s", name, detail and ("  → " .. tostring(detail)) or ""))
    end
    return ok
end

-- ---------------------------------------------------------------------------
-- 假框体
-- ---------------------------------------------------------------------------

local allFrames = {}
local UIParent, Minimap, MinimapCluster

local Frame = {}
Frame.__index = Frame

local function NewFrame(name, parent, opts)
    opts = opts or {}
    local f = setmetatable({
        _name = name,
        _parent = parent,
        _children = {},
        _regions = {},
        _scripts = {},
        _alpha = 1,
        _mouse = true,
        _shown = true,
        _w = opts.w or 32,
        _h = opts.h or 32,
        _points = opts.points or {},
        _type = opts.type or "Frame",
    }, Frame)
    if parent and parent._children then parent._children[#parent._children + 1] = f end
    allFrames[#allFrames + 1] = f
    return f
end

function Frame:GetName() return self._name end
function Frame:GetParent() return self._parent end
function Frame:GetChildren() return unpack(self._children) end
function Frame:GetRegions() return unpack(self._regions) end
function Frame:IsObjectType(kind) return self._type == kind or kind == "Frame" end
function Frame:GetScript(slot) return self._scripts[slot] end
function Frame:SetScript(slot, fn) self._scripts[slot] = fn end
function Frame:SetAlpha(a) self._alpha = a end
function Frame:GetAlpha() return self._alpha end
function Frame:EnableMouse(v) self._mouse = v end
function Frame:IsMouseEnabled() return self._mouse end
function Frame:IsShown() return self._shown end
function Frame:Show() self._shown = true end
function Frame:Hide() self._shown = false end
function Frame:GetWidth() return self._w end
function Frame:GetHeight() return self._h end
function Frame:GetNumPoints() return #self._points end
function Frame:GetPoint(i)
    local p = self._points[i]
    if not p then return nil end
    return p[1], p[2], p[3], p[4], p[5], p[6]
end
function Frame:SetPoint(point, relTo, relPoint, x, y) self._points[#self._points + 1] = { point, relTo, relPoint, x, y } end
function Frame:ClearAllPoints() self._points = {} end
function Frame:SetSize(w, h) self._w, self._h = w, h end
function Frame:SetFrameStrata() end
function Frame:SetFrameLevel() end
function Frame:SetAllPoints() end
function Frame:SetClampedToScreen() end
function Frame:SetTexCoord() end
function Frame:RegisterForClicks() end
function Frame:CreateTexture()
    local tex = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    tex._texture = "Interface\\Icons\\INV_Misc_Bag_08"
    tex.SetTexture = function(self, path) self._texture = path; self._atlas = nil end
    tex.GetTexture = function(self) return self._texture end
    tex.SetAtlas = function(self, name) self._atlas = name; self._texture = "" end
    tex.SetColorTexture = function(self, r, g, b, a) self._color = { r, g, b, a }; self._texture = nil; self._atlas = nil end
    return tex
end
function Frame:Click() self.clicked = (self.clicked or 0) + 1 end

local function Icon(parent, name, opts)
    local f = NewFrame(name, parent, opts)
    local tex = f:CreateTexture()
    f._regions[#f._regions + 1] = tex
    f:SetScript("OnClick", function() f.triggered = (f.triggered or 0) + 1 end)
    return f
end

-- ---------------------------------------------------------------------------
-- 小地图那一棵树（照着本客户端 1.60 的结构摆）
-- ---------------------------------------------------------------------------

UIParent = NewFrame("UIParent", nil, { w = 1920, h = 1080 })
MinimapCluster = NewFrame("MinimapCluster", UIParent, { w = 160, h = 160 })
local container = NewFrame(nil, MinimapCluster, { w = 160, h = 160 })
Minimap = NewFrame("Minimap", container, { w = 140, h = 140 })

-- ① 直接挂在小地图上（Questie 那类）
local questie = Icon(Minimap, "QuestieMinimapButton")
-- ①b 图标走 fileID（`SetTexture(134400)`）—— 1.60 主流写法，`GetTexture()` 回的是**数字**
local fileIdButton = Icon(Minimap, "WoWBridgeMinimapButton")
fileIdButton._regions[1]._texture = 134400
-- ①c 图标走 atlas —— `GetTexture()` 回空串，必须看 `GetAtlas()`
local atlasButton = Icon(Minimap, "HomePortalButton")
atlasButton._regions[1]._texture = ""
atlasButton._regions[1].GetAtlas = function() return "poi-portal" end
-- ①d 图标画在**子框**的纹理上（外框只是热区）
local childIcon = NewFrame("BagSyncButton", Minimap, { w = 30, h = 30 })
childIcon:SetScript("OnClick", function() childIcon.triggered = (childIcon.triggered or 0) + 1 end)
local childIconHolder = NewFrame(nil, childIcon, { w = 28, h = 28 })
do
    local t = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    t.GetTexture = function() return "Interface\\AddOns\\BagSync\\icon" end
    childIconHolder._regions[#childIconHolder._regions + 1] = t
end
-- ② LibDBIcon 那批（名字前缀，该由库名单负责，这里不该重复收）
local libdbi = Icon(Minimap, "LibDBIcon10_AtlasLoot")
-- ③ 嵌在插件自己的容器里两层深、还是 Frame + OnMouseUp（老版漏第一类）
local holder = NewFrame("PolestarHolder", Minimap, { w = 30, h = 30 })
local inner = NewFrame(nil, holder, { w = 30, h = 30 })
local polestar = NewFrame("PolestarButton", inner, { w = 28, h = 28 })
polestar._regions[#polestar._regions + 1] = (function()
    local t = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    t.GetTexture = function() return "Interface\\AddOns\\Polestar\\icon" end
    return t
end)()
polestar:SetScript("OnMouseUp", function() polestar.triggered = (polestar.triggered or 0) + 1 end)

-- ④ 挂在 UIParent 上、只用锚点指着小地图（老版结构扫描看不到）
local anchored = Icon(UIParent, "DungeonMasterButton")
anchored:SetPoint("TOPLEFT", Minimap, "TOPLEFT", -30, -30)

-- ⑤ 该排除的：暴雪自带 / 我们自己的 / 超大面板 / 没有贴图
local zoneText = Icon(MinimapCluster, "MinimapZoneText")
local queue = Icon(MinimapCluster, "QueueStatusButton")
local ours = Icon(Minimap, "MonetUIThing")
local bigPanel = NewFrame("SomeBigPanel", Minimap, { w = 320, h = 240 })
bigPanel:SetScript("OnClick", function() end)
local noTexture = NewFrame("NoTextureButton", Minimap, { w = 24, h = 24 })
noTexture:SetScript("OnClick", function() end)
-- ⑥ 暴雪自带的无名子件（挂在 IndicatorFrame 下面）
local indicator = NewFrame("IndicatorFrame", MinimapCluster, { w = 24, h = 24 })
local mailButton = NewFrame(nil, indicator, { w = 22, h = 22 })
mailButton._regions[#mailButton._regions + 1] = (function()
    local t = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    t.GetTexture = function() return "Interface\\Icons\\INV_Letter_15" end
    return t
end)()
mailButton:SetScript("OnClick", function() end)
-- ⑦ 深层暴雪无名子件（挂在 MiniMapTracking 下四层，老版只上溯两层会漏进来）
local tracking = NewFrame("MiniMapTracking", MinimapCluster, { w = 24, h = 24 })
local deepA = NewFrame(nil, tracking, { w = 24, h = 24 })
local deepB = NewFrame(nil, deepA, { w = 24, h = 24 })
local deepBlizz = NewFrame(nil, deepB, { w = 22, h = 22 })
deepBlizz._regions[#deepBlizz._regions + 1] = (function()
    local t = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    t.GetTexture = function() return "Interface\\Icons\\INV_Letter_15" end
    return t
end)()
deepBlizz:SetScript("OnClick", function() end)
-- ⑧ 暴雪小地图装饰贴图（Interface\Minimap\ 专属目录）
local compassDecor = Icon(Minimap, "SomeCompassDecor")
compassDecor._regions[1]._texture = "Interface\\Minimap\\MinimapCompassTexture"
-- ⑨ 只有 OnMouseDown 的控件（暴雪拖拽 / 按下态）
local downOnly = NewFrame("MouseDownOnlyButton", Minimap, { w = 24, h = 24 })
downOnly._regions[#downOnly._regions + 1] = (function()
    local t = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    t.GetTexture = function() return "Interface\\AddOns\\Fake\\icon" end
    return t
end)()
downOnly:SetScript("OnMouseDown", function() end)
-- ⑩ 尺寸越界（8px / 64px，老版 6–96 会误收）
local tinyButton = Icon(Minimap, "TinyButton", { w = 8, h = 8 })
local wideButton = Icon(Minimap, "WideButton", { w = 64, h = 64 })
-- ⑪ 锚点指向小地图但飘到远处（全界面锚点扫的误收来源）
local farAnchored = Icon(UIParent, "FarAnchoredButton")
farAnchored:SetPoint("TOPLEFT", Minimap, "TOPLEFT", -400, -400)
-- ⑫ 第一张纹理是问号占位、第二张才是真图标
local questionFirst = NewFrame("RealIconAfterQuestion", Minimap, { w = 28, h = 28 })
questionFirst:SetScript("OnClick", function() end)
do
    local q = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    q.GetTexture = function() return "Interface\\Icons\\INV_Misc_QuestionMark" end
    local real = NewFrame(nil, nil, { type = "Texture", w = 0, h = 0 })
    real.GetTexture = function() return "Interface\\AddOns\\Real\\icon" end
    questionFirst._regions = { q, real }
end

_G.UIParent = UIParent
_G.Minimap = Minimap
_G.MinimapCluster = MinimapCluster
_G.MinimapBackdrop = NewFrame("MinimapBackdrop", MinimapCluster, { w = 160, h = 160 })
_G.EnumerateFrames = function(prev)
    if prev == nil then return allFrames[1] end
    for i = 1, #allFrames do
        if allFrames[i] == prev then return allFrames[i + 1] end
    end
    return nil
end
_G.CreateFrame = function(kind, name, parent)
    return NewFrame(name, parent, { type = kind or "Frame" })
end
-- atlas 存在性查询（`SetEntryIcon` 用它决定走 SetAtlas 还是 SetTexture）。
_G.C_Texture = {
    GetAtlasInfo = function(name)
        if name == "poi-portal" then return { width = 32, height = 32 } end
        return nil
    end,
}

-- ---------------------------------------------------------------------------
-- ns 沙盒：只装 Drawer.lua 用到的那几件
-- ---------------------------------------------------------------------------

local printed = {}
local ns = {}
ns.Secrets = {
    Bool = function(value, default) if value == nil then return default end return value end,
    Number = function(value) if type(value) == "number" then return value end return nil end,
    IsSecret = function() return false end,
    CanRead = function() return true end,
}
ns.Widget = {
    Theme = function() end,
    Font = function() return { SetText = function() end, SetPoint = function() end } end,
    CloseButton = function() return NewFrame(nil, nil, {}) end,
    ChildrenOf = function(_, frame)
        if type(frame) ~= "table" or type(frame.GetChildren) ~= "function" then return false, nil end
        return true, { frame:GetChildren() }
    end,
    Readable = function() return true end,
}
ns.Scheduler = { Every = function() return 1 end, Unregister = function() end }
ns.EventBus = { Register = function() end }
ns.PRINT = function(_, msg) printed[#printed + 1] = tostring(msg) end
ns.Print = ns.PRINT
ns.DB = function() return {} end
ns.GetModule = function() return nil end
ns.Register = function(_, name, module) ns[name] = module; ns.MinimapDrawer = module end

local function Load()
    local chunk = assert(loadfile("Modules/Minimap/Drawer.lua"))
    chunk("MonetUI", ns)
    return ns.MinimapDrawer
end

local M = Load()

local function Text()
    return table.concat(printed, "\n")
end

local function Run(sub)
    printed = {}
    M:HandleCommand(sub)
    return Text()
end

-- ---------------------------------------------------------------------------
-- 1) scan：该收的都在、该排的都排
-- ---------------------------------------------------------------------------

local scan = Run("scan")
check("小地图直接子框的按钮收到", scan:find("QuestieMinimapButton", 1, true) ~= nil)
check("容器里两层的 Frame+OnMouseUp 收到", scan:find("PolestarButton", 1, true) ~= nil)
check("挂在 UIParent 上、锚点指向小地图的收到", scan:find("DungeonMasterButton", 1, true) ~= nil)
check("LibDBIcon 那批不重复收", scan:find("LibDBIcon10_", 1, true) == nil)
check("暴雪区域文字不收", scan:find("MinimapZoneText", 1, true) == nil)
check("排队状态按钮不收", scan:find("QueueStatusButton", 1, true) == nil)
check("我们自己的不收", scan:find("MonetUIThing", 1, true) == nil)
check("超大面板不收", scan:find("SomeBigPanel", 1, true) == nil)
check("没有贴图的不收", scan:find("NoTextureButton", 1, true) == nil)
check("暴雪无名子件（挂在 IndicatorFrame 下）不收", scan:find("IndicatorFrame 的按钮", 1, true) == nil)
check("fileID 图标的素材被认出来", scan:find("WoWBridgeMinimapButton", 1, true) ~= nil
    and scan:find("有（fileID）", 1, true) ~= nil, scan)
check("atlas 图标的素材被认出来", scan:find("HomePortalButton", 1, true) ~= nil
    and scan:find("有（atlas）", 1, true) ~= nil, scan)
check("图标画在子框纹理上的也收到", scan:find("BagSyncButton", 1, true) ~= nil, scan)

-- ---------------------------------------------------------------------------
-- 1b) 画到我们自己的纹理上：不许退回问号
-- ---------------------------------------------------------------------------

local beforeShow = #allFrames
M:Show()
local fallback, gotFileId, gotAtlas = 0, false, false
for i = beforeShow + 1, #allFrames do
    local f = allFrames[i]
    if f._type == "Texture" then
        if f._texture == "Interface\\Icons\\INV_Misc_QuestionMark" then fallback = fallback + 1 end
        if f._texture == 134400 then gotFileId = true end
        if f._atlas == "poi-portal" then gotAtlas = true end
    end
end
check("抽屉里没有一颗退回问号", fallback == 0, fallback)
check("fileID 图标真的画上去了", gotFileId)
check("atlas 图标真的画上去了", gotAtlas)
M:Hide()

-- ---------------------------------------------------------------------------
-- 2) deep：压 alpha + 关鼠标（真框不搬）
-- ---------------------------------------------------------------------------

Run("deep")
check("收进来的被压成 alpha 0", questie:GetAlpha() == 0 and polestar:GetAlpha() == 0 and anchored:GetAlpha() == 0)
check("鼠标命中被关掉", questie:IsMouseEnabled() == false and anchored:IsMouseEnabled() == false)
check("暴雪框没被动", zoneText:GetAlpha() == 1 and queue:GetAlpha() == 1)
check("我们自己的框没被动", ours:GetAlpha() == 1)
check("大面板没被动", bigPanel:GetAlpha() == 1)

-- ---------------------------------------------------------------------------
-- 3) miss：没有"疑似漏收"
-- ---------------------------------------------------------------------------

local miss = Run("miss")
check("miss 不把真图标列成疑似漏收", miss:find("✗ Questie", 1, true) == nil and miss:find("✗ Polestar", 1, true) == nil and miss:find("✗ DungeonMaster", 1, true) == nil, miss)
check("超大面板只出现在已排除清单里", miss:find("SomeBigPanel", 1, true) ~= nil)

-- ---------------------------------------------------------------------------
-- 4) click 转调：Frame 型图标走它自己的 OnMouseUp
-- ---------------------------------------------------------------------------

printed = {}
local okClick = pcall(M.HandleCommand, M, "click 1")
check("click 第 1 条不抛错", okClick)
-- `Button` 走 C 侧 Click（桩里记在 clicked），`Frame` 走它自己的脚本槽（记在 triggered）。
-- 第 1 条按标签排序不一定是哪一颗，所以对所有候选求和。
local anyTriggered = 0
for i = 1, #allFrames do
    local f = allFrames[i]
    anyTriggered = anyTriggered + (f.triggered or 0) + (f.clicked or 0)
end
check("click 真的转调到了图标本身", anyTriggered > 0, anyTriggered)

-- ---------------------------------------------------------------------------
-- 5) 误收防线与问号兜底（2026-12-26 报障「混进非插件图标 + 插件图标多是问号」）
-- ---------------------------------------------------------------------------

check("暴雪深层无名子件不收", scan:find("deepB 的按钮", 1, true) == nil)
check("暴雪小地图装饰贴图不收", scan:find("SomeCompassDecor", 1, true) == nil)
check("只有 OnMouseDown 的控件不收", scan:find("MouseDownOnlyButton", 1, true) == nil)
check("8px / 64px 越界尺寸不收", scan:find("TinyButton", 1, true) == nil
    and scan:find("WideButton", 1, true) == nil)
check("锚点指向小地图但飘远的不收", scan:find("FarAnchoredButton", 1, true) == nil)
check("误收的暴雪件没被压掉", deepBlizz:GetAlpha() == 1 and compassDecor:GetAlpha() == 1
    and downOnly:GetAlpha() == 1 and farAnchored:GetAlpha() == 1)

-- 行按钮是复用的，第二次 Show 不会新建纹理：先清零再扫全部，才能读到本次写入。
local function resetTextures()
    for i = 1, #allFrames do
        local f = allFrames[i]
        if f._type == "Texture" then f._texture, f._atlas, f._color = nil, nil, nil end
    end
end
resetTextures()
M:Show()
local gotRealAfterQuestion, questionFallback = false, 0
for i = 1, #allFrames do
    local f = allFrames[i]
    if f._type == "Texture" then
        if f._texture == "Interface\\AddOns\\Real\\icon" then gotRealAfterQuestion = true end
        if f._texture == "Interface\\Icons\\INV_Misc_QuestionMark" then questionFallback = questionFallback + 1 end
    end
end
check("问号占位纹理之后能取到真图标", gotRealAfterQuestion)
check("这一轮没有退回问号", questionFallback == 0, questionFallback)
M:Hide()

-- 隔间条目没有有效 icon 时，画主题色占位块而不是问号
local compartment = NewFrame("AddonCompartmentFrame", MinimapCluster, { w = 32, h = 32 })
compartment.registeredAddons = {
    { text = "NoIconAddon", icon = nil, func = function() end },
}
_G.AddonCompartmentFrame = compartment
M:SetEnabled(true)
resetTextures()
M:Show()
local placeholder, question3 = false, 0
for i = 1, #allFrames do
    local f = allFrames[i]
    if f._type == "Texture" then
        if f._color then placeholder = true end
        if f._texture == "Interface\\Icons\\INV_Misc_QuestionMark" then question3 = question3 + 1 end
    end
end
check("无素材隔间条目画占位块而非问号", placeholder and question3 == 0, question3)
M:Hide()
_G.AddonCompartmentFrame = nil

-- ---------------------------------------------------------------------------
-- 6) 1.60 实机二次判例（2026-12-26 截图）：模板底图是数字 fileID，不是路径
-- ---------------------------------------------------------------------------

local function AddRegion(frame, asset, w, h, kind)
    local tex = frame:CreateTexture()
    tex._w, tex._h = w, h
    if kind == "atlas" then tex:SetAtlas(asset) else tex:SetTexture(asset) end
    frame._regions[#frame._regions + 1] = tex
    return tex
end

-- 暴雪 MinimapButton 模板：第一张是圆形底图 136467，第二张才是插件真图标，
-- 末张是 WHITE8X8 画的 1px 发丝线。老判据只取第一张 ⇒ 抽屉里全是白块/黑块。
local fidBtn = NewFrame("FileIdTplButton", Minimap, { w = 32, h = 32, type = "Button" })
fidBtn:SetScript("OnClick", function() end)
AddRegion(fidBtn, 136467, 32, 32)
AddRegion(fidBtn, -4427, 24, 24)
AddRegion(fidBtn, 130871, 20, 1)

-- 暴雪小地图放大按钮：atlas 名带 UI-HUD-Minimap 前缀，不该被当插件收进来
local zoomBtn = NewFrame("UIHudZoomButton", Minimap, { w = 17, h = 17, type = "Button" })
zoomBtn:SetScript("OnClick", function() end)
AddRegion(zoomBtn, "UI-HUD-Minimap-Zoom-In", 17, 17, "atlas")

M:SetEnabled(true)
local scan6 = Run("scan")
local fidLine = ""
for line in (scan6 .. "\n"):gmatch("([^\n]*)\n") do
    if line:find("FileIdTplButton", 1, true) then fidLine = line end
end
check("模板 fileID 底图之后能取到真图标", fidLine:find("图标=有（fileID）·自身", 1, true) ~= nil, fidLine)
check("UI-HUD-Minimap atlas 不算插件图标", scan6:find("UIHudZoomButton", 1, true) == nil)
-- 这里不能 resetTextures()：它会连夹具按钮自己的图标纹理一起清掉，散落扫描就认不出图标了
M:Show()
local drewTrueIcon, drewBlizzardId = false, false
for i = 1, #allFrames do
    local f = allFrames[i]
    if f.entry and f.icon then
        if f.icon._texture == -4427 then drewTrueIcon = true end
        if f.icon._texture == 136467 or f.icon._texture == 130871 then drewBlizzardId = true end
    end
end
check("抽屉画的是真图标而不是模板底图", drewTrueIcon and not drewBlizzardId,
    "trueIcon=" .. tostring(drewTrueIcon) .. " blizzard=" .. tostring(drewBlizzardId))
M:Hide()

-- ---------------------------------------------------------------------------
-- 7) 2026-12-27 实机判例：MinimapBackdrop.ExternalEventURLButton 误收 + 同插件双入口
-- ---------------------------------------------------------------------------

-- 暴雪 parentKey 按钮（无 name）：名字白名单全落空，且带一张非暴雪 fileID 的遮罩纹理，
-- 不按对象身份排除就会被 LabelOf 叫成「MinimapBackdrop 的按钮」收进来。
local eventBtn = NewFrame(nil, _G.MinimapBackdrop, { w = 32, h = 32, type = "Button" })
eventBtn:SetScript("OnClick", function() end)
AddRegion(eventBtn, 130924, 32, 32)
AddRegion(eventBtn, "UI-HUD-Minimap-Frame-Cycle", 42, 42, "atlas")
_G.MinimapBackdrop.ExternalEventURLButton = eventBtn

local scan7 = Run("scan")
check("MinimapBackdrop.ExternalEventURLButton 不收", scan7:find("MinimapBackdrop 的按钮", 1, true) == nil)

-- 同插件双入口：隔间「去迷雾」+ 散落 QuMiWuMinimapButton 合并成一列；隔间颜色码剥离。
local qmwBtn = NewFrame("QuMiWuMinimapButton", Minimap, { w = 31, h = 31, type = "Button" })
qmwBtn:SetScript("OnClick", function() end)
AddRegion(qmwBtn, "Interface\\Icons\\INV_Misc_QuestionMark_Test", 28, 28)
_G.C_AddOns = {
    GetNumAddOns = function() return 1 end,
    GetAddOnName = function() return "QuMiWu" end,
    IsAddOnLoaded = function() return true end,
    GetAddOnTitle = function() return "去迷雾" end,
    GetAddOnMetadata = function() return "QuMiWu" end,
}
_G.AddonCompartmentFrame = {
    registeredAddons = {
        { text = "去迷雾", icon = nil, func = function() end },
        { text = "|cffe6b85cOpen|rMap", icon = "OpenMapIcon", func = function() end },
    },
}
-- 重新加载文件，让 pluginIndex 在新沙盒下按 C_AddOns 建索引
local M7 = Load()
M7:SetEnabled(true)
M7:Show()
local labels, qmwCount, openMapName = {}, 0, nil
for i = 1, #allFrames do
    if allFrames[i].entry then
        local lb = tostring(allFrames[i].entry.label)
        labels[#labels + 1] = lb
        if lb == "去迷雾" then qmwCount = qmwCount + 1 end
        if lb:find("OpenMap", 1, true) then openMapName = lb end
    end
end
check("QuMiWu 隔间与散落按钮合并成一列", qmwCount == 1, table.concat(labels, ", "))
check("隔间标签颜色码剥离", openMapName == "OpenMap", tostring(openMapName))
check("暴雪无名按钮不被压 alpha", (eventBtn._alpha or 1) > 0, tostring(eventBtn._alpha))
M7:Hide()

print(string.format("\n  %d 通过 / %d 失败", passed, failed))
os.exit(failed == 0 and 0 or 1)


