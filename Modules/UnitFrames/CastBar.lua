-- Modules/UnitFrames/CastBar.lua
-- 单位框的施法条：一条 2px 的红色三角火花，从右向左扫；可断/不可断用颜色区分。
-- 接口：输入 M.Setting；输出 M.castbar.{CreateCastBar, UpdateCast, HideCast}。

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
-- Cast indicator (player & target): NO fill bar, only a red triangle spark that
-- moves RIGHT->LEFT (reverse) under the power bar as the cast progresses.
--
-- 三角是零材质顶点形状（Widget:Shape，SetColorTexture + SetVertexOffset），不是字体里的 ▲（字体行高
-- 会让字身溢出压到能量条上），也不再读 monet_spark_up 贴图。契约不变：形状的顶点在贴图顶边中点，
-- 故把贴图 TOP 锚在能量条下沿（CAST_GAP = 0），尖端精确顶在条上，横向扫动时也不会上下漂。
-- ============================================================================

local SPARK_W        = 6          -- 三角总宽（物理像素）
local SPARK_H        = 3          -- 三角**总高**（物理像素）：玩家 2026-10-27 定 —— 含描边总共 3px
local CAST_GAP       = 0          -- 能量条下沿到三角尖端（物理像素）：0 = 尖端正好顶在条上
-- 红芯 + 深描边。贴图源按 64×32 画（4 倍）缩到 6×3：**先画大再缩小**，3px 高才有干净边缘；整枚呼吸。
local SPARK_FILL     = { 1.00, 0.18, 0.10 }   -- 内芯：危险红
local SPARK_EDGE     = { 0.10, 0.03, 0.03 }   -- 描边：近黑暖灰
local SPARK_PULSE_A0 = 0.72       -- 整枚呼吸的下限
local SPARK_PULSE_A1 = 1.00       -- 整枚呼吸的上限

--- 三角火花：**双层**染色模具（深描边垫底 + 红芯居中），颜色全靠 SetVertexColor；.fill / .edge 供换色。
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
        Widget:Shape(spark.edge, "up", { span = 1, color = { SPARK_EDGE[1], SPARK_EDGE[2], SPARK_EDGE[3], 1 } })
    end
    if spark.fill then
        Widget:Shape(spark.fill, "up", { span = 1, color = { SPARK_FILL[1], SPARK_FILL[2], SPARK_FILL[3], 1 } })
    end
end

local function TintSpark(spark, fr, fg, fb, er, eg, eb)
    if spark.fill then pcall(spark.fill.SetVertexColor, spark.fill, fr, fg, fb, 1) end
    if spark.edge then pcall(spark.edge.SetVertexColor, spark.edge, er, eg, eb, 1) end
end

local function CreateCastBar(frame)
    if frame.unit ~= "player" and frame.unit ~= "target" then return end

    local width = Setting(frame.unit, "width") or 160
    local border = (Shared("border") or 1)
    local barWidth = width - border * 2

    local mult = Media:Mult() or 1
    local sparkW, sparkH = SPARK_W * mult, SPARK_H * mult

    local cast = CreateFrame("Frame", nil, frame)
    cast:SetSize(barWidth, sparkH)
    cast:SetPoint("TOPLEFT", frame.power, "BOTTOMLEFT", 0, -(CAST_GAP * mult))

    local spark = CreateTriangleSpark(cast)
    spark:SetSize(sparkW, sparkH)
    spark.edge:SetSize(sparkW, sparkH)
    -- 芯比描边小一圈：左右各 1px、上下各 0.5px（总高 3px → 芯 2px）
    spark.fill:SetSize(sparkW - 2 * mult, sparkH - mult)
    ShapeTriangleSpark(spark)   -- 尺寸定好再画顶点三角（贴图尺寸是 SetVertexOffset 的基准）
    spark:SetPoint("TOP", cast, "TOP", 0, 0)

    cast.spark = spark
    cast:Hide()

    frame.cast = cast
    return cast
end

--- 读施法/引导信息，不让受限调用打断框。返回槽位（第 8 位 notInterruptible、第 9 位 spellID）
--- 见 Utils/Compat.lua:CastInfo；姓名板也取那里，两边共用一套槽位，别再各抄一份。
local function CastInfo(channel, unit)
    return ns.Compat:CastInfo(unit, channel)
end

--- 更新玩家/目标框的施法指示器：只摆三角，无填充条、无文字。
local function UpdateCast(frame)
    if not frame.cast then return end
    local unit = frame.unit
    if unit ~= "player" and unit ~= "target" then return end

    local name, texture, startMS, endMS, notInterruptible, spellID = CastInfo(false, unit)
    local channel = false
    if type(name) == "nil" then
        name, texture, startMS, endMS, notInterruptible, spellID = CastInfo(true, unit)
        channel = true
    end
    if type(name) == "nil" then
        frame.cast:Hide()
        frame.cast.spark:Hide()
        frame.cast:SetScript("OnUpdate", nil)
        return
    end

    -- 可断：红芯 + 近黑描边；不可断：两层一起转中性灰。机密布尔直接落回"可断"路径
    -- （值级判定不触发客户端拦截，真值测试才触发）。
    if Secrets.IsSecret(notInterruptible) then
        TintSpark(frame.cast.spark, SPARK_FILL[1], SPARK_FILL[2], SPARK_FILL[3],
                  SPARK_EDGE[1], SPARK_EDGE[2], SPARK_EDGE[3])
    elseif Secrets.Bool(notInterruptible, false) then
        local nr, ng, nb = Color:GetNeutral()
        TintSpark(frame.cast.spark, nr, ng, nb, nr * 0.45, ng * 0.45, nb * 0.45)
    else
        TintSpark(frame.cast.spark, SPARK_FILL[1], SPARK_FILL[2], SPARK_FILL[3],
                  SPARK_EDGE[1], SPARK_EDGE[2], SPARK_EDGE[3])
    end

    -- 受限时 startMS / endMS 是 Secret number，OnUpdate 里的减法会抛
    -- "attempt to perform arithmetic on a secret number value"。拿不到普通数字就把火花钉在起点、
    -- 停掉 OnUpdate（收尾交给下一次施法事件）。
    if Secrets.IsSecret(startMS) or Secrets.IsSecret(endMS) then
        frame.cast.startTimeMS = nil
        frame.cast.endTimeMS = nil
        frame.cast.channeling = channel
        frame.cast:Show()
        frame.cast.spark:Show()
        frame.cast.spark:ClearAllPoints()
        frame.cast.spark:SetPoint("TOP", frame.cast, "TOPLEFT", 0, 0)
        frame.cast:SetScript("OnUpdate", nil)
        return
    end

    -- Store times for spark calculation
    frame.cast.startTimeMS = startMS
    frame.cast.endTimeMS = endMS
    frame.cast.channeling = channel
    frame.cast:Show()
    frame.cast.spark:Show()

    -- OnUpdate 挂在**普通子框**（frame.cast）上，不挂单位框：单位框是受保护的安全单位按钮，
    -- 战斗中改它的脚本会被拒，而战斗恰恰是施条动画最要紧的时候。
    local castFrame = frame.cast
    local castTick = function(self, elapsed)
        local cast = castFrame
        if not cast or not cast.endTimeMS then
            self:SetScript("OnUpdate", nil)
            return
        end

        local now = GetTime() * 1000
        local startMS = cast.startTimeMS or 0
        local endMS = cast.endTimeMS
        local maxDur = endMS - startMS
        if maxDur <= 0 then maxDur = 1 end

        local progress
        if cast.channeling then
            progress = (endMS - now) / maxDur
        else
            progress = (now - startMS) / maxDur
        end
        if progress < 0 then progress = 0 elseif progress > 1 then progress = 1 end

        -- Move spark RIGHT -> LEFT (reverse): at progress=0 spark at RIGHT, at progress=1 at LEFT
        local barWidth = cast:GetWidth()
        local x = barWidth * (1 - progress)
        cast.spark:SetPoint("TOP", cast, "TOPLEFT", x, 0)

        -- 整枚呼吸（约 1 秒一个来回）：两层 alpha 同步，只动 alpha 不碰几何。
        local spark = cast.spark
        local a = SPARK_PULSE_A0 + (SPARK_PULSE_A1 - SPARK_PULSE_A0)
            * (0.5 + 0.5 * math.sin(GetTime() * 6))
        if spark.fill then pcall(spark.fill.SetAlpha, spark.fill, a) end
        if spark.edge then pcall(spark.edge.SetAlpha, spark.edge, a) end

        if (cast.channeling and now >= endMS) or (not cast.channeling and now >= endMS) then
            cast:Hide()
            cast.spark:Hide()
            self:SetScript("OnUpdate", nil)
        end
    end

    -- 每帧回调只在施法中挂（结束自摘）；挂载期间走 ns.Scheduler:Profile 记账，/mui perf 可见这一路开销。
    castFrame:SetScript("OnUpdate", ns.Scheduler and ns.Scheduler:Profile("unitframes:cast",
        "单位框施法条", castTick) or castTick)
end

--- 藏掉施法条（STOP/FAILED/INTERRUPTED/CHANNEL_STOP 时调用）。
local function HideCast(frame)
    if not frame.cast then return end
    frame.cast:Hide()
    frame.cast.spark:Hide()
    frame.cast.endTimeMS = nil
    frame.cast.startTimeMS = nil
    frame.cast.channeling = false
    frame.cast:SetScript("OnUpdate", nil)
end

M.castbar = {
    CreateCastBar = CreateCastBar,
    UpdateCast = UpdateCast,
    HideCast = HideCast,
}
