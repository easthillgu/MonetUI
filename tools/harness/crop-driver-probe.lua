-- tools/harness/crop-driver-probe.lua
-- 裁切驱动（Utils/Skin.lua 的 EnsureCropDriver）**执行级**探针，不进包。
--
-- 为什么不只靠 test-skin-lua.js 的正则：隐藏跳过 / 稳定退避 / 漂移即时恢复是**状态机**，
-- 静态形状对了也可能每拍空转，或者退避后遮罩回流要等 2s 才补。这里从源码切出真实那一段，
-- 塞进最小桩（Mark / Marked / Scheduler / Record），手动投拍，数每个图标被读写的次数。
--
-- 用法：lua tools/harness/crop-driver-probe.lua [Utils/Skin.lua 路径]
-- 退出码：全过 0，任何一条失败 1。

local probePath = arg and arg[0] or ...
local explicit = arg and arg[1]

local function norm(p) return (p or ""):gsub("\\", "/") end
local function RepoRoot()
    local p = norm(probePath)
    local i = p:find("tools/harness/crop%-driver%-probe.lua$", 1)
    if i then return p:sub(1, i - 1) end
    return "./"
end

local root = RepoRoot()
local skinPath = explicit or (root .. "Utils/Skin.lua")
local f = io.open(skinPath, "rb")
if not f then
    print("[FAIL] 读不到 " .. tostring(skinPath))
    os.exit(1)
end
local skinSrc = f:read("*a")
f:close()

local lines = {}
for line in (skinSrc .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line:gsub("\r$", "")
end
local function FindLine(pred, from)
    for i = from or 1, #lines do
        if pred(lines[i]) then return i end
    end
    return nil
end

local iStart = FindLine(function(l) return l == 'local cropped = setmetatable({}, { __mode = "k" })' end)
local iCrop = iStart and FindLine(function(l) return l:match("^function Skin:CropIcon%(") end, iStart)
local iEnd = iCrop and FindLine(function(l) return l == "end" end, iCrop)
if not (iStart and iCrop and iEnd) or not (iStart < iCrop and iCrop < iEnd) then
    print("[FAIL] 切不出裁切驱动段（标记行变了？先看源码再改探针）")
    print("       iStart=" .. tostring(iStart) .. " iCrop=" .. tostring(iCrop) .. " iEnd=" .. tostring(iEnd))
    os.exit(1)
end

local segment = table.concat(lines, "\n", iStart, iEnd)
local loadChunk = loadstring or load
local chunkSrc = "local Skin, Mark, Marked, Scheduler, Secrets = ...\n" .. segment .. "\nreturn Skin"

-- 机密值语义（12-04 实机：IsShown 在受限时返回机密布尔，直接比较会被拦）。
local SECRET = setmetatable({}, { __tostring = function() return "<secret>" end })
local Secrets = {}
Secrets.Bool = function(v, default)
    if v == SECRET then return default end
    return v and true or false
end
Secrets.Number = function(v)
    if v == SECRET or type(v) ~= "number" then return nil end
    return v
end

local compiled = assert(loadChunk(chunkSrc, "Utils/Skin.lua#crop-segment"))

-- ---------------------------------------------------------------------------
-- 桩：只提供这一段真正用到的东西（Mark / Marked / Scheduler / Record）
-- ---------------------------------------------------------------------------
local marks = setmetatable({}, { __mode = "k" })
local function Mark(o, k, v)
    local t = marks[o] or {}
    marks[o] = t
    t[k] = v
    return v
end
local function Marked(o, k)
    local t = marks[o]
    return t and t[k] or nil
end

local captured
local Scheduler = {}
function Scheduler:Every(ms, fn, label)
    captured = { ms = ms, fn = fn, label = label }
    return 1
end

local Skin = {}
Skin.recording = true
Skin.undo = {}
function Skin:Record(fn) self.undo[#self.undo + 1] = fn end

compiled(Skin, Mark, Marked, Scheduler, Secrets)
assert(Skin.CropIcon, "源码段没切到 Skin:CropIcon")

local pass, fail = 0, 0
local function ok(cond, label, detail)
    if cond then
        pass = pass + 1
        print("  [OK]   " .. label)
    else
        fail = fail + 1
        print("  [FAIL] " .. label .. (detail and ("  -- " .. detail) or ""))
    end
end

local function newIcon(opts)
    opts = opts or {}
    local state = {
        shown = opts.shown ~= false,
        shownErr = opts.shownErr == true,
        coords = { 0.08, 0.92, 0.08, 0.92 },
        mask = 0,
        coordWrites = 0,
        maskReads = 0,
        shownReads = 0,
        removed = 0,
    }
    local icon = {}
    function icon:IsShown()
        state.shownReads = state.shownReads + 1
        if state.shownErr then error("forbidden", 2) end
        return state.shown
    end
    function icon:GetNumMaskTextures()
        state.maskReads = state.maskReads + 1
        return state.mask
    end
    function icon:GetMaskTexture(i) return "mask" .. i end
    function icon:RemoveMaskTexture()
        state.mask = state.mask - 1
        state.removed = state.removed + 1
        return true
    end
    function icon:AddMaskTexture() state.mask = state.mask + 1 end
    function icon:GetTexCoord()
        local c = state.coords
        return c[1], c[4], c[1], c[3], c[2], c[4], c[2], c[3]
    end
    function icon:SetTexCoord(a, b, c, d)
        state.coordWrites = state.coordWrites + 1
        state.coords = { a, b, c, d }
    end
    function icon:GetTexture() return "tex" end
    function icon:SetTexture() end
    -- 直接写暴雪贴图字段会立刻报错：我们的状态只在旁表里，不碰图标自身。
    setmetatable(icon, { __newindex = function() error("direct field write on texture", 2) end })
    return icon, state
end

local function tick() captured.fn() end

local bootIcon = newIcon()
Skin:CropIcon(bootIcon, 0.08, 0.92, 0.08, 0.92)  -- 注册驱动（真实路径：CropIcon 首调 EnsureCropDriver）
assert(captured and captured.fn, "裁切驱动没注册")
ok(captured.ms == 500 and captured.label == "皮肤:裁切", "驱动仍是 500ms 且带 /mui perf 标签",
   tostring(captured.ms) .. " / " .. tostring(captured.label))

-- A. 隐藏图标：每拍只读 IsShown，其他一律不碰；显示后下一拍恢复。
local hiddenIcon, hidden = newIcon({ shown = false })
Skin:CropIcon(hiddenIcon, 0.08, 0.92, 0.08, 0.92)
hidden.coordWrites, hidden.maskReads = 0, 0
for _ = 1, 5 do tick() end
ok(hidden.maskReads == 0 and hidden.coordWrites == 0 and hidden.shownReads == 5,
   "隐藏图标 5 拍零遮罩读 / 零 SetTexCoord", string.format("shown=%d mask=%d write=%d",
   hidden.shownReads, hidden.maskReads, hidden.coordWrites))
hidden.shown = true
tick()
ok(hidden.maskReads == 1, "显示后下一拍立刻复查", "maskReads=" .. hidden.maskReads)

-- B. 稳定退避：前 4 拍每拍查，之后 3 拍跳过，第 4 拍（2s）复查。
local stableIcon, stable = newIcon()
Skin:CropIcon(stableIcon, 0.08, 0.92, 0.08, 0.92)
stable.maskReads, stable.coordWrites = 0, 0
for _ = 1, 4 do tick() end
local readsAt4 = stable.maskReads
ok(readsAt4 == 4, "稳定期前 4 拍每拍复查", "maskReads=" .. readsAt4)
for _ = 1, 3 do tick() end
ok(stable.maskReads == readsAt4, "连续 4 拍干净后退避，3 拍不复查",
   "maskReads=" .. stable.maskReads)
tick()
ok(stable.maskReads == readsAt4 + 1, "第 4 拍（2s）复查一次", "maskReads=" .. stable.maskReads)

-- C. 坐标漂移：立即补写，且下一拍恢复 0.5s 复查（不再等 2s）。
local driftIcon, drift = newIcon()
Skin:CropIcon(driftIcon, 0.08, 0.92, 0.08, 0.92)
drift.maskReads, drift.coordWrites = 0, 0
tick()
drift.coords = { 0, 1, 0, 1 }
tick()
ok(drift.coordWrites == 1, "坐标漂移立刻补写 SetTexCoord", "writes=" .. drift.coordWrites)
tick()
ok(drift.maskReads == 3, "补写后下一拍恢复 0.5s 复查", "maskReads=" .. drift.maskReads)

-- D. 遮罩回流：下一拍补摘（回滚清单追加），并恢复 0.5s 复查。
local maskIcon, masked = newIcon()
Skin:CropIcon(maskIcon, 0.08, 0.92, 0.08, 0.92)
masked.maskReads, masked.removed = 0, 0
tick()
masked.mask = 1
tick()
ok(masked.removed == 1 and masked.mask == 0, "遮罩回流当拍补摘", "removed=" .. masked.removed)
-- 补摘当拍驱动读 1 次 + StripMasks 自己读 1 次 = 2 次；下一拍恢复 0.5s 复查再加 1 次。
tick()
ok(masked.maskReads == 4, "补摘后下一拍恢复 0.5s 复查", "maskReads=" .. masked.maskReads)

-- E. IsShown 读不出来（forbidden）：照旧检查，不能永久停摆。
local errIcon, errState = newIcon({ shownErr = true })
Skin:CropIcon(errIcon, 0.08, 0.92, 0.08, 0.92)
errState.maskReads = 0
tick()
ok(errState.maskReads == 1, "IsShown 抛错时按可见处理（不永久跳过）",
   "maskReads=" .. errState.maskReads)

-- F. 机密布尔 / 机密数量（12-04 实机 taint）：过 Secrets 门，不直接比较，照旧检查。
local secIcon, sec = newIcon()
function secIcon:IsShown() sec.shownReads = sec.shownReads + 1; return SECRET end
function secIcon:GetNumMaskTextures() sec.maskReads = sec.maskReads + 1; return SECRET end
Skin:CropIcon(secIcon, 0.08, 0.92, 0.08, 0.92)
sec.maskReads = 0
local okTick, err = pcall(tick)
ok(okTick, "机密 IsShown / 遮罩数不触发直接比较", tostring(err))
ok(sec.maskReads == 1, "机密值按可见处理，驱动照常复查", "maskReads=" .. sec.maskReads)

print(string.format("\ncrop-driver-probe: %d 通过 / %d 失败", pass, fail))
os.exit(fail == 0 and 0 or 1)
