-- 宿主机 Lua 没有客户端的官方 Lua 扩展：加载线上代码前补最小同名桩（仅离线探针用）。
if not math.round then
    math.round = function(value, decimalPlaces)
        local mult = 10 ^ (decimalPlaces or 0)
        local x = value * mult
        if x >= 0 then return math.floor(x + 0.5) / mult end
        return math.ceil(x - 0.5) / mult
    end
end
if not math.clamp then
    math.clamp = function(value, minimum, maximum)
        if value < minimum then return minimum end
        if value > maximum then return maximum end
        return value
    end
end
if not string.contains then
    string.contains = function(haystack, needle)
        return string.find(haystack, needle, 1, true) ~= nil
    end
end
if not string.trim then
    string.trim = function(s, chars)
        chars = chars or " \t\r\n"
        local set = {}
        for i = 1, #chars do set[chars:sub(i, i)] = true end
        local a, b = 1, #s
        while a <= b and set[s:sub(a, a)] do a = a + 1 end
        while b >= a and set[s:sub(b, b)] do b = b - 1 end
        return s:sub(a, b)
    end
end
-- tools/test-share.lua
-- A8 轻量版的离线自测（纯 Lua 5.1，不需要游戏）：
--   1) 导出串带版本头、白名单外的顶层键（compatReport 等诊断账本）不出现；
--   2) 字符串里的引号 / 换行 / 反斜杠经过 %q → Unquote 往返不变；
--   3) 导入是合并语义：只覆盖文件里出现的叶子，没提到的不动；
--   4) 白名单外的顶层键被拒收（计入 skipped，不落进 db）；
--   5) 缺版本头 → 直接报错，一项都不写。
--
-- 跑法： lua tools/test-share.lua

local passed, failed = 0, 0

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

-- ---------------------------------------------------------------------------
-- 装了 ns 的沙盒
-- ---------------------------------------------------------------------------

local function NewNS()
    local ns = {}
    ns.DEFAULTS = {
        modules = {},
        toast   = {},
        motion  = {},
    }
    ns._db = {
        modules = { Chat = true, Bag = false },
        toast   = {
            duration = 8,
            texts    = { "他说\"你好\"", "第一行\n第二行", "C:\\WoW\\Interface" },
        },
        motion  = { pulse = false },
        mover   = { pos = { unitframePlayer = { x = 1.5, y = -2 } } },
        -- 诊断账本：不在 DEFAULTS 里，必须既不导出也不导入
        compatReport = { junk = 1 },
    }
    function ns:DB() return self._db end
    local chunk, err = loadfile("Config/Share.lua")
    assert(chunk, err)
    chunk("MonetUI", ns)
    assert(ns.ConfigShare, "Config/Share.lua 没有导出 ns.ConfigShare")
    return ns
end

-- ---------------------------------------------------------------------------

print("[1] 导出：版本头 + 白名单")
do
    local ns = NewNS()
    local text = ns.ConfigShare:Export()
    local header = ns.ConfigShare.HEADER
    check("首行是版本头", text:sub(1, #header) == header and text:sub(#header + 1, #header + 1) == "\n")
    check("导出包含 modules.Chat=true", text:find("\nmodules.Chat=true\n", 1, true) ~= nil)
    check("导出包含 mover 位置（不在 DEFAULTS 里但白名单放行）",
        text:find("\nmover.pos.unitframePlayer.x=1.5\n", 1, true) ~= nil)
    check("不导出 compatReport", text:find("compatReport", 1, true) == nil)
    check("字符串带引号", text:find('toast.texts.1="', 1, true) ~= nil)
end

print("[2] 字符串往返（引号 / 换行 / 反斜杠）")
do
    local ns = NewNS()
    local text = ns.ConfigShare:Export()

    local target = NewNS()
    target._db = { toast = {}, modules = {}, motion = {} }
    local applied, skipped, err = target.ConfigShare:Import(text)
    check("导入无错", err == nil, err)
    check("导入了若干项", (applied or 0) > 0, applied)
    check("跳过了 compatReport 那种未出现项 = 0", (skipped or 0) == 0, skipped)

    local texts = target._db.toast.texts
    check("引号往返", texts and texts[1] == '他说"你好"', texts and texts[1])
    check("换行往返", texts and texts[2] == "第一行\n第二行", texts and texts[2])
    check("反斜杠往返", texts and texts[3] == "C:\\WoW\\Interface", texts and texts[3])
    check("数字往返", target._db.toast.duration == 8, target._db.toast.duration)
    check("布尔往返", target._db.modules.Chat == true and target._db.modules.Bag == false)
    check("mover 位置往返", target._db.mover.pos.unitframePlayer.x == 1.5
        and target._db.mover.pos.unitframePlayer.y == -2)
end

print("[3] 合并语义：没提到的项不动")
do
    local target = NewNS()
    target._db = { modules = { Chat = true, Bag = true }, toast = { duration = 3 }, motion = { pulse = true } }
    local applied = target.ConfigShare:Import("MonetUI-Share-1\ntoast.duration=9\n")
    check("导入 1 项", applied == 1, applied)
    check("写到的项变了", target._db.toast.duration == 9, target._db.toast.duration)
    check("没提到的 modules.Bag 不变", target._db.modules.Bag == true)
    check("没提到的 motion.pulse 不变", target._db.motion.pulse == true)
end

print("[4] 白名单外的顶层键被拒收")
do
    local target = NewNS()
    target._db = { modules = {}, toast = {}, motion = {} }
    local applied, skipped = target.ConfigShare:Import(
        "MonetUI-Share-1\ncompatReport.junk=1\ntoast.duration=5\n")
    check("只有 toast.duration 落地", applied == 1, applied)
    check("compatReport 计一次跳过", skipped == 1, skipped)
    check("db 里没有 compatReport", target._db.compatReport == nil)
end

print("[5] 缺版本头 → 一项都不写")
do
    local target = NewNS()
    target._db = { modules = {}, toast = { duration = 1 }, motion = {} }
    local applied, _, err = target.ConfigShare:Import("toast.duration=9\n")
    check("返回错误", type(err) == "string", err)
    check("没有写任何项", applied == 0, applied)
    check("原值未被动过", target._db.toast.duration == 1, target._db.toast.duration)
end

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
