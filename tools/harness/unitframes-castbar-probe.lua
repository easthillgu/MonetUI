-- tools/harness/unitframes-castbar-probe.lua
-- 加载真实 Modules/UnitFrames/CastBar.lua，验证 Andromeda 风格完整施法条与旧极简三角切换。
-- Run: lua.exe tools/harness/unitframes-castbar-probe.lua

local ROOT = arg[0]:gsub("tools[/\\]harness[/\\].*$", "")
if ROOT == "" then ROOT = "./" end
local SRC = ROOT .. "Modules/UnitFrames/CastBar.lua"

local pass, fail = 0, 0
local function check(cond, msg)
    if cond then pass = pass + 1 else fail = fail + 1; print("FAIL: " .. tostring(msg)) end
end

-- 模拟机密数字：任何算术 / 大小比较直接报错，确保实现零机密算术。
local function NewSecret(tag)
    local mt = {
        __add = function() error("secret add") end,
        __sub = function() error("secret sub") end,
        __mul = function() error("secret mul") end,
        __div = function() error("secret div") end,
        __lt  = function() error("secret lt") end,
        __le  = function() error("secret le") end,
        __eq  = function() error("secret eq") end,
        __tostring = function() return "Secret(" .. tostring(tag) .. ")" end,
    }
    return setmetatable({ __secret = true, _tag = tag }, mt)
end

local state = { now = 100, queueMS = 200, castInfo = nil, channelInfo = nil, engineOn = true }

local function NewTexture(parent)
    local t = { _parent = parent, _shown = true, _points = {} }
    function t:Show() self._shown = true end
    function t:Hide() self._shown = false end
    function t:SetShown(v) self._shown = not not v end
    function t:SetSize(w, h) self._w, self._h = w, h end
    function t:SetWidth(w) self._w = w end
    function t:GetWidth() return self._w or 0 end
    function t:SetPoint(p, rel, rp, x, y) self._points[#self._points + 1] = { p = p, rel = rel, rp = rp, x = x or 0, y = y or 0 } end
    function t:ClearAllPoints() self._points = {} end
    function t:SetColorTexture(r, g, b, a) self._ctex = { r, g, b, a } end
    function t:SetTexture(path) self._tex = path end
    function t:SetVertexColor(r, g, b, a) self._vcol = { r, g, b, a } end
    function t:SetAlpha(a) self._alpha = a end
    return t
end

local function NewFontString(parent)
    local fs = { _parent = parent, _shown = true, _points = {}, _text = "" }
    function fs:Show() self._shown = true end
    function fs:Hide() self._shown = false end
    function fs:SetShown(v) self._shown = not not v end
    function fs:SetPoint(p, rel, rp, x, y) self._points[#self._points + 1] = { p = p, rel = rel, rp = rp, x = x or 0, y = y or 0 } end
    function fs:ClearAllPoints() self._points = {} end
    function fs:SetFont(f, s, fl) self._font = { f, s, fl } end
    function fs:SetJustifyH(j) self._justify = j end
    function fs:SetWordWrap(w) self._wrap = w end
    function fs:SetShadowColor(r, g, b, a) self._shadow = { r, g, b, a } end
    function fs:SetShadowOffset(x, y) self._shadowOff = { x, y } end
    function fs:SetText(t) self._text = t end
    function fs:GetText() return self._text end
    return fs
end

local function NewFrame(kind, parent)
    local f = { _kind = kind, _parent = parent, _shown = true, _points = {}, _scripts = {} }
    function f:Show() self._shown = true end
    function f:Hide() self._shown = false end
    function f:SetShown(v) self._shown = not not v end
    function f:IsShown() return self._shown end
    function f:SetSize(w, h) self._w, self._h = w, h end
    function f:SetWidth(w) self._w = w end
    function f:GetWidth() return self._w or 0 end
    function f:GetHeight() return self._h or 0 end
    function f:SetPoint(p, rel, rp, x, y) self._points[#self._points + 1] = { p = p, rel = rel, rp = rp, x = x or 0, y = y or 0 } end
    function f:ClearAllPoints() self._points = {} end
    function f:SetAllPoints(rel) self._allPoints = rel end
    function f:SetScript(k, fn) self._scripts[k] = fn end
    function f:GetScript(k) return self._scripts[k] end
    function f:CreateTexture(a, layer, tmpl, sub) local t = NewTexture(self); t._layer, t._sub = layer, sub; return t end
    function f:CreateFontString(a, layer) local fs = NewFontString(self); fs._layer = layer; return fs end
    function f:SetFrameLevel(l) self._level = l end
    function f:GetFrameLevel() return self._level or 1 end
    if kind == "StatusBar" then
        f._min, f._max, f._val = 0, 1, 1
        function f:SetStatusBarTexture(t) self._barTex = t or self._barTex end
        function f:GetStatusBarTexture()
            if not self._barTex then self._barTex = NewTexture(self) end
            return self._barTex
        end
        function f:SetStatusBarColor(r, g, b, a) self._color = { r, g, b, a } end
        function f:SetReverseFill(v) self._revFill = not not v end
        function f:SetMinMaxValues(a, b) self._min, self._max = a, b end
        function f:SetValue(v) self._val = v end
        function f:SetTimerDuration(d, _, dir)
            self._timerArgs = { d = d, dir = dir }
            return true
        end
    end
    return f
end

local function NewBinding()
    local b = { _enabled = false }
    function b:SetTextFormat(fmt, list) self._fmt = { fmt, list } end
    function b:SetFormatter(f) self._fmt2 = f end
    function b:SetFontString(fs) self._fs = fs end
    function b:SetEnabled(v) self._enabled = v end
    function b:SetDuration(d) self._duration = d end
    return b
end

local bindings = {}
local env = {}
env._G = env
setmetatable(env, { __index = _G })
env.math = setmetatable({ round = function(v) return math.floor(v + 0.5) end }, { __index = math })

env.CreateFrame = function(kind, name, parent) return NewFrame(kind, parent) end
env.GetTime = function() return state.now end
env.UnitCastingInfo = function() return table.unpack(state.castInfo or {}) end
env.UnitChannelInfo = function() return table.unpack(state.channelInfo or {}) end
env.UnitCastingDuration = false
env.UnitChannelDuration = false
env.C_StringUtil = { CreateSecondsFormatter = function()
    return { SetDefaultAbbreviation = function() end, SetMillisecondsThreshold = function() end }
end }
env.C_DurationUtil = { CreateDurationTextBinding = function() local b = NewBinding(); bindings[#bindings + 1] = b; return b end }
env.C_Spell = { GetSpellQueueWindow = function() return state.queueMS end }
env.Enum = {
    SecondsFormatterAbbreviation = { OneLetter = 1 },
    DurationTextBindingProperty = { RemainingDuration = 2 },
    StatusBarTimerDirection = { ElapsedTime = 10, RemainingTime = 20 },
}

local db = { unitFrames = {} }
local ns = {
    dev = false,
    Skin = { CropIcon = function(icon) icon._crop = true end },
    Color = { GetNeutral = function() return 0.5, 0.5, 0.5 end, GetBorder = function() return 0.3, 0.3, 0.3 end },
    Media = {
        Texture = function(key) return "TEX:" .. tostring(key) end,
        Mult = function() return 1 end,
        SnapSize = function(s) return math.max(10, s) end,
    },
    Widget = {},
    Secrets = {
        IsSecret = function(v) return type(v) == "table" and v.__secret == true end,
        Bool = function(v, def) if type(v) == "boolean" then return v end; return def end,
        Number = function(v) if type(v) == "number" and not (type(v) == "table" and v.__secret) then return v end; return nil end,
    },
    Compat = {},
    Scheduler = { Profile = function(_, _, _, fn) return fn end },
}
function ns.Compat:CastInfo(unit, channel)
    if unit ~= "player" and unit ~= "target" then return nil end
    local tuple = channel and state.channelInfo or state.castInfo
    if not tuple then return nil end
    return tuple[1], tuple[2], tuple[3], tuple[4], tuple[5], tuple[6]
end
function ns.Scheduler:Profile(key, label, fn) return fn end

local Widget = ns.Widget
function Widget:CreateFrame(name, parent, w, h) local f = NewFrame("Frame", parent); if w then f:SetSize(w, h or w) end; return f end
function Widget:Theme(f, opts) f._theme = opts end
function Widget:Bar(parent, w, h, key) local b = NewFrame("StatusBar", parent); b:SetStatusBarTexture("TEX:" .. tostring(key)); b:SetStatusBarTexture("TEX:" .. tostring(key)); b._fillKey = key; b._barTex = NewTexture(b); b._tex = "TEX:" .. tostring(key); if w then b:SetSize(w, h or 18) end; return b end
function Widget:Icon(parent, size) local t = parent:CreateTexture(nil, "ARTWORK"); t:SetSize(size, size); return t end
function Widget:Font(parent, size) local fs = parent:CreateFontString(nil, "OVERLAY"); fs._size = size; return fs end
function Widget:Shape(tex, kind) tex._shape = kind end
function Widget:BorderColor(f, r, g, b, a) f._bcol = { r, g, b, a or 1 } end

-- M.Setting / M.Shared（与 UnitFrames 回退链同语义）
local defaults = { width = 170, border = 1, castStyle = nil, castHeight = nil, castShowTime = nil }
local M = {
    unitFrames = db.unitFrames,
    Setting = function(unit, key)
        local sub = db.unitFrames[unit]
        if sub and sub[key] ~= nil then return sub[key] end
        if defaults[key] ~= nil then return defaults[key] end
        return nil
    end,
    Shared = function(key)
        if db.unitFrames[key] ~= nil then return db.unitFrames[key] end
        if defaults[key] ~= nil then return defaults[key] end
        return nil
    end,
}
ns.DEFAULTS = { unitFrames = {} }
ns.GetModule = function(self, name) if name == "UnitFrames" then return M end return nil end

local chunk = assert(loadfile(SRC, "t", env))
chunk("MonetUI", ns)
local CB = assert(M.castbar, "M.castbar exported")

local function NewUnit(unit)
    local frame = NewFrame("Frame", nil)
    frame.unit = unit
    frame.health = NewFrame("StatusBar", frame)
    frame.health:SetSize(168, 6)
    frame.health._level = 4
    frame.power = NewFrame("Frame", frame)
    if unit == "player" then
        frame.classPower = NewFrame("Frame", frame)
    end
    return frame
end

local player = NewUnit("player")
local target = NewUnit("target")
local pc = CB.CreateCastBar(player)
local tc = CB.CreateCastBar(target)

-- 1) 默认 compact：融合生命条布局与层级
check(pc and pc.panel and pc.panel._theme.thickness == 1, "player cast panel created & themed")
check(pc._layStyle == "compact", "default castStyle is compact (merged on health bar)")
local cp1, cp2 = pc._points[1], pc._points[2]
check(cp1 and cp1.rel == player.health and cp1.p == "TOPLEFT" and cp2 and cp2.rel == player.health and cp2.p == "BOTTOMRIGHT",
    "compact overlay covers frame.health exactly (no extra bottom space)")
check(pc._level and pc._level > player.health._level, "compact overlay frame level above health bar")
check(pc.panel._theme.bgAlpha == 0.15, "compact backdrop bg alpha 0.15 (Andromeda 0.2-like)")
check(pc.spark._shown == false, "legacy spark hidden in compact mode")
check(pc.panel.spark._points[1].rel == pc.panel.fill._barTex and pc.panel.spark._points[1].rp == "LEFT",
    "progress spark line anchored to LEFT edge of reverse-fill texture")
check(pc.panel.fill._revFill == true, "StatusBar SetReverseFill(true) enabled")

-- 2) compact 引擎驱动读条：半透明蓝叠血条 + 彩边 + 左图标 + 无文字 + 零 OnUpdate + 安全区
local durObj = { id = "d1" }
env.UnitCastingDuration = function() return durObj end
env.UnitChannelDuration = function() return { id = "cd" } end
state.now = 100
state.castInfo = { "圣光术", 134906, 100000, 102000, false, 1 }
CB.UpdateCast(player)
check(pc._shown == true and pc.panel._shown == true, "compact overlay shown during cast")
local r, g, b, a = pc.panel.fill._color[1], pc.panel.fill._color[2], pc.panel.fill._color[3], pc.panel.fill._color[4]
check(math.abs(r - 0.31) < 1e-6 and math.abs(g - 0.48) < 1e-6 and math.abs(b - 0.85) < 1e-6 and a == 0.6,
    "compact fill uses Andromeda blue at alpha 0.6 (health still visible underneath)")
check(pc.panel._bcol and math.abs(pc.panel._bcol[1] - 0.31) < 1e-6 and pc.panel._bcol[4] == 0.6,
    "compact border tinted same color at alpha 0.6")
check(pc.panel.text._shown == false and pc.panel.timer._shown == false, "compact hides text & timer like Andromeda compact")
check(pc.panel.icon._shown == true and pc.panel.icon._w == 16 and pc.panel.icon._tex == 134906, "compact 16px icon left outside bar")
check(pc.panel.shield._shown == false, "shield hidden on interruptible cast")
check(pc._scripts.OnUpdate == nil, "compact engine-driven cast: zero OnUpdate per frame")
check(pc.panel.fill._timerArgs and pc.panel.fill._timerArgs.dir == 10, "cast direction ElapsedTime")
local timerBinding
for _, bnd in ipairs(bindings) do if bnd._fs == pc.panel.timer then timerBinding = bnd end end
check(timerBinding and timerBinding._enabled == false, "compact never enables timer text binding")
check(pc.panel.safeZone._shown == true and math.abs(pc.panel.safeZone._w - 168 * 0.1) < 1e-6, "player compact safezone width 10% of health width")

-- 3) compact 引导与不可打断
state.castInfo = nil
state.channelInfo = { "引导法术", 2222, 100000, 104000, false, 2 }
CB.UpdateCast(player)
check(pc.panel.fill._timerArgs.dir == 20, "channel uses RemainingTime direction")
state.channelInfo = nil
state.castInfo = { "神铸", 3333, 100000, 102000, true, 3 }
CB.UpdateCast(target)
check(math.abs(tc.panel.fill._color[1] - 0.66) < 1e-6 and tc.panel.fill._color[4] == 0.6 and tc.panel.shield._shown == true,
    "compact uninterruptible gray alpha 0.6 + shield shown on target")
check(tc.panel.safeZone._shown == false, "target bar has no safezone")

-- 4) 机密时间：compact 有引擎走引擎、无引擎不挂 OnUpdate，全程零报错
state.engineOn = true
local sStart, sEnd = NewSecret("start"), NewSecret("end")
state.castInfo = { "机密读条", 4444, sStart, sEnd, false, 4 }
local okSecret, errSecret = pcall(CB.UpdateCast, player)
check(okSecret == true and pc._scripts.OnUpdate == nil and pc.panel.fill._min == sStart and pc.panel.fill._max == sEnd,
    "secret times with engine: no Lua math, widget receives raw secrets, no OnUpdate (" .. tostring(errSecret) .. ")")

env.UnitCastingDuration = false
env.UnitChannelDuration = false
local okSec2, errSec2 = pcall(CB.UpdateCast, player)
check(okSec2 == true and pc._scripts.OnUpdate == nil and pc.panel.timer._text == "",
    "secret times without engine: static bar, no OnUpdate, blank timer (" .. tostring(errSec2) .. ")")

-- compact 普通时钟回退也能正常推进（引导剩余比例 / 结束自收）
state.castInfo = nil
state.channelInfo = { "普通引导", 6666, 100000, 102000, false, 6 }
state.now = 100
CB.UpdateCast(player)
check(type(pc._scripts.OnUpdate) == "function", "compact plain clock fallback attaches OnUpdate")
state.now = 100.5
pc._scripts.OnUpdate(pc, 0.5)
check(math.abs(pc.panel.fill._val - 0.75) < 1e-6 and pc.panel.timer._shown == false, "compact plain channel 75% and timer stays hidden")
state.now = 103
pc._scripts.OnUpdate(pc, 2)
check(pc._shown == false and pc._scripts.OnUpdate == nil, "compact expired plain cast hides and detaches OnUpdate")

-- 5) 切到独立条 "bar"：锚在连击点下、法术名/倒计时、不透明
db.unitFrames.castStyle = "bar"
CB.LayoutCastBar(player)
state.castInfo = { "圣光术", 134906, 100000, 102000, false, 1 }
state.channelInfo = nil
state.now = 100
CB.UpdateCast(player)
local p1 = pc._points[1]
check(pc._layStyle == "bar" and p1 and p1.rel == player.classPower and p1.y == -4, "independent bar anchored below classPower with 4px gap")
check(pc.panel.fill._color[4] == 1 and pc.panel._theme.bgAlpha == 0.88, "independent bar full alpha 1 and dark backdrop")
check(pc.panel.text._shown == true and pc.panel.text._text == "圣光术" and pc.panel.timer._shown == true, "independent bar shows name & timer")

-- 独立条普通时钟回退（含 %.1f 倒计时）
env.UnitCastingDuration = false
CB.UpdateCast(player)
state.now = 100.5
pc._scripts.OnUpdate(pc, 0.5)
check(math.abs(pc.panel.fill._val - 0.25) < 1e-6 and pc.panel.timer._text == "1.5", "independent plain clock 25% and 1.5s timer")

-- 关闭倒计时开关（仅独立条）：timer 隐藏且仍零 OnUpdate
env.UnitCastingDuration = function() return durObj end
db.unitFrames.castShowTime = false
CB.LayoutCastBar(player)
CB.UpdateCast(player)
check(pc.panel.timer._shown == false and pc._scripts.OnUpdate == nil, "independent castShowTime=false hides timer without extra tick")
local fbR = pc.panel.fill._points[2]
check(fbR and fbR.rel == pc.panel and fbR.p == "BOTTOMRIGHT", "independent fill right edge anchored to panel when timer off")
db.unitFrames.castShowTime = true
CB.LayoutCastBar(player)

-- 6) 切回旧极简三角 "spark"，再切回融合 compact（免 reload）
db.unitFrames.castStyle = "spark"
CB.LayoutCastBar(player)
CB.UpdateCast(player)
check(pc.panel._shown == false and pc.spark._shown == true and type(pc._scripts.OnUpdate) == "function",
    "spark style hides bar panel and shows legacy triangle")
state.now = 101 -- 1s / 2s = 50%，三角在 barW * 0.5
pc._scripts.OnUpdate(pc, 1)
local sx = pc.spark._points[1].x
check(math.abs(sx - pc._layW * 0.5) < 1e-6, "legacy triangle sweeps right->left (halfway at 1s of 2s)")
check(pc.spark.fill._vcol[1] == 1.00 and pc.spark.fill._vcol[2] < 0.2, "legacy triangle keeps red core tint")

db.unitFrames.castStyle = "compact"
CB.LayoutCastBar(player)
CB.UpdateCast(player)
check(pc._layStyle == "compact" and pc.panel._shown == true and pc.spark._shown == false and pc.panel.text._shown == false,
    "switching back to compact hides triangle and restores health overlay")

-- 7) STOP / 无施法：干净收尾，绑定禁用，不留残留时间
state.castInfo = nil
state.channelInfo = nil
CB.UpdateCast(player)
check(pc._shown == false and pc._scripts.OnUpdate == nil and timerBinding._enabled == false and pc.panel.timer._text == "",
    "no active cast: HideCast stops OnUpdate and disables timer binding")

print(string.format("unitframes-castbar-probe: %d PASS, %d FAIL", pass, fail))
os.exit(fail == 0 and 0 or 1)
