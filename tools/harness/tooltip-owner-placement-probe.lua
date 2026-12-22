-- tools/harness/tooltip-owner-placement-probe.lua
-- 用法（项目根目录）：lua tools/harness/tooltip-owner-placement-probe.lua
--
-- 回归目标（2026-12-22 作者实报）：「鼠标悬停在队友头上时，提示内容跟悬停在队伍框架
-- 那里一样，但是提示位置却在左上角」。
-- 根因：ApplyPlacement 对**所有**单位提示先试 PlaceNearOwner；悬停世界里 3D 模型 / 姓名板
-- 上的队友时，暴雪把 GameTooltip 的 owner 设成 WorldFrame / UIParent 这类**全屏框**，
-- GetRight/GetTop/GetLeft 给的是整屏矩形 ⇒ 被判「在右半边」翻到左边 ⇒ x0 钳到 0、
-- y0 贴屏幕顶 ⇒ 提示画在左上角（锚点数=1、写失败 0、零锚点看门狗也抓不到，是**锚点写错**
-- 而不是**没写锚点**）。修法：CompactOwner 只认「按钮尺度」的 owner，全屏/读不出一律
-- 返回 false ⇒ 交回 PlaceCursor 跟随光标。
--
-- 本桩**抽取线上 Tooltip.lua 的原文段**执行 CompactOwner / PlaceNearOwner，不是照抄逻辑自己验自己。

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

local src = read("Modules/Tooltip/Tooltip.lua")

-- ==========================================================================
-- ① 静态断言：修复边界
-- ==========================================================================
check("CompactOwner 定义在 PlaceCursor 之前（防后置 local 变全局 nil）",
    src:find("local function CompactOwner(", 1, true) ~= nil
    and src:find("local function CompactOwner(", 1, true) < src:find("local function PlaceCursor(tip)", 1, true))
check("PlaceNearOwner 走 CompactOwner 的按钮尺度门",
    slice(src, "local function PlaceNearOwner(tip)", "ApplyPlacement = function(tip)")
        :find("CompactOwner(owner, uiW, uiH)", 1, true) ~= nil)
check("PlaceCursor 的光标读不出兜底也走同一道门",
    slice(src, "local function PlaceCursor(tip)", "local function PlaceMinimap(tip)")
        :find("CompactOwner(owner, ScreenSize())", 1, true) ~= nil)
check("ApplyPlacement 仍是单位提示先试贴 owner，读不到几何才退回光标",
    slice(src, "ApplyPlacement = function(tip)", "InvalidatePlacement = function()")
        :find("IsUnitTooltip(tip) and PlaceNearOwner(tip)", 1, true) ~= nil)
check("诊断能区分贴 owner 与退回光标",
    src:find('Say(("贴 owner：%s%s")', 1, true) ~= nil
    and src:find("ownerPlace = { verdict = ownerPlace.verdict", 1, true) ~= nil)

-- ==========================================================================
-- ② 原文执行：ScreenSize / CompactOwner / ownerPlace / IsUnitTooltip / PlaceNearOwner
-- ==========================================================================
local helpers = slice(src, "local function ScreenSize()", "--- 提示框现在挂在哪")
local ownerLogic = slice(src, "local function IsUnitTooltip(tip)", "ApplyPlacement = function(tip)")

local stub = [[
local SECRET = setmetatable({}, { __secret = true })
local Secrets = {
    IsSecret = function(v) return type(v) == "table" and v.__secret == true end,
    Number = function(v) if type(v) == "number" then return v end return nil end,
    Bool = function(v, d) if type(v) == "boolean" then return v end return d end,
}
local Media = { Mult = function() return 1 end }
local OFFSET = 14
local skipped = {}
local function Skipped(r) skipped[r] = (skipped[r] or 0) + 1 end
local lastAnchor, cursorKey
local anchorErrors = {}
local writes = 0
local function SetAnchor(tip, point, rel, relPoint, x, y)
    tip:ClearAllPoints()
    tip:SetPoint(point, rel, relPoint, x, y)
    writes = writes + 1
    lastAnchor = { x = x, y = y }
end

local function Frame(name, l, b, w, h)
    local f = { _name = name, _l = l, _b = b, _w = w, _h = h, _points = {} }
    f.GetName = function(self) return self._name end
    f.GetLeft = function(self) return self._l end
    f.GetRight = function(self) return self._l + self._w end
    f.GetBottom = function(self) return self._b end
    f.GetTop = function(self) return self._b + self._h end
    f.GetWidth = function(self) return self._w end
    f.GetHeight = function(self) return self._h end
    f.ClearAllPoints = function(self) self._points = {} end
    f.SetPoint = function(self, p, r, rp, x, y)
        self._points[#self._points + 1] = { p, r, rp, x or 0, y or 0 }
    end
    f.GetPoint = function(self, i)
        local q = self._points[i]
        if not q then return nil end
        return q[1], q[2], q[3], q[4], q[5]
    end
    f.GetNumPoints = function(self) return #self._points end
    return f
end

UIParent = Frame("UIParent", 0, 0, 1920, 1080)
local tip = Frame("GameTooltip", 0, 0, 250, 180)
local owner = nil
tip.GetOwner = function(self) return owner end
tip.GetUnit = function(self) return "party1" end
]] .. helpers .. "\n" .. ownerLogic .. [[

return {
    CompactOwner = CompactOwner, ScreenSize = ScreenSize,
    PlaceNearOwner = PlaceNearOwner, IsUnitTooltip = IsUnitTooltip,
    Frame = Frame, tip = tip,
    setOwner = function(v) owner = v; cursorKey = nil; lastAnchor = nil; writes = 0 end,
    anchor = function() return lastAnchor end,
    writes = function() return writes end,
    verdict = function() return ownerPlace.verdict end,
    skipped = function() return skipped end,
}
]]

local chunk, err = loader(stub, "tooltip-owner-placement")
if not chunk then
    check("原文段可加载", false, err)
    print("ALL FAIL")
    os.exit(1)
end
local okRun, api = pcall(chunk)
check("原文段可执行（无后置 local / 全局 nil）", okRun, tostring(api))
if not okRun then print("ALL FAIL"); os.exit(1) end

local F = api.Frame

-- ① 正常队伍按钮：贴 owner，翻到左边但不许落到 (0, 屏顶)
api.setOwner(F("CompactRaidGroup1Member1", 1400, 500, 180, 40))
check("队伍按钮（右半边）⇒ 贴 owner 成功", api.PlaceNearOwner(api.tip) == true, api.verdict())
local a = api.anchor()
check("★ 贴 owner 落点不是左上角：x>0 且 y 不过顶",
    a ~= nil and a.x == 1400 - 14 - 250 and a.y == 540 - 180,
    a and (a.x .. "," .. a.y) or "没写锚点")
check("判定账记「贴 owner（按钮尺度）」", tostring(api.verdict()):find("贴 owner", 1, true) ~= nil)

-- ② 核心回归：世界单位提示的全屏 owner
api.setOwner(F("WorldFrame", 0, 0, 1920, 1080))
check("★ 全屏 owner ⇒ 拒绝贴 owner（交回光标）", api.PlaceNearOwner(api.tip) == false)
check("★ 全屏 owner 一个锚点都不写", api.writes() == 0 and api.anchor() == nil)
check("判定账记「全屏 ⇒ 退回光标」", tostring(api.verdict()):find("全屏", 1, true) ~= nil
    and tostring(api.verdict()):find("退回光标", 1, true) ~= nil)
check("CompactOwner 直接判全屏为 nil", api.CompactOwner(F("WorldFrame", 0, 0, 1920, 1080), 1920, 1080) == nil)

-- ③ 其它不可贴的 owner 形态
api.setOwner(UIParent)
check("owner 就是 UIParent ⇒ 拒绝", api.PlaceNearOwner(api.tip) == false)
api.setOwner(F("BigPanel", 100, 100, 1200, 800))
check("超过半屏的面板 ⇒ 拒绝（尺寸门不是只挡全屏）", api.PlaceNearOwner(api.tip) == false)
api.setOwner(F("Offscreen", -300, 500, 180, 40))
check("落屏外的 owner ⇒ 拒绝", api.PlaceNearOwner(api.tip) == false)
local secretOwner = F("SecretOwner", 1400, 500, 180, 40)
local secretValue = setmetatable({}, { __secret = true })
secretOwner.GetLeft = function() return secretValue end
api.setOwner(secretOwner)
check("几何是机密值 ⇒ 拒绝（不做机密算术）", api.PlaceNearOwner(api.tip) == false)
api.setOwner(nil)
check("owner 读不出 ⇒ 拒绝", api.PlaceNearOwner(api.tip) == false, api.verdict())

-- ④ 左半边的小按钮：贴右边，不翻左
api.setOwner(F("PartyButton", 100, 500, 180, 40))
check("左半边按钮 ⇒ 贴 owner 成功", api.PlaceNearOwner(api.tip) == true)
a = api.anchor()
check("左半边按钮落点在按钮右侧 (294,360)",
    a ~= nil and a.x == 100 + 180 + 14 and a.y == 540 - 180,
    a and (a.x .. "," .. a.y) or "没写锚点")

-- ⑤ ScreenSize 与 IsUnitTooltip 的口径没被改坏
local sw, sh = api.ScreenSize()
check("ScreenSize 读到 1920x1080", sw == 1920 and sh == 1080, sw .. "x" .. sh)
check("IsUnitTooltip 仍认单位令牌", api.IsUnitTooltip(api.tip) == true)

print(failed == 0 and "ALL PASS" or ("FAILED " .. failed))
os.exit(failed == 0 and 0 or 1)
