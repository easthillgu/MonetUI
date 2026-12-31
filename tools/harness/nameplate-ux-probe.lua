-- tools/harness/nameplate-ux-probe.lua
-- 离线行为探针（不启动游戏、不碰真实客户端状态）：
--   1. 点击框几何（bar/name/full、barOffsetY、非负内缩、命中矩形精确还原）与受限排队 / 关闭还原 insets
--   2. 过滤逻辑（minus 与小动物解耦、ID/中文名 critter 识别、中立可攻击归 enemy）
--   3. 布局与显示逻辑（友方纯名切换、光环容器保持 Show 的幂等开关、目标三角独立于仇恨色、
--      目标整数像素放大 + SetScale(1)、百分比内/外置、名字颜色三模式、外置施法图标、堆叠碰撞框）
--   4. 单位框 target 级别标签（普通/精英/稀有/稀有精英/worldboss/elite+骷髅首领）与先写后量宽避让
-- Run: lua tools/harness/nameplate-ux-probe.lua .

local root = (arg and arg[1]) or "."
local passed, failed = 0, 0
local unpack = table.unpack or unpack

local function check(name, cond, detail)
    if cond then
        passed = passed + 1
        print("PASS " .. name)
    else
        failed = failed + 1
        print("FAIL " .. name .. (detail ~= nil and (" -> " .. tostring(detail)) or ""))
    end
end

local function near(a, b, eps) return type(a) == "number" and math.abs(a - b) <= (eps or 1e-6) end

local W = {}
local newWidget

local function MeasureText(t, size)
    if type(t) ~= "string" then return 0 end
    size = size or 10
    local w, i, n = 0, 1, #t
    while i <= n do
        local b = string.byte(t, i)
        if b < 128 then w = w + size * 0.58; i = i + 1
        elseif b < 0xE0 then w = w + size * 0.62; i = i + 2
        elseif b < 0xF0 then w = w + size; i = i + 3
        else w = w + size; i = i + 4 end
    end
    return w
end

function W.GetObjectType(self) return self._kind end
function W.SetSize(self, w, h) self._w, self._h = w, h end
function W.SetWidth(self, w) self._w = w end
function W.SetHeight(self, h) self._h = h end
function W.GetWidth(self) return self._w end
function W.GetHeight(self) return self._h end
function W.ClearAllPoints(self) self._points = {} end
function W.SetAllPoints(self, rel) self._allPoints = rel end
function W.SetPoint(self, pt, a, b, c, d)
    if type(a) == "number" and b == nil and c == nil and d == nil then
        c, b, a = a, pt, self._parent
    end
    self._points[#self._points + 1] = {
        pt = pt, rel = a or self._parent, relPt = b or pt, x = c or 0, y = d or 0,
    }
end
function W.GetPoint(self, idx)
    local p = self._points[idx or 1]
    if not p then return nil end
    return p.pt, p.rel, p.relPt, p.x, p.y
end
function W.GetNumPoints(self) return #self._points end
function W.Show(self) self._shown = true end
function W.Hide(self) self._shown = false end
function W.SetShown(self, v) self._shown = not not v end
function W.IsShown(self) return self._shown == true end
function W.IsVisible(self) return self._shown == true end
function W.SetAlpha(self, a) self._alpha = a end
function W.GetAlpha(self) return self._alpha or 1 end
function W.SetIgnoreParentAlpha(self, v) self._ignoreParentAlpha = not not v end
function W.GetIgnoreParentAlpha(self) return self._ignoreParentAlpha == true end
function W.SetScale(self, s) self._scale = s end
function W.GetScale(self) return self._scale or 1 end
function W.SetFrameLevel(self, l) self._level = l end
function W.GetFrameLevel(self) return self._level or 5 end
function W.SetFrameStrata(self, s) self._strata = s end
function W.SetScript(self, k, fn) self._scripts[k] = fn end
function W.GetScript(self, k) return self._scripts[k] end
function W.HookScript() end
function W.RegisterUnitEvent() end
function W.RegisterEvent() end
function W.UnregisterEvent() end
function W.UnregisterAllEvents() end
function W.EnableMouse() end
function W.SetMouseClickEnabled() end
function W.EnableKeyboard() end
function W.CreateTexture(self)
    local t = newWidget("Texture", self)
    self._regions[#self._regions + 1] = t
    return t
end
function W.CreateFontString(self)
    local fs = newWidget("FontString", self)
    fs._size = 10
    fs._tcolor = { 1, 1, 1, 1 }
    fs._strWidth = 0
    self._regions[#self._regions + 1] = fs
    return fs
end
function W.GetChildren(self) return unpack(self._children) end
function W.GetRegions(self) return unpack(self._regions) end
function W.SetStatusBarTexture(self, tex) self._barTex = tex end
function W.SetStatusBarColor(self, r, g, b) self._barColor = { r, g, b } end
function W.SetMinMaxValues(self, mn, mx) self._min, self._max = mn, mx end
function W.SetValue(self, v) self._value = v end
function W.GetValue(self) return self._value or 0 end
function W.SetStatusBarDesaturated(self, d) self._desat = d end
function W.SetTimerDuration(self, d) self._timerDur = d end
function W.SetTexture(self, t) self._texture = t end
function W.SetColorTexture(self, r, g, b, a) self._colorTex = { r, g, b, a or 1 } end
function W.SetVertexColor(self, r, g, b, a) self._vc = { r, g, b, a or 1 } end
function W.SetTexCoord(self, a, b, c, d) self._texCoord = { a, b, c, d } end
function W.SetText(self, t) self._text = t; self._strWidth = MeasureText(t, self._size); self._w = self._strWidth end
function W.GetText(self) return self._text end
function W.GetStringWidth(self) return self._strWidth or MeasureText(self._text, self._size) end
function W.SetFormattedText(self, fmt, ...) self:SetText(string.format(fmt, ...)) end
function W.SetTextToFit(self, t) self:SetText(t) end
function W.SetFont(self, path, size) if size then self._size = size end end
function W.GetFont(self) return "MockFont", self._size end
function W.SetJustifyH(self, j) self._justify = j end
function W.SetTextColor(self, r, g, b, a)
    if type(r) == "table" and r.r then r, g, b, a = r.r, r.g, r.b, r.a end
    self._tcolor = { r, g, b, a or 1 }
end
function W.GetTextColor(self)
    local c = self._tcolor or { 1, 1, 1, 1 }
    return c[1], c[2], c[3], c[4]
end
function W.SetEnabled(self, v) self._enabled = not not v; return true end
function W.IsEnabled(self) return self._enabled ~= false end
function W.SetUnit(self, u) self._boundUnit = u end
function W.UpdateAllAuras(self) self._auraUpdates = (self._auraUpdates or 0) + 1 end
function W.AddAuraGroup(self, name, filter) self._auraGroup = { name = name, filter = filter }; return true end
function W.SetStackingBoundsFrame(self, f) self._stackingFrame = f; return true end
function W.SetAttribute(self, k, v) self._attrs[k] = v end
function W.GetAttribute(self, k) return self._attrs[k] end

newWidget = function(kind, parent, w, h)
    local obj = {
        _kind = kind, _parent = parent, _w = w or 0, _h = h or 0,
        _shown = true, _alpha = 1, _points = {}, _children = {}, _regions = {},
        _scripts = {}, _attrs = {},
    }
    setmetatable(obj, {
        __index = function(t, k)
            local m = W[k]
            if m then return m end
            if type(k) == "string" and k:sub(1, 1):match("^%u$") then
                local stub = function() return true end
                rawset(t, k, stub)
                return stub
            end
            return nil
        end,
    })
    return obj
end

-- ============================================================================
-- 环境状态与命名空间 mock
-- ============================================================================
local stored = {}
local cvars = {
    nameplateShowEnemyNameplates = "1", nameplateShowFriendlyPlayerNameplates = "1",
    nameplateShowFriendlyNPCs = "0", nameplateShowEnemyMinus = "0",
    nameplateMaxDistance = "41", nameplateOverlapV = "1.1",
    nameplateOtherTopInset = "0.1", nameplateOtherBottomInset = "0.08",
    clampTargetNameplateToScreen = "1", nameplateMinAlpha = "0.5",
}
local secureCVars = { nameplateMaxDistance = true, nameplateShowEnemyMinus = true }
local plateState = {
    savedEnemy = { 1, 2, 3, 4 }, savedFriendly = { 5, 6, 7, 8 },
    enemy = { 1, 2, 3, 4 }, friendly = { 5, 6, 7, 8 },
    size = { 160, 28 },
}
local restricted = false
local uiparent = newWidget("Frame", nil, 1920, 1080)
local baseByUnit = {}
local unitData = {}
local currentTarget = "nameplate1"
local focusUnit = nil
local castByUnit = {}
local clock = 1000
local registered = {}
local eventHandlers = {}

local CLASS_COLORS = {
    WARRIOR = { 0.78, 0.61, 0.43 }, MAGE = { 0.25, 0.78, 0.92 },
    PALADIN = { 0.96, 0.55, 0.73 },
}
local FACTION = {
    [1] = { r = 0.8, g = 0.1, b = 0.1 }, [2] = { r = 0.8, g = 0.1, b = 0.1 },
    [3] = { r = 0.8, g = 0.15, b = 0.15 }, [4] = { r = 0.9, g = 0.7, b = 0.2 },
    [5] = { r = 0.2, g = 0.85, b = 0.3 }, [6] = { r = 0.15, g = 0.75, b = 0.25 },
    [7] = { r = 0.1, g = 0.6, b = 0.2 },
}

local function defaultUnit(token, opts)
    local u = {
        exists = true, isPlayer = false, friend = false, attack = true, playerControlled = false,
        classification = "normal", level = 60, creature = "Beast", creatureID = 1,
        tapDenied = false, reaction = 3, health = 80000, healthMax = 100000, connected = true, dead = false,
        classFile = nil, name = "测试单位", selection = { 0.85, 0.2, 0.2 },
    }
    if opts then for k, v in pairs(opts) do u[k] = v end end
    unitData[token] = u
    if not baseByUnit[token] then
        local base = newWidget("Frame", uiparent, 160, 28)
        local uf = newWidget("Frame", base, 150, 26)
        uf._ignoreParentAlpha = true
        local innerTex = uf:CreateTexture()
        innerTex:SetColorTexture(0.5, 0.2, 0.2, 1)
        base.UnitFrame = uf
        base._children[1] = uf
        baseByUnit[token] = base
    end
    return u
end

local function U(token) return unitData[token] or defaultUnit(token) end
local function UIP() return uiparent end

local Widget = {}
Widget.BORDER = 1
Widget.TEXT_GAP = 3
function Widget:CreateFrame(name, parent, w, h) return newWidget("Frame", parent or uiparent, w, h) end
function Widget:Theme(f, opts) f._themeOpts = opts or {}; return f end
function Widget:BorderColor(f, r, g, b, a) f._border = { r, g, b, a or 1 } end
function Widget:Bar(parent, w, h) return newWidget("StatusBar", parent, w, h) end
function Widget:LostBarBG(bar) return newWidget("Texture", bar, bar and bar._w or 120, bar and bar._h or 12) end
function Widget:BarWeave() end
function Widget:BarTicks() end
function Widget:Icon(parent, size) return newWidget("Texture", parent, size or 16, size or 16) end
function Widget:Font(parent, size, kind, colorKey, justify)
    local fs = newWidget("FontString", parent)
    fs._size = size or 10
    fs._tcolor = { 1, 1, 1, 1 }
    fs._justify = justify or "LEFT"
    fs._strWidth = 0
    return fs
end
function Widget:SetFont(fs, size) fs._size = size or fs._size end
function Widget:FitText(fs, text, maxW, baseSize)
    fs._size = baseSize or fs._size or 10
    fs:SetText(text)
    fs._fitMaxW = maxW
    if maxW and maxW > 0 and fs._strWidth > maxW then
        fs._size = math.max(6, fs._size * maxW / fs._strWidth)
        fs._strWidth = MeasureText(text, fs._size)
    end
end
function Widget:Shape(tex, dir) tex._shape = dir end
function Widget:SyncBarFill(bar, h) if type(h) == "number" then bar._h = h end end
function Widget:PaletteColor(key)
    if key == "cast" or key == "castBar" then return 0.95, 0.55, 0.15 end
    return 0.2, 0.75, 0.4
end
function Widget:HoverWatch() end
function Widget:PollWatch() end
function Widget:ChildrenOf(frame) if not frame then return false end; return true, frame._children or {} end
function Widget:RegionsOf(frame) if not frame then return false end; return true, frame._regions or {} end

local Color = {}
function Color:ClassColor(file) local c = CLASS_COLORS[file]; return c and c[1], c and c[2], c and c[3] end
function Color:GetBorder() return 0.35, 0.38, 0.45 end
function Color:GetNeutral() return 0.75, 0.78, 0.82 end
function Color:GetHighlight() return 1, 0.82, 0.28 end
function Color:GetEdge() return 0.5, 0.52, 0.56 end
function Color:GetResource() return 0.25, 0.5, 0.95 end

local Media = {}
function Media:Mult() return 1 end
function Media:SnapSize(s) return math.floor((s or 10) + 0.5) end
function Media:SnapUnit(u) return u or 1 end
function Media:Texture() return "Interface\\Buttons\\WHITE8X8" end
Media.fontFlags = "OUTLINE"

local Secrets = {}
function Secrets.IsSecret(v) return type(v) == "table" and v.__secret == true end
function Secrets.Bool(v, fallback) if Secrets.IsSecret(v) or v == nil then return fallback end; return not not v end
function Secrets.Number(v, fallback) if Secrets.IsSecret(v) or type(v) ~= "number" then return fallback end; return v end
Secrets.SMOOTH = {}
function Secrets.SetBar(bar, hp, mx) bar:SetMinMaxValues(0, mx or 1); bar:SetValue(hp or 0) end
function Secrets.FormatHealthPercent(fs, unit, hp, mx)
    if type(hp) == "number" and type(mx) == "number" and mx > 0 then
        fs:SetText(string.format("%.0f%%", hp / mx * 100)); return true
    end
    return false
end

local markStore = setmetatable({}, { __mode = "k" })

local baseDefaults = {
    showEnemy = true, showFriendly = true, showNPC = false, showMinor = true, showTotems = true,
    showSelf = false, hideCritters = true, hideDead = true, friendlyNameOnly = true,
    showName = true, showLevel = true, showPercent = true, showAbsorbs = true, showRaidIcon = true,
    showCast = true, showAuras = false, classColor = false, showThreat = true, tankMode = false,
    highlightTarget = true, highlightMouseover = false, highlightFocus = false, smooth = false,
    width = 120, height = 12, castHeight = 12, nameSize = 10, nameLength = 16, viewDistance = 40,
}
local initialDefaults = {}
for k, v in pairs(baseDefaults) do initialDefaults[k] = v end

local ns = {
    DEFAULTS = { nameplates = initialDefaults },
    Media = Media, Color = Color, Widget = Widget, Secrets = Secrets,
    Skin = { CropIcon = function() end, Verify = function() return {}, 0 end },
    Auras = { Filter = function() return "HARMFUL|PLAYER" end },
    Compat = {},
    EventBus = { Register = function(self, ev, fn) eventHandlers[ev] = fn end },
    Scheduler = { EveryFrame = function() return {} end, Unregister = function() end,
        Profile = function(self, _, _, fn) return fn end,
        Coalesce = function(self, fn, obj) if type(fn) == "function" then fn(obj) end end },
}
function ns:Register(name, mod) registered[name] = mod end
function ns:DB() return { nameplates = stored } end
function ns:Setting(scope, key)
    local v = stored[key]
    if v ~= nil then return v end
    return (self.DEFAULTS[scope] or {})[key]
end
function ns:InCombat() return restricted end
function ns:IsRestricted() return restricted end
function ns:IsModuleEnabled() return true end
function ns:Mark(o, k, v) markStore[o] = markStore[o] or {}; markStore[o][k] = v end
function ns:Marked(o, k) return markStore[o] and markStore[o][k] end
function ns:NewFrameData() local t = setmetatable({}, { __mode = "k" }); return t, function(f) t[f] = t[f] or {}; return t[f] end end
function ns:Print(...) end
function ns:AfterCombat(key, fn) if not restricted then fn() end end

function ns.Compat:ReadCVar(name) return cvars[name] end
function ns.Compat:EnsureAddOnLoaded() return true end
function ns.Compat:CastInfo(unit)
    local c = castByUnit[unit]
    if not c then return nil end
    return c.name, c.icon, c.startMS, c.endMS, c.notInterruptible
end
function ns.Compat:SetRaidTargetIcon(tex, unit) tex._raidUnit = unit end
function ns.Compat:CallOneOf(obj, a, b, ...)
    local f = (type(obj) == "table") and (obj[a] or obj[b]) or nil
    if type(f) == "function" then return f(obj, ...) end
    return false
end

local timerQueue = {}
local mathEnv = setmetatable({ round = function(v, d) local m = 10 ^ (d or 0); return math.floor(v * m + 0.5) / m end },
    { __index = math })

local env = {
    ns = ns,
    math = mathEnv,
    UIParent = uiparent,
    CreateColor = function(r, g, b) return { r = r, g = g, b = b, GetRGB = function(self) return self.r, self.g, self.b end } end,
    CreateFrame = function(frameType, name, parent, template)
        local kind = frameType or "Frame"
        local f = newWidget(kind, parent, 0, 0)
        if f._w == 0 then f._w, f._h = 100, 20 end
        return f
    end,
    C_Timer = { After = function(_, fn) timerQueue[#timerQueue + 1] = fn end },
    C_CurveUtil = { CreateColorCurve = function() return { SetType = function() end, AddPoint = function() end } end },
    C_CVar = {
        GetCVarInfo = function(name)
            local v = cvars[name] or ""
            return v, v, true, false, false, not not secureCVars[name], false
        end,
        SetCVar = function(name, value)
            if secureCVars[name] then return nil end
            cvars[name] = tostring(value)
        end,
    },
    C_NamePlate = {
        GetNamePlateForUnit = function(unit) if not unitData[unit] then defaultUnit(unit) end; return baseByUnit[unit] end,
        GetNamePlateSize = function() return plateState.size[1], plateState.size[2] end,
        SetNamePlateSize = function(w, h) plateState.size = { w, h } end,
    },
    C_NamePlateManager = {
        -- 官方顺序：left, right, top, bottom（arr 内下标即 1=l, 2=r, 3=top, 4=bottom）
        GetNamePlateHitTestInsets = function(t)
            local arr = (t == 0) and plateState.friendly or plateState.enemy
            return arr[1], arr[2], arr[3], arr[4]
        end,
        SetNamePlateHitTestInsets = function(t, l, r, tp, b)
            local arr = (t == 0) and plateState.friendly or plateState.enemy
            arr[1], arr[2], arr[3], arr[4] = l, r, tp, b
        end,
    },
    C_CreatureInfo = {
        GetCreatureTypeIDs = function() return { 1, 8 } end,
        GetCreatureTypeInfo = function(id) return { name = (id == 8 and "小动物" or "野兽") } end,
    },
    Enum = { NamePlateType = { Friendly = 0, Enemy = 1 }, LuaCurveType = { Linear = 1 } },
    FACTION_BAR_COLORS = FACTION,
    GetTime = function() return clock end,
    UnitExists = function(u) return U(u).exists end,
    UnitName = function(u) return U(u).name end,
    UnitIsDeadOrGhost = function(u) return U(u).dead end,
    UnitIsConnected = function(u) return U(u).connected end,
    UnitIsFriend = function(_, u) return U(u).friend end,
    UnitIsPlayer = function(u) return U(u).isPlayer end,
    UnitPlayerControlled = function(u) return U(u).playerControlled end,
    UnitCanAttack = function(_, u) return U(u).attack end,
    UnitClassification = function(u) return U(u).classification end,
    UnitCreatureType = function(u) local d = U(u); return d.creature, d.creatureID end,
    UnitLevel = function(u) return U(u).level end,
    UnitReaction = function(_, u) return U(u).reaction end,
    UnitClass = function(u) local c = U(u).classFile or "WARRIOR"; return "战士", c end,
    UnitClassBase = function(u) return U(u).classFile or "WARRIOR" end,
    UnitSelectionColor = function(u) local s = U(u).selection; return s[1], s[2], s[3] end,
    UnitIsTapDenied = function(u) return U(u).tapDenied end,
    UnitThreatSituation = function() return 3 end,
    UnitThreatPercentageOfLead = function() return 0 end,
    UnitHealth = function(u) return U(u).health end,
    UnitHealthMax = function(u) return U(u).healthMax end,
    UnitHealthPercent = function() return { GetRGB = function() return 0.88, 0.42, 0.19 end } end,
    UnitGetTotalAbsorbs = function() return 0 end,
    UnitIsUnit = function(a, b) return (b == "target" and a == currentTarget) or (b == "focus" and focusUnit == a) end,
    GetLocale = function() return "zhCN" end,
}
env._G = env
setmetatable(env, { __index = _G })

-- ============================================================================
-- 加载并运行 Nameplates.lua
-- ============================================================================
local chunk = assert(loadfile(root .. "/Modules/Nameplates/Nameplates.lua", "t", env))
local okRun, runErr = pcall(chunk, "MonetUI", ns)
check("加载 Nameplates.lua（文件作用域与 NAMEPLATE_DEFAULTS 合并无报错）", okRun, runErr)
if not okRun then os.exit(1) end

local M = registered.Nameplates
M.active = true
M.plates = M.plates or {}
M:RegisterEvents()

-- 1. 默认键补齐
check("新默认键在缺失 Core 新条目时仍自补齐进 ns.DEFAULTS.nameplates",
    M.Setting("hitboxMode") == "name" and M.Setting("targetScale") == 1.1
    and M.Setting("friendlyNameOnly") == true and M.Setting("nameColorMode") == "reaction"
    and M.Setting("percentPosition") == "outside")

-- 2. ComputeHitbox 几何
local function hitRect(outerW, outerH, l, r, t, b)
    return outerW - l - r, -outerH / 2 + b, outerH / 2 - t, l, r, t, b
end
stored.hitboxMode, stored.barOffsetY, stored.hitboxWidthScale, stored.hitboxPad = "bar", 0, 1, 2
local ow, oh, l, r, t, b, topY, botY = M.ComputeHitbox()
local rw, rb, rt = hitRect(ow, oh, l, r, t, b)
check("点击范围 bar 模式：不含名字与施法高度，上下精确对称且贴合血条",
    near(rt, topY) and near(rb, botY) and near(topY, 8) and near(botY, -8) and near(oh, 16))

stored.hitboxMode = "name"
ow, oh, l, r, t, b, topY, botY = M.ComputeHitbox()
rw, rb, rt = hitRect(ow, oh, l, r, t, b)
check("点击范围 name 模式：上沿覆盖名字行（21px），下沿只到血条下缘+留白（-8px）",
    near(topY, 21) and near(botY, -8) and near(rt, topY) and near(rb, botY))

stored.hitboxMode = "full"
ow, oh, l, r, t, b, topY, botY = M.ComputeHitbox()
check("点击范围 full 模式：下沿覆盖施法条（-24px）", near(botY, -24), botY)

stored.hitboxMode, stored.barOffsetY = "bar", 10
ow, oh, l, r, t, b, topY, botY = M.ComputeHitbox()
rw, rb, rt = hitRect(ow, oh, l, r, t, b)
check("barOffsetY=10 时点击框整体随血条平移且不失真",
    near(topY, 18) and near(botY, 2) and near(rt, topY) and near(rb, botY))

stored.barOffsetY = 0
stored.hitboxMode, stored.hitboxWidthScale = "name", 0.85
ow, oh, l, r, t, b = M.ComputeHitbox()
local _, _, _, l0 = hitRect(ow, oh, l, r, t, b)
check("点击框宽 85% 时对称内缩为非负数", l >= 0 and r >= 0 and l == r and ow >= 120 * 0.85 - 0.5, tostring(l))
stored.hitboxWidthScale, stored.hitboxMode, stored.hitboxPad = 1, "name", 2
ow, oh, l, r, t, b = M.ComputeHitbox()

-- 3. ApplyPlateSize / 受限排队 / 关闭还原
M:ApplyPlateSize()
check("开启自定义点击范围：按 ComputeHitbox 写外框与内缩（友方默认同敌方）",
    near(plateState.size[1], ow) and near(plateState.size[2], oh)
    and plateState.enemy[1] == l and plateState.enemy[2] == r and plateState.enemy[3] == t and plateState.enemy[4] == b
    and plateState.friendly[1] == l and plateState.friendly[3] == t,
    string.format("size=%s,%s want=%s,%s enemy=%s/%s/%s/%s want=%s/%s/%s/%s", plateState.size[1], plateState.size[2], ow, oh,
        plateState.enemy[1], plateState.enemy[2], plateState.enemy[3], plateState.enemy[4], l, r, t, b))

stored.friendlyClickThrough = true
M:ApplyPlateSize()
check("友方点击穿透开启：友方 insets 拉成 0 命中，敌方不受影响",
    plateState.friendly[1] == 10000 and plateState.enemy[1] == l)
stored.friendlyClickThrough = false

restricted = true
local beforeW = plateState.size[1]
stored.hitboxPad = 8
M:ApplyPlateSize()
check("受限窗口内 ApplyPlateSize 不直写受限 API", near(plateState.size[1], beforeW))
restricted = false
local ew, eh = M.ComputeHitbox()
if eventHandlers["PLAYER_REGEN_ENABLED"] then eventHandlers["PLAYER_REGEN_ENABLED"]() end
for i = 1, #timerQueue do local fn = timerQueue[i]; timerQueue[i] = nil; fn() end
check("脱战（PLAYER_REGEN_ENABLED）后补执行排队的点击范围更新", near(plateState.size[1], ew) and near(plateState.size[2], eh))

stored.forcePlateSize = false
M:ApplyPlateSize()
check("关闭自定义点击范围：还原首次保存的原生尺寸与敌方/友方原 insets",
    near(plateState.size[1], 160) and near(plateState.size[2], 28)
    and plateState.enemy[1] == 1 and plateState.enemy[4] == 4
    and plateState.friendly[1] == 5 and plateState.friendly[4] == 8)
stored.forcePlateSize = true
stored.hitboxPad = 2
M:ApplyPlateSize()

-- 4. 过滤逻辑
defaultUnit("u_minus", { classification = "minus", creature = "Humanoid", creatureID = 1 })
stored.showMinor, stored.hideCritters = false, false
check("showMinor=false 时代码层拦住 minus（即便客户端 CVar 是 secure 改不动）",
    M:ShouldShow("u_minus") == false and cvars.nameplateShowEnemyMinus == "0")
stored.showMinor, stored.hideCritters = true, true
check("showMinor=true 且 hideCritters=true 时普通 minus 小怪不被误过滤",
    M:ShouldShow("u_minus") == true)

defaultUnit("u_crit", { classification = "normal", creature = "小动物", creatureID = 8 })
check("hideCritters=true 时按官方生物类型 ID 识别并过滤小动物", M:ShouldShow("u_crit") == false)
defaultUnit("u_crit_cn", { classification = "normal", creature = "小动物" })
unitData.u_crit_cn.creatureID = nil
check("生物类型 ID 缺失时中文「小动物」名字兜底仍生效", M:ShouldShow("u_crit_cn") == false)
stored.hideCritters = false
check("关闭过滤小动物后正常显示小动物", M:ShouldShow("u_crit") == true)

defaultUnit("u_neutral_aggro", { friend = true, attack = true, isPlayer = false })
check("中立但可攻击的目标 Category 归 enemy 而不是 friendly/npc", M.Category("u_neutral_aggro") == "enemy")

-- 5. Build / Added / 纯名模式 / 光环幂等 / 目标三角与缩放 / 文字颜色与级别 / 施法条
stored.showAuras = true
stored.showMinor, stored.hideCritters = true, true
defaultUnit("nameplate1", { classification = "elite", level = 62, reaction = 3, name = "精英食人魔" })
defaultUnit("nameplate2", { friend = true, attack = false, isPlayer = true, classFile = "PALADIN", reaction = 5, name = "队友圣骑士" })

local pEnemy = M.Added("nameplate1")
local pFriendly = M.Added("nameplate2")
check("M.Added 返回自建姓名板并成功接管原生视觉", type(pEnemy) == "table" and pEnemy.blizzardHidden == true and pFriendly.blizzardHidden == true)

-- 光环容器保持 Show
local ac = pEnemy.auraContainer
check("开启减益光环后引擎容器已创建且 SetEnabled(true) + alpha=1 + Show",
    ac ~= nil and ac._enabled == true and near(ac._alpha, 1) and ac:IsShown())
if ac then
    stored.showAuras = false
    M:UpdateAll()
    local stillShownWhenOff = ac:IsShown() and near(ac._alpha, 0) and ac._enabled == false
    stored.showAuras = true
    M:UpdateAll()
    local restoredOn = ac._enabled == true and near(ac._alpha, 1) and ac:IsShown()
    check("关闭减益光环：容器 SetEnabled(false)+alpha=0 且保持 Show（不触发引擎停更）；重开即恢复",
        stillShownWhenOff and restoredOn)
else
    check("光环容器生命周期测试", false, "auraContainer 未创建")
end

-- 友方纯名模式
check("友方玩家默认进入纯名模式（藏血条/百分比/等级，边框透明）",
    pFriendly.nameOnly == true and not pFriendly.health:IsShown() and not pFriendly.percent:IsShown()
    and not pFriendly.level:IsShown() and pFriendly.name:IsShown(),
    string.format("nameOnly=%s hpShown=%s pctShown=%s lvShown=%s nameShown=%s cat=%s",
        tostring(pFriendly.nameOnly), tostring(pFriendly.health:IsShown()), tostring(pFriendly.percent:IsShown()),
        tostring(pFriendly.level:IsShown()), tostring(pFriendly.name:IsShown()), tostring(M.Category("nameplate2"))))

stored.friendlyNameOnly = false
M:Apply()
check("关闭友方纯名模式后血条恢复显示、边框恢复不透明",
    pFriendly.nameOnly == false and pFriendly.health:IsShown() and pFriendly._border and pFriendly._border[4] > 0)

stored.friendlyNameOnly = true
M:Apply()

-- 目标三角 + 像素放大 + 百分比位置 + 施法条图标外置
currentTarget = "nameplate1"
castByUnit.nameplate1 = { name = "火球术", icon = 135812, startMS = clock * 1000, endMS = (clock + 2) * 1000 }
M:Apply()

local pTarget = pEnemy
check("当前目标显示左右三角且箭头朝内（左 right、右 left），不受仇恨红边框影响",
    pTarget.targetLeft and pTarget.targetLeft:IsShown() and pTarget.targetLeft._shape == "right"
    and pTarget.targetRight and pTarget.targetRight:IsShown() and pTarget.targetRight._shape == "left")
check("目标放大按血条像素尺寸放大（1.1×120=132 barWidth）且字体层 SetScale(1)",
    near(pTarget.barWidth, 132, 0.51) and near(pTarget:GetScale(), 1),
    string.format("barWidth=%s scale=%s", tostring(pTarget.barWidth), tostring(pTarget:GetScale())))
check("目标同时带仇恨色/描边时三角仍在（语义不互相覆盖）", pTarget.targetLeft:IsShown())

stored.percentPosition = "outside"
M:Apply()
local lp = pTarget.percent._points[#pTarget.percent._points] or {}
check("百分比 outside：锚到血条右外侧（health 的 RIGHT）", lp.rel == pTarget.health and lp.pt == "LEFT" and lp.relPt == "RIGHT")

stored.percentPosition = "inside"
M:Apply()
local lp2 = pTarget.percent._points[#pTarget.percent._points] or {}
check("百分比 inside：锚到血条内右（health 的 RIGHT 内缩）", lp2.rel == pTarget.health and lp2.pt == "RIGHT")
stored.percentPosition = "outside"

-- 施法条与图标外置
check("施法中外置图标位于施法条左外侧且施法文字让开图标宽度",
    pTarget.cast:IsShown() and pTarget.cast.icon:IsShown()
    and (function() local q = pTarget.cast.icon._points[#pTarget.cast.icon._points] or {}; return q.pt == "RIGHT" and q.relPt == "LEFT" end)())
-- 把友方纯名牌设为目标再刷一次
currentTarget = "nameplate2"
M:UpdateAll()
check("纯名模式下目标三角不显示（防悬空箭头）", not pFriendly.targetLeft:IsShown(),
    string.format("nameOnly=%s shown=%s isTarget=%s", tostring(pFriendly.nameOnly), tostring(pFriendly.targetLeft:IsShown()), tostring(pFriendly.isTarget)))
currentTarget = "nameplate1"
-- 直接只触发 PLAYER_TARGET_CHANGED 回调（不走 M:UpdateAll），验证缩放变化重排后不丢施法条和缩字号排版
pTarget.cast:SetShown(false)
castByUnit.nameplate1 = { name = "火球术", icon = 135812, startMS = clock * 1000, endMS = (clock + 2) * 1000 }
eventHandlers["PLAYER_TARGET_CHANGED"]()
check("切目标仅走 PLAYER_TARGET_CHANGED 时：缩放变化重排后读条施法条仍显示且名字已重排",
    pTarget.cast:IsShown() and pTarget.name._fitMaxW ~= nil,
    string.format("castShown=%s fitMaxW=%s", tostring(pTarget.cast:IsShown()), tostring(pTarget.name._fitMaxW)))

-- 堆叠碰撞框
check("堆叠贴合开启时 SetStackingBoundsFrame 把我们的框设为碰撞框", pTarget.base._stackingFrame == pTarget)
stored.stackingFit = false
M:UpdateAll()
check("关闭堆叠贴合时立即解除 SetStackingBoundsFrame(nil)", pTarget.base._stackingFrame == nil)
stored.stackingFit = true

-- 级别与颜色
stored.nameColorMode, stored.classColor = "reaction", true
stored.showThreat = false
M:Apply()
local lv1 = pEnemy.level:GetText()
check("姓名板精英显示「62 精英」金色标签", lv1 == "62 精英" and near(pEnemy.levelR, 1) and near(pEnemy.levelG, 0.8),
    string.format("text=%s lvR=%s lvG=%s", tostring(lv1), tostring(pEnemy.levelR), tostring(pEnemy.levelG)))

defaultUnit("nameplate1", { classification = "elite", level = -1 })
M:UpdateAll()
check("副本首领 classification=elite 但骷髅级 level=-1 判为「?? 首领」", pEnemy.level:GetText() == "?? 首领", pEnemy.level:GetText())

defaultUnit("nameplate1", { classification = "worldboss", level = 63 })
M:UpdateAll()
check("worldboss 判为「63 首领」", pEnemy.level:GetText() == "63 首领")

defaultUnit("nameplate1", { classification = "rareelite", level = 61 })
M:UpdateAll()
check("稀有精英显示「61 稀有精英」琥珀色", pEnemy.level:GetText() == "61 稀有精英" and near(pEnemy.levelB, 0.22))

stored.nameColorMode = "white"
M:UpdateAll()
local r1, g1, b1 = pEnemy.name:GetTextColor()
check("名字颜色 white 模式输出纯白 (1,1,1)", r1 == 1 and g1 == 1 and b1 == 1)

stored.nameColorMode = "reaction"
stored.classColor = true
M:UpdateAll()
-- 职业色
defaultUnit("nameplate4", { isPlayer = true, friend = false, classFile = "MAGE", reaction = 3, classification = "normal" })
local pMage = M.Added("nameplate4")
local mr, mg, mb = pMage.name:GetTextColor()
check("名字颜色 reaction 模式对玩家使用职业色（法师蓝）", near(mr, CLASS_COLORS.MAGE[1], 0.01) and near(mb, CLASS_COLORS.MAGE[3], 0.01),
    string.format("rgb=%s,%s,%s classColor=%s nameColorMode=%s", tostring(mr), tostring(mg), tostring(mb), tostring(SettingProbe and 1 or stored.classColor), tostring(stored.nameColorMode)))

stored.nameColorMode = "health"
M:UpdateAll()
local hr, hg = pMage.name:GetTextColor()
check("名字颜色 health 模式走官方 UnitHealthPercent 颜色对象 (0.88, 0.42)",
    near(hr, 0.88, 0.01) and near(hg, 0.42, 0.01), tostring(hr))

stored.nameColorMode = "reaction"
stored.classColor = false
M.Removed("nameplate2")
check("单位离场 Removed：交还碰撞框、停掉光环容器引擎刷新且保持容器不销毁",
    pFriendly.base._stackingFrame == nil and pFriendly.auraContainer ~= nil and pFriendly.auraContainer._enabled == false)

-- ============================================================================
-- 第二部分：UnitFrames target 级别标签（隔离沙箱加载 + 直接取局部函数）
-- ============================================================================
local uStored = {}
local uFFD, uGetFFD
local uNs = {
    DEFAULTS = { unitFrames = { target = {} } },
    Secrets = Secrets, Color = Color, Widget = Widget, Media = Media,
    Math = { Clamp = function(v, a, b) return math.max(a, math.min(b, v)) end },
    EventBus = { Register = function() end },
    Compat = setmetatable({}, { __index = function() return function() end end }),
}
function uNs:DB() return { unitFrames = uStored } end
function uNs:Setting(_, k) return uStored[k] end
function uNs:Mark(o, k, v) self._m = self._m or setmetatable({}, { __mode = "k" }); self._m[o] = self._m[o] or {}; self._m[o][k] = v end
function uNs:Marked(o, k) return self._m and self._m[o] and self._m[o][k] end
function uNs:NewFrameData() uFFD = setmetatable({}, { __mode = "k" }); uGetFFD = function(f) uFFD[f] = uFFD[f] or {}; return uFFD[f] end; return uFFD, uGetFFD end
function uNs:Register() end
function uNs:RegisterEvent() end
function uNs:InCombat() return false end
function uNs:IsRestricted() return false end
function uNs:AfterCombat(_, fn) fn() end
function uNs:Print() end
function uNs:Schedule() end

local uEnv = { ns = uNs }
for k, v in pairs(env) do if k ~= "ns" and k ~= "_G" then uEnv[k] = v end end
uEnv._G = uEnv
setmetatable(uEnv, { __index = _G })

local ufModule
uNs.Register = function(self, name, m) if name == "UnitFrames" then ufModule = m end end

local ufChunk = assert(loadfile(root .. "/Modules/UnitFrames/UnitFrames.lua", "t", uEnv))
local okUf, errUf = pcall(ufChunk, "MonetUI", uNs)
check("加载 UnitFrames.lua（隔离沙箱）", okUf, errUf)

local UpdateNameFn, LevelTierForFn
if okUf then
    -- BFS 从 M 方法出发遍历闭包 upvalue（跳过 _ENV/ns/_G），按 upvalue 变量名定位局部函数
    local q, seenFn, seenTbl = {}, {}, {}
    for _, v in pairs(ufModule or {}) do if type(v) == "function" then q[#q + 1] = v end end
    local head, budget = 1, 0
    while head <= #q and budget < 20000 do
        local item = q[head]; head = head + 1; budget = budget + 1
        if type(item) == "function" and not seenFn[item] then
            seenFn[item] = true
            local i = 1
            while true do
                local name, val = debug.getupvalue(item, i)
                if not name then break end
                i = i + 1
                if name == "UpdateName" and type(val) == "function" then UpdateNameFn = val end
                if name == "LevelTierFor" and type(val) == "function" then LevelTierForFn = val end
                if type(val) == "function" and not seenFn[val] then
                    q[#q + 1] = val
                elseif type(val) == "table" and not seenTbl[val]
                    and name ~= "_ENV" and name ~= "ns" and name ~= "_G" and next(val) ~= nil then
                    local mt = getmetatable(val)
                    if not (type(mt) == "table" and mt.__metatable == "locked") then
                        seenTbl[val] = true
                        if #q < 4000 then
                            for _, tv in pairs(val) do
                                if type(tv) == "function" then q[#q + 1] = tv end
                            end
                        end
                    end
                end
            end
        end
        if UpdateNameFn and LevelTierForFn then break end
    end
end

check("从 UnitFrames 闭包中提取到 UpdateName 与 LevelTierFor", type(UpdateNameFn) == "function" and type(LevelTierForFn) == "function")

if type(UpdateNameFn) == "function" and type(LevelTierForFn) == "function" then
    -- 隔离副本里把 UpdateBarLook 换成空桩（只影响本测试 load 的 UnitFrames 闭包，不影响游戏代码）
    local i = 1
    while true do
        local name = debug.getupvalue(UpdateNameFn, i)
        if not name then break end
        if name == "UpdateBarLook" then debug.setupvalue(UpdateNameFn, i, function() end) end
        i = i + 1
    end

    defaultUnit("target", { isPlayer = false, classification = "normal", level = 60, classFile = nil })
    local uf = newWidget("Frame", uiparent, 170, 26)
    uf.unit = "target"
    uf.name = newWidget("FontString", uf); uf.name._size = 11
    uf.level = newWidget("FontString", uf); uf.level._size = 10
    uf.healthText = newWidget("FontString", uf); uf.healthText._size = 10; uf.healthText:SetText("80%")
    uNs:Mark(uf, "textSize", 11)

    local cases = {
        { cls = "normal",    lv = 60,  text = "lv60",    rgb = { 0.75, 0.78, 0.82 } },
        { cls = "elite",     lv = 62,  text = "lv62+",   rgb = { 1, 0.8, 0.24 } },
        { cls = "rare",      lv = 61,  text = "lv61R",   rgb = { 0.38, 0.78, 1 } },
        { cls = "rareelite", lv = 63,  text = "lv63+R",  rgb = { 1, 0.64, 0.22 } },
        { cls = "worldboss", lv = 63,  text = "lv63+B",  rgb = { 1, 0.32, 0.26 } },
        { cls = "elite",     lv = -1,  text = "lv??+B",  rgb = { 1, 0.32, 0.26 } },
    }
    local allFmtOK, allColorOK, allWidthOK = true, true, true
    local prevMaxW = nil
    local sawShrinkBackGrow = false
    for idx, c in ipairs(cases) do
        unitData.target = nil
        defaultUnit("target", { isPlayer = false, classification = c.cls, level = c.lv })
        UpdateNameFn(uf)
        if uf.level:GetText() ~= c.text then allFmtOK = false end
        local tc = uf.level._tcolor or {}
        if not (near(tc[1], c.rgb[1], 0.01) and near(tc[2], c.rgb[2], 0.01) and near(tc[3], c.rgb[3], 0.01)) then
            allColorOK = false
        end
        local levelW = uf.level:GetStringWidth()
        local healthW = uf.healthText:GetStringWidth()
        local expectMaxW = math.min(170 * 0.70, 170 - levelW - healthW - 6)
        if not near(uf.name._fitMaxW or -1, expectMaxW, 0.05) then allWidthOK = false end
        if idx == 4 then prevMaxW = uf.name._fitMaxW end -- 稀有精英（标签最宽）
        if idx == 5 and prevMaxW and uf.name._fitMaxW <= prevMaxW then sawShrinkBackGrow = false end
    end
    -- 再回到普通 Lv60，确认 label 变短后名字可用宽随之回升（证明不是拿旧宽缓存量宽）
    unitData.target = nil
    defaultUnit("target", { isPlayer = false, classification = "normal", level = 60 })
    UpdateNameFn(uf)
    if not (prevMaxW and uf.name._fitMaxW > prevMaxW + 5) then allWidthOK = false end

    check("单位框 target 六类级别标签文案全部正确（普通/精英/稀有/稀有精英/世界首领/骷髅首领）", allFmtOK)
    check("单位框 target 级别标签颜色按阶级区分（中性/金/蓝/琥珀/红）", allColorOK)
    check("单位框 target 名字避让宽度在标签写入后量宽，长标签缩短时可用宽立即回升", allWidthOK)
end

print(string.format("\nSummary: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
print("ALL PASS")
