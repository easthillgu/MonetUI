-- C5 改动标记行为探针：ConfigWidgets.IsChanged / Meta(set).isChanged / Meta(set).reset。
-- 用桩模拟 ns.DEFAULTS / ns:DB / EventBus，不依赖游戏。
local ADDON = "MonetUI"
local ns = {}

local DEFAULTS = {
    bags = { iconSize = 32, gap = 6, anchor = { frame = "x", x = 0, y = 0 } },
    nameplates = { width = 120, showName = true },
}
ns.DEFAULTS = DEFAULTS

local db = {}
function ns:DB() return db end

local fired = {}
ns.EventBus = { Fire = function(_, event, path, value) fired[#fired+1] = { event, path, value } end }

assert(loadfile("Config/Widgets.lua"))(ADDON, ns)
local Widgets = ns.ConfigWidgets

local function Eq(a, b, label)
    assert(a == b, (label or "value") .. ": expected " .. tostring(b) .. ", got " .. tostring(a))
end

-- 默认值：未改过
local get, set = Widgets.Bind("bags.iconSize")
local meta = Widgets.Meta(set)
Eq(get(), 32, "default read")
Eq(meta.isChanged(), false, "unset setting is not changed")

-- 改成不同值 → 改过；事件 Fire
set(40)
Eq(get(), 40, "stored read")
Eq(meta.isChanged(), true, "changed after set")
Eq(fired[#fired][1], "MONETUI_SETTING_CHANGED", "event fired")
Eq(fired[#fired][2], "bags.iconSize", "event path")

-- 数字容差：1e-3 内算未改
local get2, set2 = Widgets.Bind("bags.gap")
local meta2 = Widgets.Meta(set2)
set2(6.0005)
Eq(meta2.isChanged(), false, "numeric tolerance 1e-3")

-- 布尔
local get3, set3 = Widgets.Bind("nameplates.showName")
local meta3 = Widgets.Meta(set3)
set3(false)
Eq(meta3.isChanged(), true, "bool changed")
set3(true)
Eq(meta3.isChanged(), false, "bool back to default")

-- reset：标量
meta.reset()
Eq(get(), 32, "reset scalar")
Eq(meta.isChanged(), false, "not changed after reset")

-- reset：表值要拷一份，不共享 DEFAULTS 的子表引用
local get4, set4 = Widgets.Bind("bags.anchor")
local meta4 = Widgets.Meta(set4)
set4({ frame = "y", x = 5, y = 5 })
Eq(meta4.isChanged(), true, "table changed")
meta4.reset()
local got = get4()
Eq(got.frame, "x", "reset table frame")
Eq(got.x, 0, "reset table x")
assert(got ~= DEFAULTS.bags.anchor, "reset table must be a copy, not DEFAULTS reference")
Eq(meta4.isChanged(), false, "not changed after table reset")

-- IsChanged 不带 get 时按 path 直接取 DB 当前值
db.nameplates = { width = 200 }
Eq(Widgets.IsChanged("nameplates.width"), true, "IsChanged by path")
db.nameplates.width = 120
Eq(Widgets.IsChanged("nameplates.width"), false, "IsChanged by path default")

print("PASS setting-changed: value compare, tolerance, event, reset and table copy")
