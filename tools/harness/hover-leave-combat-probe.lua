-- tools/harness/hover-leave-combat-probe.lua
-- 战斗中悬停 leave 被吞导致 GameTooltip 粘滞的回归探针（切出 Widget.lua 真实 SettleInside / MouseOver / FociMouseOver 跑沙箱）。
-- 场景：
--   1) st.inside=true 时可见性读不出（readable=false），离开边沿必须照发 leave 并把 st.inside 落定 false；
--      随后的正常可读离开拍不重复发 leave，重新悬停（enter）后再离开（leave）正常收提示。
--   2) 模拟 3 帧 HoverWatch 链：A 框先遭遇不可见（readable=false），B/C 排在后面；不可见拍里 A 的 leave 不被吞，
--      A 上挂的 GameTooltip:Hide 计数恰好 +1（对应鼠标移走后提示立即消失，而不是等换目标）。
--   3) DoesAncestryIncludeAny 返回机密布尔：FociMouseOver 不做 `inside and ...` 真值判断、不抛错，退回 MouseOver；
--      IsMouseOver 也返回机密布尔时 MouseOver 安全返回 false。
-- 退出码：全过 0，有失败 1。位于 tools/harness 不部署。

local probePath = arg and arg[0] or ...
local function norm(p) return (p or ""):gsub("\\", "/") end
local root = (function()
    local p = norm(probePath)
    local i = p:find("tools/harness/hover%-leave%-combat%-probe.lua$", 1)
    return i and p:sub(1, i - 1) or "./"
end)()

local f = assert(io.open(root .. "Utils/Widget.lua", "rb"))
local src = f:read("*a")
f:close()

local lines = {}
for line in (src .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line:gsub("\r$", "")
end
local function FindLine(pred, from)
    for i = from or 1, #lines do
        if pred(lines[i]) then return i end
    end
    return nil
end

local s1 = FindLine(function(l) return l:match("^local function SettleInside%(") end)
local s2 = FindLine(function(l) return l == "end" end, s1)
local m1 = FindLine(function(l) return l:match("^local function MouseOver%(") end)
local m2 = FindLine(function(l) return l == "end" end,
    FindLine(function(l) return l:match("^local function FociMouseOver%(") end, m1))
if not (s1 and s2 and m1 and m2) then
    print("[FAIL] 切不出目标函数段")
    os.exit(1)
end

local seg = table.concat(lines, "\n", m1, m2) .. "\n" .. table.concat(lines, "\n", s1, s2) .. "\n"
local segWrapped = seg:gsub("local function SettleInside%(", "function SettleInside(")

local secretValues = setmetatable({}, { __mode = "k" })
local Secrets = {
    IsSecret = function(v) return secretValues[v] == true end,
}

local chunk = assert(load(table.concat({
    "local Secrets, idleList, Live = ...",
    "local function Snapshot(st) local o = {} for i = 1, #st do o[i] = st[i] end return o end",
    "local function SnapshotState(st)",
    "    local v = st.listVersion or 0",
    "    if st.snapshotVersion ~= v then st.snapshot = Snapshot(st.list); st.snapshotVersion = v end",
    "    return st.snapshot",
    "end",
    seg,
    "return { SettleInside = SettleInside, MouseOver = MouseOver, FociMouseOver = FociMouseOver }",
}, "\n"), "Widget.lua#hover-leave-combat"))

local W = chunk(Secrets, {}, function(e) return type(e) == "table" and not e.dead end)
assert(W and W.SettleInside and W.MouseOver and W.FociMouseOver, "导出失败")

local passed, failed = 0, 0
local function check(name, cond)
    if cond then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name)
    end
end

-- 1) 不可读离开不吞 leave + 状态消费后不重复发 + 后续 enter/leave 循环正常
do
    local enterN, leaveN = 0, 0
    local st = { inside = true, list = { { enter = function() enterN = enterN + 1 end, leave = function() leaveN = leaveN + 1 end } }, listVersion = 1 }
    W.SettleInside(st, {}, false, false)
    check("1a readable=false 的离开迁移照发 leave 一次", leaveN == 1 and st.inside == false)
    W.SettleInside(st, {}, false, true)
    W.SettleInside(st, {}, false, true)
    check("1b 状态已是 outside 时不重复发 leave", leaveN == 1)
    W.SettleInside(st, {}, true, true)
    check("1c 下一次重新悬停仍正常发 enter", enterN == 1 and st.inside == true)
    W.SettleInside(st, {}, false, true)
    check("1d 再次移开后正常发 leave（不依赖换目标解锁）", leaveN == 2 and st.inside == false)
end

-- 2) 模拟真实 HoverPass 顺序：A 先不可读离开、B 正常还在框里、C 在后面正常离开；A 吞 leave 时鼠标提示不收
do
    local tipVisible = false
    local aLeave, bLeave, cLeave = 0, 0, 0
    local stA = { inside = true, list = { { leave = function() aLeave = aLeave + 1; tipVisible = false end } }, listVersion = 1 }
    local stB = { inside = true, list = { { leave = function() bLeave = bLeave + 1 end } }, listVersion = 1 }
    local stC = { inside = true, list = { { leave = function() cLeave = cLeave + 1 end } }, listVersion = 1 }
    -- A: VisibilityOf 受限回 shown=false, readable=false → inside=false
    W.SettleInside(stA, {}, false and true, false)
    -- B: 光标还在 B 上 → inside=true 不动
    W.SettleInside(stB, {}, true, true)
    -- C: 光标离开 C → inside=false
    W.SettleInside(stC, {}, false, true)
    check("2a 受限离开那一拍提示框立即被收掉（tipVisible=false）", tipVisible == false and aLeave == 1)
    check("2b 同一拍排在其后的其它框 leave 照常推进", bLeave == 0 and cLeave == 1 and stB.inside == true)
end

-- 3) 机密布尔防御
do
    local secretBool = {}
    secretValues[secretBool] = true
    local secretBool2 = {}
    secretValues[secretBool2] = true

    local prevD = _G.DoesAncestryIncludeAny
    local prevGlobal = _G.MouseIsOver
    local frame = {
        IsMouseOver = function() return secretBool2 end,
    }
    _G.DoesAncestryIncludeAny = function() return secretBool end
    _G.MouseIsOver = function() return secretBool end

    local ok, res = pcall(W.FociMouseOver, { frame }, frame)
    check("3a DoesAncestryIncludeAny 机密布尔不抛错、不误当真 true", ok and res == false)
    check("3b IsMouseOver 机密布尔安全回落 false", W.MouseOver(frame) == false)

    -- 非机密正常布尔不受影响
    _G.DoesAncestryIncludeAny = function() return true end
    check("3c 非机密 true 正常返回 true", W.FociMouseOver({ frame }, frame) == true)
    _G.DoesAncestryIncludeAny = function() return false end
    check("3d 非机密 false 正常返回 false", W.FociMouseOver({ frame }, frame) == false)

    _G.DoesAncestryIncludeAny = prevD
    _G.MouseIsOver = prevGlobal
end

print(string.format("\nRESULT: %d PASS, %d FAIL", passed, failed))
os.exit(failed == 0 and 0 or 1)
