-- tools/harness/talent-spend-shadow-probe.lua
-- 天赋点数多层描边阴影副本防提亮回归探针（执行级：从 Utils/Skin.lua 切出真实函数段跑最小沙箱）。
-- 覆盖：
--   1) 常规现代天赋节点：4 个 ARTWORK 纯黑 SpendTextShadow 副本不被提亮，普通深色羊皮纸字照常提亮；
--   2) 机密态（CanRead 恒 false）：阴影副本与匿名深色字都不被盲提；
--   3) 同层 OVERLAY 的锚定描边副本（rank2 == myRank）靠 GetPoint 锚点关系识别，保持黑；
--   4) TalentNodeArt 把曾被提亮成白色的旧副本幂等压回纯黑，不动显隐与主字颜色，且第二轮零重复写入；
--   5) Legacy 节点（SpendText 显示 3/5、副本 SetShown(false)）副本维持黑且不被重新显示。
-- 用法：lua tools/harness/talent-spend-shadow-probe.lua
-- 退出码：全过 0，任何失败 1。不进包（位于 tools/harness）。

local probePath = arg and arg[0] or ...
local function norm(p) return (p or ""):gsub("\\", "/") end
local root = (function()
    local p = norm(probePath)
    local i = p:find("tools/harness/talent%-spend%-shadow%-probe.lua$", 1)
    return i and p:sub(1, i - 1) or "./"
end)()

local skinPath = root .. "Utils/Skin.lua"
local f = assert(io.open(skinPath, "rb"), "cannot open " .. skinPath)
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

local a1 = FindLine(function(l) return l:match("^local DRAW_LAYER_RANK =") end)
local a2 = FindLine(function(l) return l == "end" end,
    FindLine(function(l) return l:match("^local function IsLayeredShadowText%(") end, a1))
local b1 = FindLine(function(l) return l:match("^function Skin:BrightenDarkText%(") end)
local b2 = FindLine(function(l) return l == "end" end, b1)
local c1 = FindLine(function(l) return l:match("^function Skin:TalentNodeArt%(") end)
local c2 = FindLine(function(l) return l == "end" end, c1)
if not (a1 and a2 and b1 and b2 and c1 and c2) then
    print("[FAIL] 切不出目标函数段")
    os.exit(1)
end

local segment = table.concat(lines, "\n", a1, a2) .. "\n"
    .. table.concat(lines, "\n", b1, b2) .. "\n"
    .. table.concat(lines, "\n", c1, c2) .. "\n"

local canReadAll = true
local Secrets = {
    CanRead = function() return canReadAll end,
}

local palette = {
    bright  = { 0.93, 0.91, 0.86 },
    neutral = { 0.78, 0.75, 0.70 },
}
local WidgetStub = {
    PaletteColor = function(self, key)
        local c = palette[key] or palette.bright
        return c[1], c[2], c[3]
    end,
    ChildrenOf = function(self, frame)
        return true, frame._children or {}
    end,
}
local nsStub = { Widget = WidgetStub, Secrets = Secrets }

local marks = setmetatable({}, { __mode = "k" })
local function Mark(o, k, v)
    local t = marks[o]
    if not t then t = {}; marks[o] = t end
    t[k] = v
end
local function Marked(o, k)
    local t = marks[o]
    return t and t[k] or nil
end

local function IsTexture(reg) return reg._type == "Texture" end
local function ArtIdentity(reg) return reg._artId or "" end

local Skin = {
    FadeHold = function(self, reg)
        reg._fadeHold = (reg._fadeHold or 0) + 1
    end,
}

local chunk = assert(load("local Skin, ns, Widget, IsTexture, ArtIdentity, Mark, Marked = ...\n" .. segment .. "\nreturn Skin",
    "Skin.lua#talent-spend-shadow"))
chunk(Skin, nsStub, WidgetStub, IsTexture, ArtIdentity, Mark, Marked)

local function NewFS(opts)
    local fs = {
        _type = "FontString",
        _r = opts.r or 0, _g = opts.g or 0, _b = opts.b or 0, _a = opts.a or 1,
        _text = opts.text or "",
        _layer = opts.layer or "ARTWORK",
        _rel = opts.rel,
        _x = opts.x or 0, _y = opts.y or 0,
        _cx = opts.cx or 100, _cy = opts.cy or 100,
        _name = opts.name,
        _shown = opts.shown ~= false,
        setTextColorCalls = 0,
    }
    function fs:GetObjectType() return self._type end
    function fs:GetTextColor() return self._r, self._g, self._b, self._a end
    function fs:SetTextColor(r, g, b, a)
        self.setTextColorCalls = self.setTextColorCalls + 1
        self._r, self._g, self._b = r, g, b
        if a ~= nil then self._a = a end
    end
    function fs:GetText() return self._text end
    function fs:GetTextAlpha() return self._a end
    function fs:GetDrawLayer() return self._layer end
    function fs:GetCenter() return self._cx, self._cy end
    function fs:GetName() return self._name end
    function fs:GetPoint() return "CENTER", self._rel, "CENTER", self._x, self._y end
    function fs:IsShown() return self._shown end
    function fs:SetShown(v) self._shown = v; self.showCalled = (self.showCalled or 0) + 1 end
    return fs
end

local function NewButton(opts)
    local btn = {
        _type = "Button",
        Icon = { _type = "Texture", _artId = "spell-icon" },
        SpendText = opts and opts.spendText,
        SpendTextShadow1 = opts and opts.shadows and opts.shadows[1],
        SpendTextShadow2 = opts and opts.shadows and opts.shadows[2],
        SpendTextShadow3 = opts and opts.shadows and opts.shadows[3],
        SpendTextShadow4 = opts and opts.shadows and opts.shadows[4],
        spendTextShadows = opts and opts.shadows,
        _regions = {},
        _children = {},
    }
    function btn:GetObjectType() return "Button" end
    function btn:GetRegions() return table.unpack(self._regions) end
    function btn:GetChildren() return table.unpack(self._children) end
    return btn
end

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
local function IsBlack(fs) return fs._r == 0 and fs._g == 0 and fs._b == 0 end

-- 1) 常规现代天赋节点：4 阴影保持纯黑，普通深棕羊皮纸正文照常提亮
do
    local main = NewFS({ r = 1, g = 0.82, b = 0, text = "2", layer = "OVERLAY", cx = 110, cy = 5 })
    local shadows = {
        NewFS({ text = "2", layer = "ARTWORK", rel = main, x = -1, y = 1, cx = 109, cy = 6 }),
        NewFS({ text = "2", layer = "ARTWORK", rel = main, x = 1, y = 1, cx = 111, cy = 6 }),
        NewFS({ text = "2", layer = "ARTWORK", rel = main, x = -1, y = -1, cx = 109, cy = 4 }),
        NewFS({ text = "2", layer = "ARTWORK", rel = main, x = 1, y = -1, cx = 111, cy = 4 }),
    }
    local label = NewFS({ r = 0.18, g = 0.11, b = 0.06, text = "等级 2", layer = "OVERLAY" })
    local btn = NewButton({ spendText = main, shadows = shadows })
    btn._regions = { main, shadows[1], shadows[2], shadows[3], shadows[4], label }

    Skin:BrightenDarkText(btn)
    local allBlack = true
    for _, s in ipairs(shadows) do if not IsBlack(s) then allBlack = false end end
    check("1a 常规天赋节点 4 个阴影副本不被提亮", allBlack)
    check("1b 普通深棕正文（等级 2）仍被正常提亮", label._r > 0.5)
    check("1c 彩色主数字 SpendText 颜色不动", main._r == 1 and main._g == 0.82)
end

-- 2) 机密态（CanRead 恒 false）：无主框匿名深色字与阴影副本都不盲提
do
    local main = NewFS({ r = 1, g = 1, b = 1, text = "5", layer = "OVERLAY", cx = 110, cy = 5 })
    local s1 = NewFS({ text = "5", layer = "ARTWORK", rel = main, x = -1, y = 1, cx = 109, cy = 6 })
    local anonDark = NewFS({ r = 0.2, g = 0.2, b = 0.2, text = "未知字", layer = "OVERLAY" })
    local btn = NewButton({ spendText = main, shadows = { s1 } })
    btn._regions = { main, s1, anonDark }

    canReadAll = false
    Skin:BrightenDarkText(btn)
    canReadAll = true

    check("2a 全机密态下阴影副本保持纯黑", IsBlack(s1) and s1.setTextColorCalls == 0)
    check("2b 全机密态下读不出正文的深色字不盲提", anonDark.setTextColorCalls == 0)
end

-- 3) 同层 OVERLAY 的锚定副本（旧版 rank2 > myRank 漏判）也豁免
do
    local main = NewFS({ r = 1, g = 1, b = 1, text = "3", layer = "OVERLAY" })
    local sameLayerShadow = NewFS({ r = 0, g = 0, b = 0, text = "3", layer = "OVERLAY", rel = main, x = 1, y = -1, name = nil })
    local btn = NewButton({})
    btn._regions = { main, sameLayerShadow }

    Skin:BrightenDarkText(btn)
    check("3a 同层 OVERLAY 的锚定描边副本不被提亮", IsBlack(sameLayerShadow))
end

-- 4) TalentNodeArt 修复旧提亮污染 + 幂等零重复写 + 不动显隐/主字 + 照常 FadeHold 方框贴图
do
    local main = NewFS({ r = 1, g = 0.82, b = 0, text = "4", layer = "OVERLAY" })
    local s1 = NewFS({ r = 0.95, g = 0.93, b = 0.9, text = "4" })
    local s2 = NewFS({ r = 0.9, g = 0.9, b = 0.9, text = "4" })
    local s3 = NewFS({ text = "4", shown = false })
    local s4 = NewFS({ text = "4" })
    local borderTex = { _type = "Texture", _artId = "talents-node-square-epic" }
    local btn = NewButton({ spendText = main, shadows = { s1, s2, s3, s4 } })
    btn._regions = { main, s1, borderTex }

    Skin:TalentNodeArt(btn)
    check("4a TalentNodeArt 把已被提亮的副本压回纯黑", IsBlack(s1) and IsBlack(s2) and IsBlack(s3) and IsBlack(s4))
    check("4b 主数字 SpendText 颜色不受影响", main._r == 1 and main._g == 0.82 and main.setTextColorCalls == 0)
    check("4c 隐藏副本显隐不被触碰（不重显示）", s3:IsShown() == false and (s3.showCalled or 0) == 0)
    check("4d 原有 talents-node-square 方框压暗逻辑仍生效", borderTex._fadeHold == 1)

    Skin:BrightenDarkText(btn)
    check("4e 修复后 BrightenDarkText 也不会再把副本提亮", IsBlack(s1) and IsBlack(s2) and IsBlack(s3) and IsBlack(s4))

    local callsAfterFirst = s1.setTextColorCalls + s2.setTextColorCalls + s3.setTextColorCalls + s4.setTextColorCalls
    Skin:TalentNodeArt(btn)
    local callsAfterSecond = s1.setTextColorCalls + s2.setTextColorCalls + s3.setTextColorCalls + s4.setTextColorCalls
    check("4f 第二轮 TalentNodeArt 幂等零重复写色", callsAfterSecond == callsAfterFirst)
end

-- 5) Legacy 式节点：SpendText 显示 3/5 白字，副本隐藏，全程维持黑且隐藏
do
    local main = NewFS({ r = 1, g = 1, b = 1, text = "3/5", layer = "OVERLAY" })
    local shadows = {}
    for i = 1, 4 do shadows[i] = NewFS({ text = "3/5", shown = false }) end
    local btn = NewButton({ spendText = main, shadows = shadows })
    btn._regions = { main, shadows[1], shadows[2], shadows[3], shadows[4] }

    Skin:BrightenDarkText(btn)
    Skin:TalentNodeArt(btn)
    local ok = true
    for _, s in ipairs(shadows) do
        if not IsBlack(s) or s:IsShown() or (s.showCalled or 0) > 0 then ok = false end
    end
    check("5a Legacy 3/5 节点副本维持纯黑且不重新显示", ok)
end

print(string.format("\nRESULT: %d PASS, %d FAIL", passed, failed))
os.exit(failed == 0 and 0 or 1)
