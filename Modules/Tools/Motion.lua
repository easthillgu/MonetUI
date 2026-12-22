-- Utils/Motion.lua
-- A6（docs/ANALYSIS-EUI-FEATURES-2026-12-22.md）：动画的"按类别开关"，关掉时**零对象**。
--
-- 本仓的动效只有两源，所以只开两档（不为了"齐"去编第三档）：
--   pulse —— 边框 / 血条底的"呼吸 + 战斗闪光"，由 LibMonetColor-Anim 的统一 ticker 驱动。
--            关掉的做法是把它 style 里的三条波形压成 false：`combat.pulse` / `combat.enterFlash` /
--            `lowHealth.pulse`。压完之后 sinkPulseActive 全 false ⇒ 那个共享 ticker 自己 Hide，
--            不是"还在跑但看不见"。
--   fade  —— 通知横幅的淡入 / 淡出。关掉时调用点直接落到终态（alpha 1 / 立刻收列），不排任何过渡。
--
-- 纪律（A7 同款）：本文件**不建帧、不挂 OnUpdate、不注册事件**。它只在开关变化时读写下 style；
-- 模块关掉时连 style 都不碰（Core 的 off 就不跑 Initialize）。
-- 增加新类别时先问：关掉它，这一路是不是真的"一个对象都不剩"？

local ADDON_NAME, ns = ...
local EventBus = ns.EventBus

local M = { name = "Motion" }
ns.Motion = M

-- 类别表：键 = 存档键（db.motion.<键>），值 = 默认开关 + 面板文案。
M.CATEGORIES = {
    pulse = { default = true, label = "边框与血条的呼吸 / 战斗闪光" },
    fade  = { default = true, label = "通知横幅的淡入淡出" },
}

local enabled = false   -- 模块开关；关掉后所有类别一律按"落地到终态"处理

--- 存档表。缺键回落 DEFAULTS.motion（由 Core 投影）。
function M:Settings()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.motion) ~= "table" then db.motion = {} end
    return db.motion
end

function M:GetSetting(key)
    local value = self:Settings()[key]
    if value == nil then
        local defaults = ns.DEFAULTS and ns.DEFAULTS.motion
        value = defaults and defaults[key]
    end
    if value == nil then
        local def = M.CATEGORIES[key]
        value = def and def.default
    end
    return value and true or false
end

--- 这一类别现在是"允许动"吗。所有调用点都走这一个门。
function M:On(key)
    if not enabled then return false end
    return self:GetSetting(key)
end

--- 语义别名：面板层读起来更像人话。
function M:Pulse() return self:On("pulse") end
function M:Fade() return self:On("fade") end

--- 把 pulse 的开关写进动画库的 style。**不建任何对象**：库自己的共享 ticker 在
--- 没有任何活跃脉冲时会自己 Hide（LibMonetColor-Anim §11）。
function M:ApplyPulse()
    local Anim = ns.GetAnim and ns:GetAnim()
    if not Anim or type(Anim.SetStyle) ~= "function" then return false end

    local on = self:Pulse()
    local ok = pcall(Anim.SetStyle, Anim, {
        combat = { pulse = on, enterFlash = on },
        lowHealth = { pulse = on },
    })
    -- style 变了要重算一次现有 sink：不然已经在呼吸的那些要等到下一个事件才停。
    if ok and type(Anim.RefreshAll) == "function" then
        pcall(Anim.RefreshAll, Anim)
    end
    return ok
end

function M:Apply()
    self:ApplyPulse()
end

function M:Set(key, value)
    if not M.CATEGORIES[key] then return false end
    self:Settings()[key] = value and true or false
    self:Apply()
    EventBus:Fire("MONETUI_MOTION_CHANGED", key, value and true or false)
    return true
end

function M:Initialize()
    enabled = true
    -- 动画库可能比我们晚就绪（库在 Init.lua 里按需加载）：进世界后再落一次。
    ns:OnLogin(function() M:ApplyPulse() end)
    self:ApplyPulse()
end

function M:SetEnabled(value)
    enabled = value and true or false
    -- 模块关掉 = 所有类别落地：style 全 false（ticker 自己停）+ fade 门返回 false。
    self:ApplyPulse()
end

--- /mui motion [on|off|status]（模块级 on/off 由 Core 统一处理，这里只补状态读数）。
function M:HandleCommand(rest)
    local cmd = (rest or ""):match("^%s*(%S*)"):lower()
    if cmd == "" or cmd == "status" then
        local Anim = ns.GetAnim and ns:GetAnim()
        ns:Print(string.format("动效：模块 %s · pulse %s · fade %s · 动画库 %s",
            enabled and "开" or "关",
            self:Pulse() and "开" or "关",
            self:Fade() and "开" or "关",
            Anim and "在" or "缺席"))
        return true
    end
    if M.CATEGORIES[cmd] then
        local value = self:GetSetting(cmd)
        self:Set(cmd, not value)
        ns:Print(string.format("%s：%s", M.CATEGORIES[cmd].label, (not value) and "开" or "关"))
        return true
    end
    ns:Print("用法：/mui motion [status] | pulse | fade")
    return true
end

ns:Register("Motion", M)
