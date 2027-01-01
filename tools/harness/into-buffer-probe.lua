-- into-buffer-probe.lua
-- 验证 Utils/Widget.lua 的复用缓冲版取子 / 取 region（ChildrenInto / RegionsInto）：
-- 多返回值整组落进 out、读不出来给 0（不抛）、复用同一张 out 不残留旧引用、out.n 记账正确。
--   lua tools/harness/into-buffer-probe.lua

local root = arg[1] or "."
local fh = assert(io.open(root .. "/Utils/Widget.lua", "rb"))
local src = fh:read("*a")
fh:close()

local a = assert(src:find("local grabTarget, grabCount", 1, true), "grabTarget 不见了")
local b = assert(src:find("function Widget:RegionsInto", 1, true), "Widget:RegionsInto 不见了")
local c = assert(src:find("\nend", b, true), "Widget:RegionsInto 没有收尾")
local block = src:sub(a, c + 3)

local Widget = {}
local env = setmetatable({ Widget = Widget }, { __index = _G })
local chunk, err
if type(setfenv) == "function" then
    chunk, err = loadstring(block, "Widget.Into")
    if chunk then setfenv(chunk, env) end
else
    chunk, err = load(block, "Widget.Into", "t", env)
end
assert(chunk, "取出来的片段加载失败: " .. tostring(err))
chunk()

local failures = 0
local function check(label, ok)
    if not ok then failures = failures + 1 end
    print((ok and "  [OK]   " or "  [FAIL] ") .. label)
end

-- 1. 多返回值整组落进 out
local k1, k2, k3 = {}, {}, {}
local frame = {
    GetChildren = function() return k1, k2, k3 end,
    GetRegions = function() return "r1", "r2" end,
}
local out = { n = 0 }
local n = Widget:ChildrenInto(frame, out)
check("ChildrenInto 返回 3 且次序正确", n == 3 and out[1] == k1 and out[2] == k2 and out[3] == k3 and out.n == 3)

local rn = Widget:RegionsInto(frame, out)
check("RegionsInto 返回 2 且清掉旧槽位", rn == 2 and out[1] == "r1" and out[2] == "r2"
    and out[3] == nil and out.n == 2)

-- 2. 读不出来 ⇒ 0，不抛，旧槽同样清干净
local forbidden = {
    GetChildren = function() error("forbidden", 0) end,
    GetRegions = function() error("forbidden", 0) end,
}
local before = out.n
local zn = Widget:ChildrenInto(forbidden, out)
check("GetChildren 抛错 ⇒ 0（不抛）并清空旧槽", zn == 0 and out.n == 0 and out[1] == nil and out[2] == nil and before == 2)
local zr = Widget:RegionsInto(forbidden, out)
check("GetRegions 抛错 ⇒ 0（不抛）", zr == 0 and out.n == 0)

-- 3. 缺方法 / nil 对象 ⇒ 0
check("缺方法 ⇒ 0", Widget:ChildrenInto({}, out) == 0 and Widget:RegionsInto({}, out) == 0)
check("nil 对象 ⇒ 0", Widget:ChildrenInto(nil, out) == 0 and Widget:RegionsInto(nil, out) == 0)

-- 4. 复用同一张 out、条数变少时不留残引用（GC 会把旧框一直挂着）
local big = { GetChildren = function() return k1, k2, k3 end }
local small = {
    GetChildren = function() return k1 end,
    GetRegions = function() return "r1" end,
}
local scratch = { n = 0 }
Widget:ChildrenInto(big, scratch)
local sn = Widget:ChildrenInto(small, scratch)
check("复用时多余槽位已清 nil", sn == 1 and scratch[1] == k1 and scratch[2] == nil and scratch[3] == nil and scratch.n == 1)

-- 5. 连续两趟互不串台（模拟 FadeChrome 按深度分表复用）
local pool = {}
pool[0] = pool[0] or { n = 0 }
pool[1] = pool[1] or { n = 0 }
local n0 = Widget:ChildrenInto(big, pool[0])
local n1 = Widget:RegionsInto(small, pool[1])
check("不同深度的 scratch 互不覆盖", n0 == 3 and pool[0][3] == k3 and n1 == 1 and pool[1][1] == "r1")

print(failures == 0 and "全部通过" or (failures .. " 项未通过"))
os.exit(failures == 0 and 0 or 1)
