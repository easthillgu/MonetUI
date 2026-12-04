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

-- Refcount 收缩后按存活单位重注册；没人听了就整体 UnregisterEvent，否则死单位会永远留在 RegisterUnitEvent 的 filter 里。
local function ResyncUnitFilter(event)
    local list = callbacks[event]
    local plainCount = (list and #list) or 0
    local sets = unitSets[event]
    -- 关键边界（与 RegisterUnit 里那条必须对称）：同一事件上只要还有普通 Register 回调，引擎就必须保持
    -- 「全单位」投递；RegisterUnitEvent 会顶掉 RegisterEvent 的整事件投递，残留的普通回调就只在那几个单位上触发。
    if sets and plainCount == 0 then
        local units = {}
        for u in pairs(sets) do units[#units + 1] = u end
        if #units > 0 then
            pcall(frame.RegisterUnitEvent, frame, event, unpack(units))
            return
        end
        unitSets[event] = nil
    end
    if plainCount > 0 then
        if not registered[event] then
            registered[event] = true
            pcall(frame.RegisterEvent, frame, event)
        end
        return
    end
    local listeners = unitListeners[event]
    if listeners and #listeners > 0 then return end
    unitListeners[event] = nil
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

    if not registered[event] then
        registered[event] = true
        -- Internal MONETUI_* events are fired by Fire(): the shared frame must never RegisterEvent them.
        if not string.find(event, "^MONETUI_") then
            -- EnsureFrame() 必须在 pcall 之外先求值：pcall(frame.RegisterEvent, EnsureFrame(), event) 会在 pcall 外索引仍是 nil 的 `frame`；未知 / 受限事件绝不能中止模块初始化。
            local f = EnsureFrame()
            -- 零售服删掉 / 改名了的事件（例如 WORLD_MAP_UPDATE）不必在登录时报一行：先问 C_EventUtils.IsEventValid 认不认，没有这个 API 的客户端退回 pcall 兜底。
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
    end
    return callback
end

--- Subscribe to a unit event, filtered to one unit token.
function EventBus:RegisterUnit(event, unit, callback)
    if type(event) ~= "string" or type(unit) ~= "string" then return end
    if type(callback) ~= "function" then return end

    EnsureFrame()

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

    -- **同一事件上已经有普通 Register 回调时不能设单位过滤**：RegisterUnitEvent 会顶掉 RegisterEvent 的整事件投递，
    -- 普通回调从此只在那几个单位上触发。这时退成普通注册，单位过滤交给 Dispatch 自己做（它本来就按 entry.unit 比）。
    local plain = callbacks[event]
    if plain and #plain > 0 then
        if not registered[event] then
            registered[event] = true
            pcall(frame.RegisterEvent, frame, event)
        end
        return callback
    end

    local units = {}
    for u in pairs(sets) do
        units[#units + 1] = u
    end
    local ok = pcall(frame.RegisterUnitEvent, frame, event, unpack(units))
    if not ok and not registered[event] then
        registered[event] = true
        pcall(frame.RegisterEvent, frame, event)
    end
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
