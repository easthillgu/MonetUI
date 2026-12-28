-- Utils/Fx.lua
-- 统一动效层（A9）：全仓 UI 过渡走这一个入口，不再各自建 OnUpdate 私有帧。
--
-- 两条路，各管一类效果，但共用**同一条 Scheduler 每帧订阅**（"动效:主循环"）：
--   ① 原生 AnimationGroup（1.60 已确认完整存在）—— 框体 / 贴图的 alpha、缩放过渡。
--      `Fx:Alpha` / `Fx:ScaleX` / `Fx:Play`；group 按「目标对象 + key」缓存在弱表旁表里，
--      每次重播只 RemoveAnimations 后重建动画，不往任何对象写字段（不污染暴雪框）。
--   ② Lua 标量补间 —— 渐隐对象是暴雪控件（聊天页签 / 输入框）或需要按值重涂（InfoBar / Widget hover），
--      以及 Cursor 的连续帧采样，必须留在我们自己的 Lua 里推进；`Fx:Tween` / `Fx:Track`。
--
-- 空闲零开销：没有补间、没有 Track 时立刻注销 Scheduler 订阅（不留空转 OnUpdate）。
-- 动效总开关：`Fx:FadeOn()` 读 `Motion:Fade()`；关掉后调用方直接落终态，不建 AnimationGroup / 不排补间。
--
-- 纪律：
--   * 只给**我们自己的**框体 / 贴图建 AnimationGroup；聊天页签 / 输入框等暴雪受保护对象一律走 `Fx:Tween`。
--   * 绝不往暴雪对象写字段；缓存都在弱键旁表。
--   * 回调由 Scheduler 统一驱动，签名一律 `(elapsed)` 一个参数。

local ADDON_NAME, ns = ...

local Scheduler = ns.Scheduler
local Math = ns.Math

local Fx = {}
ns.Fx = Fx

local groups   = setmetatable({}, { __mode = "k" })  -- [target] = { [key] = AnimationGroup }
local handles  = setmetatable({}, { __mode = "k" })  -- [target] = { [key] = handle }（当前在播的组）
local tweens   = {}                                   -- [key] = tween
local tracks   = {}                                   -- [key] = fn(elapsed)
local driverId = nil
local groupSeq = 0
local workKeys = {}   -- Tick 的复用迭代队列（避免每帧建表；Cursor 只挂 Track 时也零分配）
local workVals = {}
local doneList = {}

local function Now()
    if Math and type(Math.NowSec) == "function" then
        local ok, t = pcall(Math.NowSec, Math)
        if ok and type(t) == "number" then return t end
    end
    return nil
end

local function HasWork()
    return next(tweens) ~= nil or next(tracks) ~= nil
end

local function SyncDriver()
    if HasWork() then
        if not driverId then
            driverId = Scheduler:EveryFrame(Fx.Tick, "动效:主循环")
        end
    elseif driverId then
        Scheduler:Unregister(driverId)
        driverId = nil
    end
end

--- 一帧：先推进 Lua 补间/连续效果，再统一把空队列的驱动摘掉；回调里可安全再注册新补间。
--- 无补间时连时钟都不读；迭代队列复用，Track 每帧零分配。
function Fx.Tick(elapsed)
    local dt = elapsed or 0

    if next(tweens) ~= nil then
        local n = 0
        for key, tw in pairs(tweens) do
            n = n + 1
            workKeys[n] = key
            workVals[n] = tw
        end
        local now = Now()
        local doneN = 0
        for i = 1, n do
            local key, tw = workKeys[i], workVals[i]
            workKeys[i], workVals[i] = nil, nil
            if tweens[key] == tw then
                local t
                if tw.start and now then
                    t = (now - tw.start) / tw.dur
                else
                    tw.acc = (tw.acc or 0) + dt
                    t = tw.acc / tw.dur
                end
                if t < 0 then t = 0 elseif t > 1 then t = 1 end
                local finished = t >= 1
                if finished and tweens[key] == tw then tweens[key] = nil end
                local value = tw.from + (tw.to - tw.from) * t
                tw.value = value
                tw.apply(value, t, tw)
                if finished then
                    doneN = doneN + 1
                    doneList[doneN] = tw
                end
            end
        end
        for i = 1, doneN do
            local tw = doneList[i]
            doneList[i] = nil
            if tw.onDone then tw.onDone(tw.to) end
        end
    end

    if next(tracks) ~= nil then
        local n = 0
        for key, fn in pairs(tracks) do
            n = n + 1
            workKeys[n] = key
            workVals[n] = fn
        end
        for i = 1, n do
            local key, fn = workKeys[i], workVals[i]
            workKeys[i], workVals[i] = nil, nil
            if tracks[key] == fn then fn(dt) end
        end
    end

    SyncDriver()
end

--- Lua 标量补间（线性，0→1 进度交给 apply(value, t)）。同 key 后一次替换前一次，旧 onDone 不再触发。
function Fx:Tween(key, from, to, duration, apply, opts)
    if key == nil or type(apply) ~= "function" then return nil end
    from, to = tonumber(from) or 0, tonumber(to) or 0
    duration = tonumber(duration) or 0

    if duration <= 0 or from == to then
        tweens[key] = nil
        apply(to, 1, nil)
        if opts and type(opts.onDone) == "function" then opts.onDone(to) end
        SyncDriver()
        return nil
    end

    local tw = {
        key = key,
        from = from,
        to = to,
        dur = duration,
        value = from,
        apply = apply,
        onDone = opts and opts.onDone or nil,
        start = Now(),
        acc = 0,
    }
    tweens[key] = tw
    SyncDriver()
    return tw
end

--- 取消一个补间（不触发 onDone，不写终值；调用方负责落终态）。
function Fx:Cancel(key)
    if key == nil then return false end
    if not tweens[key] then return false end
    tweens[key] = nil
    SyncDriver()
    return true
end

function Fx:IsTweening(key)
    return key ~= nil and tweens[key] ~= nil
end

--- 连续帧效果（Cursor 拖尾等）：与补间共用同一条主循环，不再各建 OnUpdate 帧。
function Fx:Track(key, fn)
    if key == nil or type(fn) ~= "function" then return false end
    tracks[key] = fn
    SyncDriver()
    return true
end

function Fx:Untrack(key)
    if key == nil or not tracks[key] then return false end
    tracks[key] = nil
    SyncDriver()
    return true
end

function Fx:IsTracking(key)
    return key ~= nil and tracks[key] ~= nil
end

--- 动效总开关：Motion 模块在关 / 未加载 / 配置关掉 fade 时停用过渡（调用方直接落终态）。
function Fx:FadeOn()
    local Motion = ns.Motion
    if not Motion or type(Motion.Fade) ~= "function" then return true end
    return Motion:Fade()
end

-- ---------------------------------------------------------------------------
-- 原生 AnimationGroup 路径
-- ---------------------------------------------------------------------------

local function GetGroup(target, key)
    local slot = groups[target]
    if not slot then
        slot = {}
        groups[target] = slot
    end
    local g = slot[key]
    if not g then
        if type(target) ~= "table" or type(target.CreateAnimationGroup) ~= "function" then
            return nil
        end
        local ok, created = pcall(target.CreateAnimationGroup, target)
        if not ok or not created then return nil end
        g = created
        slot[key] = g
    end
    return g
end

local function ConfigureAnim(anim, spec)
    local kind = spec.type or "Alpha"
    if kind == "Alpha" then
        anim:SetFromAlpha(spec.from or 0)
        anim:SetToAlpha(spec.to == nil and 1 or spec.to)
    elseif kind == "Scale" then
        -- 1.60 的 Region:SetScale 校验必须 > 0；动画端点同样避开 0。
        local function safeScale(v) return (v and v > 0) and v or 0.001 end
        local fx, fy = safeScale(spec.fromX or 1), safeScale(spec.fromY or 1)
        local tx, ty = safeScale(spec.toX or 1), safeScale(spec.toY or 1)
        anim:SetScaleFrom(fx, fy)
        anim:SetScaleTo(tx, ty)
        local origin = spec.origin
        if origin then
            anim:SetOrigin(origin[1], origin[2] or 0, origin[3] or 0)
        end
    end
    anim:SetDuration(spec.duration or 0)
    if spec.delay and spec.delay > 0 then
        -- 显式 true：把这个延迟计入组时长（1.60 默认值按文档为 true，但别把 OnFinished 时机押在默认值上）。
        anim:SetStartDelay(spec.delay, true)
    end
    if spec.order then anim:SetOrder(spec.order) end
end

--- 在目标对象上播一组原生动画。specs 例：
---   { { type="Alpha", from=0, to=1, duration=.15, delay=0, order=1 } }
---   { { type="Scale", fromX=1, toX=0, fromY=1, toY=1, duration=8, origin={"LEFT",0,0} } }
--- opts: key（默认 "__default"）、loop（"REPEAT"/"BOUNCE"/"NONE"）、speed、onDone(finished)
--- 返回 handle（可传给 IsActive / Stop）；没有可用 AnimationGroup 时返回 nil，由调用方兜底。
function Fx:Play(target, specs, opts)
    if type(target) ~= "table" or type(specs) ~= "table" or #specs == 0 then return nil end
    opts = opts or {}
    local key = opts.key or "__default"
    local g = GetGroup(target, key)
    if not g then return nil end

    local slot = handles[target]
    if not slot then
        slot = {}
        handles[target] = slot
    end
    local old = slot[key]
    if old then
        slot[key] = nil
        if old.group and old.group.Stop then pcall(old.group.Stop, old.group) end
        if old.group and old.group.SetScript then pcall(old.group.SetScript, old.group, "OnFinished", nil) end
    end

    if g.SetScript then pcall(g.SetScript, g, "OnFinished", nil) end
    if g.Stop then pcall(g.Stop, g) end
    if g.RemoveAnimations then pcall(g.RemoveAnimations, g) end

    local built = {}
    for i = 1, #specs do
        local spec = specs[i]
        local ok, anim = pcall(g.CreateAnimation, g, spec.type or "Alpha")
        if not ok or not anim then
            if g.RemoveAnimations then pcall(g.RemoveAnimations, g) end
            return nil
        end
        local okCfg = pcall(ConfigureAnim, anim, spec)
        if not okCfg then
            if g.RemoveAnimations then pcall(g.RemoveAnimations, g) end
            return nil
        end
        built[#built + 1] = anim
    end
    if g.SetLooping then pcall(g.SetLooping, g, opts.loop or "NONE") end
    -- 关键：AnimationGroup 默认不在结束时把动画终值写回对象；Alpha 动画若前面 SetAlpha(0) 起播，
    -- 播完会回退到 0，表现为“淡入一结束横幅就消失”。Blizzard 的 Toast 模板同样带 setToFinalAlpha="true"。
    if g.SetToFinalAlpha then pcall(g.SetToFinalAlpha, g, true) end
    if opts.speed and g.SetAnimationSpeedMultiplier then
        pcall(g.SetAnimationSpeedMultiplier, g, opts.speed)
    end

    groupSeq = groupSeq + 1
    local handle = { target = target, key = key, group = g, token = groupSeq, loop = opts.loop }
    slot[key] = handle

    if g.SetScript then
        g:SetScript("OnFinished", function()
            local by = handles[target]
            if not by or by[key] ~= handle then return end
            by[key] = nil
            if type(opts.onDone) == "function" then opts.onDone(true) end
        end)
    end

    local okPlay = pcall(g.Play, g)
    if not okPlay then
        slot[key] = nil
        if g.SetScript then pcall(g.SetScript, g, "OnFinished", nil) end
        return nil
    end
    return handle
end

function Fx:IsActive(target, key)
    key = key or "__default"
    local by = handles[target]
    local h = by and by[key]
    if not h then return false end
    if h.group and h.group.IsPlaying then
        local ok, playing = pcall(h.group.IsPlaying, h.group)
        if ok and playing == false then return false end
    end
    return true
end

function Fx:Stop(target, key)
    key = key or "__default"
    local by = handles[target]
    local h = by and by[key]
    if not h then return false end
    by[key] = nil
    if h.group and h.group.Stop then pcall(h.group.Stop, h.group) end
    if h.group and h.group.SetScript then pcall(h.group.SetScript, h.group, "OnFinished", nil) end
    return true
end

--- 透明度过渡（自建框体 / 贴图）：失败时直接落终值并调 onDone(false)，调用方不必再写一套兜底。
function Fx:Alpha(target, from, to, duration, opts)
    opts = opts or {}
    from = from == nil and 0 or from
    to = to == nil and 1 or to
    if type(target) ~= "table" then return nil end
    local handle = self:Play(target, {
        { type = "Alpha", from = from, to = to, duration = duration, delay = opts.delay, order = opts.order },
    }, { key = opts.key, loop = opts.loop, speed = opts.speed, onDone = opts.onDone })
    if not handle then
        -- 原生组不可用时退回共享主循环的 Lua 补间，而不是“瞬间落终值”——
        -- 否则带 onDone 的流程（如 Toast 淡入→停留）会被一拍走完，表现为闪一下消失。
        if type(target.SetAlpha) == "function" then
            target:SetAlpha(from)
            self:Tween(target, from, to, duration, function(v)
                target:SetAlpha(v)
            end, { onDone = function()
                if type(opts.onDone) == "function" then opts.onDone(false) end
            end })
        elseif type(opts.onDone) == "function" then
            opts.onDone(false)
        end
    end
    return handle
end

--- 横向缩放过渡（自绘排空线 / 进度条等；默认以左边缘为原点）。
function Fx:ScaleX(target, from, to, duration, opts)
    opts = opts or {}
    from = from == nil and 1 or from
    to = to == nil and 0 or to
    if type(target) ~= "table" then return nil end
    -- 1.60 的 Region:SetScale 要求必须 > 0；原生 Scale 动画的端点也避开 0（0.001 视觉上等同收完）。
    local fromX = from > 0 and from or 0.001
    local toX = to > 0 and to or 0.001
    local handle = self:Play(target, {
        {
            type = "Scale",
            fromX = fromX, toX = toX, fromY = 1, toY = 1,
            duration = duration, delay = opts.delay, order = opts.order,
            origin = opts.origin or { "LEFT", 0, 0 },
        },
    }, { key = opts.key, loop = opts.loop, speed = opts.speed, onDone = opts.onDone })
    if not handle then
        -- 兜底不能调 Region:SetScale(to)：本客户端的 SetScale 只有一个参数（等比缩放），
        -- 会把“横向排空”变成整块缩没。有宽度的对象改为 Lua 补间宽度；否则只通知失败。
        local baseW
        if type(target.GetWidth) == "function" and type(target.SetWidth) == "function" then
            local okW, w = pcall(target.GetWidth, target)
            if okW and type(w) == "number" and w > 0 then baseW = w end
        end
        if baseW then
            target:SetWidth(baseW * from)
            self:Tween(target, from, to, duration, function(v)
                target:SetWidth(baseW * v)
            end, { onDone = function()
                if type(opts.onDone) == "function" then opts.onDone(false) end
            end })
        elseif type(opts.onDone) == "function" then
            opts.onDone(false)
        end
    end
    return handle
end