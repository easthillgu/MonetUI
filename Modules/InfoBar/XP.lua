-- Modules/InfoBar/XP.lua
-- Experience line (底部经验线): the XP progress *is* the bottom hairline of the info bar -- the filled part
-- of that line is the percentage, and a ▼ rides its leading edge, tip down on the line (the spark shape
-- comes from the cast indicator in UnitFrames).  No text is parked anywhere: the numbers only appear when the mouse comes near
-- the triangle, inside a small hover zone, and they go away with the mouse.
--
-- Two modes share the same line:
--   * xp   -- while there is still experience to earn: the fill is blue (theme "resource").
--   * rep  -- at max level the watched faction takes the line over, so the hairline is never dead weight;
--             the colour is the game's own reaction colour (red -> orange -> yellow -> green).
-- Effects: a gain slides the fill and the triangle from the old value to the new one (the triangle goes
-- white-hot on the way), and a level-up blinks the fresh segment instead of sliding backwards.

local ADDON_NAME, ns = ...


-- 旁表标记（见 Core.lua 的 ns:Mark）：不往暴雪的框体上写字段，
-- 否则那个框体之后跑的暴雪代码会被判成“被 MonetUI 污染”。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local M = ns.InfoBar
if not M then return end

local EventBus = ns.EventBus
local Color    = ns.Color
local Fx       = ns.Fx
local Secrets  = ns.Secrets
local Media    = ns.Media
local Widget   = ns.Widget

local LINE    = 1     -- line thickness in physical pixels: the bottom hairline is always 1px
local MARKER  = 8     -- 三角**宽度**（物理像素）；贴图是 16×8 的 2:1 三角，所以高 = 宽 / 2
local HOVER_W = 24    -- hover zone width around the triangle
local HOVER_H = 10    -- only the lower half of the strip, so a data block above keeps its own tooltip

local GAIN_TIME  = 0.45   -- seconds for the fill + triangle to slide to a new value
local BLINK_TIME = 0.70   -- seconds for the level-up blink

local EPS = 0.0005

local bar                        -- the info bar we decorate
local root, hairline, fill, rested, marker, zone

local mode                       -- "xp" | "rep"  (what the line is showing right now)
local lastFaction                -- last watched factionID; a switch snaps instead of sliding
local displayed = 0              -- the percentage currently drawn (lags behind while animating)
local shown = false              -- was the line up on the previous Apply
local anim                       -- { kind = "gain"|"blink", t, dur, from, to, restEnd, r, g, b }

-- XP 速率（#29）：滚动窗口内"经验增益 / 时间"。xp 是当前级内进度，升级会归零 ⇒ 一换级就清样本，
-- 否则首尾差值把"升级重置"算成负增益。样本只在 Apply（事件驱动，含 PLAYER_XP_UPDATE）时推，
-- 所以窗口里存的是"最近一次有增长"的那段，速率 = 末样本 xp − 初样本 xp / 时间差。
local XP_WINDOW = 300            -- 秒：只统计最近 5 分钟
local XP_MIN_SPAN = 30           -- 秒：跨度太短不算速率（一次击杀的抖动没意义）
local xpSamples                  -- { {t=, xp=}, ... } 时间升序
local xpLevel                    -- 采样时的等级；变了就重置样本
local xpRate = 0                 -- 每秒经验（0 = 近期无增长）
local xpRateSpan = 0             -- 速率覆盖的时间跨度（秒），给"预计"用

local function SampleXP(data)
    if data.level ~= xpLevel then
        xpLevel = data.level
        xpSamples = {}
        xpRate, xpRateSpan = 0, 0
    end
    xpSamples = xpSamples or {}
    local now = GetTime()
    xpSamples[#xpSamples + 1] = { t = now, xp = data.xp }
    -- 丢窗口外的旧样本（至少留两个，否则算不出跨度）
    while #xpSamples > 2 and now - xpSamples[1].t > XP_WINDOW do
        table.remove(xpSamples, 1)
    end
    local first, last = xpSamples[1], xpSamples[#xpSamples]
    local span = last.t - first.t
    if span >= XP_MIN_SPAN and last.xp >= first.xp then
        xpRate = (last.xp - first.xp) / span
        xpRateSpan = span
    else
        xpRate, xpRateSpan = 0, 0
    end
end

--- 把"每秒经验"折算成人话：xp/分钟 + 按当前速率还要多久升下一级。
--- 速率来自实测窗口，不是每怪经验（每怪差异大、不可靠），所以只给时间估计，不给"几只怪"。
local function FormatRate(data)
    if xpRate <= 0 then return nil end
    local perMin = xpRate * 60
    local remain = (data.max or 0) - (data.xp or 0)
    local eta
    if remain > 0 then
        local secs = remain / xpRate
        -- 超一天就当"近期速率不足以估"（低速率会算出几百小时的荒谬值）
        if secs > 86400 then eta = nil else eta = ns.Math and ns.Math:DurationText(secs) or string.format("%d 分钟", math.floor(secs / 60)) end
    end
    return string.format("%.0f /分钟", perMin), eta
end

local function Px(length)
    return length * Media:Mult()
end

--- 三角的**宽度**（UI 单位）。物理像素走，和底边衬线同一个规矩；极端缩放 / 4K 下夹一个下限。
local function MarkerSize()
    local size = Px(MARKER)
    if size < 4 then size = 4 end
    return size
end

--- 三角高度（UI 单位）：贴图是 16×8，宽高比 2:1。
local function MarkerHeight()
    return MarkerSize() / 2
end

local function Format(number)
    if type(number) ~= "number" then return "-" end
    local ok, text = pcall(_G.BreakUpLargeNumbers, math.floor(number))
    if ok and type(text) == "string" then return text end
    return tostring(math.floor(number))
end

-- ============================================================================
-- 暴雪经验条 / 状态追踪条：alpha 0 接管，关模块时还原
-- ============================================================================
--
-- 客户端把经验条挪到屏幕最下方的状态追踪条（MainStatusTrackingBarContainer，含"经验值: x/y"）；
-- 我们的经验线就是进度本身，所以原条要收起来。
--
-- **只能 alpha 0 + 关鼠标，不能 Hide**（AGENTS「收暴雪的 HUD 帧」）：暴雪会自己把它 Show 回来，
-- Hide 与它的 Show 互相顶 —— 屏幕上就是"一闪一闪、时而可见"。alpha 0 的框客户端仍算
-- "显示着"，不触发它的 Show 逻辑，拉锯就没了。原 alpha / 鼠标状态记在旁表，关模块时还原。

local BLIZZARD_XP = {
    "MainStatusTrackingBarContainer", "PlayerXPBar", "ExperienceBar", "MainStatusBar",
}

-- 《无限》1.60 的满级是 60。`GetMaxLevelForPlayerExpansion()` 在该客户端对低等级角色
-- 可能返回旧资料片的上限（如 50）或 0，直接拿来判满级会把 <60 的玩家误判成满级、
-- 经验线让位给声望且暴雪原条被我们压着 → 玩家看到"经验线不见了"。
-- 因此把满级上限夹在 1..60；API 缺失/异常时回落 60。
local FORVER_MAX_LEVEL = 60
local function EffectiveMaxLevel(cap)
    if type(cap) ~= "number" or cap <= 0 or cap < FORVER_MAX_LEVEL then return FORVER_MAX_LEVEL end
    if cap > FORVER_MAX_LEVEL then return FORVER_MAX_LEVEL end
    return cap
end

--- 单个暴雪经验条框的压制：先记一次原始状态（旁表），再走 Widget:Mute 的默认软压制
--- （alpha 0 + 子树关鼠标，不换父、不卸事件）。
--- **不许用 detach 档**：StatusTrackingBarContainerMixin:GetStatusTrackingManager() 直接
--- `return self:GetParent()`（1.60 FrameXML StatusTrackingManager.lua:222），换父成隐藏父帧后
--- UpdateShownState 里的 `GetStatusTrackingManager():CheckForLayoutChange()` 会变成
--- "attempt to call a nil value"（实机触发路径：退出编辑模式 → EditModeManagerFrame:HideSystemSelections）。
--- 暴雪刷新会把 alpha 写回 1，交给下面 0.5s 一次的补压重写回 0。
local function MuteBlizzardXPFrame(f)
    if type(f.SetAlpha) ~= "function" then return end
    if not Marked(f, "xpHidden") then
        Mark(f, "xpHidden", true)
        local okA, a = pcall(f.GetAlpha, f)
        Mark(f, "xpAlpha", (okA and type(a) == "number") and a or 1)
        if type(f.EnableMouse) == "function" and type(f.IsMouseEnabled) == "function" then
            local okM, on = pcall(f.IsMouseEnabled, f)
            Mark(f, "xpMouse", okM and Secrets.Bool(on, true) or true)
        end
    end
    if ns.Widget then
        pcall(ns.Widget.ReassertMute, ns.Widget, f, { combat = "write", depth = 4 })
    end
    -- 双保险：Mute 在 alpha 读回为机密/不等时可能提前返回，这里仍把 alpha 压到 0。
    pcall(f.SetAlpha, f, 0)
    if type(f.EnableMouse) == "function" and type(f.IsMouseEnabled) == "function" then
        local okM, on = pcall(f.IsMouseEnabled, f)
        if okM and Secrets.Bool(on, false) then pcall(f.EnableMouse, f, false) end
    end
end

--- 暴雪刷新（换区域 / 编辑模式 / 状态条重建）会把 alpha 写回 1，还会换新对象；
--- 0.5 秒一次的低频重压：检查全局名而不是缓存对象，新对象也能当场接管。
local function ReinforceBlizzardXP()
    if not M.active then return end
    for _, name in ipairs(BLIZZARD_XP) do
        local f = _G[name]
        if f and type(f.SetAlpha) == "function" then
            MuteBlizzardXPFrame(f)
        end
    end
end

local function HideBlizzardXP()
    for _, name in ipairs(BLIZZARD_XP) do
        local f = _G[name]
        if f then MuteBlizzardXPFrame(f) end
    end
    -- 低频兜底：0.5 秒一次，幂等；暴雪换新对象 / 把父帧改回去都会被拉回来。
    if ns.Widget and not Marked(_G.UIParent, "xpReinforce") then
        Mark(_G.UIParent, "xpReinforce", true)
        ns.Widget:PollWatch(_G.UIParent, ReinforceBlizzardXP, 0.5)
    end
end

--- 把暴雪经验条还回去（InfoBar 关掉时）。alpha / 鼠标 / 父帧还原成我们接手前的样子。
local function ShowBlizzardXP()
    for _, name in ipairs(BLIZZARD_XP) do
        local f = _G[name]
        if f and Marked(f, "xpHidden") then
            local alpha = Marked(f, "xpAlpha")
            local mouse = Marked(f, "xpMouse")
            Mark(f, "xpHidden", nil)
            Mark(f, "xpAlpha", nil)
            Mark(f, "xpMouse", nil)
            local restored = false
            if ns.Widget then
                local okU = pcall(ns.Widget.Unmute, ns.Widget, f, { combat = "write", depth = 4 })
                restored = okU and not ns.Widget:IsMuted(f)
            end
            if not restored then
                if type(f.SetAlpha) == "function" then
                    pcall(f.SetAlpha, f, type(alpha) == "number" and alpha or 1)
                end
                if mouse and type(f.EnableMouse) == "function" then
                    pcall(f.EnableMouse, f, true)
                end
            end
        end
    end
end
-- ============================================================================
-- 读数：经验优先，满级后交给声望
-- ============================================================================

--- 读经验。满级（`level >= 满级上限`，或旧口径 `UnitXPMax <= 0`）或客户端给回秘密值时返回 nil，交给声望模式。
local function ReadXP()
    local okXP, xp = pcall(_G.UnitXP, "player")
    local okMax, maximum = pcall(_G.UnitXPMax, "player")
    if not okXP or not okMax then return nil end

    xp      = Secrets.Number(xp)
    maximum = Secrets.Number(maximum)
    if not xp or not maximum or maximum <= 0 then return nil end

    -- 休息经验是可选的：nil 就是没有存货，不算错。
    local okRest, rest = pcall(_G.GetXPExhaustion)
    rest = okRest and Secrets.Number(rest) or nil

    local okLevel, level = pcall(_G.UnitLevel, "player")
    level = okLevel and Secrets.Number(level) or nil

    local maxLevel
    if type(_G.GetMaxLevelForPlayerExpansion) == "function" then
        local okCap, cap = pcall(_G.GetMaxLevelForPlayerExpansion)
        if okCap then maxLevel = Secrets.Number(cap) end
    end
    maxLevel = EffectiveMaxLevel(maxLevel)

    -- **满级判定：不能只看 `maximum <= 0`**。本客户端 60 级时 `UnitXPMax` 仍然返回
    -- 217400（上一级那条经验条的上限），于是满级玩家的线永远钉在 0% 的经验模式 ——
    -- 表现就是"经验线三角停在最左、追踪了声望也不切换"（2026-12-09 实机读数：
    -- level=60 / maxLevel=60 / xp=0 / xpmax=217400）。
    -- 满级上限固定夹在 60（见 EffectiveMaxLevel）：API 返回旧资料片上限时不再误判 <60 满级。
    if level and level >= maxLevel then return nil end

    local disabled = false
    if type(_G.IsXPUserDisabled) == "function" then
        local okOff, off = pcall(_G.IsXPUserDisabled)
        disabled = okOff and Secrets.Bool(off) or false
    end

    local percent = xp / maximum
    if percent < 0 then percent = 0 elseif percent > 1 then percent = 1 end

    local restEnd = (xp + (rest or 0)) / maximum
    if restEnd > 1 then restEnd = 1 end

    return {
        mode     = "xp",
        percent  = percent,
        restEnd  = restEnd,
        xp       = xp,
        max      = maximum,
        rest     = (rest and rest > 0) and rest or 0,
        level    = level,
        maxLevel = maxLevel,
        disabled = disabled,
    }
end

--- 读当前监视的声望。没有监视对象 / 本客户端没有这套 API 时返回 nil。
local function ReadRep()
    local api = _G.C_Reputation
    if type(api) ~= "table" or type(api.GetWatchedFactionData) ~= "function" then return nil end

    local ok, data = pcall(api.GetWatchedFactionData)
    if not ok or type(data) ~= "table" then return nil end

    local factionID = Secrets.Number(data.factionID)
    if not factionID or factionID == 0 then return nil end

    local minValue = Secrets.Number(data.currentReactionThreshold)
    local maxValue = Secrets.Number(data.nextReactionThreshold)
    local standing = Secrets.Number(data.currentStanding)
    if not minValue or not maxValue or not standing then return nil end

    -- 同一级别内的进度：跨级时区间由暴雪给的两个阈值决定；满级（阈值相等）就直接当满条。
    local span  = maxValue - minValue
    local value = standing - minValue
    local percent
    if span > 0 then
        percent = value / span
    else
        percent, span, value = 1, 0, 0
    end
    if percent < 0 then percent = 0 elseif percent > 1 then percent = 1 end

    return {
        mode      = "rep",
        factionID = factionID,
        percent   = percent,
        value     = value,
        max       = span,
        name      = data.name,
        reaction  = Secrets.Number(data.reaction),
    }
end

--- 这条线现在该画什么：有经验画经验，满级了画声望（可以用设置关掉）。
local function ReadProgress()
    local data = ReadXP()
    if data then return data end
    if M:GetSetting("xpFaction") ~= false then return ReadRep() end
    return nil
end

--- 颜色：经验用主题的 resource，声望用游戏自己的反应色（红 → 橙 → 黄 → 绿）。
local function ColourOf(data)
    if data.mode == "rep" then
        local palette = _G.FACTION_BAR_COLORS
        local entry = palette and palette[data.reaction or 4]
        if type(entry) == "table" and entry.r then
            return entry.r, entry.g, entry.b
        end
        return 0.8, 0.8, 0.2
    end
    return Color:GetResource()
end

-- ============================================================================
-- 画：几何与配色
-- ============================================================================

local function Tint(data)
    local r, g, b = ColourOf(data)
    fill:SetVertexColor(r, g, b, 1)
    rested:SetVertexColor(r, g, b, 0.35)
    marker:SetVertexColor(r, g, b, 1)
end

--- 把线、三角、悬停区摆到某个百分比上。restEnd 是休息经验那一截的终点（声望模式传 nil）。
local function Draw(percent, restEnd)
    local width = root:GetWidth() or 0
    if width <= 0 then return end

    if percent < 0 then percent = 0 elseif percent > 1 then percent = 1 end

    fill:SetTexCoord(0, percent, 0, 1)

    if restEnd then
        if restEnd < percent then restEnd = percent elseif restEnd > 1 then restEnd = 1 end
        rested:SetTexCoord(0, restEnd, 0, 1)
        rested:SetShown(restEnd > percent + 0.001)
    else
        rested:Hide()
    end

    -- 锚点算像素：FontString 不能锚到父框架的百分比位置。
    local x = math.round(percent * width)
    local half = MarkerSize() / 2
    local markerX = x
    if markerX < half then markerX = half end
    if markerX > width - half then markerX = width - half end

    marker:ClearAllPoints()
    -- 尖端顶在经验条上沿（和 Build 里同一套几何），横坐标跟着进度走
    marker:SetPoint("BOTTOM", root, "BOTTOMLEFT", markerX, Px(LINE))

    -- 悬停区跟着三角走，但不许被屏幕边缘切掉一半
    local zoneX = x
    local zoneHalf = Px(HOVER_W) / 2
    if width > Px(HOVER_W) then
        if zoneX < zoneHalf then zoneX = zoneHalf end
        if zoneX > width - zoneHalf then zoneX = width - zoneHalf end
    end

    zone:ClearAllPoints()
    zone:SetPoint("CENTER", root, "BOTTOMLEFT", zoneX, Px(HOVER_H) / 2)
end

-- ============================================================================
-- 特效：涨的时候滑过去，升级的时候闪一下
-- ============================================================================

local Apply   -- 前向声明：动画收尾要回头再对一次目标值

local function StepAnim(current, t)
    if not root or not current then return end

    if current.kind == "gain" then
        -- Smoothstep：起步和收尾都软，中段快，和施法条火花的走法一致。
        local eased = t * t * (3 - 2 * t)
        local percent = current.from + (current.to - current.from) * eased
        displayed = percent
        Draw(percent, current.restEnd)

        -- 三角越接近终点越白（白热），落定回本色
        local hot = (1 - eased) * 0.8
        marker:SetVertexColor(current.r + (1 - current.r) * hot,
                              current.g + (1 - current.g) * hot,
                              current.b + (1 - current.b) * hot, 1)
    else
        -- 升级：整段短促地闪两下，alpha 呼吸而不是变色
        local pulse = 0.35 + 0.65 * math.abs(math.cos(t * math.pi * 1.5))
        fill:SetVertexColor(current.r, current.g, current.b, pulse)
        marker:SetVertexColor(current.r, current.g, current.b, pulse)
        rested:SetVertexColor(current.r, current.g, current.b, 0.35 * pulse)
    end
end

--- 经验动画走统一 Fx（共享 Scheduler 主循环）；收尾再 Apply 对一次目标值。
local function StartAnim(spec)
    if not root then return end
    local current = spec
    anim = current
    Fx:Tween("infobar:xp", 0, 1, spec.dur, function(_, t)
        if anim ~= current then return end
        StepAnim(current, t)
    end, {
        onDone = function()
            if anim ~= current then return end
            anim = nil
            if root then Apply() end
        end,
    })
end
--- 涨了：从当前画到的值滑到新值。动画中途又涨一次就从半路接着滑。
local function StartGain(data, from, to)
    local r, g, b = ColourOf(data)
    StartAnim({
        kind = "gain", dur = GAIN_TIME,
        from = from, to = to,
        restEnd = data.restEnd,
        r = r, g = g, b = b,
    })
end

local function StartBlink(data)
    local r, g, b = ColourOf(data)
    StartAnim({ kind = "blink", dur = BLINK_TIME, r = r, g = g, b = b })
end

--- 停下动画并把画布交回 Apply（它会把颜色重置回本色）。
local function StopAnim()
    if not root then return end
    Fx:Cancel("infobar:xp")
    anim = nil
end

--- 逐步收敛到目标值：没有动画时直接画，涨了滑过去，掉了（升级）闪一下。
Apply = function()
    if not root then return end

    -- 设置里关掉"底部经验线"时整条（底边衬线 + 进度 + 三角 + 悬停区）都藏掉；
    -- 以前只藏 fill/marker，root 的 hairline 仍留在屏幕上，看起来就是开关没生效。
    if M:GetSetting("xp") == false then
        fill:Hide()
        rested:Hide()
        marker:Hide()
        zone:Hide()
        M:HideTooltip()
        StopAnim()
        shown = false
        root:Hide()
        return
    end

    -- 底边衬线始终显示，颜色跟随主题（ApplyDecorations 在主题切换时会调到这里）。
    root:Show()
    do
        local r, g, b = Color:GetEdge()
        hairline:SetVertexColor(r, g, b, 1)
    end

    local data = ReadProgress()
    if not data then
        -- 没有经验 / 声望数据：只留底边衬线，进度相关元素全部藏起来。
        fill:Hide()
        rested:Hide()
        marker:Hide()
        zone:Hide()
        M:HideTooltip()
        StopAnim()
        shown = false
        return
    end

    fill:Show()
    marker:Show()
    zone:Show()
    Tint(data)

    -- #29：经验模式下按事件采样，滚动窗口算速率（声望模式不采，速率只对经验有意义）。
    if data.mode == "xp" then SampleXP(data) end

    local target = data.percent
    local switched = (data.mode == "rep") and (data.factionID ~= lastFaction)
    lastFaction = data.factionID

    -- 刚显示 / 换了模式（经验↔声望）/ 换了个监视的声望：直接落位，
    -- 别从 0 或者上一条线的位置划一遍
    if not shown or data.mode ~= mode or switched then
        mode = data.mode
        StopAnim()
        Draw(target, data.restEnd)
        displayed = target
        shown = true
        return
    end

    -- 动画自己在画：等它跑完再回头对目标值，免得两套位置打架
    if anim then return end

    if target > displayed + EPS then
        StartGain(data, displayed, target)
    elseif target < displayed - EPS then
        -- 掉回起点 = 升级 / 声望跨级：直接落到新的位置，然后闪两下
        Draw(target, data.restEnd)
        displayed = target
        StartBlink(data)
    else
        Draw(target, data.restEnd)
        displayed = target
    end
end

-- ============================================================================
-- 提示框：鼠标凑到三角附近才出来
-- ============================================================================

local function Tooltip()
    local tip = _G.GameTooltip
    if not tip then return end

    local data = ReadProgress()
    if not data then return end

    if data.mode == "rep" then
        pcall(tip.AddLine, tip, "声望", 0.6, 0.8, 1)
        pcall(tip.AddLine, tip, data.name or "-", 1, 1, 1)

        if data.max > 0 then
            pcall(tip.AddDoubleLine, tip, "当前",
                string.format("%s / %s（%.1f%%）", Format(data.value), Format(data.max), data.percent * 100),
                1, 1, 1, 1, 1, 1)
            pcall(tip.AddDoubleLine, tip, "还需", Format(data.max - data.value), 1, 1, 1, 1, 1, 1)
        else
            pcall(tip.AddLine, tip, "该声望已满", 1, 1, 1)
        end

        local standing = data.reaction and _G["FACTION_STANDING_LABEL" .. data.reaction]
        if type(standing) == "string" and standing ~= "" then
            pcall(tip.AddDoubleLine, tip, "关系", standing, 1, 1, 1, 1, 1, 1)
        end
        return
    end

    pcall(tip.AddLine, tip, "经验", 0.6, 0.8, 1)
    pcall(tip.AddDoubleLine, tip, "当前",
        string.format("%s / %s（%.1f%%）", Format(data.xp), Format(data.max), data.percent * 100),
        1, 1, 1, 1, 1, 1)
    pcall(tip.AddDoubleLine, tip, "还需", Format(data.max - data.xp) .. " 升级", 1, 1, 1, 1, 1, 1)

    -- #29：最近 XP_WINDOW 秒的实测速率 + 按该速率估的升级时间。速率<=0（近期没涨经验）就不显示这两行。
    local rateText, etaText = FormatRate(data)
    if rateText then
        pcall(tip.AddDoubleLine, tip, "速率", rateText .. "（近 " .. math.floor(xpRateSpan / 60) .. " 分钟）",
            0.45, 0.75, 1, 1, 1, 1)
        if etaText then
            pcall(tip.AddDoubleLine, tip, "预计", etaText .. "升下一级", 0.45, 0.75, 1, 1, 1, 1)
        end
    end

    if data.rest > 0 then
        pcall(tip.AddDoubleLine, tip, "休息经验", Format(data.rest) .. "（双倍剩余）", 0.45, 0.75, 1, 1, 1, 1)
    end

    if data.level and data.maxLevel and data.maxLevel > 0 then
        pcall(tip.AddDoubleLine, tip, "等级", string.format("%d / %d", data.level, data.maxLevel),
            1, 1, 1, 1, 1, 1)
    end

    if data.disabled then
        pcall(tip.AddLine, tip, "经验获取已关闭（右键头像可重新开启）", 1, 0.65, 0.45)
    end
end

-- ============================================================================
-- 诊断：`/mui infobar xp` 印"此刻为什么这么画"
-- ============================================================================

--- 满级不切换这类问题，判据全在那几个原始读数上（尤其是 `UnitXPMax` 满级不归零），
--- 所以这条命令把输入和判定结果一起印，别让下一个人对着 0% 的线猜。
--- 返回值 = 同一段文本（实机探针要拿它：聊天框读不到 `ns:Print`）。
function M:XPReport()
    local lines = {}
    local function Say(text)
        lines[#lines + 1] = text
        ns:Print(text)
    end

    local function num(fn, ...)
        local ok, v = pcall(fn, ...)
        if not ok then return "读不到" end
        v = Secrets.Number(v)
        if v == nil then return "读不到" end
        return tostring(v)
    end

    local level    = num(_G.UnitLevel, "player")
    local xp       = num(_G.UnitXP, "player")
    local xpmax    = num(_G.UnitXPMax, "player")
    local maxLevel = (type(_G.GetMaxLevelForPlayerExpansion) == "function")
        and num(_G.GetMaxLevelForPlayerExpansion) or "无此 API"
    local capNum
    if type(_G.GetMaxLevelForPlayerExpansion) == "function" then
        local okCap, cap = pcall(_G.GetMaxLevelForPlayerExpansion)
        if okCap then capNum = Secrets.Number(cap) end
    end
    local effectiveCap = EffectiveMaxLevel(capNum)

    Say(("经验线：等级 %s / 满级 API %s（判定上限 %d），XP %s / %s。"):format(level, maxLevel, effectiveCap, xp, xpmax))
    if tostring(level) == tostring(effectiveCap) or tostring(level) == "60" then
        Say("  已满级（60）→ 经验线让位给声望（本客户端满级时 UnitXPMax 仍返回上限，不能拿它判满级）。")
    end

    local function sayBlizzard()
        Say(("  暴雪经验条：设置 xp=%s，InfoBar.active=%s。"):format(
            tostring(M:GetSetting("xp")), tostring(M.active and true or false)))
        for _, name in ipairs(BLIZZARD_XP) do
            local f = _G[name]
            if not f then
                Say(("    %s：不存在"):format(name))
            else
                local okA, a = pcall(f.GetAlpha, f)
                local astr
                if not okA then astr = "读不到"
                elseif Secrets.IsSecret(a) then astr = "机密"
                else astr = tostring(a) end
                local parent = "无"
                if type(f.GetParent) == "function" then
                    local okP, par = pcall(f.GetParent, f)
                    if okP and par and type(par.GetName) == "function" then
                        local okN, n = pcall(par.GetName, par)
                        parent = okN and tostring(n or "未命名") or "?"
                    end
                end
                local muted = ns.Widget and ns.Widget:IsMuted(f) and "是" or "否"
                local detached = ns.Widget and ns.Widget:IsDetached(f) and "是" or "否"
                Say(("    %s：alpha=%s，隐藏标记=%s，Mute=%s，detach=%s，父=%s"):format(
                    name, astr, Marked(f, "xpHidden") and "是" or "否", muted, detached, parent))
            end
        end
    end

    local data = ReadProgress()
    if not data then
        local why
        if M:GetSetting("xp") == false then
            why = "设置里把经验线关了"
        elseif M:GetSetting("xpFaction") == false then
            why = "设置里关了声望接管，且满级没有经验可画"
        else
            why = "没有监视中的声望"
        end
        Say("  当前无线可画：" .. why .. "。")
        sayBlizzard()
        return table.concat(lines, "\n")
    end

    if data.mode == "rep" then
        Say(("  正在画：声望「%s」· %s / %s（%.1f%%）%s"):format(
            tostring(data.name or "-"), Format(data.value), Format(data.max), data.percent * 100,
            data.max <= 0 and "（该声望已满）" or ""))
    else
        Say(("  正在画：经验 · %s / %s（%.1f%%）"):format(
            Format(data.xp), Format(data.max), data.percent * 100))
    end

    -- 画布现状：`data` 只说明"该画什么"，这三个数才是"屏幕上真的画成了什么"
    -- （Apply 没跑到 / 动画没落位时两者会对不上，实机判据就靠这一行）。
    Say(("  画布现状：line=%s，三角=%s，落位 %.1f%%"):format(
        tostring(mode or "-"),
        (marker and marker:IsShown()) and "显示" or "隐藏",
        (displayed or 0) * 100))
    sayBlizzard()
    return table.concat(lines, "\n")
end

-- ============================================================================
-- 建
-- ============================================================================

local function Build(parentBar)
    if root then return end
    bar = parentBar

    root = CreateFrame("Frame", nil, bar)
    root:SetAllPoints(bar)
    -- 画在底板和数据块之上（数据块在条体层级 +1）
    root:SetFrameLevel(bar:GetFrameLevel() + 4)

    -- 底边衬线：始终显示，不管有没有经验。作为轨道，经验进度叠在它上面。
    hairline = root:CreateTexture(nil, "ARTWORK", nil, -1)
    hairline:SetColorTexture(1, 1, 1, 1)
    hairline:SetHeight(Px(LINE))
    hairline:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    hairline:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    do
        local r, g, b = Color:GetEdge()
        hairline:SetVertexColor(r, g, b, 1)
    end

    -- 休息经验先画、已得经验盖在上面：同一根衬线，宽的那截在底下
    rested = root:CreateTexture(nil, "ARTWORK", nil, 0)
    rested:SetColorTexture(1, 1, 1, 1)
    rested:SetHeight(Px(LINE))
    rested:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    rested:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    rested:Hide()

    fill = root:CreateTexture(nil, "ARTWORK", nil, 1)
    fill:SetColorTexture(1, 1, 1, 1)
    fill:SetHeight(Px(LINE))
    fill:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    fill:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)

    marker = root:CreateTexture(nil, "OVERLAY")
    -- 三角用零材质顶点形状（Widget:Shape，SetColorTexture + SetVertexOffset）：底边贴底、尖端在底边中点，
    -- 尖端顶经验条上沿（Px(LINE)），整个骑在线上，线的颜色（进度色 / 声望色）一点不被盖住。
    -- 不用字体 ▼：位置随字体行高漂，和施法条那颗火花是同一个毛病；也不再读 monet_spark_down 贴图。
    marker:SetSize(MarkerSize(), MarkerHeight())
    marker:SetPoint("BOTTOM", root, "BOTTOMLEFT", 0, Px(LINE))
    Widget:Shape(marker, "down", { span = 0.9 })
    marker:SetVertexColor(1, 1, 1, 1)

    -- 只有这一小片认鼠标；悬停它也算悬停条身（M:Hover）
    zone = CreateFrame("Frame", nil, root)
    zone:SetSize(Px(HOVER_W), Px(HOVER_H))
    zone:SetPoint("CENTER", root, "BOTTOMLEFT", 0, Px(HOVER_H) / 2)
    zone:SetFrameLevel(root:GetFrameLevel() + 1)
    zone:EnableMouse(true)

    zone:SetScript("OnEnter", function(self)
        M:Hover(true)
        M:ShowTooltip(self)
        Tooltip()
        local tip = _G.GameTooltip
        if tip then pcall(tip.Show, tip) end
    end)

    zone:SetScript("OnLeave", function()
        M:Hover(false)
        M:HideTooltip()
    end)

    -- 暴雪经验条：alpha 0 接管（见文件头 HideBlizzardXP 的注释），关模块时由 ShowBlizzardXP 还原。
    HideBlizzardXP()

    local function Refresh()
        HideBlizzardXP()
        if M.active then Apply() end
    end

    -- PLAYER_XP_UPDATE 覆盖击杀 / 任务；UPDATE_EXHAUSTION 与 PLAYER_UPDATE_RESTING 覆盖旅店休息；
    -- PLAYER_LEVEL_UP 会把线从经验切到声望；UPDATE_FACTION 是声望自己变；分辨率变了三角要重新落位。
    EventBus:Register("PLAYER_XP_UPDATE",      Refresh)
    EventBus:Register("UPDATE_EXHAUSTION",     Refresh)
    EventBus:Register("PLAYER_UPDATE_RESTING", Refresh)
    EventBus:Register("PLAYER_LEVEL_UP",       Refresh)
    EventBus:Register("UPDATE_FACTION",        Refresh)
    EventBus:Register("PLAYER_ENTERING_WORLD", Refresh)
    EventBus:Register("DISPLAY_SIZE_CHANGED",  Refresh)

    -- **低频兜底：这条线该画经验还是声望**。本客户端的事件缺口不止一次（BAG_UPDATE 那条就是），
    -- "追踪声望一起切不过来"如果只是没发 UPDATE_FACTION，玩家看到的就是"点了没反应"。
    -- 2 秒对一次模式 / 监视的声望，**只有真的变了才重画** —— 每拍 Apply 会把经验采样灌满重复样本。
    local pollMode, pollFaction
    local function PollMode()
        if not M.active then return end
        local data = ReadProgress()
        local m = data and data.mode or "none"
        local f = data and data.factionID or nil
        if m == pollMode and f == pollFaction then return end
        pollMode, pollFaction = m, f
        Apply()
    end
    if ns.Widget then ns.Widget:PollWatch(root, PollMode, 2) end

    Apply()
end

M:AddDecoration({
    key   = "xp",
    build = Build,
    apply = function() if root then Apply() end end,
    -- InfoBar 关掉时把暴雪经验条还回去（我们是 alpha 0 接管的，不还原它会一直透明）。
    remove = ShowBlizzardXP,
})

