-- tools/test-fonts.lua
-- 字体政策离线自测（纯 Lua，不需要游戏）：
--   1) 双轨漏斗：≤13px → PingFangPixel + "OUTLINE, MONOCHROME"；>13px → Nowar + 无描边 + 2,-2 黑阴影；
--   2) cooldown 键任何字号都用 super-effective；icon 键永远 MonetIcons；
--   3) 默认口径哨兵（fontFlags / outlineFlags / nil）按字号解析；显式自定义 flags（emphasisFlags）原样保留；
--   4) ShadowFor：带 OUTLINE 的硬边文字不加阴影；无描边的大字轨给 2,-2 黑阴影。
--
-- 跑法： lua tools/test-fonts.lua

local passed, failed = 0, 0

-- 纯 Lua 沙盒没有客户端的官方扩展方法；补一个等价桩（与客户端 string.contains 同义）。
if not string.contains then
    string.contains = function(s, needle)
        return string.find(s, needle, 1, true) ~= nil
    end
end

local function check(name, ok, detail)
    if ok then
        passed = passed + 1
        print(string.format("  ok   %s", name))
    else
        failed = failed + 1
        print(string.format("  FAIL %s%s", name, detail and ("  → " .. tostring(detail)) or ""))
    end
    return ok
end

-- 沙盒里加载 Utils/Media.lua（只用到注册表 / 漏斗函数；文件尾的 CreateFrame 给一个空壳）。
local ns = {}
local prevCreateFrame = rawget(_G, "CreateFrame")
_G.CreateFrame = function()
    return { RegisterEvent = function() end, SetScript = function() end }
end
local chunk, loadErr = loadfile("Utils/Media.lua")
if not chunk then
    _G.CreateFrame = prevCreateFrame
    error("无法加载 Utils/Media.lua: " .. tostring(loadErr))
end
chunk("MonetUI", ns)
_G.CreateFrame = prevCreateFrame

local Media = ns.Media
if not Media then error("Utils/Media.lua 没有导出 ns.Media") end

local PIXEL, LARGE, CD, ICON = Media.font.pixel, Media.font.large, Media.font.cooldown, Media.font.icon

-- 1) FontFor / 双轨阈值（>13px 一律大字轨，不能再出硬描边）
check("≤13px 用点阵苹方", Media:FontFor("pixel", 10) == PIXEL and Media:FontFor("pixel", 13) == PIXEL)
check(">13px 用大字轨", Media:FontFor("pixel", 14) == LARGE and Media:FontFor("pixel", 15) == LARGE and Media:FontFor("pixel", 24) == LARGE)
check("字体按字号决定，与 key 无关", Media:FontFor("large", 12) == PIXEL and Media:FontFor("pixel", 14) == LARGE)
check("cooldown 键任何字号都是 super-effective",
    Media:FontFor("cooldown", 10) == CD and Media:FontFor("cooldown", 40) == CD)
check("icon 键永远是图标字体", Media:FontFor("icon", 24) == ICON)
check("未知 key 回落点阵", Media:FontFor("nope", 12) == PIXEL)

-- 2) FlagsFor：>13px 不再套 OUTLINE / THICKOUTLINE
check("≤13px flags = OUTLINE, MONOCHROME", Media:FlagsFor(10) == "OUTLINE, MONOCHROME" and Media:FlagsFor(13) == "OUTLINE, MONOCHROME")
check(">13px flags 无描边", Media:FlagsFor(14) == "" and Media:FlagsFor(24) == "" and Media:FlagsFor(40) == "",
    string.format("14=%q 24=%q 40=%q", tostring(Media:FlagsFor(14)), tostring(Media:FlagsFor(24)), tostring(Media:FlagsFor(40))))
check("默认口径哨兵按字号换挡",
    Media:EffectiveFlags(nil, 12) == "OUTLINE, MONOCHROME"
    and Media:EffectiveFlags(Media.fontFlags, 14) == ""
    and Media:EffectiveFlags(Media.outlineFlags, 24) == "")
check("显式自定义 flags 原样保留",
    Media:EffectiveFlags(Media.emphasisFlags, 12) == "THICKOUTLINE, MONOCHROME"
    and Media:EffectiveFlags("", 12) == "")
check("提示框字号统一 12px + 点阵硬描边",
    Media.tooltipSize == 12 and Media:FontFor("pixel", Media.tooltipSize) == PIXEL
    and Media:FlagsFor(Media.tooltipSize) == "OUTLINE, MONOCHROME",
    string.format("size=%s flags=%q", tostring(Media.tooltipSize), tostring(Media:FlagsFor(Media.tooltipSize))))

-- 3) ShadowFor：描边轨无阴影；大字轨 2,-2 黑阴影
local sh = Media:ShadowFor("", 24)
check("硬边文字不加阴影", Media:ShadowFor("OUTLINE, MONOCHROME", 12) == nil
    and Media:ShadowFor("THICKOUTLINE, MONOCHROME", 12) == nil)
check("大字轨 2,-2 纯黑阴影",
    type(sh) == "table" and sh.x == 2 and sh.y == -2 and sh.r == 0 and sh.g == 0 and sh.b == 0 and sh.a == 1)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end