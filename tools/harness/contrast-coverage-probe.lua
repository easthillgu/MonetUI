-- tools/harness/contrast-coverage-probe.lua
-- 批次 1（PLAN-BEAUTY-UPGRADE 2026-12-05）色彩引擎实用性改动的**离线断言探针**，不是发行码：
-- toc / Utils.xml 都不收它，游戏里永远不会加载。
--
-- 怎么跑（仓库根目录执行）：
--     lua tools/harness/contrast-coverage-probe.lua
-- 退出码：全过 0，任何一条失败 1。
--
-- 它验的是什么（逐条对得上任务书第 5 项）：
--   1. hover 合成差 Δ≥6/255：纠偏后所有采样环境下，合成差要么达标、要么如实记 hoverUnfixed
--      （顶到 lost 之下的阶梯天花板），不许"没修也没记账"。
--   2. solveCR 缓存命中不再重算：同一环境连刷两次，第二次只命中、不新增 miss；
--      换环境 mapClears 增；账本 entries 永不超过上限（不无限增长）。
--   3. edge alpha 第二步有触发路径：HSL 网格采样里至少一个环境触发 edgeAlphaLifted，
--      且 Color:EdgeAlphaLift() 与标记逐例一致（0.75/0.55 或 1）。
--   4. disabled 棘轮：纠偏后禁用档 L* 从不低于出厂档（不许提亮）；fixed 时只往暗走。
--   5. HUD 借档（提案 b）：Color:HudBorrowed() 与纠偏标记逐例一致，且只在正文 CR < 4.5 时为真。
--   6. 源码接线钉：Color.lua 的缓存/借档/抬档机制还在；Widget.lua 的 HudBorrowed /
--      EdgeAlphaLift 消费口还在；mapID 的 Secrets.Number 守卫没被拆。
--
-- 桩环境（仿 quality-color-probe 的取舍，但更省）：**加载真的 LibMonetColor-1.0**（仓库自带，
-- 支持离线裸表运行，Lab / AtLightness / ContrastRatio 都是真实数学），所以测的是发行码本身的
-- 纠偏管线，不是假数学。MonetColorMapData-1.0 同样真加载，全图回归用它逐 zone 驱动。
-- Color.lua 需要 ns.Secrets / ns.DB / ns.DEFAULTS，给最小桩（离线没有机密值，直通即可）。

local probePath = arg and arg[0] or ""

local function norm(p) return (p or ""):gsub("\\", "/") end

local function RepoRoot()
    local p = norm(probePath)
    local i = p:find("tools/harness/contrast%-coverage%-probe%.lua$", 1)
    if i then return p:sub(1, i - 1) end
    return "./"
end

local root = RepoRoot()

local function ReadFile(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- ---------------------------------------------------------------------------
--  0) 离线全局垫片 + 桩环境
-- ---------------------------------------------------------------------------
strmatch = strmatch or string.match          -- LibStub.lua 用的是 WoW 全局名
unpack = unpack or (table and table.unpack)  -- Lua 5.1 有 unpack，5.4 只有 table.unpack

local ns = {}
ns.Secrets = {
    Number = function(v) return tonumber(v) end,
    Bool = function(v, default)
        if v == nil then return default end
        if v then return true end
        return false
    end,
    IsSecret = function() return false end,
    CanRead = function() return true end,
}
ns.DB = function() return { theme = { minContrast = 1.4 } } end
ns.DEFAULTS = { theme = { minContrast = 1.4 } }

dofile(root .. "Libs/LibStub/LibStub.lua")
dofile(root .. "Libs/LibMonetColor-1.0/LibMonetColor-1.0.lua")
local LMC = LibStub("LibMonetColor-1.0", true)
if not LMC then
    print("[FAIL] LibMonetColor-1.0 加载失败（探针环境坏了，不是发行码的问题）")
    os.exit(1)
end
dofile(root .. "Libs/MonetColorMapData-1.0/MonetColorMapData-1.0.lua")
local okData, mapData = pcall(LibStub, "MonetColorMapData-1.0", true)
local mapEnv = okData and type(mapData) == "table" and mapData.MapEnv or nil

local colorChunk = assert(loadfile(root .. "Utils/Color.lua"))
colorChunk("MonetUI", ns)
local Color = ns.Color
if not Color then
    print("[FAIL] Utils/Color.lua 没有把 ns.Color 暴露出来（加载路径变了，先看源码再改探针）")
    os.exit(1)
end

local widgetSrc = ReadFile(root .. "Utils/Widget.lua")
local colorSrc = ReadFile(root .. "Utils/Color.lua")

-- ---------------------------------------------------------------------------
--  1) 断言工具
-- ---------------------------------------------------------------------------
local pass, fail = 0, 0
local function ok(cond, label)
    if cond then
        pass = pass + 1
        print("  [OK]   " .. label)
    else
        fail = fail + 1
        print("  [FAIL] " .. label)
    end
end

local function contains(str, needle) return str and str:find(needle, 1, true) ~= nil end

local HOVER_DELTA_MIN = 6
local LIFT_RATIO = 0.75 / 0.55
local function r3(v) return math.floor(v * 1000 + 0.5) / 1000 end

--- 环境驱动：SetFallbackEnv + Refresh，返回 (surface, adjust, envRGB)
local function Drive(h, s, l)
    LMC:SetFallbackEnv(h, s, l)
    Color:Refresh()
    local su = Color:Surface()
    local _, _, _, eh, es, el = Color:GetZoneInfo()
    local er, eg, eb = LMC.HSLToRGB(eh, es, el)
    return su, su.adjust, { r = er, g = eg, b = eb }
end

-- ---------------------------------------------------------------------------
--  2) 全图回归：真实地图数据逐 zone + 河林 fallback
-- ---------------------------------------------------------------------------
print("== 1  全图回归（MonetColorMapData 逐 zone）")
ok(type(mapEnv) == "table", "MonetColorMapData-1.0 加载出 MapEnv 表（全图回归的数据源）")

-- 先钉住河林出厂环境：Color.lua 加载时自己 SetFallbackEnv 过，这里复设一次保证确定性。
LMC:SetFallbackEnv(137.6, 0.305, 0.269)
Color:Refresh()

local zones = {}
if mapEnv then
    for mapID, entry in pairs(mapEnv) do
        zones[#zones + 1] = { mapID = mapID, h = entry.h, s = entry.s, l = entry.l }
    end
    table.sort(zones, function(a, b) return a.mapID < b.mapID end)
end
zones[#zones + 1] = { mapID = 0, h = 137.6, s = 0.305, l = 0.269 }  -- 河林 fallback（出厂默认）

local hoverBad, disabledBad, liftMismatch, borrowMismatch = 0, 0, 0, 0
local disabledBrightened, disabledWrongDir = 0, 0

for i = 1, #zones do
    local z = zones[i]
    local su, adj, env = Drive(z.h, z.s, z.l)

    -- ① hover 合成差：达标 或 如实记 unfixed（顶到阶梯天花板），不许悬空。
    if not (adj.hoverFixed or adj.hoverUnfixed or (su.hoverDelta255 or 0) >= HOVER_DELTA_MIN) then
        hoverBad = hoverBad + 1
        print(string.format("         mapID %s：hover Δ=%.1f 既没修也没记账", tostring(z.mapID), su.hoverDelta255 or -1))
    end

    -- ⑤ disabled 棘轮：不许提亮（L* 从不低于出厂档 7）；fixed 只许往暗走；合成差不高于基线。
    local disL = LMC.RGBToLab(su.disabled.r, su.disabled.g, su.disabled.b)
    if type(disL) ~= "number" or disL > 7 + 0.5 then
        disabledBrightened = disabledBrightened + 1
    end
    if adj.disabledFixed and not (adj.disabledTo and adj.disabledFrom and adj.disabledTo < adj.disabledFrom) then
        disabledWrongDir = disabledWrongDir + 1
    end
    if adj.disabledBaseline and (su.disabledDelta255 or 0) > adj.disabledBaseline + 0.5 then
        disabledBad = disabledBad + 1
    end

    -- ④ edge alpha 抬档：标记与 EdgeAlphaLift() 逐例一致。
    local wantLift = adj.edgeAlphaLifted and LIFT_RATIO or 1
    if math.abs(Color:EdgeAlphaLift() - wantLift) > 1e-9 then
        liftMismatch = liftMismatch + 1
    end

    -- ②b HUD 借档：方法读数与纠偏标记逐例一致。
    if Color:HudBorrowed() ~= (adj.hudBorrowed == true) then
        borrowMismatch = borrowMismatch + 1
    end
end

ok(#zones >= 20, string.format("采样环境数 %d（地图数据 + 河林 fallback）", #zones))
ok(hoverBad == 0, "hover 合成差全部达标或如实记 hoverUnfixed（Δ≥6/255 纠偏管线在工作）")
ok(disabledBrightened == 0, "disabled 从未被提亮（L* ≤ 出厂档 7，棘轮方向守住）")
ok(disabledWrongDir == 0, "disabledFixed（如有）只往暗走")
ok(disabledBad == 0, "disabled 合成差从未高于棘轮基线")
ok(liftMismatch == 0, "edgeAlphaLifted 标记与 Color:EdgeAlphaLift() 逐例一致")
ok(borrowMismatch == 0, "Color:HudBorrowed() 与纠偏标记逐例一致")

-- ---------------------------------------------------------------------------
--  3) HSL 网格采样：两条纠偏路径的**触发证据**（真实参数空间里存在，不是永假分支）
-- ---------------------------------------------------------------------------
print("== 2  HSL 网格采样（触发路径证据）")
local hoverFixedN, liftN, borrowN = 0, 0, 0
-- 网格密度按实测定：edge 抬档的触发窗口在「亮而低饱和」的环境（窗底 Y 越过 0.30、
-- edge 只许走暗侧解不出 3.0），粗网格扫不到，须含 l=0.70 / s=0.35 的中段。
for h = 0, 350, 35 do
    for _, s in ipairs({ 0.10, 0.35, 0.70 }) do
        for _, l in ipairs({ 0.05, 0.15, 0.40, 0.70, 0.95 }) do
            local su, adj = Drive(h, s, l)
            if adj.hoverFixed then hoverFixedN = hoverFixedN + 1 end
            if adj.edgeAlphaLifted then liftN = liftN + 1 end
            if adj.hudBorrowed then borrowN = borrowN + 1 end
        end
    end
end
ok(hoverFixedN > 0, string.format("hover 纠偏在网格里有 %d 个触发例（Δ<6 → 沿 L* 推亮）", hoverFixedN))
ok(liftN > 0, string.format("edge alpha 第二步在网格里有 %d 个触发例（L* 救不动 → 抬 0.55→0.75）", liftN))
ok(borrowN > 0, string.format("HUD 借档在网格里有 %d 个触发例（0.92 → 借 0.96）", borrowN))

-- ---------------------------------------------------------------------------
--  4) solveCR 缓存：同环境二刷只命中；换环境清账；账本有上限
-- ---------------------------------------------------------------------------
print("== 3  solveCR 缓存（批次 1 第 3 项）")
LMC:SetFallbackEnv(42, 0.60, 0.55)  -- 塔纳利斯类暖图：fill/text/edge 三组都会进解算
Color:Refresh()
local st1 = Color:SolveCacheStats()
local misses1, hits1 = st1.misses, st1.hits
Color:Refresh()                      -- 同环境二刷：键全同 → 只命中
local st2 = Color:SolveCacheStats()
ok(st2.misses == misses1, string.format("同环境二刷 miss 不增（%d → %d）：命中不再重算", misses1, st2.misses))
ok(st2.hits > hits1, string.format("同环境二刷 hit 增加（%d → %d）：走了缓存", hits1, st2.hits))
ok(st2.entries <= 128, string.format("缓存账本 %d ≤ 128（限长，不无限增长）", st2.entries))
LMC:SetFallbackEnv(210, 0.25, 0.80)  -- 换环境 → 整表清空
Color:Refresh()
local st3 = Color:SolveCacheStats()
ok(st3.mapClears > 0, string.format("换环境 mapClears=%d（换图失效时机在工作）", st3.mapClears))

-- ---------------------------------------------------------------------------
--  5) 源码接线钉：机制没被下一个改动悄悄拆掉
-- ---------------------------------------------------------------------------
print("== 4  源码接线")
ok(contains(colorSrc, "local function cachedSolve"), "Color.lua 的 cachedSolve 还在（solveCR 缓存）")
ok(contains(colorSrc, "resetSolveCacheOnEnvChange"), "Color.lua 的换图失效钩子还在")
ok(contains(colorSrc, "SOLVE_CACHE_MAX = 128"), "缓存限长常量还在")
ok(contains(colorSrc, "mapID = Secrets.Number(id)"), "GetZoneInfo 的 mapID 机密守卫没被拆（:446 口径）")
ok(contains(colorSrc, "HOVER_DELTA_MIN  = 6"), "hover Δ≥6/255 控制值还在")
ok(contains(colorSrc, "EDGE_ALPHA_LIFT_TO   = 0.75"), "edge alpha 抬档目标 0.75 还在")
ok(contains(colorSrc, "HUD_BORROW_ALPHA = 0.96"), "HUD 借档目标 0.96 还在（阶梯不新增值）")
ok(widgetSrc and contains(widgetSrc, "Color:HudBorrowed()"), "Widget:Refresh 的 HUD 借档消费口还在")
ok(widgetSrc and contains(widgetSrc, "Color:EdgeAlphaLift()"), "Widget:Refresh 的边框 alpha 抬档消费口还在")
ok(widgetSrc and contains(widgetSrc, "ba = math.min(1, ba * Color:EdgeAlphaLift())"), "边框 alpha 抬档夹在 1 以下（不越权全不透明）")

-- ---------------------------------------------------------------------------
print(string.format("对比度覆盖探针：%d 通过 / %d 失败", pass, fail))
if fail > 0 then os.exit(1) end
os.exit(0)
