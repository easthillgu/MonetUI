-- tools/dev/taint-fix-probe.lua
-- 2026-12-01 Backdrop taint 修复的**执行级**验证（不是静态正则）。
--
-- 背景：实机链路（WoWBridge / !WuxianWorkshop）在测试服全角色 disabled，`wuxian run`
-- 报 409 link_down，无法在游戏内注入探针。本脚本 mock 客户端的机密值语义，直接 dofile
-- 真实的 Utils/Secrets.lua 与 Utils/Widget.lua，调用两条修复过的路径，断言：
--   机密 / 当前不可访问的尺寸绝不传进暴雪 API（SetBackdrop / SetTexCoord）。
--
-- 关键场景是 12-01 复犯判例：`issecretvalue=false` 但 `canaccessvalue=false` —— 旧门
-- （只问 issecretvalue）会放过，新门（Secrets.Number）必须挡住。
--
-- 用法：lua tools/dev/taint-fix-probe.lua
-- 退出码 0 = 全部通过，1 = 有失败。

local ROOT = arg and arg[0] or "tools/dev/taint-fix-probe.lua"
ROOT = ROOT:match("^(.*)/[^/]+$") or "."
local UTILS = ROOT .. "/../../Utils/"

-- ---------------------------------------------------------------------------
-- 1. mock 客户端机密值
-- ---------------------------------------------------------------------------
-- 机密数用 table 表示；对它做任何算术都会抛（模拟客户端的 secret number）。
local function secretNumber()
    return setmetatable({ tag = "secret" }, {
        __add = function() error("attempt to perform arithmetic on a secret number value", 2) end,
        __div = function() error("attempt to perform arithmetic on a secret number value", 2) end,
        __tostring = function() return "<secret>" end,
    })
end

--- mode: "classic"  = issecret=true,  canaccess=false （11-30 首例）
---        "recurrence" = issecret=false, canaccess=false （12-01 复犯，旧门漏过）
---        "readable"  = 两者都 true
local mode = "readable"

local function isSecretish(v)
    return type(v) == "table" and v.tag == "secret"
end

_G.issecretvalue = function(v)
    if mode == "classic" then return isSecretish(v) end
    if mode == "recurrence" then return false end  -- 关键：说"不是机密"
    return false
end
_G.canaccessvalue = function()
    return mode == "readable"
end
-- recurrence / classic 都不可访问；readable 可访问。对任何值都返回 false 时，
-- Secrets.CanRead(nil) 仍提前 return true，不受影响。

local function dim(v)
    if mode == "readable" then return 100 end
    return secretNumber()
end

-- ---------------------------------------------------------------------------
-- 2. mock addon 环境与最小 WoW API
-- ---------------------------------------------------------------------------
local marks = setmetatable({}, { __mode = "k" })
local ns = {}
ns.Mark = function(_, o, k, v)
    local t = marks[o] or {}
    marks[o] = t
    t[k] = v
    return v
end
ns.Marked = function(_, o, k)
    local t = marks[o]
    return t and t[k] or nil
end
ns.Math = { FX = { hoverFade = 0.1 } }
ns.Scheduler = {}
ns.EventBus = { Register = function() end }
ns.Color = { GetSurface = function() return 0.4, 0.4, 0.4 end }
ns.Media = {
    texture = { blank = "BLANK", monet_stripe_weave = "WEAVE" },
    Mult = function() return 0.64 end,
}
ns.Secrets = nil -- 由 dofile(Secrets.lua) 填

local calls = {}
local function tex()
    return {
        SetTexture = function(_, ...) calls.texture = (calls.texture or 0) + 1 end,
        SetAllPoints = function() end,
        SetTexCoord = function(_, ...) calls.texcoord = (calls.texcoord or 0) + 1 end,
        SetVertexColor = function() end,
        SetBlendMode = function(_, mode) calls.blend = mode end,
    }
end

local function frame()
    local f = {
        SetBackdrop = function() calls.backdrop = (calls.backdrop or 0) + 1 end,
        GetWidth = function() return dim() end,
        GetHeight = function() return dim() end,
        CreateTexture = function() return tex() end,
        IsMouseOver = function() return false end,
        IsShown = function() return true end,
        -- ButtonMaterial 用的：没有暴雪名 → 走 PollWatch 分支（mock 里不实际挂轮询）
        GetName = function() return nil end,
    }
    return f
end

-- ---------------------------------------------------------------------------
-- 3. 加载真实源码
-- ---------------------------------------------------------------------------
local loaded = {}
loaded["Utils/Secrets.lua"] = assert(loadfile(UTILS .. "Secrets.lua"), "load Secrets.lua")
loaded["Utils/Secrets.lua"]("MonetUI", ns)
loaded["Utils/Widget.lua"] = assert(loadfile(UTILS .. "Widget.lua"), "load Widget.lua")
loaded["Utils/Widget.lua"]("MonetUI", ns)
local Widget = ns.Widget
assert(Widget and Widget.ApplyBackdrop and Widget.BarWeave, "Widget 入口缺失")
-- ButtonMaterial 对暴雪按钮会走 PollWatch；探针不实际排程，避免 scheduler mock 的复杂度。
Widget.PollWatch = function() end

-- ---------------------------------------------------------------------------
-- 4. 断言
-- ---------------------------------------------------------------------------
local failures = 0
local function check(name, ok, detail)
    print(string.format("  [%s] %s%s", ok and "PASS" or "FAIL", name,
          detail and ("  -- " .. detail) or ""))
    if not ok then failures = failures + 1 end
end

local function runCase(label, expectedBlocked)
    mode = label
    calls = {}
    local f = frame()

    -- Secrets.Number 本身：机密 / 不可访问时必须拿不到普通数字
    local rawW = dim()
    local num = ns.Secrets.Number(rawW)
    check(label .. ": Secrets.Number " .. (expectedBlocked and "拒绝" or "放行") .. "尺寸",
          expectedBlocked and num == nil or num == 100,
          "got " .. tostring(num))

    -- ApplyBackdrop：不可访问时绝不调用 SetBackdrop，且留下 pending 标记
    Widget:ApplyBackdrop(f, { thickness = 1 })
    check(label .. ": ApplyBackdrop 不触碰 SetBackdrop",
          expectedBlocked and calls.backdrop == nil or calls.backdrop == 1,
          "calls=" .. tostring(calls.backdrop or 0))
    local pending = ns:Marked(f, "backdropPending")
    check(label .. ": pending 标记" .. (expectedBlocked and "已置" or "已清"),
          expectedBlocked and pending == true or pending == nil)

    -- BarWeave：不可访问时贴图照建，但不写 texcoord
    local b = frame()
    Widget:BarWeave(b, { alpha = 0.1, blend = "ADD" })
    check(label .. ": BarWeave 仍建贴图", calls.texture == 1, "calls=" .. tostring(calls.texture or 0))
    check(label .. ": BarWeave 不写 SetTexCoord",
          expectedBlocked and calls.texcoord == nil or calls.texcoord == 1,
          "calls=" .. tostring(calls.texcoord or 0))
    check(label .. ": BarWeave 走传入的 ADD 混合", calls.blend == "ADD",
          "blend=" .. tostring(calls.blend))
    -- 主题重涂（不传 blend）必须从 mark 读回，不能回退到血条的 BLEND。
    calls.blend = nil
    Widget:BarWeave(b, { alpha = 0.1 })
    check(label .. ": BarWeave 重涂保持 ADD", calls.blend == "ADD",
          "blend=" .. tostring(calls.blend))
end

print("=== 12-01 Backdrop taint 修复 · 执行级验证 ===")
print("A. 11-30 首例：issecret=true / canaccess=false")
runCase("classic", true)
print("B. 12-01 复犯：issecret=false / canaccess=false（旧门漏过）")
runCase("recurrence", true)
print("C. 可读尺寸：两道门都放行")
runCase("readable", false)

-- 对照：证明旧门（只问 issecretvalue）在复犯场景确实会漏过去，测试不是空打。
mode = "recurrence"
check("对照：旧 issecretvalue 门在复犯场景会误判为可读",
      _G.issecretvalue(dim()) == false and _G.canaccessvalue(dim()) == false)

-- 老构建兼容：没有 canaccessvalue 时退回 IsSecret 判据
_G.canaccessvalue = nil
mode = "classic"
check("老构建回退：无 canaccessvalue 时仍挡住机密尺寸",
      ns.Secrets.Number(secretNumber()) == nil)
_G.canaccessvalue = function() return true end

-- ---------------------------------------------------------------------------
-- 5. 槽位织纹（ButtonMaterial）的尺寸门：与 BarWeave 同源，同样不能拿机密尺寸
--    做除法传 SetTexCoord。暴雪受保护按钮（收养的宠物条/姿态条）是真实宿主。
-- ---------------------------------------------------------------------------
local function runSlotCase(label, expectedBlocked)
    mode = label
    calls = {}
    local b = frame()
    Widget:ButtonMaterial(b, { alpha = 0, weaveAlpha = 0.25 })
    -- 两张：weave（织纹）+ sheen（顶亮渐变，alpha=0 也建）
    check(label .. ": ButtonMaterial 建织纹贴图", calls.texture == 2,
          "calls=" .. tostring(calls.texture or 0))
    check(label .. ": ButtonMaterial " .. (expectedBlocked and "不写" or "写入") .. " SetTexCoord",
          expectedBlocked and calls.texcoord == nil or calls.texcoord == 1,
          "calls=" .. tostring(calls.texcoord or 0))
    check(label .. ": 槽位织纹走 ADD 混合", calls.blend == "ADD",
          "blend=" .. tostring(calls.blend))
end
print("D. 槽位织纹 · 11-30 首例机密尺寸")
runSlotCase("classic", true)
print("E. 槽位织纹 · 12-01 复犯（issecret=false / canaccess=false）")
runSlotCase("recurrence", true)
print("F. 槽位织纹 · 可读尺寸")
runSlotCase("readable", false)

print("\n" .. (failures == 0 and "全部通过" or (failures .. " 项失败")))
os.exit(failures == 0 and 0 or 1)
