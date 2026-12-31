-- 小地图「活动链接」(hidePromo) 与「着陆页」(hideLanding) 源头断流与无损还原离线探针：
--   lua tools/harness/minimap-promo-unlink-probe.lua [repoRoot]
--
-- 本探针加载**真实 Utils/Widget.lua**（验证通用原语 CutFrameEvents / RestoreFrameEvents / IsFrameCut），
-- 只对 ShowWatch 做调用计数包装，用它验证：断流成功后 Minimap 完全不再调 ShowWatch 挂兜底监听。
--
-- 模型来源（客户端 FrameXML / GitHub Gethe/wow-ui-source）：
--   · 活动链接 12.1.7（commit 1b7e710）：OnLoad 注册 EXTERNAL_EVENT_URL_CHANGED + EventRegistry 回调
--     "Minimap.OnScaleUpdated" -> self.UpdateTransform（注册时捕获旧函数引用，改 btn.UpdateTransform 字段注销不掉且污染）；
--     Refresh 里 SetShown 拉回按钮。forever（commit 2b3f093）只有 EXTERNAL_EVENT_URL_CHANGED。
--   · 着陆页（Blizzard_Minimap/Mainline/Minimap.lua:960-1048）：OnLoad 注册
--     EventRegistry "ExpansionLandingPage.OverlayChanged" -> OnOverlayChanged（驱动 RefreshButton 重显的唯一源头），
--     非强制阵营规则分支注册 12 个 Garrison 事件；OnShow 挂 4 个 pulse 回调、OnHide 用 UnregisterCallback(name, self) 自清。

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

local function Upvalue(fn, wanted, seen)
    seen = seen or {}
    if type(fn) ~= "function" or seen[fn] then return nil end
    seen[fn] = true
    for i = 1, math.huge do
        local name, value = debug.getupvalue(fn, i)
        if not name then break end
        if name == wanted then return value end
        if type(value) == "function" then
            local found = Upvalue(value, wanted, seen)
            if found ~= nil then return found end
        end
    end
    return nil
end

local function SetUpvalue(fn, wanted, newValue)
    for i = 1, math.huge do
        local name = debug.getupvalue(fn, i)
        if not name then return false end
        if name == wanted then debug.setupvalue(fn, i, newValue) return true end
    end
    return false
end

local GARRISON_EVENTS = {
    "GARRISON_SHOW_LANDING_PAGE", "GARRISON_HIDE_LANDING_PAGE",
    "GARRISON_BUILDING_ACTIVATABLE", "GARRISON_BUILDING_ACTIVATED",
    "GARRISON_ARCHITECT_OPENED", "GARRISON_MISSION_FINISHED",
    "GARRISON_MISSION_NPC_OPENED", "GARRISON_SHIPYARD_NPC_OPENED",
    "GARRISON_INVASION_AVAILABLE", "GARRISON_INVASION_UNAVAILABLE",
    "SHIPMENT_UPDATE", "PLAYER_ENTERING_WORLD",
}
local GARRISON_SET = {}
for _, ev in ipairs(GARRISON_EVENTS) do GARRISON_SET[ev] = true end

local PULSE_EVENTS = {
    "ExpansionLandingPage.TriggerPulseLock", "ExpansionLandingPage.HidePulse",
    "ExpansionLandingPage.ClearPulses", "ExpansionLandingPage.TriggerAlert",
}

local function MakeER()
    local ER = { list = {} }
    function ER:RegisterCallback(event, fn, owner)
        self.list[event] = self.list[event] or {}
        local list = self.list[event]
        for i = 1, #list do
            if list[i].fn == fn and list[i].owner == owner then return end
        end
        list[#list + 1] = { fn = fn, owner = owner }
    end
    function ER:UnregisterCallback(event, a, b)
        local list = self.list[event]
        if not list then return end
        local targetFn, targetOwner
        if b ~= nil then targetFn, targetOwner = a, b else targetOwner = a end
        for i = #list, 1, -1 do
            local e = list[i]
            if e.owner == targetOwner and (targetFn == nil or e.fn == targetFn) then
                table.remove(list, i)
            end
        end
    end
    function ER:TriggerEvent(event, ...)
        local list = self.list[event]
        if not list then return end
        local snapshot = {}
        for i = 1, #list do snapshot[i] = list[i] end
        for i = 1, #snapshot do snapshot[i].fn(snapshot[i].owner, ...) end
    end
    function ER:OwnerCount(event, owner)
        local list = self.list[event] or {}
        local n = 0
        for i = 1, #list do
            if list[i].owner == owner then n = n + 1 end
        end
        return n
    end
    function ER:OwnerHasFn(event, owner, fn)
        local list = self.list[event] or {}
        for i = 1, #list do
            if list[i].owner == owner and list[i].fn == fn then return true end
        end
        return false
    end
    return ER
end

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
        chunk = assert(loadfile(root .. "/Utils/Widget.lua"))
        setfenv(chunk, env)
    else
        chunk = assert(loadfile(root .. "/Utils/Widget.lua", "t", env))
    end
    chunk("MonetUI", ns)
    assert(ns.Widget and ns.Widget.CutFrameEvents and ns.Widget.RestoreFrameEvents, "真实 Widget 未导出 CutFrameEvents/RestoreFrameEvents")
    return ns.Widget
end

local function RunModel(modelName, hasTransform, landingModeGarrison)
    print("== 模型 " .. modelName .. " ==")
    local env = setmetatable({}, { __index = _G })
    env._G = env

    local stats = { refreshCalls = 0, transformCalls = 0, clearPointsCalls = 0, landingRefresh = 0 }
    local ER = MakeER()
    env.EventRegistry = ER
    env.C_ExternalEventURL = { CanShow = function() return true end, HasURL = function() return true end }
    env.C_Minimap = { ClearMinimapInsetInfo = function() end }

    -- 通用按钮 C 面模拟：方法挂原型 mixin，实例表只放模拟 C 字段（rawget 检测是否被写入插件 Lua 键）
    local base = {}
    function base:SetAlpha(a) self.alpha = a end
    function base:GetAlpha() return self.alpha end
    function base:IsShown() return self.shown end
    function base:IsProtected() return false end
    function base:ClearAllPoints() stats.clearPointsCalls = stats.clearPointsCalls + 1 end
    function base:SetPoint() end
    function base:UnregisterEvent(ev) self.events[ev] = nil end
    function base:RegisterEvent(ev) self.events[ev] = true end
    function base:RegisterUnitEvent(ev, unit) self.events[ev] = true; self.unitEvents[ev] = unit end
    function base:UnregisterUnitEvent(ev) self.events[ev] = nil; self.unitEvents[ev] = nil end
    function base:Hide() self:SetShown(false) end
    function base:SetShown(value)
        value = value and true or false
        local was = self.shown
        self.shown = value
        if value and not was and self.OnShow then self:OnShow() end
        if not value and was and self.OnHide then self:OnHide() end
    end

    -- 1) 活动链接模型
    local promoMixin = setmetatable({}, { __index = base })
    function promoMixin:OnShow() self:Refresh() end
    function promoMixin:OnHide() env.C_Minimap.ClearMinimapInsetInfo("ExternalEventURLMinimapButton") end
    function promoMixin:OnEvent(event)
        if event == "EXTERNAL_EVENT_URL_CHANGED" then self:Refresh() end
    end
    function promoMixin:Refresh()
        stats.refreshCalls = stats.refreshCalls + 1
        self:SetShown(env.C_ExternalEventURL.CanShow() and env.C_ExternalEventURL.HasURL())
        if self:IsShown() and type(self.UpdateTransform) == "function" then self:UpdateTransform() end
    end
    local origTransformFn
    if hasTransform then
        promoMixin.UpdateTransform = function(self)
            stats.transformCalls = stats.transformCalls + 1
            self:ClearAllPoints()
            self:SetPoint("TOPLEFT", -7, -96)
        end
        origTransformFn = promoMixin.UpdateTransform
    end

    local promo = setmetatable({ alpha = 1, shown = false, events = {}, unitEvents = {} }, { __index = promoMixin })
    promo:Refresh()
    promo:RegisterEvent("EXTERNAL_EVENT_URL_CHANGED")
    if hasTransform then ER:RegisterCallback("Minimap.OnScaleUpdated", promo.UpdateTransform, promo) end

    -- 2) 着陆页模型（mode 1 = Garrison，mode 2 = ExpansionOverlay）
    local landingMixin = setmetatable({}, { __index = base })
    function landingMixin:IsInGarrisonMode() return self.mode == 1 end
    function landingMixin:OnShow()
        for _, name in ipairs(PULSE_EVENTS) do ER:RegisterCallback(name, self.HidePulse, self) end
    end
    function landingMixin:OnHide()
        for _, name in ipairs(PULSE_EVENTS) do ER:UnregisterCallback(name, self) end
    end
    function landingMixin:OnEvent(event)
        if self:IsInGarrisonMode() and GARRISON_SET[event] then
            self.garrisonHandled = (self.garrisonHandled or 0) + 1
        end
    end
    function landingMixin:RefreshButton()
        stats.landingRefresh = stats.landingRefresh + 1
        self:SetShown(true) -- 官方 RefreshButton 会 SetShown(true) 把着陆页拉回来
    end
    function landingMixin:OnOverlayChanged() self:RefreshButton() end
    landingMixin.HidePulse = function() end

    local landing = setmetatable({
        alpha = 1, shown = true, events = {}, unitEvents = {},
        mode = landingModeGarrison and 1 or 2,
    }, { __index = landingMixin })
    if landingModeGarrison then
        for _, ev in ipairs(GARRISON_EVENTS) do landing:RegisterEvent(ev) end
    end
    ER:RegisterCallback("ExpansionLandingPage.OverlayChanged", landing.OnOverlayChanged, landing)
    landing:SetShown(true) -- 触发原生 OnShow 挂 4 个 pulse 回调

    -- 旁观者：别的 owner 的同名回调绝不应被我们注销
    local bystander = {}
    local bystanderFired = 0
    ER:RegisterCallback("ExpansionLandingPage.OverlayChanged", function() bystanderFired = bystanderFired + 1 end, bystander)
    ER:RegisterCallback("Minimap.OnScaleUpdated", function() bystanderFired = bystanderFired + 1 end, bystander)

    local settings = { hidePromo = true, hideLanding = true }
    local db = { minimap = settings }
    local watchCalls = {}
    local marks = setmetatable({}, { __mode = "k" })
    local modules = {}
    local ns = {
        Secrets = { IsSecret = function() return false end },
        ResolveObject = function(path)
            if path == "MinimapBackdrop.ExternalEventURLButton" then return promo end
            if path == "ExpansionLandingPageMinimapButton" then return landing end
            return nil
        end,
        Register = function(_, name, val) modules[name] = val end,
        Mark = function(_, o, k, v)
            local t = marks[o]
            if not t then t = {} marks[o] = t end
            t[k] = v
        end,
        Marked = function(_, o, k)
            local t = marks[o]
            return t and t[k] or nil
        end,
        InCombat = function() return false end,
        AfterCombat = function() end,
        Print = function() end,
        DB = function() return db end,
    }
    env.InCombatLockdown = function() return false end
    env.UnitAffectingCombat = function() return false end

    local Widget = LoadRealWidget(env, ns)
    local origShowWatch = Widget.ShowWatch
    Widget.ShowWatch = function(self, obj, fn)
        watchCalls[obj] = (watchCalls[obj] or 0) + 1
        return origShowWatch(self, obj, fn)
    end

    local chunk
    if _VERSION == "Lua 5.1" then
        chunk = assert(loadfile(root .. "/Modules/Minimap/Minimap.lua"))
        setfenv(chunk, env)
    else
        chunk = assert(loadfile(root .. "/Modules/Minimap/Minimap.lua", "t", env))
    end
    chunk("MonetUI", ns)

    local M = assert(modules.Minimap, "Minimap 模块未注册")
    local ApplyButtons = assert(Upvalue(M.HandleCommand, "ApplyButtons"), "找不到 ApplyButtons 闭包")
    local Restore = assert(Upvalue(M.SetEnabled, "Restore"), "找不到 Restore 闭包")
    assert(SetUpvalue(Restore, "original", { objects = {} }), "初始化 original 快照表失败")

    -- 1) 开启两开关：源头断流，且不挂 ShowWatch
    ApplyButtons()
    check(promo.shown == false and promo.alpha == 0 and landing.shown == false and landing.alpha == 0,
        "hidePromo 与 hideLanding 开启后两按钮均隐藏且 alpha=0")
    check(promo.events["EXTERNAL_EVENT_URL_CHANGED"] == nil and ER:OwnerCount("Minimap.OnScaleUpdated", promo) == 0,
        "hidePromo 事件与 Minimap.OnScaleUpdated 回调均已断流")
    check(ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 0,
        "hideLanding 的 OverlayChanged 回调已注销（重显源头切断）")
    local allGarrisonGone = true
    for _, ev in ipairs(GARRISON_EVENTS) do
        if landing.events[ev] ~= nil then allGarrisonGone = false end
    end
    check(allGarrisonGone, "hideLanding 的 12 个 Garrison 事件全部退订")
    local pulseGone = true
    for _, name in ipairs(PULSE_EVENTS) do
        if ER:OwnerCount(name, landing) ~= 0 then pulseGone = false end
    end
    check(pulseGone, "hideLanding 4 个 pulse 回调由原生 OnHide 自动注销")
    check(watchCalls[promo] == nil and watchCalls[landing] == nil,
        "断流成功后两按钮 ShowWatch 调用次数均为 0（无 HookScript/轮询登记）")
    check(Widget:IsFrameCut(promo) == true and Widget:IsFrameCut(landing) == true
        and rawget(promo, "muiCutEvents") == nil and rawget(landing, "muiCutEvents") == nil,
        "断流账本记于 Mark 旁表，按钮实例上零新增 Lua 字段")
    check(rawget(promo, "UpdateTransform") == nil and promo.UpdateTransform == origTransformFn
        and rawget(landing, "OnOverlayChanged") == nil,
        "未覆写 UpdateTransform / OnOverlayChanged 方法引用")

    -- 2) 推事件与 EventRegistry 广播：不走 ShowWatch 也稳在隐藏；旁观者回调不受影响
    local beforeRefresh, beforeLandingRefresh, beforeTransform =
        stats.refreshCalls, stats.landingRefresh, stats.transformCalls
    if promo.events["EXTERNAL_EVENT_URL_CHANGED"] then promo:OnEvent("EXTERNAL_EVENT_URL_CHANGED") end
    for _, ev in ipairs(GARRISON_EVENTS) do
        if landing.events[ev] then landing:OnEvent(ev) end
    end
    ER:TriggerEvent("Minimap.OnScaleUpdated", 1.25)
    ER:TriggerEvent("ExpansionLandingPage.OverlayChanged")
    check(promo.shown == false and landing.shown == false
        and stats.refreshCalls == beforeRefresh and stats.landingRefresh == beforeLandingRefresh
        and stats.transformCalls == beforeTransform,
        "URL 事件 + 12 个 Garrison 事件 + 两路 EventRegistry 广播均无法再拉起隐藏按钮")
    check(bystanderFired == 2, "旁观者的同名 EventRegistry 回调不受牵连（仍照常触发 2 次）")

    -- 幂等重复套用
    for _ = 1, 3 do ApplyButtons() end
    check(ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 0 and watchCalls[promo] == nil,
        "重复套用幂等：回调保持 0，ShowWatch 仍为 0")

    -- 3) 关闭开关：完整恢复原订阅（关开关免 /reload）
    settings.hidePromo = false
    settings.hideLanding = false
    ApplyButtons()
    check(Widget:IsFrameCut(promo) == false and Widget:IsFrameCut(landing) == false,
        "关闭开关后断流账本清空")
    check(promo.events["EXTERNAL_EVENT_URL_CHANGED"] == true, "活动链接恢复 EXTERNAL_EVENT_URL_CHANGED 订阅")
    if hasTransform then
        check(ER:OwnerCount("Minimap.OnScaleUpdated", promo) == 1
            and ER:OwnerHasFn("Minimap.OnScaleUpdated", promo, origTransformFn),
            "活动链接恢复 1 份原引用 Minimap.OnScaleUpdated 回调（无双份）")
    else
        check(ER:OwnerCount("Minimap.OnScaleUpdated", promo) == 0 and rawget(promo, "UpdateTransform") == nil,
            "forever 快照无 UpdateTransform 时不造字段、不造回调")
    end
    check(ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 1
        and ER:OwnerHasFn("ExpansionLandingPage.OverlayChanged", landing, landingMixin.OnOverlayChanged),
        "着陆页恢复 1 份原引用 OverlayChanged 回调")
    if landingModeGarrison then
        local allBack = true
        for _, ev in ipairs(GARRISON_EVENTS) do if landing.events[ev] ~= true then allBack = false end end
        check(allBack, "Garrison 模式恢复全部 12 个事件订阅")
    end

    -- 恢复后真实触发一次，确认原生链工作
    local r0, l0 = stats.refreshCalls, stats.landingRefresh
    ER:TriggerEvent("ExpansionLandingPage.OverlayChanged")
    if promo.events["EXTERNAL_EVENT_URL_CHANGED"] then promo:OnEvent("EXTERNAL_EVENT_URL_CHANGED") end
    check(stats.refreshCalls == r0 + 1 and stats.landingRefresh == l0 + 1 and promo.shown == true and landing.shown == true,
        "恢复订阅后原生 Refresh / RefreshButton 正常响应事件")

    -- 4) 反复开关 3 轮不叠回调
    for _ = 1, 3 do
        settings.hidePromo, settings.hideLanding = true, true
        ApplyButtons()
        assert(ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 0)
        settings.hidePromo, settings.hideLanding = false, false
        ApplyButtons()
        assert(ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 1)
    end
    check(true, "连续 3 轮开关切换，OverlayChanged 回调始终 0/1 不叠加")

    -- 5) 隐藏态直接走模块总还原 Restore()：订阅也必须恢复
    settings.hidePromo, settings.hideLanding = true, true
    ApplyButtons()
    Restore()
    check(promo.events["EXTERNAL_EVENT_URL_CHANGED"] == true
        and ER:OwnerCount("ExpansionLandingPage.OverlayChanged", landing) == 1
        and Widget:IsFrameCut(promo) == false and Widget:IsFrameCut(landing) == false,
        "M:Restore() 总还原路径同样恢复两按钮订阅")
end

local file = assert(io.open(root .. "/Modules/Minimap/Minimap.lua", "r"))
local source = file:read("*a")
file:close()
local codeOnly = {}
for line in (source .. "\n"):gmatch("(.-)\r?\n") do
    codeOnly[#codeOnly + 1] = line:gsub("%-%-.*$", "")
end
local codeText = table.concat(codeOnly, "\n")
check(not codeText:find("%.UpdateTransform%s*=[^=]") and not codeText:find("UpdateTransform%s*=%s*function")
    and not codeText:find("%.OnOverlayChanged%s*=[^=]"),
    "源码静态检查：不存在对 UpdateTransform / OnOverlayChanged 方法槽的赋值覆盖")

RunModel("12.1.7 活动链接 + 着陆页 Garrison 模式", true, true)
RunModel("forever 活动链接 + 着陆页 Overlay 模式", false, false)

print(string.format("结果：%d PASS, %d FAIL", pass, fail))
if fail > 0 then os.exit(1) end
print("ALL PASS")
