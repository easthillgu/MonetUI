-- tools/harness/bags-tracker-anchor-probe.lua
-- 用法（项目根目录）：lua tools/harness/bags-tracker-anchor-probe.lua
--
-- 回归目标（2026-12-22 作者实报）：「任务追踪栏没有内容后，背包停靠位置又不对了」。
-- 链路：QuestTracker.lua ApplyGeometry 里 `#display == 0 ⇒ tracker:Hide()`（追踪栏空了整框隐藏），
--       Bags.lua 的 TrackerUsable 原本一律要求 IsShown ⇒ 判锚框不可用 ⇒ LayoutWindows 落到
--       「降级：屏幕右侧一列」，且补扫要等锚框重新 Show（没任务就永远等不到）⇒ 背包跳位。
-- 修法按 Utils/Mover.lua AnchorUsable 的「两类锚框分开判」口径：自绘 MonetUIQuestTracker
-- 是「隐藏是常态」那一类（模块开 + 几何有效即可用），具名全局框仍要求 IsShown。
--
-- 本桩**抽取线上 Bags.lua 源码原文**执行 TrackerUsable / TrackerLeft，不是照抄一份逻辑自己验自己。

local function read(path)
    local f = assert(io.open(path, "r"), "missing " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

local function slice(src, from, upto)
    local a = assert(src:find(from, 1, true), "missing marker " .. from)
    local b = assert(src:find(upto, a, true), "missing marker " .. upto)
    return src:sub(a, b - 1)
end

local loader = loadstring or load
local failed = 0
local function check(name, ok, detail)
    if not ok then failed = failed + 1 end
    print((ok and "PASS " or "FAIL ") .. name
        .. (detail and ("  ->  " .. tostring(detail)) or ""))
end

local src = read("Modules/Bags/Bags.lua")
local qtSrc = read("Modules/QuestTracker/QuestTracker.lua")

-- ==========================================================================
-- ① 静态断言：修复边界
-- ==========================================================================
local layout = slice(src, "local function LayoutWindows(mode)",
    "--- 两列都重排（背包在前、银行在后）")
check("LayoutWindows 把锚框名字传给 TrackerUsable",
    layout:find("TrackerUsable(base, anchor.frame)", 1, true) ~= nil)
check("降级补扫也传锚框名字",
    layout:find("TrackerUsable(_G[anchor.frame], anchor.frame)", 1, true) ~= nil)
check("排版分支记进 lastLayout 账",
    layout:find("lastLayout = {", 1, true) ~= nil
    and layout:find('branch = sideRight and "贴锚框左边" or "降级：屏幕右侧一列"', 1, true) ~= nil)
check("/mui bags anchor 诊断子命令在位",
    src:find('if rest == "anchor" then', 1, true) ~= nil
    and src:find("[mui bags anchor] rect=", 1, true) ~= nil)
local usable = slice(src, "local function TrackerUsable(frame, frameName)",
    "--- 最近一次排版的分支账")
check("隐藏可用门只认自绘追踪框 + 模块启用单源",
    usable:find('frameName == "MonetUIQuestTracker"', 1, true) ~= nil
    and usable:find('pcall(ns.IsModuleEnabled, ns, "QuestTracker")', 1, true) ~= nil)
check("矩形有效 + 屏幕内两道门没被绕过",
    usable:find("width <= 0 or height <= 0", 1, true) ~= nil
    and usable:find("left + width < 0 or left > sw", 1, true) ~= nil)
local geom = slice(qtSrc, "local function ApplyGeometry(y)",
    "--- 一条任务的目标读数")
check("追根：追踪栏没有内容时确实整框 Hide",
    geom:find("if #display == 0 then", 1, true) ~= nil
    and geom:find("tracker:Hide()", 1, true) ~= nil)

-- ==========================================================================
-- ② 原文执行：TrackerUsable / TrackerLeft
-- ==========================================================================
local code = slice(src, "local function TrackerUsable(frame, frameName)",
    "--- Tile the visible, not-yet-dragged windows in category order from the anchor.")

local stub = [[
local Secrets = {
    Number = function(v) if type(v) == "number" then return v end return nil end,
    CanRead = function() return true end,
    Bool = function(v, d) if type(v) == "boolean" then return v end return d end,
}
local moduleOn = true
local ns = {
    IsModuleEnabled = function(_, name) return name == "QuestTracker" and moduleOn end,
}
_G.UIParent = {
    GetWidth = function() return 1920 end,
    GetHeight = function() return 1080 end,
}
local function Frame(shown, rect)
    return {
        _shown = shown, _rect = rect,
        IsShown = function(self) return self._shown end,
        GetRect = function(self)
            if not self._rect then return nil end
            local r = self._rect
            return r[1], r[2], r[3], r[4]
        end,
        GetLeft = function(self) return self._rect and self._rect[1] or nil end,
    }
end
]] .. code .. [[
return TrackerUsable, TrackerLeft, function(v) moduleOn = v end, Frame
]]

local chunk, err = loader(stub, "bags-tracker-anchor")
if not chunk then
    check("原文段可加载", false, err)
    print("ALL FAIL")
    os.exit(1)
end
local okRun, TrackerUsable, TrackerLeft, SetModule, Frame = pcall(chunk)
check("原文段可执行（无后置 local / 全局 nil）", okRun, tostring(TrackerUsable))
if not okRun then print("ALL FAIL"); os.exit(1) end

local function make(shown, rect)
    return Frame(shown, rect)
end
local goodRect = { 1500, 400, 240, 300 }   -- left,bottom,width,height，落在 1920x1080 内

-- ① 正常：追踪栏有内容
check("显示 + 有效矩形 ⇒ 可用（贴追踪框左边）",
    TrackerUsable(make(true, goodRect), "MonetUIQuestTracker") == true)

-- ② 核心回归：追踪栏没有内容（Hide）但模块仍开、几何有效
check("★ 隐藏（追踪栏无内容）+ 模块开 + 几何有效 ⇒ 仍可用",
    TrackerUsable(make(false, goodRect), "MonetUIQuestTracker") == true)

-- ③ 模块关闭：必须仍走降级（2026-11-10 判例）
SetModule(false)
check("隐藏 + 模块关 ⇒ 不可用（降级落点不被破坏）",
    TrackerUsable(make(false, goodRect), "MonetUIQuestTracker") == false)
SetModule(true)

-- ④ 几何无效 / 屏幕外：即使模块开也不能用
check("隐藏 + 无矩形 ⇒ 不可用",
    TrackerUsable(make(false, nil), "MonetUIQuestTracker") == false)
check("隐藏 + 零高度矩形 ⇒ 不可用",
    TrackerUsable(make(false, { 1500, 400, 240, 0 }), "MonetUIQuestTracker") == false)
check("隐藏 + 屏幕外矩形 ⇒ 不可用",
    TrackerUsable(make(false, { 2400, 400, 240, 300 }), "MonetUIQuestTracker") == false)

-- ⑤ 分类口径没串味：具名全局框隐藏时仍不可用
check("具名全局面板隐藏 ⇒ 不可用（IsShown 门还在）",
    TrackerUsable(make(false, goodRect), "MonetUIMinimapPanel") == false)
check("具名全局面板显示 ⇒ 可用",
    TrackerUsable(make(true, goodRect), "MonetUIMinimapPanel") == true)

-- ⑥ 左边缘合理性门：隐藏框给离谱 GetLeft 时不能把整列钳飞
check("TrackerLeft 正常值返回数值", TrackerLeft(make(false, goodRect)) == 1500)
check("TrackerLeft 负值 / 屏幕外 ⇒ nil（不钳飞）",
    TrackerLeft(make(false, { -40, 400, 240, 300 })) == nil
    and TrackerLeft(make(false, { 2600, 400, 240, 300 })) == nil)
check("TrackerLeft 无矩形 ⇒ nil", TrackerLeft(make(false, nil)) == nil)
check("TrackerLeft 无 GetLeft ⇒ nil", TrackerLeft({}) == nil)

print(failed == 0 and "ALL PASS" or ("FAILED " .. failed))
os.exit(failed == 0 and 0 or 1)
