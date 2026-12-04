-- tools/harness/state-hooks-probe.lua
-- Widget:StateHooks（自建控件的 EUI 三入口覆盖）**执行级**探针，不进包。
-- 从 Widget.lua 切出真实函数体，塞最小桩，逐条投调用：
--   Enable / Disable / SetEnabled 任一入口都回调；重复登记幂等；钩失败留轮询；
--   回滚停旗（安全钩不可卸载，只能让回调变 no-op）。
-- 用法：lua tools/harness/state-hooks-probe.lua [Utils/Widget.lua 路径]
-- 退出码：0 全过 / 1 有失败。

local probePath = arg and arg[0] or ...
local explicit = arg and arg[1]
local function norm(p) return (p or ""):gsub("\\", "/") end
local function RepoRoot()
    local p = norm(probePath)
    local i = p:find("tools/harness/state%-hooks%-probe.lua$", 1)
    if i then return p:sub(1, i - 1) end
    return "./"
end
local root = RepoRoot()
local widgetPath = explicit or (root .. "Utils/Widget.lua")
local fh = io.open(widgetPath, "rb")
if not fh then print("[FAIL] 读不到 " .. tostring(widgetPath)) os.exit(1) end
local src = fh:read("*a")
fh:close()

local lines = {}
for line in (src .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line:gsub("\r$", "") end
local function FindLine(pred, from)
    for i = from or 1, #lines do if pred(lines[i]) then return i end end
    return nil
end
local iStart = FindLine(function(l) return l:match("^%-%- Skin:Rollback 的登记入口") end)
local iFn = iStart and FindLine(function(l) return l:match("^function Widget:StateHooks%(") end, iStart)
local iEnd = iFn and FindLine(function(l) return l == "end" end, iFn)
if not (iStart and iFn and iEnd) then
    print("[FAIL] 切不出 StateHooks 段（标记行变了？）")
    os.exit(1)
end
local segment = table.concat(lines, "\n", iStart, iEnd)
local loadChunk = loadstring or load
local compiled = assert(loadChunk("local ns, Widget, Mark, Marked, hooksecurefunc = ...\n"
    .. segment .. "\nreturn Widget", "Utils/Widget.lua#state-hooks"))

local pass, fail = 0, 0
local function ok(cond, label, detail)
    if cond then pass = pass + 1; print("  [OK]   " .. label)
    else fail = fail + 1; print("  [FAIL] " .. label .. (detail and ("  -- " .. detail) or "")) end
end

local marks = setmetatable({}, { __mode = "k" })
local function Mark(o, k, v)
    local t = marks[o] or {}; marks[o] = t; t[k] = v; return v
end
local function Marked(o, k) local t = marks[o]; return t and t[k] or nil end

local undos = {}
local ns = { Skin = { Record = function(_, fn) undos[#undos + 1] = fn end } }
local Widget = {}
local hooks = {}
local hookImpl = {}
local function makeHook(failMethod)
    return function(obj, name, fn)
        if name == failMethod then error("hook blocked", 2) end
        hooks[#hooks + 1] = { obj = obj, name = name, fn = fn }
        local original = obj[name]
        obj[name] = function(self, ...)
            local a, b, c, d = original(self, ...)
            fn()
            return a, b, c, d
        end
    end
end
-- 间接层：编译进源码段的局部函数不能重新赋值，改它读的表即可切换失败场景。
local function hooksecurefunc(...) return hookImpl.fn(...) end
hookImpl.fn = makeHook(nil)
compiled(ns, Widget, Mark, Marked, hooksecurefunc)

local function newFrame()
    return {
        calls = 0,
        Enable = function() end,
        Disable = function() end,
        SetEnabled = function() end,
    }
end

-- A. 三入口覆盖：每次状态调用都触发回调一次。
local f = newFrame()
local fired = 0
local installed = Widget:StateHooks(f, function() fired = fired + 1 end)
ok(installed == true, "StateHooks 装成")
ok(#hooks == 3, "钩了 Enable / Disable / SetEnabled 三个入口", "hooks=" .. #hooks)
f:Enable(); f:Disable(); f:SetEnabled(true)
ok(fired == 3, "三个入口各触发一次回调", "fired=" .. fired)

-- B. 幂等：同 fn 不重复钩；异 fn 不抢。
local before = #hooks
local same = Widget:StateHooks(f, function() end)
ok(same == false, "同帧已有另一 fn 时不抢（避免两条回调互相打架）")
ok(#hooks == before, "拒绝时没有新增钩子")
local f2 = newFrame()
local fn2 = function() end
ok(Widget:StateHooks(f2, fn2) == true and Widget:StateHooks(f2, fn2) == true,
   "同一 fn 重复登记返回 true（幂等）")
ok(#hooks == before + 3, "幂等路径没有重复挂钩", "hooks=" .. #hooks)

-- C. 钩失败：返回 false，调用方保留 PollWatch 兜底；不落标记。
local f3 = newFrame()
local beforeFail, fired3 = #hooks, 0
hookImpl.fn = makeHook("SetEnabled")
local okFail = Widget:StateHooks(f3, function() fired3 = fired3 + 1 end)
ok(okFail == false, "任一入口钩失败即报失败")
ok(Marked(f3, "stateHooks") == nil, "失败时不落标记（下次还能重试）")
ok(#hooks > beforeFail, "失败前的钩子卸不掉（安全钩的限制）")
f3:Enable()
ok(fired3 == 0, "失败后停旗：已挂的钩子只 no-op，兜底轮询独自负责重涂", "fired=" .. fired3)

-- D. 回滚：安全钩不能卸载，停旗后回调变 no-op，标记清掉可重装。
hookImpl.fn = makeHook(nil)
local f4 = newFrame()
local fired4 = 0
local fn4 = function() fired4 = fired4 + 1 end
Widget:StateHooks(f4, fn4)
f4:Enable()
ok(fired4 == 1, "回滚前回调有效")
local undo = undos[#undos]
undos[#undos] = nil
undo()
f4:Disable(); f4:SetEnabled(false)
ok(fired4 == 1, "回滚后旧回调变 no-op（安全钩不可卸载）", "fired=" .. fired4)
ok(Marked(f4, "stateHooks") == nil, "回滚清标记")
local hooksBefore = #hooks
ok(Widget:StateHooks(f4, fn4) == true, "回滚后可重新装")
f4:Enable()
ok(fired4 == 2, "重装后回调生效", "fired=" .. fired4)
ok(#hooks == hooksBefore + 3, "重装只挂三个入口")

print(string.format("\nstate-hooks-probe: %d 通过 / %d 失败", pass, fail))
os.exit(fail == 0 and 0 or 1)
