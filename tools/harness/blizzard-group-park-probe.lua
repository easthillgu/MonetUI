-- 暴雪组队框抗回写离线回归：真实 Blizzard.lua + 模拟进副本后的父框重挂 / alpha 回写 / 受限窗口。
--   lua tools/harness/blizzard-group-park-probe.lua
-- 锁住 EUI 式「隐藏父框 + 父链纠偏 + 解禁补做」机制，防止 21:13 幽灵提示回归。

local root = arg[1] or "."
local unpack = table.unpack or unpack
local env = setmetatable({}, { __index = _G })
env._G = env

local FAILED = 0
local function check(name, ok)
    print((ok and "  ok  " or " FAIL ") .. name)
    if not ok then FAILED = FAILED + 1 end
end

local Node = {}
Node.__index = Node
local function NewNode(name)
    return setmetatable({
        name = name, parent = nil, alpha = 1, mouse = true, points = {}, kids = {},
        parentWrites = 0, alphaWrites = 0, shown = true,
    }, Node)
end
function Node:GetName() return self.name end
function Node:GetParent() return self.parent end
function Node:SetParent(p) self.parentWrites = self.parentWrites + 1; self.parent = p end
function Node:SetAlpha(a) self.alphaWrites = self.alphaWrites + 1; if not self.failWrite then self.alpha = a end end
function Node:GetAlpha() return self.alpha end
function Node:EnableMouse(v) self.mouse = v end
function Node:EnableMouseMotion() end
function Node:IsMouseEnabled() return self.mouse end
function Node:GetChildren() return unpack(self.kids) end
function Node:GetRegions() end
function Node:GetNumPoints() return #self.points end
function Node:GetPoint(i) return unpack(self.points[i] or {}) end
function Node:ClearAllPoints() self.points = {} end
function Node:SetPoint(p, rel, rp, x, y) self.points[1] = { p, rel, rp, x, y } end
function Node:UnregisterAllEvents() self.unregistered = (self.unregistered or 0) + 1 end
function Node:Show() self.shown = true end
function Node:Hide() self.shown = false end
function Node:IsProtected() return self.protected == true end
function Node:SetAllPoints() end

local UIParent = NewNode("UIParent")
env.UIParent = UIParent
local frames, members = {}, {}
for _, name in ipairs({ "CompactRaidFrameContainer", "CompactRaidFrameManager",
                        "CompactPartyFrame", "PartyFrame" }) do
    frames[name] = NewNode(name)
    env[name] = frames[name]
end
for g = 1, 8 do
    for m = 1, 5 do
        local f = NewNode("CompactRaidGroup" .. g .. "Member" .. m)
        f.unit = "raid" .. (g * 5 + m)
        f.parent = frames.CompactRaidFrameContainer
        frames.CompactRaidFrameContainer.kids[#frames.CompactRaidFrameContainer.kids + 1] = f
        members[#members + 1] = f
        env[f:GetName()] = f
    end
end

local marks = setmetatable({}, { __mode = "k" })
local polls = {}
local events = {}
local module = {}
local restricted = false
local scheduler = { jobs = {} }
function scheduler:Every(_, fn) self.jobs[#self.jobs + 1] = fn; return #self.jobs end
function scheduler:Unregister(id) self.jobs[id] = nil end
local ns = {
    Widget = {}, Scheduler = scheduler,
    EventBus = { Register = function(_, name, fn)
        events[name] = events[name] or {}
        events[name][#events[name] + 1] = fn
    end },
    Secrets = {
        Number = function(v) return v end,
        Bool = function(v, d) if v == nil then return d end return v end,
        CanRead = function() return true end,
        IsSecret = function() return false end,
    },
}
function ns.Widget:ChildrenOf(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return false, nil end
    local ok, kids = pcall(function() return { frame:GetChildren() } end)
    return ok and true or false, ok and kids or nil
end
function ns.Widget:PollWatch(frame, fn) polls[frame] = fn; return fn end
function ns.Widget:Unwatch(frame, fn) if polls[frame] == fn then polls[frame] = nil end end
function ns:GetModule(name) assert(name == "UnitFrames"); return module end
function ns:NewFrameData()
    local data = setmetatable({}, { __mode = "k" })
    local function ffd(obj)
        local t = data[obj]
        if not t then t = {}; data[obj] = t end
        return t
    end
    return ffd, ffd
end
function ns:CanRunProtectedWork() return not restricted end
function ns:IsRestricted() return restricted end
function ns:Mark(obj, key, value)
    local d = marks[obj]; if not d then d = {}; marks[obj] = d end
    d[key] = value
end
function ns:Marked(obj, key) local d = marks[obj]; return d and d[key] end

function env.CreateFrame(_, name, parent) local f = NewNode(name); f.parent = parent; return f end
env.C_Timer = { After = function() end }
env.InCombatLockdown = function() return false end

local chunk
if _VERSION == "Lua 5.1" then
    chunk = assert(loadfile(root .. "/Modules/UnitFrames/Blizzard.lua")); setfenv(chunk, env)
else
    chunk = assert(loadfile(root .. "/Modules/UnitFrames/Blizzard.lua", "t", env))
end
chunk("MonetUI", ns)
local M = module

local function Upvalue(fn, wanted)
    for i = 1, 100 do
        local name, value = debug.getupvalue(fn, i)
        if not name then break end
        if name == wanted then return value end
    end
    error("找不到 Blizzard.lua 局部变量: " .. wanted)
end
local GroupFlushLoose = Upvalue(M.ConfigureBlizzardGroupFrames, "GroupFlushLoose")

local state = { enabled = true, hide = true, party = true, raid = true }
local function Configure()
    M:ConfigureBlizzardGroupFrames({ state = function()
        return state.enabled, state.hide, state.party, state.raid
    end })
end

Configure()
local c = frames.CompactRaidFrameContainer
local sink = c:GetParent()
check("压制时根框挂进隐藏 sink", sink ~= nil and sink ~= UIParent and sink.shown == false)
check("根框 alpha 归零 + 沉箱锚点", c:GetAlpha() == 0
    and c.points[1][1] == "TOPLEFT" and c.points[1][3] == "BOTTOMRIGHT")
check("纠偏回调已登记（PollWatch）", polls[c] ~= nil)

-- 暴雪回写：换父 + alpha 写回 1（进副本 / 编辑模式常见组合）
c:SetParent(UIParent)
c:SetAlpha(1)
local writes = c.parentWrites
polls[c]()
check("父框被改走 + alpha 回写后当场纠回", c:GetParent() == sink and c:GetAlpha() == 0
    and c.parentWrites > writes)

-- 受限窗口：SetParent 被拒，只记账；解禁后补做
restricted = true
c:SetParent(UIParent)
writes = c.parentWrites
polls[c]()
GroupFlushLoose()
check("受限窗口不写受保护框", c:GetParent() == UIParent and c.parentWrites == writes)
restricted = false
GroupFlushLoose()
check("解禁后欠补落地", c:GetParent() == sink)

-- 成员框被重挂到 sink 下别的分支：沿父链遇 sink 也算藏好
local m = members[1]
m:SetParent(sink)
check("成员框挂进 sink 子树判藏好", M:IsParkedOwner(m) == true)
m:SetParent(UIParent)
check("成员框挂回屏幕判漏网", M:IsParkedOwner(m) == false)

-- 关闭压制：归还原父框并恢复 alpha
state.hide = false
Configure()
check("关闭压制后根框归还原父 + alpha 恢复", c:GetParent() == UIParent and c:GetAlpha() == 1)

state.hide = true
Configure()
local rows = M:BlizzardGroupAudit()
local joined = table.concat(rows, "\n")
check("诊断含父框与抗回写账", joined:find("父框=隐藏sink", 1, true) ~= nil
    and joined:find("抗回写：", 1, true) ~= nil)

print(FAILED == 0 and "ALL PASS" or (FAILED .. " FAILED"))
os.exit(FAILED == 0 and 0 or 1)
