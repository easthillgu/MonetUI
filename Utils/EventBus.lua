-- Utils/EventBus.lua
-- Event bus: decoupled pub/sub between Core and the modules.
-- Events are registered *lazily* (only what a module actually asked for): on the Forever client a restricted / unknown event raises, so never register a fixed list, and never touch COMBAT_LOG_EVENT_UNFILTERED. Callbacks always receive the event name first.

local ADDON_NAME, ns = ...

local EventBus = {}
ns.EventBus = EventBus

local callbacks     = {}   -- event -> ordered list of callbacks
local unitListeners = {}   -- event -> ordered list of { unit = unit, cb = cb }
local unitSets      = {}   -- event -> { unit -> refcount }
local registered    = {}   -- event -> true (plain RegisterEvent already done)
local frame

-- 复用同一张 scratch 表做派发快照：UNIT_AURA / UNIT_POWER_UPDATE 等高频事件每派发都稳定分配 1~2 张表 = 持续 GC 压力。
-- dispatchDepth 防重入：重入时内层退回「每次新建」，绝不污染外层正在用的 buffer。
local dispatchScratch = {}
local dispatchDepth = 0

-- 每个事件只报第一次失败（高频事件逐次 print 会刷屏，违反「失败一次性 print 警告」）；
-- 计数留着：第二次提示「后续被静默」，免得玩家以为错误只发生了一次，将来 `/mui` 诊断也能读。
local reported = {}

--- 每个事件被静默掉的失败次数（诊断用；不要在热路径里调用）。
function EventBus:FailureCounts()
    local copy = {}
    for event, n in pairs(reported) do copy[event] = n end
    return copy
end

local function Report(event, err)
    local key = tostring(event)
    local n = (reported[key] or 0) + 1
    reported[key] = n
    if n == 1 then
        print("|cffff6b6b[MonetUI]|r EventBus '" .. key .. "': " .. tostring(err))
    elseif n == 2 then
        -- 第二条才说"后面的不再打印"：只静默、什么都不提示，会让人以为错误只发生了一次。
        print("|cffff6b6b[MonetUI]|r EventBus '" .. key .. "' 的失败会继续被静默（同一事件只提示一次）")
    end
end

local function EnsureFrame()
    if frame then return frame end
    frame = CreateFrame("Frame")
    frame:SetScript("OnEvent", function(_, event, ...)
        EventBus:Dispatch(event, ...)
    end)
    return frame
end

--- 派发一个回调：dev 版逐回调 pcall + 首次失败提示；发布版直接调用。
--- 高频事件（UNIT_AURA / UNIT_POWER_UPDATE）上每回调一次 pcall 是恒定开销，发布版没有诊断需求。
local function Invoke(cb, event, ...)
    if not ns.dev then return cb(event, ...) end
    local ok, err = pcall(cb, event, ...)
    if not ok then Report(event, err) end
end

local function RemoveFromList(list, value)
    for i = #list, 1, -1 do
        if list[i] == value then
            table.remove(list, i)
        end
    end
end

-- 引擎注册统一走普通 RegisterEvent：1.60（build 71427）实测 RegisterUnitEvent 在这条共享 frame 上
-- 收不到事件 —— 同一个 UNIT_SPELLCAST_START，RegisterUnit 探针恒 0、旁边一个普通 Register 探针
-- 立刻收到 9 次；给该事件补一个普通 callback 后单位回调也随之恢复。Dispatch 本来就按 entry.unit
-- 精确过滤（见下），全单位投递 + 自己过滤在语义上与 RegisterUnitEvent 完全等价，且没有它的
-- 2 单位上限 / 与 RegisterEvent 互相顶掉 / 早期注册失效这些坑。
-- C_EventUtils.IsEventValid 门照抄自 Register：受限客户端上未知事件不能让模块初始化炸掉。
local function RegisterEngineEvent(event)
    if registered[event] then return end
    registered[event] = true
    if string.find(event, "^MONETUI_") then return end
    local f = EnsureFrame()
    local known = true
    local valid = _G.C_EventUtils and _G.C_EventUtils.IsEventValid
    if type(valid) == "function" then
        local okValid, isValid = pcall(valid, event)
        if okValid then known = isValid and true or false end
    end
    if known then
        local ok, err = pcall(f.RegisterEvent, f, event)
        if not ok then Report(event, err) end
    end
end

-- Refcount 收缩：最后一个监听走了就退掉引擎注册，否则事件会一直往我们身上派发。
local function ResyncUnitFilter(event)
    local list = callbacks[event]
    local listeners = unitListeners[event]
    if (list and #list > 0) or (listeners and #listeners > 0) then
        RegisterEngineEvent(event)
        return
    end
    unitSets[event] = nil
    if frame then pcall(frame.UnregisterEvent, frame, event) end
    registered[event] = nil
end

--- Subscribe to a WoW (or internal) event.
function EventBus:Register(event, callback)
    if type(event) ~= "string" then return end
    if type(callback) ~= "function" then return end

    local list = callbacks[event]
    if not list then
        list = {}
        callbacks[event] = list
    end
    list[#list + 1] = callback

    RegisterEngineEvent(event)
    return callback
end

--- Subscribe to a unit event, filtered to one unit token.
function EventBus:RegisterUnit(event, unit, callback)
    if type(event) ~= "string" or type(unit) ~= "string" then return end
    if type(callback) ~= "function" then return end

    local listeners = unitListeners[event]
    if not listeners then
        listeners = {}
        unitListeners[event] = listeners
    end
    listeners[#listeners + 1] = { unit = unit, cb = callback }

    local sets = unitSets[event]
    if not sets then
        sets = {}
        unitSets[event] = sets
    end
    sets[unit] = (sets[unit] or 0) + 1

    -- 引擎注册统一走普通事件 + Dispatch 按 entry.unit 过滤（见 RegisterEngineEvent 注释）。
    RegisterEngineEvent(event)
    return callback
end

function EventBus:Unregister(event, callback)
    local list = callbacks[event]
    if list then RemoveFromList(list, callback) end

    local listeners = unitListeners[event]
    if listeners then
        local changed = false
        for i = #listeners, 1, -1 do
            if listeners[i].cb == callback then
                local unit = listeners[i].unit
                table.remove(listeners, i)
                local sets = unitSets[event]
                local count = sets and sets[unit]
                if count then
                    if count > 1 then sets[unit] = count - 1 else sets[unit] = nil end
                    changed = true
                end
            end
        end
        if changed then ResyncUnitFilter(event) end
    end

    -- 最后一个回调走了就把引擎注册也退掉：否则那个事件会一直往我们身上派发。
    ResyncUnitFilter(event)
end

function EventBus:UnregisterAll(event)
    callbacks[event] = nil
    unitListeners[event] = nil
    unitSets[event] = nil
    ResyncUnitFilter(event)
end

function EventBus:Dispatch(event, ...)
    -- **先快照再派发**：回调里调 Unregister 会改列表（table.remove 前移），直接遍历会跳过后面几个回调；热路径复用 dispatchScratch，重入时退回一次性分配。
    local list = callbacks[event]
    if list and #list > 0 then
        if dispatchDepth == 0 then
            dispatchDepth = dispatchDepth + 1
            local n = #list
            for i = 1, n do dispatchScratch[i] = list[i] end
            for i = 1, n do
                local cb = dispatchScratch[i]
                dispatchScratch[i] = nil
                Invoke(cb, event, ...)
            end
            dispatchDepth = dispatchDepth - 1
        else
            local snapshot = {}
            for i = 1, #list do snapshot[i] = list[i] end
            for i = 1, #snapshot do
                Invoke(snapshot[i], event, ...)
            end
        end
    end

    local listeners = unitListeners[event]
    if listeners and #listeners > 0 then
        local unit = ...
        if dispatchDepth == 0 then
            dispatchDepth = dispatchDepth + 1
            local n = #listeners
            for i = 1, n do dispatchScratch[i] = listeners[i] end
            for i = 1, n do
                local entry = dispatchScratch[i]
                dispatchScratch[i] = nil
                if entry.unit == unit then
                    Invoke(entry.cb, event, ...)
                end
            end
            dispatchDepth = dispatchDepth - 1
        else
            local snapshot = {}
            for i = 1, #listeners do snapshot[i] = listeners[i] end
            for i = 1, #snapshot do
                local entry = snapshot[i]
                if entry.unit == unit then
                    Invoke(entry.cb, event, ...)
                end
            end
        end
    end
end

--- Fire an internal (non-WoW) event, e.g. "MONETUI_THEME_CHANGED".
function EventBus:Fire(event, ...)
    self:Dispatch(event, ...)
end
