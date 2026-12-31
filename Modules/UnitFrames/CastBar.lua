-- Modules/UnitFrames/CastBar.lua
-- 玩家 / 目标单位框施法指示器，两种样式（unitFrames.castStyle，面板即改即生效）：
--   "compact"（默认）参考 Andromeda compact（SeparateCastbar=false）：进度直接叠在生命条上，
--             半透明填充（alpha 0.6）透出下方血量、同色细边（alpha 0.6）、左外侧法术图标 + 不可打断盾徽
--             + 填充前沿竖向亮线 + 玩家安全区；compact 惯例不塞法术名/倒计时文字，不占额外高度。
--   "bar"     独立进度条（挂在单位框下方）：不透明填充 + 法术名 + 剩余秒数。
--   "spark"   旧版极简 6×3 红三角（无条、无文字，右→左扫动 + 呼吸）。
-- 驱动优先级：客户端引擎 SetTimerDuration + DurationTextBinding（机密期零 Lua 每帧开销、
-- 不挂 OnUpdate）→ 普通数字时钟（仅非机密时挂共享 CastTick）。进度竖线锚在 StatusBar 填充贴图
-- 右缘，由客户端原生绘制跟随，不消耗 Lua 位移代码。
-- 接口：输入 M.Setting / M.Shared；输出 M.castbar.{CreateCastBar, LayoutCastBar, UpdateCast, HideCast}。

local ADDON_NAME, ns = ...

local Secrets = ns.Secrets
local Widget  = ns.Widget
local Media   = ns.Media
local Color   = ns.Color

local M = ns:GetModule("UnitFrames")
if not M then return end

local Setting = M.Setting
local Shared  = M.Shared

-- ============================================================================
-- 常量与默认（Core.DEFAULTS.unitFrames 之外再备一份模块默认，缺省配置也能跑）
-- ============================================================================

local CAST_DEFAULTS = {
    castStyle    = "compact",
    castHeight   = 14,
    castShowTime = true,
}

local function CastSetting(key)
    local v = Shared(key)
    if type(v) == "nil" then return CAST_DEFAULTS[key] end
    return v
end

local BORDER = 1

-- Andromeda 配色语义：可断主题蓝、不可断灰、亮线浅金白、安全区玫红。
local CAST_BLUE       = { 0.31, 0.48, 0.85 }
local CAST_GRAY       = { 0.66, 0.65, 0.65 }
local SPARK_CORE      = { 1.00, 0.96, 0.80 }
local SPARK_LINE_EDGE = { 0.03, 0.04, 0.07, 0.72 }
local SAFE_ZONE       = { 0.87, 0.25, 0.42, 0.26 }

local LEGACY_GAP      = 0
local LEGACY_SPARK_W  = 6
local LEGACY_SPARK_H  = 3
local LEGACY_FILL     = { 1.00, 0.18, 0.10 }
local LEGACY_EDGE     = { 0.10, 0.03, 0.03 }
local LEGACY_PULSE_A0 = 0.72
local LEGACY_PULSE_A1 = 1.00

-- 引擎倒计时格式化器（加载期建一次，所有玩家/目标框共用；与姓名板同一套构建参数）。
local castFormatter
if type(_G.C_StringUtil) == "table" and type(C_StringUtil.CreateSecondsFormatter) == "function" then
    local ok, f = pcall(C_StringUtil.CreateSecondsFormatter)
    if ok and f then
        castFormatter = f
        local E = _G.Enum
        if E and E.SecondsFormatterAbbreviation and E.SecondsFormatterAbbreviation.OneLetter then
            pcall(f.SetDefaultAbbreviation, f, E.SecondsFormatterAbbreviation.OneLetter)
        end
        pcall(f.SetMillisecondsThreshold, f, 60)
    end
end

local CastTick
local HideCast
local UpdateCast

-- ============================================================================
-- 完整施法条组件（样式 "bar"）
-- ============================================================================

local function CreateTimerBinding(timer)
    if type(_G.C_DurationUtil) ~= "table" or type(C_DurationUtil.CreateDurationTextBinding) ~= "function" then
        return nil
    end
    local okB, binding = pcall(C_DurationUtil.CreateDurationTextBinding)
    if not (okB and binding and type(binding.SetFontString) == "function") then return nil end
    local E = _G.Enum
    if castFormatter and E and E.DurationTextBindingProperty and type(binding.SetTextFormat) == "function" then
        pcall(binding.SetTextFormat, binding, "{}", {
            { property = E.DurationTextBindingProperty.RemainingDuration, formatter = castFormatter },
        })
    elseif castFormatter and type(binding.SetFormatter) == "function" then
        pcall(binding.SetFormatter, binding, castFormatter)
    end
    if not pcall(binding.SetFontString, binding, timer) then return nil end
    pcall(binding.SetEnabled, binding, false)
    return binding
end

local function BuildBarPanel(cast)
    local panel = Widget:CreateFrame(nil, cast, nil, nil)
    Widget:Theme(panel, { thickness = BORDER, bgAlpha = 0.88 })
    panel:SetAllPoints(cast)
    cast.panel = panel

    -- 填充用显式 monet_barfill：纯顶点色平涂，不叠渐变剖面。
    -- SetReverseFill(true)：从右往左推进（原生 C 层反转，SetTimerDuration 引擎推进与 SetValue 回退都跟随）。
    local fill = Widget:Bar(panel, nil, nil, "monet_barfill")
    fill:SetReverseFill(true)
    panel.fill = fill

    -- 竖向进度亮线（0 材质纯色贴图，深底衬边 + 亮金白芯）：
    -- 反向填充的前沿是填充贴图的 LEFT 缘，锚在 barTex LEFT 由客户端原生绘制跟随，无需 Lua 算 x。
    local barTex = fill:GetStatusBarTexture()
    local sparkEdge = panel:CreateTexture(nil, "OVERLAY", nil, -1)
    sparkEdge:SetColorTexture(SPARK_LINE_EDGE[1], SPARK_LINE_EDGE[2], SPARK_LINE_EDGE[3], SPARK_LINE_EDGE[4])
    local spark = panel:CreateTexture(nil, "OVERLAY", nil, -1)
    spark:SetColorTexture(SPARK_CORE[1], SPARK_CORE[2], SPARK_CORE[3], 1)
    if barTex then
        sparkEdge:SetPoint("CENTER", barTex, "LEFT", 0, 0)
        spark:SetPoint("CENTER", barTex, "LEFT", 0, 0)
    else
        sparkEdge:SetPoint("LEFT", fill, "LEFT", 0, 0)
        spark:SetPoint("LEFT", fill, "LEFT", 0, 0)
    end
    panel.sparkEdge, panel.spark = sparkEdge, spark

    -- 玩家延迟安全区（Andromeda SafeZone）：盖在填充之上、文字与进度线之下。
    local safeZone = panel:CreateTexture(nil, "OVERLAY", nil, -2)
    safeZone:SetColorTexture(SAFE_ZONE[1], SAFE_ZONE[2], SAFE_ZONE[3], SAFE_ZONE[4])
    safeZone:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -BORDER, -BORDER)
    safeZone:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -BORDER, BORDER)
    safeZone:Hide()
    panel.safeZone = safeZone

    -- 文字在进度线与安全区之后创建（同 OVERLAY 层默认子层后建后画），保证不被进度线盖住。
    local timer = Widget:Font(panel, 10, "pixel", "neutral", "RIGHT")
    timer:SetPoint("RIGHT", panel, "RIGHT", -3, 0)
    timer:SetShadowColor(0, 0, 0, 0.85)
    timer:SetShadowOffset(1, -1)
    timer.binding = CreateTimerBinding(timer)
    panel.timer = timer

    local text = Widget:Font(panel, 10, "pixel", "white", "LEFT")
    text:SetWordWrap(false)
    text:SetShadowColor(0, 0, 0, 0.85)
    text:SetShadowOffset(1, -1)
    text:SetPoint("LEFT", panel, "LEFT", 4, 0)
    text:SetPoint("RIGHT", timer, "LEFT", -4, 0)
    panel.text = text

    -- 左外侧法术图标 + 1px 暗底衬框 + 右下角不可打断盾徽（与姓名板同源画法）。
    local icon = Widget:Icon(panel, 18, "ARTWORK")
    icon:SetPoint("RIGHT", panel, "LEFT", -4, 0)
    ns.Skin:CropIcon(icon, 0.08, 0.92, 0.08, 0.92)
    panel.icon = icon

    local iconBg = panel:CreateTexture(nil, "BACKGROUND", nil, 1)
    iconBg:SetColorTexture(0.04, 0.04, 0.06, 0.95)
    iconBg:SetPoint("TOPLEFT", icon, "TOPLEFT", -BORDER, BORDER)
    iconBg:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", BORDER, -BORDER)
    panel.iconBg = iconBg

    local shield = Widget:Icon(panel, 11, "OVERLAY")
    shield:SetTexture(Media:Texture("monet_combat_shield"))
    shield:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 2, -2)
    panel.shield = shield

    panel:Hide()
end

-- ============================================================================
-- 旧版极简三角（样式 "spark"，原逻辑保留可切回）
-- ============================================================================

local function CreateTriangleSpark(parent)
    local host = CreateFrame("Frame", nil, parent)

    local edge = host:CreateTexture(nil, "OVERLAY", nil, 1)
    edge:SetPoint("CENTER", host, "CENTER", 0, 0)

    local fill = host:CreateTexture(nil, "OVERLAY", nil, 2)
    fill:SetPoint("CENTER", host, "CENTER", 0, 0)

    host.fill, host.edge = fill, edge
    host:Hide()
    return host
end

local function ShapeTriangleSpark(spark)
    if not spark then return end
    if spark.edge then
        Widget:Shape(spark.edge, "up", { span = 1, color = { LEGACY_EDGE[1], LEGACY_EDGE[2], LEGACY_EDGE[3], 1 } })
    end
    if spark.fill then
        Widget:Shape(spark.fill, "up", { span = 1, color = { LEGACY_FILL[1], LEGACY_FILL[2], LEGACY_FILL[3], 1 } })
    end
end

local function TintSpark(spark, fr, fg, fb, er, eg, eb)
    if spark.fill then pcall(spark.fill.SetVertexColor, spark.fill, fr, fg, fb, 1) end
    if spark.edge then pcall(spark.edge.SetVertexColor, spark.edge, er, eg, eb, 1) end
end

-- ============================================================================
-- 布局（配置 / 尺寸档变化时重摆一次；UpdateCast 里走缓存比较，稳态零几何写入）
-- ============================================================================

local function CastStyle()
    local s = CastSetting("castStyle")
    if s == "spark" then return "spark" end
    if s == "bar" then return "bar" end
    return "compact"
end

local function LayoutCastBar(frame)
    local cast = frame and frame.cast
    if not cast then return end
    local unit = frame.unit
    if unit ~= "player" and unit ~= "target" then return end

    local style = CastStyle()
    local h = CastSetting("castHeight")
    if type(h) ~= "number" or h < 12 then h = 12 elseif h > 24 then h = 24 end
    local width = Setting(unit, "width") or 160
    local border = Shared("border") or 1
    local barW = width - border * 2
    local showTime = (style == "bar") and (CastSetting("castShowTime") ~= false) or false
    local healthH = (frame.health and frame.health:GetHeight()) or 6
    if type(healthH) ~= "number" or healthH < 2 then healthH = 6 end

    if cast._layStyle == style and cast._layH == h and cast._layW == barW and cast._layT == showTime
        and cast._layHH == healthH then
        return
    end
    cast._layStyle, cast._layH, cast._layW, cast._layT = style, h, barW, showTime
    cast._layHH = healthH
    cast.barW = barW

    local panel = cast.panel
    local timer = panel.timer
    local fill = panel.fill
    local text = panel.text
    local icon = panel.icon
    local safeZone = panel.safeZone

    cast:SetSize(barW, h)
    cast:ClearAllPoints()
    safeZone:ClearAllPoints()

    if style == "spark" then
        panel:Hide()
        cast:SetPoint("TOPLEFT", frame.power, "BOTTOMLEFT", 0, -(LEGACY_GAP * (Media:Mult() or 1)))
        return
    end

    cast.spark:Hide()
    if style == "compact" then
        -- 融合生命条（Andromeda compact）：精确盖住 frame.health，不占下方额外空间、不碰连击点；
        -- 血条/名字/血量%文字都保持原样，进度叠在血条区域内。
        cast:SetPoint("TOPLEFT", frame.health, "TOPLEFT", 0, 0)
        cast:SetPoint("BOTTOMRIGHT", frame.health, "BOTTOMRIGHT", 0, 0)

        Widget:Theme(panel, { thickness = BORDER, bgAlpha = 0.15 })
        timer:SetShown(false)
        timer:SetText("")
        text:Hide()

        fill:ClearAllPoints()
        fill:SetPoint("TOPLEFT", panel, "TOPLEFT", 0, 0)
        fill:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)

        local iconSize = math.max(16, healthH + 6)
        icon:SetSize(iconSize, iconSize)
        panel.iconBg:ClearAllPoints()
        panel.iconBg:SetPoint("TOPLEFT", icon, "TOPLEFT", -BORDER, BORDER)
        panel.iconBg:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", BORDER, -BORDER)
        local shSize = math.max(8, math.round(iconSize * 0.62))
        panel.shield:SetSize(shSize, shSize)
        panel.shield:ClearAllPoints()
        panel.shield:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 2, -2)

        panel.sparkEdge:SetSize(4, healthH + 4)
        panel.spark:SetSize(2, healthH + 4)
        safeZone:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 0, 0)
        safeZone:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", 0, 0)
    else
        -- 独立进度条：玩家框下方还有职业连击点，锚在 classPower holder 底沿再往下 4px；目标框锚框底 -5px。
        if unit == "player" and frame.classPower then
            cast:SetPoint("TOPLEFT", frame.classPower, "BOTTOMLEFT", 0, -4)
        else
            cast:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, -5)
        end

        Widget:Theme(panel, { thickness = BORDER, bgAlpha = 0.88 })
        local br, bg, bb = Color:GetBorder()
        Widget:BorderColor(panel, br, bg, bb, 1)

        timer:SetShown(showTime)
        if not showTime then timer:SetText("") end
        fill:ClearAllPoints()
        fill:SetPoint("TOPLEFT", panel, "TOPLEFT", BORDER, -BORDER)
        if showTime then
            fill:SetPoint("BOTTOMRIGHT", timer, "BOTTOMLEFT", -3, BORDER)
        else
            fill:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -BORDER, BORDER)
        end
        text:ClearAllPoints()
        text:SetPoint("LEFT", panel, "LEFT", 4, 0)
        text:SetPoint("RIGHT", timer, "LEFT", -4, 0)
        text:Show()

        local iconSize = h + 4
        icon:SetSize(iconSize, iconSize)
        panel.iconBg:ClearAllPoints()
        panel.iconBg:SetPoint("TOPLEFT", icon, "TOPLEFT", -BORDER, BORDER)
        panel.iconBg:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", BORDER, -BORDER)
        local shSize = math.max(8, math.round(iconSize * 0.62))
        panel.shield:SetSize(shSize, shSize)
        panel.shield:ClearAllPoints()
        panel.shield:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 2, -2)

        panel.sparkEdge:SetSize(4, h - BORDER * 2)
        panel.spark:SetSize(2, h - BORDER * 2)
        safeZone:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -BORDER, -BORDER)
        safeZone:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -BORDER, BORDER)
    end
    panel:Show()
end

local function CreateCastBar(frame)
    if frame.unit ~= "player" and frame.unit ~= "target" then return end

    local width = Setting(frame.unit, "width") or 160
    local border = Shared("border") or 1
    local barWidth = width - border * 2

    local cast = CreateFrame("Frame", nil, frame)
    cast:SetSize(barWidth, 14)
    cast.hostFrame = frame
    -- 融合模式下压在血条填充/刻度之上（普通子框，不在受限锁内改保护属性）。
    if frame.health and type(frame.health.GetFrameLevel) == "function" then
        local okL, lv = pcall(frame.health.GetFrameLevel, frame.health)
        if okL and type(lv) == "number" then pcall(cast.SetFrameLevel, cast, lv + 3) end
    end

    -- 旧款三角始终建（极小开销），便于免 /reload 切回 spark 样式。
    local mult = Media:Mult() or 1
    local sparkW, sparkH = LEGACY_SPARK_W * mult, LEGACY_SPARK_H * mult
    local spark = CreateTriangleSpark(cast)
    spark.edge:SetSize(sparkW, sparkH)
    spark.fill:SetSize(sparkW - 2 * mult, sparkH - mult)
    ShapeTriangleSpark(spark)
    cast.spark = spark

    BuildBarPanel(cast)

    frame.cast = cast
    LayoutCastBar(frame)
    cast:Hide()
    return cast
end

-- ============================================================================
-- 驱动与刷新
-- ============================================================================

local function CastInfo(channel, unit)
    return ns.Compat:CastInfo(unit, channel)
end

local function StopCastTick(cast)
    cast:SetScript("OnUpdate", nil)
end

local CastTickTracked
if type(ns.Scheduler) == "table" and type(ns.Scheduler.Profile) == "function" then
    CastTickTracked = ns.Scheduler:Profile("unitframes:cast", "单位框施法条",
        function(self, elapsed) if CastTick then CastTick(self, elapsed) end end)
else
    CastTickTracked = function(self, elapsed) if CastTick then CastTick(self, elapsed) end end
end

CastTick = function(cast, elapsed)
    if cast._layStyle == "spark" then
        local endMS = cast.endTimeMS
        local startMS = cast.startTimeMS
        if type(endMS) ~= "number" or type(startMS) ~= "number" then
            StopCastTick(cast)
            return
        end
        local now = GetTime() * 1000
        local maxDur = endMS - startMS
        if maxDur <= 0 then maxDur = 1 end
        local progress = cast.channeling and ((endMS - now) / maxDur) or ((now - startMS) / maxDur)
        if progress < 0 then progress = 0 elseif progress > 1 then progress = 1 end

        local spark = cast.spark
        local barWidth = cast:GetWidth()
        local x = barWidth * (1 - progress)
        spark:ClearAllPoints()
        spark:SetPoint("TOP", cast, "TOPLEFT", x, 0)

        local a = LEGACY_PULSE_A0 + (LEGACY_PULSE_A1 - LEGACY_PULSE_A0) * (0.5 + 0.5 * math.sin(GetTime() * 6))
        if spark.fill then pcall(spark.fill.SetAlpha, spark.fill, a) end
        if spark.edge then pcall(spark.edge.SetAlpha, spark.edge, a) end

        if now >= endMS then HideCast(cast.hostFrame) end
        return
    end

    local endClock = cast.endClock
    local startClock = cast.startClock
    if type(endClock) ~= "number" or type(startClock) ~= "number" then
        StopCastTick(cast)
        return
    end
    local now = GetTime()
    if cast.barTick then
        local dur = endClock - startClock
        if dur <= 0 then dur = 1 end
        local p = (now - startClock) / dur
        if cast.channeling then p = 1 - p end
        if p < 0 then p = 0 elseif p > 1 then p = 1 end
        pcall(cast.panel.fill.SetValue, cast.panel.fill, p)
    end
    if cast.textTick then
        local left = endClock - now
        if left < 0 then left = 0 end
        local s = string.format("%.1f", left)
        if s ~= cast._timerStr then
            cast._timerStr = s
            cast.panel.timer:SetText(s)
        end
    end
    if cast.barTick and now >= endClock then HideCast(cast.hostFrame) end
end

local function UpdateLegacySpark(frame, notInt)
    local cast = frame.cast
    local spark = cast.spark

    if notInt then
        local nr, ng, nb = Color:GetNeutral()
        TintSpark(spark, nr, ng, nb, nr * 0.45, ng * 0.45, nb * 0.45)
    else
        TintSpark(spark, LEGACY_FILL[1], LEGACY_FILL[2], LEGACY_FILL[3], LEGACY_EDGE[1], LEGACY_EDGE[2], LEGACY_EDGE[3])
    end

    local barW = cast.barW or 160
    local startClock, endClock = cast.startClock, cast.endClock
    if type(startClock) ~= "number" or type(endClock) ~= "number" then
        spark:ClearAllPoints()
        spark:SetPoint("TOP", cast, "TOPLEFT", 0, 0)
        cast:SetScript("OnUpdate", nil)
    else
        cast.endTimeMS, cast.startTimeMS = endClock * 1000, startClock * 1000
        local dur = endClock - startClock
        if dur <= 0 then dur = 1 end
        local now = GetTime()
        local progress = cast.channeling and ((endClock - now) / dur) or ((now - startClock) / dur)
        if progress < 0 then progress = 0 elseif progress > 1 then progress = 1 end
        spark:ClearAllPoints()
        spark:SetPoint("TOP", cast, "TOPLEFT", barW * (1 - progress), 0)
        cast:SetScript("OnUpdate", CastTickTracked)
    end
    cast:Show()
    spark:Show()
end

local function UpdateBar(frame, name, texture, startMS, endMS, channel, notInt, showTime)
    local cast = frame.cast
    local panel = cast.panel
    local unit = frame.unit
    local fill = panel.fill
    local timer = panel.timer

    local compact = (cast._layStyle == "compact")
    cast.spark:Hide()
    panel.text:SetText(name)
    if compact then panel.text:Hide() end

    local hasIcon = type(texture) ~= "nil"
    if hasIcon then
        panel.icon:SetTexture(texture)
        panel.icon:Show()
        panel.iconBg:Show()
    else
        panel.icon:Hide()
        panel.iconBg:Hide()
    end
    panel.shield:SetShown(notInt and hasIcon)

    -- Andromeda compact：填充 alpha=0.6 透出下方血条，外框同色 alpha=0.6；独立条全不透明。
    local fr, fg, fb = CAST_BLUE[1], CAST_BLUE[2], CAST_BLUE[3]
    if notInt then fr, fg, fb = CAST_GRAY[1], CAST_GRAY[2], CAST_GRAY[3] end
    fill:SetStatusBarColor(fr, fg, fb, compact and 0.6 or 1)
    if compact then Widget:BorderColor(panel, fr, fg, fb, 0.6) end

    -- 条值域交给 widget 直接收原始时间戳（SetMinMaxValues 允许机密）；机密不做 or 真值兜底。
    local from, to = startMS, endMS
    if not Secrets.IsSecret(from) then from = from or 0 end
    if not Secrets.IsSecret(to) then to = to or 1 end
    pcall(fill.SetMinMaxValues, fill, from, to)

    -- 倒计时引擎绑定先统一关闭，只有 SetTimerDuration + SetDuration 双成功才开启；
    -- 避免切到下一条无引擎时间的读条时残留上一条的绑定自走。
    local b = timer.binding
    if b then pcall(b.SetEnabled, b, false) end
    timer:SetText("")

    -- 引擎时长对象：条与倒计时都交给客户端推进（机密战斗照常走，且不需挂 OnUpdate）。
    local durationObj
    do
        local fn
        if channel then fn = _G.UnitChannelDuration else fn = _G.UnitCastingDuration end
        if type(fn) == "function" then
            local okD, d = pcall(fn, unit)
            if okD then durationObj = d end
        end
    end
    local engine, engineText = false, false
    if durationObj and type(fill.SetTimerDuration) == "function" then
        local E = _G.Enum
        local dir = (channel and E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.RemainingTime)
            or (E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.ElapsedTime)
        if dir and pcall(fill.SetTimerDuration, fill, durationObj, nil, dir) then
            engine = true
            if showTime and b and type(b.SetDuration) == "function" then
                pcall(b.SetEnabled, b, true)
                if pcall(b.SetDuration, b, durationObj) then engineText = true end
            end
        end
    end

    -- 普通数字时钟（Secrets.Number 只对非机密数字返回值，机密返回 nil；CastInfo 是毫秒，GetTime 是秒，统一转秒）。
    local startMSNum = Secrets.Number(startMS)
    local endMSNum   = Secrets.Number(endMS)
    local startClock = startMSNum and (startMSNum / 1000) or nil
    local endClock   = endMSNum and (endMSNum / 1000) or nil
    cast.startClock, cast.endClock, cast.channeling = startClock, endClock, channel
    cast.barTick  = (not engine) and (type(endClock) == "number") and (type(startClock) == "number")
    cast.textTick = (not engineText) and (showTime and type(endClock) == "number") or false
    if cast.barTick then pcall(fill.SetMinMaxValues, fill, 0, 1) end
    cast._timerStr = nil

    -- 玩家延迟安全区：按法术队列窗口占整条时长的比例贴在右端（只用普通数字算宽度）。
    local safeZone = panel.safeZone
    if unit == "player" and type(startClock) == "number" and type(endClock) == "number" and endClock > startClock then
        local queueMS
        local qfn = _G.C_Spell and _G.C_Spell.GetSpellQueueWindow
        if type(qfn) == "function" then
            local okQ, q = pcall(qfn)
            if okQ and not Secrets.IsSecret(q) and type(q) == "number" then queueMS = q end
        end
        if queueMS and queueMS > 0 then
            local frac = queueMS / ((endClock - startClock) * 1000)
            if frac > 0 and frac < 1 then
                local baseW = cast.barW or 160
                if not compact then baseW = baseW - BORDER * 2 end
                safeZone:SetWidth(baseW * frac)
                safeZone:Show()
            else
                safeZone:Hide()
            end
        else
            safeZone:Hide()
        end
    else
        safeZone:Hide()
    end

    panel.sparkEdge:Show()
    panel.spark:Show()
    panel:Show()
    cast:Show()

    if cast.barTick or cast.textTick then
        -- 立即推进一次初值，避免首帧前显示满条 / 空时间。
        CastTick(cast)
        if cast.barTick or cast.textTick then cast:SetScript("OnUpdate", CastTickTracked) end
    else
        cast:SetScript("OnUpdate", nil)
    end
end

UpdateCast = function(frame)
    if not (frame and frame.cast) then return end
    local unit = frame.unit
    if unit ~= "player" and unit ~= "target" then return end

    local name, texture, startMS, endMS, notInterruptible = CastInfo(false, unit)
    local channel = false
    if type(name) == "nil" then
        name, texture, startMS, endMS, notInterruptible = CastInfo(true, unit)
        channel = true
    end
    if type(name) == "nil" then return HideCast(frame) end

    LayoutCastBar(frame)
    local notInt = Secrets.Bool(notInterruptible, false)
    local cast = frame.cast
    cast:SetScript("OnUpdate", nil)
    if cast.panel and cast.panel.timer and cast.panel.timer.binding then
        pcall(cast.panel.timer.binding.SetEnabled, cast.panel.timer.binding, false)
    end
    if CastStyle() == "spark" then
        local cast = frame.cast
        local startMSNum, endMSNum = Secrets.Number(startMS), Secrets.Number(endMS)
        cast.startClock = startMSNum and (startMSNum / 1000) or nil
        cast.endClock   = endMSNum and (endMSNum / 1000) or nil
        cast.channeling = channel
        UpdateLegacySpark(frame, notInt)
    else
        UpdateBar(frame, name, texture, startMS, endMS, channel, notInt,
            (CastStyle() == "bar") and (CastSetting("castShowTime") ~= false))
    end
end

--- 藏掉施法条（STOP / FAILED / INTERRUPTED / CHANNEL_STOP / 样式切走 / 切目标时调用）。
--- 恢复官方行为：只停我们自己的子框与绑定，不碰单位框或暴雪对象。
HideCast = function(frame)
    if not (frame and frame.cast) then return end
    local cast = frame.cast
    cast:SetScript("OnUpdate", nil)
    cast:Hide()
    if cast.spark then cast.spark:Hide() end
    if cast.panel then
        cast.panel:Hide()
        cast.panel.safeZone:Hide()
        local timer = cast.panel.timer
        if timer then
            if timer.binding then pcall(timer.binding.SetEnabled, timer.binding, false) end
            timer:SetText("")
        end
    end
    cast.endTimeMS, cast.startTimeMS = nil, nil
    cast.startClock, cast.endClock = nil, nil
    cast.channeling = false
    cast.barTick, cast.textTick = false, false
    cast._timerStr = nil
end

M.castbar = {
    CreateCastBar  = CreateCastBar,
    LayoutCastBar  = LayoutCastBar,
    UpdateCast     = UpdateCast,
    HideCast       = HideCast,
}
