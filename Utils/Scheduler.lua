-- Utils/Scheduler.lua
-- 统一帧驱动调度器：一个主帧替掉各功能自建的 OnUpdate 驱动帧；intervalMs <= 0 = 每帧订阅（回调收 elapsed，秒），有活才 Show、最后一个订阅走了就 Hide。
-- 纪律 ①-③：回调一律 pcall（一路抛错不能吞掉同拍其余订阅，失败只印前两条）；回调里再注册 = 遍历中插键（Lua 5.1 未定义）⇒ 先进 pending 下一拍并入；intervalMs 收毫秒、elapsed 是秒，只在入口换算一次。
-- 纪律 ④-⑤：回调签名只能是 `(elapsed)`（本调度器只投一个参数，不像 SetScript 的 (self, elapsed)）；注册必须带标签 `Every(ms, fn, "模块:用途")` —— 本客户端无 debug 表，标签是 /mui perf 里唯一能回答「#5 是谁」的东西。

local ADDON_NAME, ns = ...

local Scheduler = {}
ns.Scheduler = Scheduler

--- 诊断数据面版本号（`/mui perf` 会打出来）：每次改 Snapshot 行结构或账本语义就 +1 —— 避免「以为装了新代码、其实还在跑旧版」，不必靠猜字段。
--- 1 = 订阅明细 + 聚合；2 = 加外部驱动账（Profile / ExternalSnapshot）+ Snapshot 行带 where；3 = where 换成注册处显式传的 tag。
Scheduler.diagRev = 3

local masterFrame, masterAnim = nil, nil
local masterRunning = false
local masterAnimLast = 0
local subs = {}   -- id -> { intervalSec, fn, acc, active }
local pending = {}   -- 本拍注册的订阅（下一拍才并入 subs）
local frameSubs = {} -- id -> 每帧订阅；有每帧工作时才遍历这张表
local timedSubs = {} -- id -> 定频订阅；没有每帧工作时由 AnimationGroup 驱动
local nextSubId = 1
local ticking = false

local failures = {}   -- id -> 这一路被静默掉的失败次数
local timings = {}    -- id -> { calls, cost, max }（秒）

-- 聚合账：逐路明细在注销时删掉（id 单调递增，留着就是每次注册攒一行永不回收的垃圾），总数留在 totals 里，`Count()` 的第二返回值读它。
local totals = { calls = 0, cost = 0, failures = 0 }

--- 外部计时账：Widget 的三张 watch 表（hover / show / poll）不是本表的订阅（各自建帧、没有 id 也没有 intervalSec），
--- 但同样要能在 `/mui perf` 里看到 —— 全仓自建 OnUpdate 驱动有 50 处，只看在册订阅等于瞎。
--- 另开一本而不塞进 timings：Snapshot 行格式按订阅写死，混进字符串 key 会让 PrintStats 的 `%d` 直接抛错；数据面分开、打印时合并。
local external = {}   -- key -> { label, calls, cost, max }（秒）

local function RecordExternal(key, label, dt)
    local st = external[key]
    if not st then
        st = { label = label or tostring(key), calls = 0, cost = 0, max = 0 }
        external[key] = st
    end
    if not dt or dt <= 0 then dt = 0 end
    st.calls = st.calls + 1
    st.cost = st.cost + dt
    if dt > st.max then st.max = dt end
end

local function HasWork()
    return next(subs) ~= nil or next(pending) ~= nil
end

--- 失败记账。`dead` = 回调跑完之后这一路已经不在册（回调自己把自己注销了）：那时 `failures[id]` 刚被 Unregister 清掉，
--- 再写一笔就会把它复活成"僵尸行"，所以只进聚合账 + 打一条，不落明细。
local function ReportFailure(id, err, dead)
    totals.failures = totals.failures + 1
    if dead then
        print("|cffff6b6b[MonetUI]|r Scheduler 订阅 #" .. tostring(id) .. "（回调里已注销）: " .. tostring(err))
        return
    end
    local n = (failures[id] or 0) + 1
    failures[id] = n
    if n == 1 then
        print("|cffff6b6b[MonetUI]|r Scheduler 订阅 #" .. tostring(id) .. ": " .. tostring(err))
    elseif n == 2 then
        -- 第二条才说"后面的不再打印"：只静默、什么都不提示，会让人以为错误只发生了一次。
        print("|cffff6b6b[MonetUI]|r 订阅 #" .. tostring(id) .. " 的失败会继续被静默（同一订阅只提示两次）")
    end
end

--- 计时源：`GetTime()` 的粒度量不到一帧里的微小差值（1.60 上每一路都是 累计 0.000s / 峰值 0.000s，18083 次调用全归零），
--- 「找最贵的一路」整个失效。这台客户端有 `debugprofilestop`（type=function、返回**毫秒**且带四位小数）⇒ 优先用它，没有才退 GetTime。
--- 两者都读不到就不计时：一个回调都不许因为仪表而抛。
local HaveProfileStop = type(_G.debugprofilestop) == "function"

local function Now()
    if HaveProfileStop then
        local ok, v = pcall(_G.debugprofilestop)
        if ok and type(v) == "number" then return v / 1000 end
    end
    if type(GetTime) == "function" then
        local ok, v = pcall(GetTime)
        if ok and type(v) == "number" then return v end
    end
    return nil
end

--- 单路耗时。换源之后绝对值终于可信，但**排序找最贵的那一路**仍是主要用途。
local function RecordCost(id, dt)
    if not dt or dt <= 0 then dt = 0 end
    local st = timings[id]
    if not st then
        st = { calls = 0, cost = 0, max = 0 }
        timings[id] = st
    end
    st.calls = st.calls + 1
    st.cost = st.cost + dt
    if dt > st.max then st.max = dt end
    totals.calls = totals.calls + 1
    totals.cost = totals.cost + dt
end

--- pcall 在这里、不在调用点：一个订阅的失败不能影响同拍其余订阅。每帧订阅收 elapsed，定频订阅**不收参数**（有的回调看 `...`）。
--- 计时与 pcall **都只在 dev 版做**（与 EventBus.Dispatch 同口径）：`Now()` 内部是 `pcall(debugprofilestop)`，
--- 每帧订阅每拍两次调用；`pcall(sub.fn)` 在 13 路每帧订阅上就是每帧 13 次受保护调用 —— 发布版纯开销，
--- 而 `/mui perf` 本来也只在 dev 版可用。发布版直调后，单个回调抛错会中断本拍后续订阅（这是已接受的取舍：
--- 客户端仍会报出那条错，比"每帧为所有订阅买一次 pcall"便宜得多）。
local function Invoke(id, sub, elapsed)
    if not ns.dev then
        if sub.intervalSec <= 0 then return sub.fn(elapsed) end
        return sub.fn()
    end
    local before = Now()
    local ok, err
    if sub.intervalSec <= 0 then
        ok, err = pcall(sub.fn, elapsed)
    else
        ok, err = pcall(sub.fn)
    end
    -- 回调可能**把自己注销**（Toast 播完就摘掉动画订阅）：那一拍 Unregister 刚把 `timings[id]` / `failures[id]` 删掉，
    -- 这里再记一笔就会把它们复活成"僵尸账"（calls 停在 1、永不更新，在 /mui perf 里照样占一行）。只在**仍活着**时落明细，错误照旧报。
    if before and sub.active then
        local after = Now()
        RecordCost(id, (before and after) and (after - before) or nil)
    end
    if not ok then ReportFailure(id, err, not sub.active) end
end

local function MasterTick(elapsed)
    ticking = true
    if next(pending) ~= nil then
        local fresh = pending
        pending = {}
        for id, sub in pairs(fresh) do
            -- 注册完又被自己摘掉的（active=false）不并入。
            if sub.active then
                subs[id] = sub
                if sub.intervalSec <= 0 then frameSubs[id] = sub else timedSubs[id] = sub end
            end
        end
    end
    local function tickSet(set)
      for id, sub in pairs(set) do
        if sub.active then
            sub.acc = sub.acc + elapsed
            if sub.intervalSec <= 0 or sub.acc >= sub.intervalSec then
                if sub.intervalSec <= 0 then
                    sub.acc = 0
                    Invoke(id, sub, elapsed)
                else
                    sub.acc = sub.acc - sub.intervalSec
                    Invoke(id, sub, nil)
                end
            end
        end
      end
    end
    -- When a frame subscriber exists, both sets must advance.  Otherwise the
    -- animation driver only wakes for timed work, so skip frameSubs entirely.
    if next(frameSubs) ~= nil then tickSet(frameSubs); tickSet(timedSubs)
    else tickSet(timedSubs) end
    ticking = false
end

local function HasFrameWork()
    for _, sub in pairs(subs) do
        if sub.active and sub.intervalSec <= 0 then return true end
    end
    for _, sub in pairs(pending) do
        if sub.active and sub.intervalSec <= 0 then return true end
    end
    return false
end

local function GetMaster()
    if not masterFrame then
        masterFrame = CreateFrame("Frame")
        masterFrame:Hide()
        masterFrame:SetScript("OnUpdate", function(_, elapsed) MasterTick(elapsed) end)
        -- 没有每帧订阅时用 AnimationGroup 的 OnLoop 每 0.05s 驱动一次：客户端在两次回调之间不跑 Lua，
        -- 比 OnUpdate 每帧空转省一大截。有每帧订阅（光标拖尾 / 提示框跟随）时仍切回 OnUpdate，保住 60Hz 手感。
        masterAnim = masterFrame:CreateAnimationGroup()
        masterAnim:SetLooping("REPEAT")
        local step = masterAnim:CreateAnimation()
        step:SetDuration(0.05)
        masterAnim:SetScript("OnLoop", function()
            local now = Now() or 0
            local dt = masterAnimLast > 0 and (now - masterAnimLast) or 0.05
            masterAnimLast = now
            MasterTick(dt > 0 and dt or 0.05)
        end)
    end
    return masterFrame
end

local function ApplyMode()
    if not masterRunning or not masterFrame then return end
    if HasFrameWork() then
        if masterAnim then pcall(masterAnim.Stop, masterAnim) end
        masterFrame:SetScript("OnUpdate", function(_, elapsed) MasterTick(elapsed) end)
    else
        masterFrame:SetScript("OnUpdate", nil)
        if masterAnim then pcall(masterAnim.Play, masterAnim) end
    end
end

local function EnsureRunning()
    local f = GetMaster()
    if masterRunning then
        ApplyMode()
        return
    end
    masterRunning = true
    masterAnimLast = 0
    f:Show()
    ApplyMode()
end

--- 没事可做就收帧。pending 也算活：主帧藏了，攒着的订阅就永远并不进来。
local function SyncRunning()
    if HasWork() then
        EnsureRunning()
        return
    end
    if masterAnim then pcall(masterAnim.Stop, masterAnim) end
    if masterFrame and masterFrame:IsShown() then masterFrame:Hide() end
    masterRunning = false
end

--- `intervalMs` 是**毫秒**（调用点都按毫秒写），而 OnUpdate 给的 `elapsed` 是**秒** —— 只在这里换算一次。
--- 直接把 250 当阈值存进去 = 「250 秒一次」：姓名板守卫和鼠标提示兜底扫描实际几分钟才跑一拍，且不报错、看起来还在工作。
--- 标签只用于诊断：`/mui perf` 里 `#5` 这种编号说明不了任何事。为什么由注册处显式传、而不是自动取源码位置：
--- 本客户端（1.60.1 / 70862）**根本没有 `debug` 表**（实测 debug=false · getinfo=false），「按栈层取」「按函数取」两版都只返回 nil；
--- 下面 WhereOf 只作「有 debug 的客户端」的兜底，本客户端恒 nil。裸名 `debug` 会被 `tools.wuxian.check` 判成 missing-lib，
--- 所以只 rawget 一次用 local 持有：行为不变，只是让静态闸门看得见「先探后用」。
local debugLib = rawget(_G, "debug")

local function WhereOf(fn)
    if type(debugLib) ~= "table" or type(debugLib.getinfo) ~= "function" then return nil end
    local ok, info = pcall(debugLib.getinfo, fn, "S")
    if not ok or type(info) ~= "table" then return nil end
    local src = info.short_src or info.source
    if type(src) ~= "string" or src == "" then return nil end
    -- 只留文件名，路径对读日志的人没有价值
    local name = src:match("[^\\/]+$") or src
    local line = tonumber(info.linedefined) or tonumber(info.currentline)
    if not line or line <= 0 then return name end
    return string.format("%s:%d", name, line)
end

--- 诊断能力自检（`/mui perf diag`）：遇到「诊断字段是空的」，先跑这个看客户端到底给了什么。
function Scheduler:ProbeDebug()
    local out = {
        hasDebug = type(debugLib) == "table",
        hasGetinfo = (type(debugLib) == "table" and type(debugLib.getinfo) == "function"),
    }
    if not out.hasGetinfo then return out end
    local sample = function() return 1 end
    local okF, infoF = pcall(debugLib.getinfo, sample, "S")
    if okF and type(infoF) == "table" then
        out.fn = string.format("%s:%s", tostring(infoF.short_src), tostring(infoF.linedefined))
    else
        out.fn = "失败：" .. tostring(infoF)
    end
    local okL, infoL = pcall(debugLib.getinfo, 1, "Sl")
    if okL and type(infoL) == "table" then
        out.level = string.format("%s:%s", tostring(infoL.short_src), tostring(infoL.currentline))
    else
        out.level = "失败：" .. tostring(infoL)
    end
    return out
end

function Scheduler:Every(intervalMs, fn, label)
    if type(fn) ~= "function" then return nil end
    local id = nextSubId
    nextSubId = nextSubId + 1
    local sub = {
        intervalSec = (tonumber(intervalMs) or 0) / 1000,
        fn = fn,
        acc = 0,
        active = true,
        tag = label or WhereOf(fn),
    }
    if ticking then
        -- 遍历中插键是未定义行为：延后一拍生效（纪律 2）。
        pending[id] = sub
    else
        subs[id] = sub
        if sub.intervalSec <= 0 then frameSubs[id] = sub else timedSubs[id] = sub end
    end
    EnsureRunning()
    return id
end

function Scheduler:EveryFrame(fn, label)
    return self:Every(0, fn, label)
end

-- 同帧脏标记合并（oUF Tags stringsToUpdate 的同类）：同一帧里对同一个 key 反复 Coalesce
-- 只保留最后一次的 fn，下一帧统一执行一次。key 可以是任意非 nil 值（常用框体表）；
-- 入队顺序保持首次标记顺序，flush 期间再 Coalesce 会自然落进下一帧的新表。
-- 用 C_Timer.After(0) 而不是常驻 EveryFrame 订阅：没事时零驱动、不占 Scheduler 的每帧通道。
local coalesceQueue = {}   -- { key, ... }
local coalesceFns = {}     -- key -> fn（同帧覆盖）
local coalesceArmed = false

local function FlushCoalesced()
    coalesceArmed = false
    local keys, fns = coalesceQueue, coalesceFns
    coalesceQueue, coalesceFns = {}, {}
    for i = 1, #keys do
        local key = keys[i]
        local fn = fns[key]
        if fn then
            fns[key] = nil
            local ok, err = pcall(fn, key)
            if not ok then
                totals.failures = totals.failures + 1
                if ns.dev then
                    print("|cffff6b6b[MonetUI]|r 同帧合并回调失败: " .. tostring(err))
                end
            end
        end
    end
end

--- 把 `fn(key)` 记进下一帧统一执行；同一帧同一 key 只跑最后一次登记的那个 fn。
--- 不依赖 Scheduler 主帧，C_Timer 不在时退化为立即执行（合并失效但行为正确）。
function Scheduler:Coalesce(key, fn)
    if key == nil or type(fn) ~= "function" then return end
    if coalesceFns[key] == nil then coalesceQueue[#coalesceQueue + 1] = key end
    coalesceFns[key] = fn
    if coalesceArmed then return end
    coalesceArmed = true
    local timer = _G.C_Timer
    if type(timer) == "table" and type(timer.After) == "function" then
        timer.After(0, FlushCoalesced)
    else
        FlushCoalesced()
    end
end

--- 同步路径（切目标 / Apply / 自查）要立刻看到最新文本时调用：把攒着的一批当场刷掉。
function Scheduler:FlushCoalesced()
    FlushCoalesced()
end

function Scheduler:Unregister(id)
    if not id then return end
    -- 两张表都要查：可能是本拍刚注册、还没并进来的那一路。
    local sub = pending[id]
    pending[id] = nil
    if sub then sub.active = false end
    sub = subs[id]
    subs[id] = nil
    if sub then
        sub.active = false
        frameSubs[id] = nil
        timedSubs[id] = nil
    end
    -- 明细跟着订阅走，聚合账留着。
    timings[id] = nil
    failures[id] = nil
    SyncRunning()
end

function Scheduler:StopAll()
    for id, sub in pairs(subs) do sub.active = false subs[id] = nil end
    for id in pairs(frameSubs) do frameSubs[id] = nil end
    for id in pairs(timedSubs) do timedSubs[id] = nil end
    for id, sub in pairs(pending) do sub.active = false pending[id] = nil end
    SyncRunning()
end

--- 在册订阅数。第二个返回值是聚合账（老调用点只接一个，行为不变）。
function Scheduler:Count()
    local n = 0
    for _ in pairs(subs) do n = n + 1 end
    local waiting = 0
    for _ in pairs(pending) do waiting = waiting + 1 end
    return n, {
        running = n,
        pending = waiting,
        calls = totals.calls,
        cost = totals.cost,
        failures = totals.failures,
    }
end

--- 给「按需挂 / 摘的 OnUpdate 驱动」套一层计时壳。施法条、名板投射条、属性面板、滚动条拖动都是**只在干活时存在**的每帧回调：
--- 搬成常驻订阅会空闲也每帧空转，但它们恰恰是战斗中最密的每帧路径，所以驱动照旧自己 SetScript("OnUpdate", Scheduler:Profile(key, label, fn))，
--- 挂上期间每拍记一笔到 external 账（与订阅表分开：Snapshot 行格式按 intervalSec 写死，字符串 key 会让 PrintStats 的 `%d` 抛错）。
--- 壳**不 pcall、不吞错、不改参数**：原回调抛错照旧冒到客户端，那是既有行为。
function Scheduler:Profile(key, label, fn)
    if not key or type(fn) ~= "function" then return fn end
    -- 计时壳只在 dev 版生成。发布版返回原函数：以前每拍仍付两次 `Now()`（各一次 `pcall(debugprofilestop)`），
    -- 聊天输入框渐隐那一路 47 分钟累计 170,860 次、记账本身 1.97s —— 比被记账的回调还贵。
    if not ns.dev then return fn end
    return function(...)
        local before = Now()
        fn(...)
        local after = Now()
        RecordExternal(key, label, (before and after) and (after - before) or nil)
    end
end

--- 外部驱动的数据面（`/mui perf` 与 PrintStats 读它）。按累计耗时排序。
function Scheduler:ExternalSnapshot()
    local rows = {}
    for key, st in pairs(external) do
        rows[#rows + 1] = {
            key = key,
            label = st.label,
            calls = st.calls,
            cost = st.cost,
            max = st.max,
        }
    end
    table.sort(rows, function(a, b) return a.cost > b.cost end)
    return rows
end

--- 清零全部计时账（订阅明细 + 聚合 + 外部驱动），**不动订阅本身**。
--- 峰值（max）是历史最高：改完一处想看「现在多少钱」不清零就永远读旧尖峰（InfoBar 那次 24.5ms 就是靠清零前后对比才确认是它）。
function Scheduler:ResetCosts()
    for id in pairs(timings) do timings[id] = nil end
    for id in pairs(failures) do failures[id] = nil end
    for key in pairs(external) do external[key] = nil end
    totals.calls, totals.cost, totals.failures = 0, 0, 0
end

--- 逐路数据面：按累计耗时排序（最贵的在最前），只读、不改任何状态。
function Scheduler:Snapshot()
    local rows = {}
    for id, sub in pairs(subs) do
        local st = timings[id] or { calls = 0, cost = 0, max = 0 }
        rows[#rows + 1] = {
            id = id,
            intervalSec = sub.intervalSec,
            everyFrame = sub.intervalSec <= 0,
            active = sub.active,
            calls = st.calls,
            cost = st.cost,
            max = st.max,
            failures = failures[id] or 0,
            tag = sub.tag,
        }
    end
    table.sort(rows, function(a, b) return a.cost > b.cost end)
    local waiting = 0
    for _ in pairs(pending) do waiting = waiting + 1 end
    return rows, {
        running = #rows,
        pending = waiting,
        calls = totals.calls,
        cost = totals.cost,
        failures = totals.failures,
    }
end

--- 把账印出来（诊断入口；一次印完，调用点自己决定何时触发）。
function Scheduler:PrintStats()
    local rows, stats = self:Snapshot()
    print(("|cffbebfb3[MonetUI] Scheduler|r 在册 %d · 等一拍 %d · 累计调用 %d 次 / %0.3f 秒 · 被静默的失败 %d")
        :format(stats.running, stats.pending, stats.calls, stats.cost, stats.failures))
    for i = 1, #rows do
        local row = rows[i]
        -- 峰值六位小数：单次常在几十微秒，三位会全打成 0.000s（11-05 实测）
        print(("  #%d %s · 调用 %d · 累计 %0.4fs · 峰值 %0.6fs · 失败 %d   %s"):format(
            row.id,
            row.everyFrame and "每帧" or ("%0.3fs"):format(row.intervalSec),
            row.calls, row.cost, row.max, row.failures,
            row.tag or "（未标名）"))
    end
    local ext = self:ExternalSnapshot()
    if #ext > 0 then
        print(("  — 外部驱动 %d 路（按需挂摘，不进订阅表）—"):format(#ext))
        for i = 1, #ext do
            local row = ext[i]
            print(("  %s · 调用 %d · 累计 %0.4fs · 峰值 %0.6fs"):format(
                row.label, row.calls, row.cost, row.max))
        end
    end
    return #rows
end

return Scheduler
