-- skin-walk-probe.lua
-- 离线验证 2026-12-04 的两处"少走节点"改动，取代不了的实机项（观感）不在这里断言：
--   ① `SweepTree` 单趟合并遍历：深度档与原版一致（按钮 1 / 滑块 1 / 滚动条 3 / 图标 5），
--      且**每个节点只取一次 GetChildren**（原版是四棵递归各取一次）。
--   ② `Widget:WalkChildren` 的豁免 / 归属：命中就整棵跳过（不回调、不递归），两个计数器都要对。
-- 取源方式与 childrenof-probe 同款：从真文件里切块，加载进替身环境，测的就是仓库里的那份代码。
--   lua tools/harness/skin-walk-probe.lua [仓库根]

local root = arg[1] or "."

local function readSrc(rel)
    local fh = assert(io.open(root .. "/" .. rel, "rb"), "打不开 " .. rel)
    local s = fh:read("*a")
    fh:close()
    return s
end

--- 从 src 里切 [from, to] 两段标记之间的整块（含两端行）。
local function slice(src, from, to, what)
    local a = assert(src:find(from, 1, true), "找不到起点：" .. what)
    local b = assert(src:find(to, a, true), "找不到终点：" .. what)
    return src:sub(a, b + #to - 1)
end

local failures = 0
local function check(label, ok, detail)
    if not ok then failures = failures + 1 end
    print((ok and "  [OK]   " or "  [FAIL] ") .. label .. (detail and ("  —— " .. detail) or ""))
end

--------------------------------------------------------------------------------
-- ① 合并深扫
--------------------------------------------------------------------------------
local skins = readSrc("Modules/Skins/Skins.lua")
local subkind = slice(skins, "local function SubKind(child)", "ns.Skins = M", "SubKind")
subkind = subkind:gsub("ns%.Skins = M", "")            -- 切块尾的多余赋值，丢掉
local sweepBlock = slice(skins, "local SkinIconButton", "ns.SweepTree = SweepTree", "SweepTree")
-- 切块里只有 `local SkinIconButton` 的声明，单钮实现（SkinIconButton = function…）在文件后半段，
-- 这里单独切出来拼进同一个 chunk（局部变量必须在**同一块**里可见）。
local iconBlock = slice(skins, "local ITEM_BUTTON_KEYS = {", "--- Flatten + square-crop every item-icon Button", "SkinIconButton")
iconBlock = iconBlock:gsub("--- Flatten + square%-crop every item%-icon Button", "")

local actions = {}
local kidsCalls = 0
local function act(name) actions[#actions + 1] = name end

local SkinStub = {}
for _, m in ipairs({ "RadioButton", "CheckButton", "Button", "ScrollFrame", "ScrollArrowButton",
                     "ScrollThumb", "Slider", "FlattenSlotArt", "Icon", "ItemQualityBorder" }) do
    SkinStub[m] = function(self, obj) act(m .. ":" .. tostring(obj.label or "?")) end
end
SkinStub.IsContentIcon = function() return false end

local function Marked() return false end
local function Mark() end
local function FieldOf(o, k) return o[k] end

local nsStub = {}
local WidgetStub = {}
function WidgetStub:ChildrenOf(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return false, nil end
    kidsCalls = kidsCalls + 1
    local kids = frame.kids or {}
    return true, kids
end
function WidgetStub:IsWalkExempt() return false end
function WidgetStub:IsForeignFrame() return false end
nsStub.Widget = WidgetStub

local env = setmetatable({
    ns = nsStub, Skin = SkinStub, M = { HookRowButton = function() end },
    Marked = Marked, Mark = Mark, FieldOf = FieldOf,
    LooksLikeItemButton = function() return false end,
    GetFFD = function(o) o.fd = o.fd or {}; return o.fd end,
    Secrets = { CanRead = function() return true end, IsSecret = function() return false end },
    ipairs = ipairs, pairs = pairs, pcall = pcall, type = type, tostring = tostring,
    select = select, Error = error,
    cipairs = ipairs,
}, { __index = _G })

local chunk, err
if type(setfenv) == "function" then
    chunk, err = loadstring(subkind .. "\n" .. sweepBlock .. "\n" .. iconBlock, "SweepBlock")
    if chunk then setfenv(chunk, env) end
else
    chunk, err = load(subkind .. "\n" .. sweepBlock .. "\n" .. iconBlock, "SweepBlock", "t", env)
end
assert(chunk, "SweepTree 片段加载失败: " .. tostring(err))
chunk()

local SweepTree = assert(nsStub.SweepTree, "ns.SweepTree 没挂上（切片失败）")

--- 造一棵"每层一个按钮 + 一个滚动条 + 一个滑块 / Frame"的链，最深 7 层。
local nodes = 0
local function makeNode(kind, depth, maxDepth)
    nodes = nodes + 1
    local node = {
        label = kind .. depth,
        kind = kind,
        fd = {},
        IsObjectType = function(_, t) return t == "Button" and kind == "Button" end,
    }
    node.GetObjectType = function() return kind end
    node.GetWidth = function() return 20 end
    node.GetHeight = function() return 20 end
    node.kids = {}
    if depth < maxDepth then
        node.kids[1] = makeNode("Button", depth + 1, maxDepth)
        node.kids[2] = makeNode("Frame", depth + 1, maxDepth)
        node.kids[3] = makeNode("ScrollFrame", depth + 1, maxDepth)
        node.kids[4] = makeNode("Slider", depth + 1, maxDepth)
    end
    node.GetChildren = function()
        kidsCalls = kidsCalls + 1
        if #node.kids == 0 then return end
        return node.kids[1], node.kids[2], node.kids[3], node.kids[4]
    end
    return node
end

local rootFrame = {}
rootFrame.kids = {}
rootFrame.GetChildren = function()
    return rootFrame.kids[1], rootFrame.kids[2], rootFrame.kids[3], rootFrame.kids[4]
end
rootFrame.kids[1] = makeNode("Button", 1, 7)
rootFrame.kids[2] = makeNode("Frame", 1, 7)
rootFrame.kids[3] = makeNode("ScrollFrame", 1, 7)
rootFrame.kids[4] = makeNode("Slider", 1, 7)
rootFrame.GetObjectType = function() return "Frame" end

local visited = SweepTree(rootFrame, nil, false, nil)
check("SweepTree 返回访问节点数", visited > 0, "visited=" .. tostring(visited))

-- 每个节点只取一次 GetChildren：原版四棵递归会各取一次（≈4× 的 pcall + 表分配）。
local childCalls = {}
for i = 1, #actions do childCalls[i] = actions[i] end
check("节点数 ×1 次 GetChildren（合并后不再四棵各取一遍）",
      kidsCalls <= visited + 1, ("GetChildren %d 次 / 访问 %d 节点"):format(kidsCalls, visited))

local function depthOfAction(prefix)
    local deepest, count = 0, 0
    for i = 1, #actions do
        local a = actions[i]
        if a:sub(1, #prefix) == prefix then
            count = count + 1
            local d = tonumber(a:match(":(%a+)(%d+)$") and a:match("(%d+)$") or "0") or 0
            if d > deepest then deepest = d end
        end
    end
    return count, deepest
end

local btnCount, btnDepth = depthOfAction("Button:Button")
check("按钮扫只在直接子层（与 WalkChildren(frame,1) 同）", btnCount > 0 and btnDepth == 1,
      ("按钮动作 %d 个 / 最深第 %d 层"):format(btnCount, btnDepth))

local _, scrollDepth = depthOfAction("ScrollFrame:ScrollFrame")
check("滚动条扫到第 3 层（与 SkinScrollsIn 同）", scrollDepth == 3, "最深第 " .. scrollDepth .. " 层")

local _, iconDepth = depthOfAction("ItemQualityBorder:Button")
check("图标铺平到第 5 层（旧 IconWidgetsIn 从 0 起算 depth>4 的实际覆盖）", iconDepth == 5,
      "最深第 " .. iconDepth .. " 层")

local _, sliderDepth = depthOfAction("Slider:Slider")
check("滑块只在直接子层", sliderDepth == 1 and depthOfAction("Slider:Slider") > 0, "最深第 " .. sliderDepth .. " 层")

--------------------------------------------------------------------------------
-- ② WalkChildren 的豁免 / 归属
--------------------------------------------------------------------------------
local widget = readSrc("Utils/Widget.lua")
local walkBlock = slice(widget, "local walkExempt = setmetatable({}, { __mode = \"k\" })",
                        "return visited, skipped", "WalkChildren")
walkBlock = walkBlock .. "\nend"

-- 只取需要的部分：豁免表 + ExemptWalk/IsWalkExempt + WalkChildren（归属判定用替身，单独断言在
-- test-skin-lua 的静态检查里；这里验的是"命中即整棵跳过"这条语义）。
local prefix = slice(widget, "local CONTENT_TYPES = {", "function Widget:IsContentFrame", "content types")
local wenv = setmetatable({
    type = type, pcall = pcall, pairs = pairs, ipairs = ipairs, rawget = rawget, tostring = tostring,
    Secrets = { IsSecret = function() return false end, CanRead = function() return true end },
}, { __index = _G })
local W = { skipForeign = true }
wenv.Widget = W
local chunk2, err2
if type(setfenv) == "function" then
    chunk2, err2 = loadstring(walkBlock, "WalkBlock")
    if chunk2 then setfenv(chunk2, wenv) end
else
    chunk2, err2 = load(walkBlock, "WalkBlock", "t", wenv)
end
assert(chunk2, "WalkChildren 片段加载失败: " .. tostring(err2))
chunk2()

local exempted = {}
local foreign = {}
W.ChildrenOf = function(self, frame)
    kidsCalls = kidsCalls + 1
    return true, frame.kids or {}
end
W.IsForeignFrame = function(self, frame) return foreign[frame] == true end

local hit = 0
local leaves = { {}, {} }
foreign[leaves[1]] = true
W:ExemptWalk(leaves[2])          -- 走公开入口登记（豁免表是模块局部，外面塞不进去）
local mid = { kids = { leaves[1], leaves[2] }, GetChildren = function() return leaves[1], leaves[2] end }
local top = { kids = { mid }, GetChildren = function() return mid end }

local v, s = W:WalkChildren(top, 2, function() hit = hit + 1 end)
check("豁免 / 归属命中就整棵跳过（不回调到深层）", hit == 1 and v == 1,
      ("玩到的节点 %d / 跳过 %d"):format(v, s))
check("两个计数器都返回（visited / skipped）", v == 1 and s == 2, ("visited=%d skipped=%d"):format(v, s))

print(failures == 0 and "全部通过" or (failures .. " 项未通过"))
os.exit(failures == 0 and 0 or 1)
