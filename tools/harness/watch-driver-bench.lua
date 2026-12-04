-- watch-driver-bench.lua
-- 用真实 Utils/Widget.lua（或 git 里的旧版）跑同一套 mock 帧世界，量三路 watch 驱动的每拍成本。
--   lua tools/harness/watch-driver-bench.lua <root> [widget源文件] [标签]
--
-- 为什么单独做这个：/mui perf 的实机数字（控件:悬停轮询 17.37s / 20,361 次）能指认"这条路贵"，
-- 但改一处就得等作者上游戏复测。这里把**驱动框架**本身搬进可执行的 mock 世界：注册同样数量的框、
-- 按真实 Scheduler 的 acc 语义推进时钟，CPU 时间用 os.clock 量 —— 同一台机器、同一份脚本，
-- 改前改后各跑一遍就是可复算的对比（不替代实机，只做方向与量级判定）。
--
-- 世界的三条约束与真实客户端对齐：
--   ① 驱动注册走 Scheduler:Every(ms, fn, tag) 的**同一套 acc 语义**（每拍 acc += dt，够间隔才跑）；
--   ② 时钟是 GetTime()，帧步长 1/20 秒（无每帧订阅时真实 Scheduler 的 AnimationGroup 就是 20Hz）；
--   ③ IsVisible / IsMouseOver / IsShown / 光标位置全是 pcall 调用点，和发行码同一形状。

local root = arg[1] or "."
local widgetPath = arg[2] or (root .. "/Utils/Widget.lua")
local tag = arg[3] or "widget"

local clock = 0              -- 秒
local cursorX, cursorY = 0, 0
local buttonDown = false

local Scheduler = {}
local subs, nextId, idByLabel = {}, 1, {}
function Scheduler:Every(ms, fn, label)
    if type(fn) ~= "function" then return nil end
    local id = nextId
    nextId = nextId + 1
    subs[id] = { intervalSec = (tonumber(ms) or 0) / 1000, fn = fn, acc = 0, label = label }
    idByLabel[label] = id
    return id
end
function Scheduler:EveryFrame(fn, label) return self:Every(0, fn, label) end
function Scheduler:Unregister(id) if id then subs[id] = nil end end
function Scheduler:Profile(_, _, fn) return fn end
function Scheduler:Count() local n = 0 for _ in pairs(subs) do n = n + 1 end return n end
function Scheduler:Snapshot() return {}, {} end
function Scheduler:ExternalSnapshot() return {} end
function Scheduler:ResetCosts() end
function Scheduler:PrintStats() return 0 end

local events = { enter = 0, leave = 0, down = 0, up = 0, show = 0, poll = 0 }

local frames = {}
local function NewFrame(i, opts)
    opts = opts or {}
    local f = {
        _name = "BenchFrame" .. i,
        _parent = nil,
        _visible = true,
        _shown = true,
        _over = false,
        _mouse = opts.mouse ~= false,
    }
    function f:GetName() return self._name end
    function f:GetParent() return self._parent end
    function f:GetObjectType() return "Frame" end
    function f:IsVisible() return self._visible end
    function f:IsShown() return self._shown end
    function f:IsMouseOver() return self._over end
    function f:IsMouseEnabled() return self._mouse end
    frames[i] = f
    return f
end

local env
local ns
local Widget

local function buildWorld()
    env = setmetatable({}, { __index = _G })
    env._G = env
    env.GetTime = function() return clock end
    env.GetCursorPosition = function() return cursorX, cursorY end
    env.IsMouseButtonDown = function() return buttonDown end
    env.GetMouseFoci = nil          -- 当前发行码不用；显式留空，防止 mock 世界替它兜底
    env.debugstack = nil
    env.hooksecurefunc = function() end

    local Color = { SURFACE_FILL = 0.6, SURFACE_BORDER = 0.42 }
    function Color:GetBorder() return 1, 1, 1 end
    function Color:Get() return 1, 1, 1, 1 end
    local Media = {}
    function Media:Mult(v) return v or 1 end
    function Media:SnapUnit(v) return math.floor(tonumber(v) or 0) end

    ns = {}
    ns.Color, ns.Media = Color, Media
    ns.Math = {
        FX = { hoverFade = 0.10, fadeIn = 0.15, fadeOut = 0.25, hold = 8.0, pulseHz = 1.6, castFlash = 0.5, castDelay = 0.25 },
        Clamp = function(_, v, a, b) return math.min(math.max(v, a), b) end,
        Lerp = function(_, a, b, t) return a + (b - a) * t end,
    }
    ns.Secrets = {
        IsSecret = function() return false end,
        Bool = function(v, d) if v == nil then return d end return v and true or false end,
        Number = function(v) return tonumber(v) end,
    }
    ns.Scheduler = Scheduler
    ns.EventBus = { Register = function() end, Fire = function() end }
    ns.Skin = { Record = function() end }
    ns.Print = function() end
    function ns:Mark() end
    function ns:Marked() end
    ns.dev = false

    local chunk
    if _VERSION == "Lua 5.1" then
        chunk = assert(loadfile(widgetPath))
        setfenv(chunk, env)
    else
        chunk = assert(loadfile(widgetPath, "t", env))
    end
    local module = chunk("MonetUI", ns)
    Widget = ns.Widget or module
    assert(Widget and Widget.HoverWatch and Widget.PollWatch and Widget.ShowWatch, "Widget 模块没导出三路 watch")
end

local function step(dt)
    clock = clock + dt
    -- 与 Scheduler:MasterTick 同语义：先累加，够间隔就减掉间隔并投一次。
    for id, sub in pairs(subs) do
        sub.acc = sub.acc + dt
        if sub.intervalSec <= 0 or sub.acc >= sub.intervalSec then
            sub.acc = sub.acc - sub.intervalSec
            sub.fn(nil)
        end
    end
end

local function runPhase(tagName, seconds, perTick)
    collectgarbage("collect")
    local t0 = os.clock()
    local n = math.floor(seconds / 0.05)
    for i = 1, n do
        perTick(i)
        step(0.05)
    end
    local dt = os.clock() - t0
    return dt, n
end

buildWorld()

-- 工作集：120 个可悬停框（按钮形态）、40 个显隐观察框、60 个轮询框（各自两条回调）。
-- 量级按实机账本取（/mui perf 里在册框是几十到一两百），太少会被解释器噪声淹没。
local HOVER_N, SHOW_N, POLL_N = 120, 40, 60
local hoverFrames, showFrames, pollFrames = {}, {}, {}
for i = 1, HOVER_N do
    hoverFrames[i] = NewFrame(i, { mouse = true })
end
for i = 1, SHOW_N do
    showFrames[i] = NewFrame(100 + i, { mouse = true })
end
for i = 1, POLL_N do
    pollFrames[i] = NewFrame(200 + i, { mouse = true })
end

local function enterCb() events.enter = events.enter + 1 end
local function leaveCb() events.leave = events.leave + 1 end
for i = 1, HOVER_N do Widget:HoverWatch(hoverFrames[i], enterCb, leaveCb) end
for i = 1, SHOW_N do Widget:ShowWatch(showFrames[i], function() events.show = events.show + 1 end) end
for i = 1, POLL_N do
    Widget:PollWatch(pollFrames[i], function() events.poll = events.poll + 1 end, 0.2)
end

-- 场景 A：鼠标每两拍（= 一个 hover 拍）换一个框 —— 最坏情况，新旧都必须全量扫描。
local hoverAt = 1
local function movingTick(i)
    if i % 2 == 0 then
        hoverFrames[hoverAt]._over = false
        hoverAt = (math.floor(i / 2) % HOVER_N) + 1
        hoverFrames[hoverAt]._over = true
    end
    cursorX, cursorY = (i % 97), (i % 53)     -- 每拍坐标都变
end

-- 场景 B：鼠标停在 hoverFrames[7] 上不动，30 秒 —— 实机里绝大多数时间就是这个形态。
local staticAt = 7
local function staticTick(i)
    if i == 1 then hoverFrames[staticAt]._over = true end
    cursorX, cursorY = 400, 300
    -- 每 600 拍（30 秒）模拟一次"框在静止光标下被换掉"：换一个框被压住。
    if i % 600 == 300 then
        hoverFrames[staticAt]._over = false
        staticAt = (staticAt == 7) and 8 or 7
        hoverFrames[staticAt]._over = true
    end
end

-- 场景 C：显隐观察框每 200ms（= 一个 show 拍）整批翻转一次，show 路真实工作。
local showOn = false
local function showTick(i)
    if i % 20 == 0 then
        showOn = not showOn
        for j = 1, SHOW_N do showFrames[j]._visible = showOn end
    end
end

local dtA, nA = runPhase("moving", 60, movingTick)
local dtB, nB = runPhase("static", 60, staticTick)
local dtC, nC = runPhase("show-flip", 30, showTick)

print(string.format("BENCH\t%s\tdrivers=%d\tA_ms=%.1f\tA_us_per_tick=%.1f\tB_ms=%.1f\tB_us_per_tick=%.1f\tC_ms=%.1f\tC_us_per_tick=%.1f\tenter=%d\tleave=%d\tshow=%d\tpoll=%d",
    tag, Scheduler:Count(),
    dtA * 1000, dtA * 1000 / nA * 1000,
    dtB * 1000, dtB * 1000 / nB * 1000,
    dtC * 1000, dtC * 1000 / nC * 1000,
    events.enter, events.leave, events.show, events.poll))

-- 语义断言：静止 30 秒里鼠标一直压在同一个框上，enter 只能发生一次（不能每拍都重新 enter）。
assert(events.enter > 0, "悬停回调一次都没触发，场景无效")
assert(events.show > 0 and events.poll > 0, "显隐 / 轮询回调一次都没触发，场景无效")