-- Utils/Math.lua
-- Math utilities: lerp / clamp / round / colour helpers / number formatting.
-- Lua 5.1 compatible (no bit32, no goto, no table.unpack).

local ADDON_NAME, ns = ...

local Math = {}
ns.Math = Math

--- 动效时长的单一来源（出现 / 停留 / 消失三段）；颜色不在这里 —— 一律从 Color 的主题槽取。
Math.FX = {
    fadeIn      = 0.15,  -- Toast 淡入
    fadeOut     = 0.25,  -- Toast 淡出
    hold        = 8.0,   -- Toast 默认停留（DEFAULTS.toast.duration 的兜底，仍由设置覆盖）
    pulseHz     = 1.6,   -- 信息栏战斗脉冲周期（次/秒）
    castFlash   = 0.5,   -- 名板打断 / 失败红闪
    castDelay   = 0.25,  -- 名板退条尾闪
    hoverFade   = 0.10,  -- 自绘背板悬停淡入
}

-- 1.60 官方 Lua 数学扩展优先（luamathextensionsdocumentation.lua）；老解释器才退回纯 Lua。
function Math:Lerp(a, b, t)
    if math.lerp then return math.lerp(a, b, t) end
    return a + (b - a) * t
end

function Math:Clamp(val, lo, hi)
    if math.clamp then return math.clamp(val, lo, hi) end
    if val < lo then return lo end
    if val > hi then return hi end
    return val
end

function Math:Clamp01(val)
    val = val or 0
    if math.clamp then return math.clamp(val, 0, 1) end
    if val < 0 then return 0 end
    if val > 1 then return 1 end
    return val
end

function Math:Round(val, decimals)
    if math.round then return math.round(val, decimals or 0) end
    local mult = 10 ^ (decimals or 0)
    return math.floor(val * mult + 0.5) / mult
end

function Math:IsInRange(val, lo, hi)
    return val >= lo and val <= hi
end

function Math:SafeDiv(a, b, fallback)
    if not b or b == 0 then return fallback or 0 end
    return a / b
end

--- 官方高精度时钟（1.60 文档全局 `GetTimePreciseSec`，osdocumentation.lua）。
--- 取代散在 Async / Scheduler / Core / SimpleConfig 的 `debugprofilestop` 私有计时：
--- `GetTime()` 是「本帧开始时刻」，同一帧内读两次恒等、量不到帧内差值；
--- `GetTimePreciseSec()` 是单调高精度秒，官方 API 一份收口，老客户端再退 debugprofilestop / GetTime。
--- 三个都读不到返回 nil（仪表绝不因此抛错）。
local HAVE_PRECISE_SEC = type(_G.GetTimePreciseSec) == "function"
local HAVE_PROFILE_STOP = type(_G.debugprofilestop) == "function"

function Math:NowSec()
    if HAVE_PRECISE_SEC then
        local ok, v = pcall(_G.GetTimePreciseSec)
        if ok and type(v) == "number" then return v end
    end
    if HAVE_PROFILE_STOP then
        local ok, v = pcall(_G.debugprofilestop)
        if ok and type(v) == "number" then return v / 1000 end
    end
    if type(_G.GetTime) == "function" then
        local ok, v = pcall(_G.GetTime)
        if ok and type(v) == "number" then return v end
    end
    return nil
end

function Math:NowMs()
    local sec = self:NowSec()
    return sec and sec * 1000 or nil
end

-- Convert HSL to RGB (h: 0-360, s/l: 0-1)
function Math:HSLToRGB(h, s, l)
    h = ((h or 0) % 360 + 360) % 360
    s = self:Clamp01(s)
    l = self:Clamp01(l)

    if s == 0 then
        return l, l, l
    end

    local c = (1 - math.abs(2 * l - 1)) * s
    local hp = h / 60
    local x = c * (1 - math.abs(hp % 2 - 1))
    local m = l - c / 2
    local r, g, b

    if     hp < 1 then r, g, b = c, x, 0
    elseif hp < 2 then r, g, b = x, c, 0
    elseif hp < 3 then r, g, b = 0, c, x
    elseif hp < 4 then r, g, b = 0, x, c
    elseif hp < 5 then r, g, b = x, 0, c
    else               r, g, b = c, 0, x
    end

    return r + m, g + m, b + m
end

-- Convert RGB to HSL (r/g/b: 0-1)
function Math:RGBToHSL(r, g, b)
    r = self:Clamp01(r)
    g = self:Clamp01(g)
    b = self:Clamp01(b)

    local max = math.max(r, g, b)
    local min = math.min(r, g, b)
    local l = (max + min) / 2
    local h, s

    if max == min then
        h, s = 0, 0
    else
        local d = max - min
        s = l > 0.5 and d / (2 - max - min) or d / (max + min)
        if max == r then
            h = (g - b) / d
            if g < b then h = h + 6 end
        elseif max == g then
            h = (b - r) / d + 2
        else
            h = (r - g) / d + 4
        end
        h = h * 60
    end

    return h, s, l
end

function Math:RGBToHex(r, g, b)
    r = math.round(self:Clamp01(r) * 255)
    g = math.round(self:Clamp01(g) * 255)
    b = math.round(self:Clamp01(b) * 255)
    return string.format("%02x%02x%02x", r, g, b)
end

--- 可直接拼进文本的富文本颜色码（`|cAARRGGBB`）。
--- 1.60 实测：`C_ColorUtil.GenerateTextColorCode(color)` 返回的是**裸 8 位十六进制**
--- （如 `ffffa502`，不含 `|c` 前缀）。原样直接拼进文本会显示成字面 `ffffa502...`
--- （任务追踪进度 `(ffffa5020/20)` 的成因）。这里统一补前缀；若某客户端返回完整
--- `|c...` 或 6 位 RGB 也一并兼容，最终只交出可被 FontString 解析的标记。
-- official-api: ok - 1.60 的 GenerateTextColorCode 返回裸十六进制（无 |c 前缀）且各构建格式不一，需归一化再拼富文本
function Math:TextColorCode(r, g, b)
    local util = _G.C_ColorUtil
    if util and type(util.GenerateTextColorCode) == "function" then
        local color = _G.CreateColor and _G.CreateColor(r, g, b) or { r = r, g = g, b = b, a = 1 }
        local ok, code = pcall(util.GenerateTextColorCode, color)
        if ok and type(code) == "string" then
            if string.sub(code, 1, 2) == "|c" then return code end
            if string.match(code, "^%x%x%x%x%x%x%x%x$") then return "|c" .. code end
            if string.match(code, "^%x%x%x%x%x%x$") then return "|cff" .. code end
        end
    end
    return "|cff" .. self:RGBToHex(r, g, b)
end

--- "#rrggbb" / "rrggbb" -> 0..1 的 r,g,b；非法返回 nil（调用点走兜底）。Skin 页签色与配置色板共用这一个漏斗。
function Math:HexToRGB(hex)
    if type(hex) ~= "string" then return nil end
    local h = hex:gsub("#", "")
    if #h ~= 6 then return nil end
    local r, g, b = h:match("(..)(..)(..)")
    if not r then return nil end
    return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

--- 1234 -> "1.2K", 1500000 -> "1.5M"；style = "cn" 走 万 / 亿 刻度（12345 -> "1.2万"）。
-- official-api: ok - 老构建/离线兜底；主路径已由 NumberFormat 走 AbbreviateNumbers，本函数保留任意小数位与旧测试口径
function Math:ShortNumber(value, decimals, style)
    value = tonumber(value)
    if not value then return "0" end
    decimals = decimals or 1

    local negative = value < 0
    if negative then value = -value end

    local out
    if style == "cn" then
        if value >= 1e12 then
            out = string.format("%." .. decimals .. "f万亿", value / 1e12)
        elseif value >= 1e8 then
            out = string.format("%." .. decimals .. "f亿", value / 1e8)
        elseif value >= 1e4 then
            out = string.format("%." .. decimals .. "f万", value / 1e4)
        else
            out = tostring(math.round(value))
        end
    elseif value >= 1e12 then
        out = string.format("%." .. decimals .. "fT", value / 1e12)
    elseif value >= 1e9 then
        out = string.format("%." .. decimals .. "fB", value / 1e9)
    elseif value >= 1e6 then
        out = string.format("%." .. decimals .. "fM", value / 1e6)
    elseif value >= 1e5 then
        out = string.format("%." .. decimals .. "fK", value / 1e3)
    else
        out = tostring(math.round(value))
    end

    if negative then out = "-" .. out end
    return out
end

--- Add thousands separators: 1234567 -> "1,234,567".
--- 优先走官方 `BreakUpLargeNumbers`（经 Utils/NumberFormat.lua:Full，机密值也能直传）；
--- 老客户端缺 API 才退回纯 Lua 实现。
function Math:Comma(value)
    if ns.NumberFormat and type(ns.NumberFormat.Full) == "function" then
        local ok, text = pcall(ns.NumberFormat.Full, value)
        if ok and text ~= nil then return text end
    end
    value = tonumber(value)
    if not value then return "0" end

    local formatted = tostring(math.round(math.abs(value)))
    local negative = value < 0
    while true do
        local replaced
        formatted, replaced = string.gsub(formatted, "^(-?%d+)(%d%d%d)", "%1,%2")
        if replaced == 0 then break end
    end
    if negative then formatted = "-" .. formatted end
    return formatted
end

--- 75 -> "1:15", 3671 -> "1:01:11", 90061 -> "1d 1h".
-- official-api: ok - 输出格式与当前 UI 测试强绑定，CreateSecondsFormatter 无法保持现有 d/h/m 口径
function Math:FormatTime(seconds)
    seconds = tonumber(seconds)
    if not seconds or seconds < 0 then return "" end
    seconds = math.round(seconds)

    local days = math.floor(seconds / 86400)
    local hours = math.floor((seconds % 86400) / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    local secs = seconds % 60

    if days > 0 then
        return string.format("%dd %dh", days, hours)
    elseif hours > 0 then
        return string.format("%d:%02d:%02d", hours, minutes, secs)
    else
        return string.format("%d:%02d", minutes, secs)
    end
end

--- Compact duration for auras: 3599 -> "59m", 86399 -> "23h", 90000 -> "1d".
-- official-api: ok - 输出格式与当前 UI 测试强绑定，CreateSecondsFormatter 无法保持现有紧凑口径
function Math:DurationText(seconds)
    seconds = tonumber(seconds)
    if not seconds or seconds < 0 then return "" end

    if seconds >= 86400 then
        return string.format("%dd", math.floor(seconds / 86400))
    elseif seconds >= 3600 then
        return string.format("%dh", math.floor(seconds / 3600))
    elseif seconds >= 60 then
        return string.format("%dm", math.floor(seconds / 60))
    else
        return string.format("%d", math.round(seconds))
    end
end

--- Seconds until the displayed value next changes.
--- half = true: 显示四舍五入到桶（k*bucket + bucket/2 处变）；half = false: 向下取整（k*bucket 处变）。
local function TimeToNextChange(seconds, bucket, half)
    local boundary
    if half then
        boundary = (math.floor(seconds / bucket - 0.5) + 0.5) * bucket
    else
        boundary = math.floor(seconds / bucket) * bucket
    end
    local wait = seconds - boundary
    if wait < 0.02 then wait = 0.02 end
    return wait
end

--- Action-bar countdown text, two tunable clock switches:
---   seconds < tenthsTH -> 一位小数 ("4.3")；seconds >= mmssTH -> mm:ss / h:mm / d ("1:05", "3d")；否则紧凑 DurationText ("42", "59m")；阈值 <= 0 = 关掉。
--- Returns: valueText, suffix, secondsUntilTheTextChanges, bucket（"seconds"|"minutes"|"hours"|"days"，供调用方上色）。
function Math:Countdown(seconds, tenthsTH, mmssTH)
    seconds = tonumber(seconds)
    if not seconds or seconds < 0 then return "", "", nil, nil end

    -- Keep one decimal of precision before the switch so 9.96 does not print "9".
    local tenths = math.round(seconds * 10) / 10

    if tenthsTH and tenthsTH > 0 and tenths < tenthsTH then
        return string.format("%.1f", tenths), "", TimeToNextChange(seconds, 0.1, true), "seconds"
    end

    if mmssTH and mmssTH > 0 and seconds >= mmssTH then
        if seconds < 3600 then
            local m = math.floor(seconds / 60)
            local s = math.round(seconds % 60)
            if s >= 60 then m, s = m + 1, 0 end
            return string.format("%d:%02d", m, s), "", TimeToNextChange(seconds, 1, true), "minutes"
        elseif seconds < 86400 then
            local h = math.floor(seconds / 3600)
            local m = math.round((seconds % 3600) / 60)
            if m >= 60 then h, m = h + 1, 0 end
            return string.format("%d:%02d", h, m), "", TimeToNextChange(seconds, 60, true), "hours"
        else
            return tostring(math.floor(seconds / 86400)), "d",
                TimeToNextChange(seconds, 86400, false), "days"
        end
    end

    -- DurationText fallback, with the matching change boundary.
    if seconds >= 86400 then
        return tostring(math.floor(seconds / 86400)), "d",
            TimeToNextChange(seconds, 86400, false), "days"
    elseif seconds >= 3600 then
        return tostring(math.floor(seconds / 3600)), "h",
            TimeToNextChange(seconds, 3600, false), "hours"
    elseif seconds >= 60 then
        return tostring(math.floor(seconds / 60)), "m",
            TimeToNextChange(seconds, 60, false), "minutes"
    else
        return string.format("%d", math.round(seconds)), "",
            TimeToNextChange(seconds, 1, true), "seconds"
    end
end

function Math:Percent(current, maximum, decimals)
    current = tonumber(current)
    maximum = tonumber(maximum)
    if not current or not maximum or maximum == 0 then return 0 end
    return tonumber(string.format("%." .. (decimals or 0) .. "f", current / maximum * 100))
end

--- Cut a UTF-8 string to `limit` CHARACTERS + "..."：按字符边界走（按字节切会落在汉字中间，画出破字形），够了就原样返回。
function Math:Shorten(str, limit, dots)
    if type(str) ~= "string" then return str end
    limit = tonumber(limit)
    if not limit or limit <= 0 or #str <= limit then return str end

    local pos, count = 1, 0
    while count < limit and pos <= #str do
        local byte = str:byte(pos)
        if byte < 0xC0 then pos = pos + 1       -- ASCII (a continuation byte never starts a character)
        elseif byte < 0xE0 then pos = pos + 2   -- 2-byte
        elseif byte < 0xF0 then pos = pos + 3   -- 3-byte, i.e. every CJK character
        else pos = pos + 4 end                  -- 4-byte
        count = count + 1
    end
    if pos > #str then return str end
    return str:sub(1, pos - 1) .. (dots and "..." or "")
end

--- "Lady Sylvanas Windrunner" -> "L. S. Windrunner"：除最后一个词外都缩成首字母；中文名无空格，原样留下（长度上限交给 Shorten）。
function Math:AbbrName(name)
    if type(name) ~= "string" then return name end
    -- 捕获组保留整个首字符（前导字节 + 其后续字节）并吃掉自己的尾随空格，每个词收缩成 "X. "。
    return (name:gsub("(%s?)(.[\128-\191]*)%S+%s", "%2. "))
end
