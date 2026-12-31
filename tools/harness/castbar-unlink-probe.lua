-- 暴雪施法条隐藏/归还离线探针（M:HideBlizzardCastBars）：
--   lua tools/harness/castbar-unlink-probe.lua [repoRoot]
--
-- 对照客户端 1.60 源码事实验证新实现：
--   1) CastingBarFrameBaseTemplate XML 无 <OnHide>；OnShow 负责用 UnitCastingInfo 刷新 self.value ——
--      绝不再用 SetScript 覆盖它（旧实现关闭时 SetScript("OnShow", nil) 弄丢原脚本，且开启/关闭分用
--      FFD 与 Marked 两套账本导致关闭根本没进还原分支）。
--   2) 纯 alpha=0 不可靠：HandleCastStart 里 ApplyAlpha(1.0) 与根框 FadeOutAnim <Alpha> 会把根透明度写回 1。
--      新实现只退 3 个施法开始单位事件 + PLAYER_ENTERING_WORLD，保留 STOP/DELAYED 等收尾事件；
--      恢复用 RegisterUnitEvent(ev, unit) 还原单位订阅，不主动调 Show()/OnEvent（避免在我方栈跑 OnShow 机密算术）。
--   3) TargetFrameSpellBar 走官方 CVar showTargetCastbar 会话原值快照：由暴雪自己的 CVAR_UPDATE 处理显隐。

local root = arg[1] or "."

local pass, fail = 0, 0
local function check(cond, label)
    if cond then
        pass = pass + 1
        print("  [PASS] " .. label)
    else
        fail = fail + 1
        print("  [FAIL] " .. label)
    end
end

local START_EVENTS = { "UNIT_SPELLCAST_START", true, "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_EMPOWER_START" }
local ALL_UNIT_EVENTS = {
    "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_EMPOWER_START",
    "UNIT_SPELLCAST_DELAYED", "UNIT_SPELLCAST_CHANNEL_UPDATE", "UNIT_SPELLCAST_EMPOWER_UPDATE",
    "UNIT_SPELLCAST_EMPOWER_STAGE", "UNIT_SPELLCAST_EMPOWER_STAGE_NP", "UNIT_SPELLCAST_STOP",
    "UNIT_SPELLCAST_CHANNEL_STOP", "UNIT_SPELLCAST_EMPOWER_STOP", "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED",
}

local function LoadRealWidget(env, ns)
    ns.Color = { SURFACE_FILL = 0.6, SURFACE_BORDER = 0.42, GetBorder = function() return 1, 1, 1 end, Get = function() return 1, 1, 1, 1 end }
    ns.Media = { Mult = function(_, v) return v or 1 end, SnapUnit = function(_, v) return math.floor(tonumber(v) or 0) end }
    ns.Math = {
        FX = { hoverFade = 0.1, fadeIn = 0.1, fadeOut = 0.1, hold = 1, pulseHz = 1, castFlash = 0.5, castDelay = 0.2 },
        Clamp = function(_, v, a, b) return math.min(math.max(v, a), b) end,
        Lerp = function(_, a, b, t) return a + (b - a) * t end,
    }
    ns.Scheduler = {
        Every = function() return 1 end, EveryFrame = function() return 1 end,
        Unregister = function() end, Count = function() return 0 end,
        Snapshot = function() return {}, {} end, Profile = function(_, _, fn) return fn end,
    }
    ns.EventBus = { Register = function() end, Fire = function() end }
    ns.Fx = {}
    ns.Skin = { Record = function() end }
    ns.dev = false
    local chunk
    if _VERSION == "Lua 5.1" then
        chunk = assert(loadfile(root .. "/Utils/Widget.lua")); setfenv(chunk, env)
    else
        chunk = assert(loadfile(root .. "/Utils/Widget.lua", "t", env))
    end
    chunk("MonetUI", ns)
    return ns.Widget
end

local env = setmetatable({}, { __index = _G })
env._G = env
env.InCombatLockdown = function() return false end
env.UnitAffectingCombat = function() return false end

local cvars = { showTargetCastbar = "1" }
env.C_CVar = { GetCVar = function(name) return cvars[name] end, SetCVar = function(name, v) cvars[name] = tostring(v) end }

local marks = setmetatable({}, { __mode = "k" })
local ns = {
    Secrets = { IsSecret = function() return false end, CanRead = function() return true end, Number = function(v) return v end, Bool = function(v, d) if v == nil then return d end return v and true or false end },
    Scheduler = { Every = function() return 1 end, Unregister = function() end },
    EventBus = { Register = function() end },
    Skin = {},
    Print = function() end,
}
function ns:Mark(o, k, v)
    local t = marks[o]; if not t then t = {}; marks[o] = t end
    t[k] = v
end
function ns:Marked(o, k) local t = marks[o]; return t and t[k] or nil end
function ns:NewFrameData()
    local store = setmetatable({}, { __mode = "k" })
    return store, function(o) local d = store[o]; if not d then d = {}; store[o] = d end; return d end
end
local module = {}
function ns:GetModule(name) assert(name == "UnitFrames"); return module end
function ns:CanRunProtectedWork() return true end
function ns:IsRestricted() return false end
function ns:InCombat() return false end
function ns:AfterCombat() end

LoadRealWidget(env, ns)

-- 模拟 TargetSpellBar 原生 CVAR_UPDATE 链（由 CVar.Write 触发，统计在原生上下文执行的显隐更新次数）
local targetNativeCVARRuns = 0
local nativeCtx = false
local externalShowTotal = 0

local CVar = {}
function CVar.Exists(name) return cvars[name] ~= nil end
function CVar.Current(name) return cvars[name], cvars[name] ~= nil end
function CVar.Text(v) if v == nil then return nil end return tostring(v) end
function CVar.Write(name, value)
    cvars[name] = tostring(value)
    -- 模拟客户端原生分发 CVAR_UPDATE（仅 TargetSpellBar 监听它）
    local tsb = env.TargetFrameSpellBar
    if tsb and name == "showTargetCastbar" and tsb.cvarListener then
        targetNativeCVARRuns = targetNativeCVARRuns + 1
        nativeCtx = true
        tsb:OnEvent("CVAR_UPDATE", "showTargetCastbar", cvars[name])
        nativeCtx = false
    end
    return true
end
ns.CVar = CVar

-- 通用帧基座（带脚本槽读写计数与 Show 外部调用计数）
local setScriptTotal = 0
local function NewBaseFrame(name, unit)
    local f = {
        _name = name, alpha = 1, shown = false, unit = unit,
        events = {}, unitEvents = {}, unitStr = unit, casting = false, showCastbar = true,
        applyAlphaCalls = 0,
    }
    f.nativeOnShow = function(self) self.valueSynced = (self.valueSynced or 0) + 1 end
    function f:GetScript(which) if which == "OnShow" then return self.nativeOnShow end return nil end
    function f:SetScript(which, fn) setScriptTotal = setScriptTotal + 1 end
    function f:SetAlpha(a) self.alpha = a end
    function f:GetAlpha() return self.alpha end
    function f:IsShown() return self.shown end
    function f:IsProtected() return false end
    function f:SetShown(v) v = v and true or false; self.shown = v; if v and self.nativeOnShow then self:nativeOnShow() end end
    function f:Show() if not nativeCtx then externalShowTotal = externalShowTotal + 1 end; self:SetShown(true) end
    function f:Hide() self:SetShown(false) end
    function f:UnregisterEvent(ev) self.events[ev] = nil; self.unitEvents[ev] = nil end
    function f:RegisterEvent(ev) self.events[ev] = true end
    function f:UnregisterUnitEvent(ev) self.unitEvents[ev] = nil; self.events[ev] = nil end
    function f:RegisterUnitEvent(ev, u) self.events[ev] = true; self.unitEvents[ev] = u end
    return f
end

-- 引擎分发模拟：只有事件仍被订阅才送达 OnEvent（Blizzard 自己上下文）
local function Deliver(frame, event, unit)
    if event ~= "CVAR_UPDATE" and not frame.events[event] then return false end
    if frame.unitEvents[event] and unit and frame.unitEvents[event] ~= unit then return false end
    nativeCtx = true
    frame:OnEvent(event, unit or frame.unit)
    nativeCtx = false
    return true
end

local playerBar = NewBaseFrame("PlayerCastingBarFrame", "player")
function playerBar:ApplyAlpha(a) self.applyAlphaCalls = self.applyAlphaCalls + 1; self:SetAlpha(a) end
function playerBar:OnEvent(event, arg1)
    if event == "CVAR_UPDATE" then return end
    if arg1 and self.unit and arg1 ~= self.unit then return end
    if event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_CHANNEL_START" or event == "UNIT_SPELLCAST_EMPOWER_START" then
        self.casting = true
        self:ApplyAlpha(1.0) -- 对应 CastingBarFrame.lua:430 起手把根 alpha 拉回 1
        self:UpdateShownState(true)
    elseif event == "PLAYER_ENTERING_WORLD" then
        if self.casting then self:ApplyAlpha(1.0); self:UpdateShownState(true) end
    elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_FAILED" then
        self.casting = false
        self:SetShown(false)
    end
end
function playerBar:ShouldShowCastBar() return self.showCastbar and (self.unit ~= nil) end
function playerBar:UpdateShownState(desired) self:SetShown(desired and self:ShouldShowCastBar()) end
for _, ev in ipairs(ALL_UNIT_EVENTS) do playerBar:RegisterUnitEvent(ev, "player") end
playerBar:RegisterEvent("PLAYER_ENTERING_WORLD")

local targetBar = NewBaseFrame("TargetFrameSpellBar", "target")
targetBar.cvarListener = true
function targetBar:OnEvent(event, arg1, arg2)
    if event == "CVAR_UPDATE" then
        if arg1 == "showTargetCastbar" then
            self.showCastbar = (arg2 == "1")
            if not self.showCastbar then self:Hide() elseif self.casting then self:Show() end
        end
        return
    end
    if event == "UNIT_SPELLCAST_START" then
        self.casting = true
        self:UpdateShownState(true)
    elseif event == "UNIT_SPELLCAST_STOP" then
        self.casting = false
        self:SetShown(false)
    end
end
function targetBar:ShouldShowCastBar() return self.showCastbar and (self.unit ~= nil) end
function targetBar:UpdateShownState(desired) self:SetShown(desired and self:ShouldShowCastBar()) end
for _, ev in ipairs(ALL_UNIT_EVENTS) do targetBar:RegisterUnitEvent(ev, "target") end

env.PlayerCastingBarFrame = playerBar
env.TargetFrameSpellBar = targetBar

local chunk
if _VERSION == "Lua 5.1" then
    chunk = assert(loadfile(root .. "/Modules/UnitFrames/Blizzard.lua")); setfenv(chunk, env)
else
    chunk = assert(loadfile(root .. "/Modules/UnitFrames/Blizzard.lua", "t", env))
end
chunk("MonetUI", ns)
local M = assert(module.HideBlizzardCastBars and module, "UnitFrames 模块未加载到 HideBlizzardCastBars")

-- 制造玩家正在读条中开启隐藏的场景
Deliver(playerBar, "UNIT_SPELLCAST_START", "player")
check(playerBar.shown == true and playerBar.casting == true, "前置：开启前玩家原生施法条正在显示读条")

-- 1) 开启隐藏
check(M:HideBlizzardCastBars(true) == true, "开启 HideBlizzardCastBars 返回 complete=true")
check(playerBar.shown == false and playerBar.alpha ~= nil, "开启后玩家施法条立即隐藏")
check(playerBar.nativeOnShow and playerBar:GetScript("OnShow") == playerBar.nativeOnShow
    and setScriptTotal == 0,
    "全程未调用 SetScript，原生 OnShow 脚本引用一字未动")
check(targetBar.showCastbar == false and cvars.showTargetCastbar == "0" and targetNativeCVARRuns >= 1 and targetBar.shown == false,
    "目标施法条通过官方 showTargetCastbar CVar 由原生 CVAR_UPDATE 隐藏")

-- 2) 断流中：事件分发验证（引擎只送达仍订阅的事件）
Deliver(playerBar, "UNIT_SPELLCAST_STOP", "player")
check(playerBar.casting == false, "已开始的事件停止收尾订阅仍保留：在飞读条能原生收尾 self.casting=false")
local applyBefore = playerBar.applyAlphaCalls
Deliver(playerBar, "UNIT_SPELLCAST_START", "player")
Deliver(playerBar, "PLAYER_ENTERING_WORLD", "player")
check(playerBar.casting == false and playerBar.shown == false and playerBar.applyAlphaCalls == applyBefore,
    "新施法 START 与 PEW 不再送达：不触发 ApplyAlpha(1.0) 也不重显（杜绝 alpha 被写回 1 闪烁）")
Deliver(targetBar, "UNIT_SPELLCAST_START", "target")
check(targetBar.shown == false and targetBar.casting == true, "showTargetCastbar=0 时目标正在读条也保持隐藏（ShouldShowCastBar 原生门控）")

-- 3) 关闭开关归还
check(M:HideBlizzardCastBars(false) == true, "关闭 HideBlizzardCastBars 返回 complete=true")
check(playerBar:GetScript("OnShow") == playerBar.nativeOnShow and playerBar.nativeOnShow ~= nil,
    "关闭后原生 OnShow 仍是原函数（旧实现这里会变成 nil）")
check(playerBar.unitEvents["UNIT_SPELLCAST_START"] == "player"
    and playerBar.unitEvents["UNIT_SPELLCAST_CHANNEL_START"] == "player"
    and playerBar.unitEvents["UNIT_SPELLCAST_EMPOWER_START"] == "player"
    and playerBar.events["PLAYER_ENTERING_WORLD"] == true,
    "恢复订阅用 RegisterUnitEvent 精确还原 player 单位订阅 + PLAYER_ENTERING_WORLD")
check(externalShowTotal == 0 and playerBar.shown == false and targetBar.shown == true and cvars.showTargetCastbar == "1",
    "恢复未调用 Show()：玩家条等下一次原生施法亮起；目标条由原生 CVAR_UPDATE 对在读条立即亮回")
Deliver(playerBar, "UNIT_SPELLCAST_START", "player")
check(playerBar.shown == true and playerBar.casting == true and playerBar.valueSynced and playerBar.valueSynced >= 1,
    "恢复后下一次原生施法正常走原生 OnEvent + OnShow 刷新 value，零污染")

-- 4) 反复开关 3 轮 + 原生 OnShow 不丢
for _ = 1, 3 do
    M:HideBlizzardCastBars(true)
    assert(playerBar:GetScript("OnShow") == playerBar.nativeOnShow and playerBar.shown == false)
    M:HideBlizzardCastBars(false)
    assert(playerBar:GetScript("OnShow") == playerBar.nativeOnShow)
end
check(setScriptTotal == 0 and externalShowTotal == 0, "连续 3 轮开关 SetScript / 外部 Show 调用次数恒为 0")

-- 5) 用户原本 showTargetCastbar="0" 的会话，开关还原后仍为 "0"（不篡改用户原设置）
cvars.showTargetCastbar = "0"
targetBar.showCastbar = false
M:HideBlizzardCastBars(true)
M:HideBlizzardCastBars(false)
check(cvars.showTargetCastbar == "0", "原值为 0 的用户，开关还原后 showTargetCastbar 保持 0")

-- 6) CVar.Write 写入失败时回退单位事件断流，且关闭时能完整还原单位事件订阅
local origWrite = CVar.Write
CVar.Write = function() return false end
targetBar.showCastbar = true
M:HideBlizzardCastBars(true)
check(targetBar.unitEvents["UNIT_SPELLCAST_START"] == nil, "CVar 写失败时目标施法条自动回退到单位事件断流")
CVar.Write = origWrite
M:HideBlizzardCastBars(false)
check(targetBar.unitEvents["UNIT_SPELLCAST_START"] == "target", "关闭开关后回退断流的单位事件订阅也完整恢复")

-- 7) 源码静态检查：HideBlizzardCastBars 函数体剥离注释后无 SetScript / ShowWatch / PollWatch / Show(
local file = assert(io.open(root .. "/Modules/UnitFrames/Blizzard.lua", "r"))
local source = file:read("*a")
file:close()
local lines = {}
for line in (source .. "\n"):gmatch("(.-)\r?\n") do lines[#lines + 1] = line:gsub("%-%-.*$", "") end
local body = table.concat(lines, "\n"):match("function M:HideBlizzardCastBars%(enable%)(.-)\nend\n")
body = body or ""
check(not body:find("SetScript") and not body:find("ShowWatch") and not body:find("PollWatch")
    and not body:find("%.Show%(") and not body:find("UnregisterAllEvents"),
    "源码静态检查：HideBlizzardCastBars 无 SetScript / ShowWatch / PollWatch / Show( / UnregisterAllEvents")

print(string.format("结果：%d PASS, %d FAIL", pass, fail))
if fail > 0 then os.exit(1) end
print("ALL PASS")
