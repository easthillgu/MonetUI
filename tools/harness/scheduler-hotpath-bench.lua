-- scheduler-hotpath-bench.lua
-- 真实 Utils/Scheduler.lua 的每拍开销：dev 版（计时 + pcall）vs 发布版（直调）。
--   lua tools/harness/scheduler-hotpath-bench.lua <root> dev|release [秒]
--
-- 场景：14 路每帧订阅 + 14 路 100ms 订阅（与实机在册规模同量级），60fps 驱动 60 秒。
-- 回调本体故意极轻（一次加法），这样量到的就是**框架**成本；发布版省掉的就是回调整体预算。

local root = arg[1] or "."
local mode = arg[2] or "release"
local seconds = tonumber(arg[3]) or 60

local clock = 0
local frameScript

local frameStub = {}
function frameStub:SetScript(_, fn) frameScript = fn end
function frameStub:Hide() end
function frameStub:Show() end
function frameStub:IsShown() return true end
function frameStub:CreateAnimationGroup()
    return {
        SetLooping = function() end,
        SetScript = function() end,
        CreateAnimation = function() return { SetDuration = function() end } end,
        Play = function() end,
        Stop = function() end,
    }
end

local env = setmetatable({}, { __index = _G })
env._G = env
env.GetTime = function() return clock end
env.debugprofilestop = function() return clock * 1000 end
env.CreateFrame = function() return frameStub end

local ns = { dev = (mode == "dev") }
local chunk
if _VERSION == "Lua 5.1" then
    chunk = assert(loadfile(root .. "/Utils/Scheduler.lua"))
    setfenv(chunk, env)
else
    chunk = assert(loadfile(root .. "/Utils/Scheduler.lua", "t", env))
end
local Scheduler = chunk("MonetUI", ns)

local hits = 0
local function bump() hits = hits + 1 end
for i = 1, 14 do Scheduler:EveryFrame(bump, "bench:frame") end
for i = 1, 14 do Scheduler:Every(100, bump, "bench:interval") end
assert(frameScript, "Scheduler 没挂 OnUpdate")

local ticks = math.floor(seconds * 60)
collectgarbage("collect")
local t0 = os.clock()
for _ = 1, ticks do
    clock = clock + 1 / 60
    frameScript(nil, 1 / 60)
end
local dt = os.clock() - t0
print(string.format("SCHED\t%s\tticks=%d\thits=%d\tms=%.1f\tus_per_tick=%.2f",
    mode, ticks, hits, dt * 1000, dt * 1000 / ticks * 1000))
assert(hits > ticks * 15, "订阅没被驱动")
