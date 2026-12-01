-- tools/dev/weave-unify-probe.lua
-- 2026-12-01 织纹统一的**执行级抽样验证**（不是静态正则）。
--
-- 背景：槽位织纹（Widget:ButtonMaterial）与面板织纹（Widget:BarWeave）是两条独立路径。
-- 12-01 把槽位从固定白 (1,1,1) 改成 Color:GetSurface("weave")、统一 ADD、登记独立弱表重涂。
-- 本探针真实加载 LMC / Utils/Secrets.lua / Utils/Color.lua / Utils/Widget.lua，按**真实调用点**
-- 抽 6 个按钮 + 1 个显式 tint 对照 + 3 条面板/血条织纹路径，实测每张 weave 贴图收到的
-- SetVertexColor / SetBlendMode，证明：
--   1) 所有装饰织纹 RGB 都等于 Color:GetSurface("weave")（同一档，不是各写各的白）；
--   2) 浓度按表面语义分层（0.25 / 0.18 / 0.15 / 0.12 / 0.14 / 0 / 0.85），色系不分家；
--   3) 换主题后 RefreshThemes 把新 weave 色刷到**每一处**（按钮 + 面板 + 凹槽）；
--   4) 显式 opts.r/g/b 仍优先，主题刷新不覆盖调用方的指定色；
--   5) 机密尺寸下 FitWeave / PollWatch 都不写 SetTexCoord（12-01 Backdrop taint 判例）。
--
-- 用法（仓库根）：lua tools/dev/weave-unify-probe.lua
-- 退出码 0 = 全部通过，1 = 有失败。

local ROOT = (arg and arg[0] or "tools/dev/weave-unify-probe.lua"):match("^(.*)/[^/]+$") or "."
local BASE = ROOT .. "/../.."

-- ---------------------------------------------------------------------------
-- 1. 本机 Lua 5.4 缺 WoW 全局别名（同 tools/dev/contrast-probe.lua）
-- ---------------------------------------------------------------------------
_G.strmatch  = _G.strmatch or string.match
_G.strfind   = _G.strfind or string.find
_G.strsub    = _G.strsub or string.sub
_G.strupper  = _G.strupper or string.upper
_G.strlower  = _G.strlower or string.lower
_G.strformat = _G.strformat or string.format
_G.strlen    = _G.strlen or string.len
_G.strrep    = _G.strrep or string.rep
_G.format    = _G.format or string.format
_G.tinsert   = _G.tinsert or table.insert
_G.tremove   = _G.tremove or table.remove
_G.unpack    = _G.unpack or table.unpack
_G.wipe      = _G.wipe or function(t) for k in pairs(t) do t[k] = nil end return t end
_G.GetTime   = _G.GetTime or function() return os.clock() end

local function loadNs(path, ...)
    local fn, err = loadfile(BASE .. "/" .. path)
    if not fn then error("loadfile " .. path .. ": " .. tostring(err)) end
    return fn(...)
end

-- ---------------------------------------------------------------------------
-- 2. 机密值语义（按值判定，比全局 mode 更贴近真实客户端）
-- ---------------------------------------------------------------------------
local function isSecretish(v)
    return type(v) == "table" and v.tag == "secret"
end
local function secretNumber()
    return setmetatable({ tag = "secret" }, {
        __add = function() error("attempt to perform arithmetic on a secret number value", 2) end,
        __div = function() error("attempt to perform arithmetic on a secret number value", 2) end,
        __tostring = function() return "<secret>" end,
    })
end
_G.issecretvalue = function(v) return isSecretish(v) end
_G.canaccessvalue = function(v) return not isSecretish(v) end

-- ---------------------------------------------------------------------------
-- 3. 加载真实的配色引擎
-- ---------------------------------------------------------------------------
loadNs("Libs/LibStub/LibStub.lua")
loadNs("Libs/LibMonetColor-1.0/LibMonetColor-1.0.lua")
loadNs("Libs/MonetColorMapData-1.0/MonetColorMapData-1.0.lua")
loadNs("Libs/MonetColorMapData-1.0/MonetColorMapEnvOverride.lua")
loadNs("Libs/MonetColorMapData-1.0/MonetColorMapEnvAtlas.lua")
local LMC = LibStub("LibMonetColor-1.0", true)
assert(LMC, "LibMonetColor 没起来")
LMC:SetFallbackEnv(137.6, 0.305, 0.269)   -- 河林（作者拍板默认）

-- ---------------------------------------------------------------------------
-- 4. addon 私有环境 + 最小 WoW API mock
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
ns.Math = {
    FX = { hoverFade = 0.1 },
    Lerp = function(_, a, b, t) return a + (b - a) * t end,
    RGBToHex = function() return "ffffff" end,
}
ns.Media = {
    texture = {
        blank = "BLANK", monet_stripe_weave = "WEAVE",
        monet_barfill = "BARFILL", monet_hairline = "HAIRLINE",
    },
    Mult = function() return 0.64 end,
    SnapUnit = function(_, n) return n end,
}
ns.EventBus = { Register = function() end }
ns.Scheduler = {}

local function makeTex()
    local t = {}
    t.SetTexture = function() end
    t.SetAllPoints = function() end
    t.SetTexCoord = function(_, ...) t.texcoord = (t.texcoord or 0) + 1 end
    t.SetVertexColor = function(_, r, g, b, a)
        t.vc = { r, g, b, a }
        t.vcCalls = (t.vcCalls or 0) + 1
    end
    t.SetBlendMode = function(_, m) t.blend = m end
    t.SetGradient = function() end
    t.SetSnapToPixelGrid = function() end
    t.SetTexelSnappingBias = function() end
    t.SetHeight = function() end
    t.ClearAllPoints = function() end
    t.SetPoint = function() end
    t.SetColorTexture = function() end
    t.SetAlpha = function() end
    return t
end

local function makeFrame(name, w, h)
    local f = { textures = {} }
    f.GetName = function() return name end
    f.GetWidth = function() return w or 36 end
    f.GetHeight = function() return h or 36 end
    f.CreateTexture = function(_, _, layer, _, sub)
        local t = makeTex()
        t.layer, t.sub = layer, sub
        f.textures[#f.textures + 1] = t
        return t
    end
    f.HookScript = function(_, ev, fn) f.hook = { ev = ev, fn = fn } end
    f.SetScript = function() end
    f.IsMouseOver = function() return false end
    f.IsShown = function() return true end
    f.SetBackdrop = function(_, bd) f.backdrop = bd end
    f.SetBackdropColor = function(_, r, g, b, a) f.bgColor = { r, g, b, a } end
    f.SetBackdropBorderColor = function(_, r, g, b, a)
        f.borderColor = { r, g, b, a }
        f.borderCalls = (f.borderCalls or 0) + 1
    end
    f.GetBackdropBorderColor = function() return 1, 1, 1, 1 end
    return f
end

-- ---------------------------------------------------------------------------
-- 5. 加载真实源码（顺序 = Utils.xml：Secrets → Color → Widget）
-- ---------------------------------------------------------------------------
loadNs("Utils/Secrets.lua", "MonetUI", ns)
loadNs("Utils/Color.lua", "MonetUI", ns)
loadNs("Utils/Widget.lua", "MonetUI", ns)
assert(ns.Secrets and ns.Secrets.Number, "Secrets 缺失")
assert(ns.Color and ns.Color.GetSurface, "Color 缺失")
assert(ns.Widget and ns.Widget.ButtonMaterial and ns.Widget.BarWeave, "Widget 入口缺失")
local Color, Widget = ns.Color, ns.Widget

-- 轮询不实际排程，但把回调记下来，好在机密 / 可读两种尺寸下手动触发。
local polls = {}
Widget.PollWatch = function(_, fr, cb) polls[#polls + 1] = { frame = fr, cb = cb } end

-- ---------------------------------------------------------------------------
-- 6. 抽样：真实调用点（文件:行），name 有 MonetUI 前缀 = 我们自己的框（HookScript 分支）
-- ---------------------------------------------------------------------------
local BUTTONS = {
    { label = "动作条按钮",     src = "ActionBars/Button.lua:61",  name = "MonetUIActionButton1",
      opts = { alpha = 0, weaveAlpha = 0.25, layer = "BACKGROUND", sublevel = 3 }, wantAlpha = 0.25 },
    { label = "背包格",         src = "Bags/Bags.lua:489",         name = nil,
      opts = { alpha = 0, weaveAlpha = 0.25 }, wantAlpha = 0.25 },
    { label = "配置行",         src = "SimpleConfig.lua:321",      name = "MonetUIConfigRow1",
      opts = { alpha = 0, weaveAlpha = 0.15 }, wantAlpha = 0.15 },
    { label = "配置页签",       src = "SimpleConfig.lua:671",      name = "MonetUIConfigTab1",
      opts = { alpha = 0, weaveAlpha = 0.18 }, wantAlpha = 0.18 },
    { label = "信息栏模式钮",   src = "InfoBar/Currency.lua:465",  name = nil,
      opts = { alpha = 0, weaveAlpha = 0.25 }, wantAlpha = 0.25 },
    { label = "背包按钮(织纹0)", src = "Bags/Bags.lua:1663",       name = nil,
      opts = { alpha = 0, weaveAlpha = 0 }, wantAlpha = 0 },
    { label = "显式 tint 对照", src = "(探针注入)",                 name = "MonetUIExplicitTint1",
      opts = { alpha = 0, weaveAlpha = 0.25, r = 0.1, g = 0.2, b = 0.3 },
      wantAlpha = 0.25, explicit = { 0.1, 0.2, 0.3 } },
}
-- 面板侧：Skin:Panel / Skin:Well 都经 Widget:BarWeave；血条是 BLEND 的血条底。
local PANELS = {
    { label = "窗口大板 Skin:Panel", alpha = 0.12, blend = "ADD",   wantBlend = "ADD" },
    { label = "凹槽 Skin:Well",      alpha = 0.14, blend = "ADD",   wantBlend = "ADD" },
    { label = "血条底 BarWeave",     alpha = 0.85, blend = nil,     wantBlend = "BLEND" },
}

local function approx(a, b) return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6 end
local function eqRGB(vc, r, g, b)
    return vc and approx(vc[1], r) and approx(vc[2], g) and approx(vc[3], b)
end
local function fmt(vc)
    if not vc then return "nil" end
    return string.format("%.4f, %.4f, %.4f", vc[1], vc[2], vc[3])
end

local failures = 0
local function check(name, ok, detail)
    print(string.format("  [%s] %s%s", ok and "PASS" or "FAIL", name,
          detail and ("  -- " .. detail) or ""))
    if not ok then failures = failures + 1 end
end

-- ---------------------------------------------------------------------------
-- 7. 主题 A：河林默认 —— 建按钮 / 建面板织纹，逐张实测
-- ---------------------------------------------------------------------------
print("=== 织纹统一 · 执行级抽样 ===")
local records = {}   -- { label, tex, wantAlpha, wantBlend, explicit }
for _, b in ipairs(BUTTONS) do
    local f = makeFrame(b.name)
    Widget:ButtonMaterial(f, b.opts)
    local weave = f.textures[1]      -- [1]=weave, [2]=sheen
    records[#records + 1] = { label = b.label, src = b.src, tex = weave,
                              wantAlpha = b.wantAlpha, wantBlend = "ADD", explicit = b.explicit }
end
for _, p in ipairs(PANELS) do
    local f = makeFrame("MonetUIPanel" .. #records)
    Widget:Theme(f, { thickness = 1 })       -- 模拟 Skin:Panel 的 Widget:Theme(bg, ...)
    local weave = Widget:BarWeave(f, { alpha = p.alpha, blend = p.blend })
    records[#records + 1] = { label = p.label, src = "Widget:BarWeave", tex = weave,
                              wantAlpha = p.alpha, wantBlend = p.wantBlend }
end

local function reportTheme(tag)
    local r, g, b = Color:GetSurface("weave")
    print(string.format("\n--- %s  Color:GetSurface(\"weave\") = (%s) ---", tag, fmt({ r, g, b })))
    print(string.format("  %-22s %-7s %-24s %-6s %s", "样本", "alpha", "weave 顶点色 RGB", "blend", "同档"))
    for _, rec in ipairs(records) do
        local want = rec.explicit or { r, g, b }
        local ok = eqRGB(rec.tex.vc, want[1], want[2], want[3])
        print(string.format("  %-22s %-7s (%s)  %-6s %s",
              rec.label, string.format("%.2f", rec.wantAlpha), fmt(rec.tex.vc),
              tostring(rec.tex.blend), ok and "✓" or "✗"))
    end
    return r, g, b
end

local ar, ag, ab = reportTheme("主题 A · 河林默认")
for _, rec in ipairs(records) do
    local want = rec.explicit or { ar, ag, ab }
    check("A: " .. rec.label .. " 织纹色" .. (rec.explicit and "保持显式 tint" or "= 主题 weave 档"),
          eqRGB(rec.tex.vc, want[1], want[2], want[3]),
          "got (" .. fmt(rec.tex.vc) .. ")")
    check("A: " .. rec.label .. " 混合模式 = " .. rec.wantBlend,
          rec.tex.blend == rec.wantBlend, "got " .. tostring(rec.tex.blend))
    check("A: " .. rec.label .. " 浓度 = " .. tostring(rec.wantAlpha),
          approx(rec.tex.vc[4], rec.wantAlpha), "got " .. tostring(rec.tex.vc[4]))
end

-- ---------------------------------------------------------------------------
-- 8. 主题 B：换环境色 + 受控注入 —— 验「每一处都走同一个 GetSurface 通道」
-- ---------------------------------------------------------------------------
-- 8a. 真实换环境：SetFallbackEnv 会 ClearCache + Refresh，weave 档跟着重算。
local beforeCalls = {}
for i, rec in ipairs(records) do beforeCalls[i] = rec.tex.vcCalls or 0 end
LMC:SetFallbackEnv(35, 0.50, 0.50)
Color:Refresh()
Widget:RefreshThemes()
local br, bg_, bb = Color:GetSurface("weave")
print(string.format("\n主题 B（换 env h=35 s=.50 l=.50）weave = (%s)；A = (%s)",
      fmt({ br, bg_, bb }), fmt({ ar, ag, ab })))

for i, rec in ipairs(records) do
    local want = rec.explicit or { br, bg_, bb }
    check("B: " .. rec.label .. " 重涂后色仍 = 当前主题 weave",
          eqRGB(rec.tex.vc, want[1], want[2], want[3]),
          "got (" .. fmt(rec.tex.vc) .. ")")
    check("B: " .. rec.label .. " 重涂真的执行了（vcCalls 递增）",
          (rec.tex.vcCalls or 0) > (beforeCalls[i] or 0),
          "before=" .. tostring(beforeCalls[i]) .. " after=" .. tostring(rec.tex.vcCalls))
end

-- 8b. 受控注入：把 GetSurface 换成一个「weave 档返回可识别不同值」的 spy。
--     这一步不依赖真实配色是否因换地图而变，直接证明重涂链路覆盖**每一处**织纹。
local realGetSurface = Color.GetSurface
local spyHits = 0
Color.GetSurface = function(self, key)
    if key == "weave" then
        spyHits = spyHits + 1
        return 0.11, 0.22, 0.33
    end
    return realGetSurface(self, key)
end
Widget:RefreshThemes()
Color.GetSurface = realGetSurface
print(string.format("\n受控注入 weave=(0.1100, 0.2200, 0.3300)，GetSurface(\"weave\") 命中 %d 次", spyHits))
for _, rec in ipairs(records) do
    if not rec.explicit then
        check("C: " .. rec.label .. " 注入后一起变成新 weave 色",
              eqRGB(rec.tex.vc, 0.11, 0.22, 0.33), "got (" .. fmt(rec.tex.vc) .. ")")
    else
        check("C: " .. rec.label .. " 显式 tint 不被主题刷新覆盖",
              eqRGB(rec.tex.vc, 0.1, 0.2, 0.3), "got (" .. fmt(rec.tex.vc) .. ")")
    end
end
check("C: 注入被所有非显式样本消费（>= 非显式样本数）",
      spyHits >= 8, "hits=" .. spyHits)

-- ---------------------------------------------------------------------------
-- 9. 机密尺寸：FitWeave 与 PollWatch 都不写 SetTexCoord（12-01 taint 判例）
-- ---------------------------------------------------------------------------
print("\n--- 机密尺寸抽样 ---")
-- 9a. 我们自己的框（HookScript 分支）：尺寸机密 → FitWeave 直接返回
local ownFrame = makeFrame("MonetUISecretOwn", secretNumber(), secretNumber())
Widget:ButtonMaterial(ownFrame, { alpha = 0, weaveAlpha = 0.25 })
check("D: 自己框机密尺寸下不写 SetTexCoord",
      ownFrame.textures[1].texcoord == nil,
      "calls=" .. tostring(ownFrame.textures[1].texcoord or 0))
-- 尺寸变可读后，HookScript 里那次 FitWeave 会补写
ownFrame.GetWidth = function() return 36 end
ownFrame.GetHeight = function() return 36 end
if ownFrame.hook and ownFrame.hook.fn then pcall(ownFrame.hook.fn) end
check("D: 自己框尺寸可读后 OnSizeChanged 补写 SetTexCoord",
      (ownFrame.textures[1].texcoord or 0) >= 1,
      "calls=" .. tostring(ownFrame.textures[1].texcoord or 0))

-- 9b. 暴雪受保护按钮（PollWatch 分支）：机密时不写，可读时才写
local pollBefore = #polls
local blizzFrame = makeFrame(nil, secretNumber(), secretNumber())
Widget:ButtonMaterial(blizzFrame, { alpha = 0, weaveAlpha = 0.25 })
check("E: 暴雪按钮机密尺寸下不写 SetTexCoord",
      blizzFrame.textures[1].texcoord == nil,
      "calls=" .. tostring(blizzFrame.textures[1].texcoord or 0))
local cb = polls[#polls] and polls[#polls].cb
check("E: PollWatch 回调已登记", type(cb) == "function" and #polls > pollBefore)
if type(cb) == "function" then pcall(cb) end
check("E: 机密尺寸下轮询回调也不写 SetTexCoord",
      blizzFrame.textures[1].texcoord == nil,
      "calls=" .. tostring(blizzFrame.textures[1].texcoord or 0))
blizzFrame.GetWidth = function() return 36 end
blizzFrame.GetHeight = function() return 36 end
if type(cb) == "function" then pcall(cb) end
check("E: 尺寸可读后轮询回调补写 SetTexCoord",
      (blizzFrame.textures[1].texcoord or 0) >= 1,
      "calls=" .. tostring(blizzFrame.textures[1].texcoord or 0))

print("\n" .. (failures == 0 and "全部通过" or (failures .. " 项失败")))
os.exit(failures == 0 and 0 or 1)
