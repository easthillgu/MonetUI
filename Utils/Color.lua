-- Utils/Color.lua — colour access layer: LibMonetColor-1.0 integration with a graceful fallback.
-- "5 + 3" model: functional 5 (primary / health / resource / danger / neutral) + signature 3 (edge / ambient / highlight); only the signature three and the Monet neutral come from the engine, health / resource / danger stay UI-managed and must never be "Monetised".
-- Above the 5+3 sit the surface ladder (GetSurface, five CIE L*) and the contrast contract (composite the translucent plate over the zone's world colour, enforce a per-pair minimum CR).

local ADDON_NAME, ns = ...

local LibStub = _G.LibStub
local LMC = LibStub and LibStub("LibMonetColor-1.0", true)
local Secrets = ns.Secrets      -- Secrets.lua 在本文件之前加载（见 Utils.xml）

-- 2026-11-12 作者拍板：默认（fallback）环境色 = 河林（mapID 2548，{h=137.6, s=0.305, l=0.269}），认不出的地图一律按它派生；走引擎官方 SetFallbackEnv（内部 ClearCache+Refresh，加载期无订阅者、不重涂）。
if LMC and type(LMC.SetFallbackEnv) == "function" then
    pcall(LMC.SetFallbackEnv, LMC, 137.6, 0.305, 0.269)
end

local Color = {}
ns.Color = Color

--- 表面系数（唯一真相）：Widget 画底衬 / 边框，本文件判对比，都读这两张表 ——
--- 分成两处就会漂：11-14 通透化后账本仍按旧不透明板算，蓝边实际 2.75 却报 4.86 全绿。
Color.SURFACE_FILL = { panel = 0.60, lost = 0.42, hover = 0.55 }
Color.SURFACE_BORDER = 1.00   -- 12-12 作者：亮度折扣先放开（原 0.65）。1px 结构线不再乘 0.65 落地，
                              -- 剩 edge 自身的 a（默认 0.80）当上限；和 EllesmereUI 的 borderAlpha=1 对齐。

-- Palette used when LibMonetColor is missing or the engine is off.  2026-11-12：默认配色 = 河林
-- （h=137.6 s=0.305 l=0.269）；signature 3 + primary 是实机喂给引擎公共函数算出的逐位结果（引擎规则改版需重跑）；
-- highlight / neutral 沿用本表 alpha；health / resource / danger 是功能色，不 Monet 化。
local FALLBACK = {
    edge      = { r = 0.809, g = 0.653, b = 0.763, a = 0.800 },  -- 河林 edge（引擎实测）
    ambient   = { r = 0.261, g = 0.248, b = 0.290, a = 0.253 },  -- 河林 ambient（引擎实测）
    highlight = { r = 0.497, g = 0.541, b = 0.532, a = 0.50 },   -- 河林 highlight（RGB 引擎实测）
    neutral   = { r = 0.726, g = 0.736, b = 0.729, a = 0.85 },   -- 河林 neutral（RGB 引擎实测）

    health    = { r = 0.24, g = 0.90, b = 0.28, a = 1.00 },
    resource  = { r = 0.20, g = 0.50, b = 0.90, a = 1.00 },
    danger    = { r = 1.00, g = 0.24, b = 0.22, a = 1.00 },
    primary   = { r = 0.809, g = 0.653, b = 0.763, a = 1.00 },   -- 河林 edge RGB
}

-- 亮度阶梯（CIE L*）：把 panel / hover / lost / weave / fill 五档在同一色相家族里按亮度拉开。之前
-- panel=ambient×0.35 对 lost=neutral×0.32，14 个区域实测 CR 只有 1.00–1.19 —— 不是色相不对，是亮度
-- 几乎重合、换色相也分不开。阶梯只动亮度，色相仍由引擎给。
local SURFACE_KEYS = { "disabled", "panel", "hover", "lost", "weave", "fill" }
local SURFACE_STEPS = {
    disabled = 7,   -- 禁用控件底（美术提升 ⑥）：比 panel 低一档，靠明度读"不可用"，不靠压 alpha
    panel = 10,   -- 窗口底衬：近乎无光，只负责承托内容
    hover = 16,   -- 悬停底衬：12-01 从 13 提到 16 —— 原 +3 L* 在半透明合成后只差 6/255
                  -- （河林）到 10/255（塔纳利斯），读作"没变化"；+6 后为 8–12/255、CR 1.12–1.18。
                  -- 透明度仍保持 0.55：12-01 实测 alpha 拉齐到 0.60 反而让差异缩到 5/255
                  -- （原本的 alpha 差让 hover 透出更亮的世界色，实际帮了忙，不能抹平）。
    lost  = 23,   -- 掉血空槽：保持 23 —— 再压到 16 会让 panel(10)↔lost 的 CR 掉到 1.16，
                  -- 击穿 1.4 的阶梯合同（实测 20 也已经 1.30，21 是 1.35）；改由 fill 提亮 + 织纹降浓度拉开对比。
    weave = 36,   -- 织纹发丝线：压在空槽之上、比填充暗；血条浓度 0.20（12-12 由 0.35 降下来）
    fill  = 70,   -- 血条填充：12-12 作者「亮度折扣先放开」，60 → 70。lost↔fill CR 3.76 → 5.20，
                  -- 空槽不动（受 1.4 阶梯合同压着），对比全靠填充这一端抬起来。
}

-- 每档吃哪个色相。fill 不在表里 = edge 的 RGB 反相（"反色血条"招牌）；hover 与 panel 同色相，悬停只许动亮度。
local SURFACE_HUE = { disabled = "neutral", panel = "ambient", hover = "ambient", lost = "neutral", weave = "neutral" }

-- 引擎没带 1.2.0 工具函数时的回退乘数：就是此前各调用点写死的那几个数，缺工具函数只"回到旧观感"。
local SURFACE_MUL_LEGACY = { disabled = 0.22, panel = 0.35, hover = 0.40, lost = 0.32, weave = 1, fill = 1 }

local theme
local surface
local useMonetColor = true

local function clamp01(v)
    if type(v) ~= "number" then return nil end
    if v < 0 then return 0 end
    if v > 1 then return 1 end
    return v
end

--- 引擎工具函数的唯一入口：老 vendored 副本缺 1.2.0 的 AtLightness / RGBToLab / ContrastRatio，
--- 查不到 / 抛错 / 返回非数都算「拿不到」，回 nil 退回旧观感（AtLightness 回三值，逐个转发）。
--- pcall 不许省：缺守卫时引擎一抛就带崩整次主题刷新。
local function optionalLMC(name, ...)
    if not (LMC and type(LMC[name]) == "function") then return nil end
    local args = { ... }
    local ok, results = pcall(function()
        local out = {}
        for i, v in ipairs({ LMC[name](unpack(args)) }) do
            if type(v) ~= "number" then break end
            out[i] = v
        end
        return out
    end)
    if not ok or #results == 0 then return nil end
    return unpack(results)
end

--- 把一块颜色放到指定的 CIE L*（色相、饱和都不动）；拿不到结果返回 nil 让调用方退回旧乘数。
local function place(r, g, b, targetL)
    local pr, pg, pb = optionalLMC("AtLightness", r, g, b, targetL)
    local cr, cg, cb = clamp01(pr), clamp01(pg), clamp01(pb)
    if not (cr and cg and cb) then return nil end
    return cr, cg, cb
end

local function lightnessOf(c)
    return optionalLMC("RGBToLab", c.r, c.g, c.b)
end

local function contrastOf(a, b)
    return optionalLMC("ContrastRatio", a.r, a.g, a.b, b.r, b.g, b.b)
end

-- ------------------------------------------------------------------ 区域色护照（A 地基 · 2026-12-07）
-- 判据口径 = **带号 + lStep**（总控 2026-12-07 拍板四数之一，d=4° 不动色相）：
--   band = floor(h/15)*15（15° 一带，共 24 带）；lStep = round(l*1000)（l 的千分位台阶）。
-- 同一个 (band, lStep) 单元格里不许出现两个区 —— 同带同明度 = 玩家眼里"换图界面没变"（色相坍缩）。
-- Δh < d(4°) 的区对只是**审计项**（护照 36 区有 35 对，纯 Δh 判不完），不阻断。
-- 这张表是**随包出去的静态副本**（运行期不参与任何计算，surfaceColor 一个字节没动），
-- 由 `node tools/zone-hue-audit.js` 与三份数据文件（atlas > game > parent）+ manifest 三方对拍；
-- 数据变了就重跑 `--emit` 重出本表与 tools/zone-hue-passport.json，别手改单边。
-- 证据等级：`文档规则`（逐行取自本仓已发行数据，非 1.60 实机像素）。
-- 字段序见 Color.ZONE_HUE_FIELDS：mapID / 区名 / h / s / l / 带号 / 家族 / lStep / 最近邻Δh / 来源 / 版本
Color.ZONE_HUE_FIELDS = { "map", "name", "h", "s", "l", "band", "family", "lStep", "nearestDist", "source", "version" }
Color.ZONE_HUE_RULES = { d = 4, bandDeg = 15, lStepScale = 1000, fallback = 2548 }
-- 已登记退化格：黑海岸 1439 / 尘泥沼泽 1445（同带 30、同 lStep 379、Δh 4.5°）—— B 路色相重排待解，本闸只锁不新增。
Color.ZONE_HUE_PASSPORT = {
    { 947, "艾泽拉斯", 81.5, 0.385, 0.339, 75, "黄绿", 339, 2.4, "parent", "derive@2026-12-05" },
    { 1411, "杜隆塔尔", 35.1, 0.431, 0.386, 30, "橙黄", 386, 0.1, "atlas", "atlas@2026-12-05" },
    { 1412, "莫高雷", 43.3, 0.494, 0.41, 30, "橙黄", 410, 0.7, "atlas", "atlas@2026-12-05" },
    { 1413, "贫瘠之地", 47, 0.298, 0.395, 45, "黄", 395, 1.7, "game", "10000@2026-11-08" },
    { 1414, "卡利姆多", 65.3, 0.443, 0.316, 60, "黄", 316, 3.9, "parent", "derive@2026-12-05" },
    { 1415, "东部王国", 111.2, 0.34, 0.36, 105, "绿", 360, 0.3, "parent", "derive@2026-12-05" },
    { 1417, "阿拉希高地", 89.2, 0.631, 0.299, 75, "黄绿", 299, 0.8, "game", "10000@2026-11-08" },
    { 1420, "提瑞斯法林地", 22.1, 0.296, 0.235, 15, "橙黄", 235, 3.3, "game", "10000@2026-11-08" },
    { 1421, "银松森林", 84.7, 0.394, 0.141, 75, "黄绿", 141, 0.8, "game", "10000@2026-11-08" },
    { 1424, "希尔斯布莱德丘陵", 83.9, 0.778, 0.201, 75, "黄绿", 201, 0.8, "game", "10000@2026-11-08" },
    { 1426, "丹莫罗", 187.8, 0.468, 0.707, 180, "青", 707, 17.1, "game", "10000@2026-11-08" },
    { 1429, "艾尔文森林", 59.4, 0.861, 0.186, 45, "黄", 186, 2, "game", "10000@2026-11-08" },
    { 1436, "西部荒野", 61.4, 0.737, 0.364, 60, "黄", 364, 2, "game", "10000@2026-11-08" },
    { 1438, "泰达希尔", 42.6, 0.408, 0.373, 30, "橙黄", 373, 0.1, "atlas", "atlas@2026-12-05" },
    { 1439, "黑海岸", 42.5, 0.447, 0.379, 30, "橙黄", 379, 0.1, "atlas", "atlas@2026-12-05" },
    { 1440, "灰谷", 149.4, 0.539, 0.256, 135, "青绿", 256, 1, "game", "10000@2026-11-08" },
    { 1441, "千针石林(含闪光平原)", 25.4, 0.39, 0.403, 15, "橙黄", 403, 3.3, "game", "10000@2026-11-08" },
    { 1442, "石爪山脉", 32.8, 0.575, 0.369, 30, "橙黄", 369, 2.3, "atlas", "atlas@2026-12-05" },
    { 1443, "凄凉之地", 39.8, 0.319, 0.418, 30, "橙黄", 418, 0.4, "atlas", "atlas@2026-12-05" },
    { 1444, "菲拉斯", 111.5, 0.418, 0.18, 105, "绿", 180, 0.3, "game", "10000@2026-11-08" },
    { 1445, "尘泥沼泽", 38, 0.435, 0.379, 30, "橙黄", 379, 1.4, "atlas", "atlas@2026-12-05" },
    { 1446, "塔纳利斯", 12.3, 0.322, 0.42, 0, "红", 420, 6.4, "game", "10000@2026-11-08" },
    { 1447, "艾萨拉", 35.2, 0.43, 0.366, 30, "橙黄", 366, 0.1, "atlas", "atlas@2026-12-05" },
    { 1448, "费伍德森林", 39.4, 0.537, 0.36, 30, "橙黄", 360, 0.4, "atlas", "atlas@2026-12-05" },
    { 1449, "安戈洛环形山", 45.3, 0.57, 0.322, 45, "黄", 322, 1.7, "atlas", "atlas@2026-12-05" },
    { 1450, "月光林地", 51.4, 0.358, 0.345, 45, "黄", 345, 3.2, "atlas", "atlas@2026-12-05" },
    { 1453, "暴风城", 159.5, 0.289, 0.235, 150, "青绿", 235, 3.6, "game", "10000@2026-11-08" },
    { 1454, "奥格瑞玛", 18.7, 0.868, 0.31, 15, "橙黄", 310, 3.4, "game", "10000@2026-11-08" },
    { 1455, "铁炉堡", 167.6, 0.349, 0.568, 165, "青", 568, 8.1, "game", "10000@2026-11-08" },
    { 1456, "雷霆崖", 54.6, 0.424, 0.373, 45, "黄", 373, 3.2, "game", "10000@2026-11-08" },
    { 1457, "达纳苏斯", 150.4, 0.33, 0.266, 150, "青绿", 266, 1, "game", "10000@2026-11-08" },
    { 1458, "幽暗城", 204.9, 0.33, 0.22, 195, "蓝", 220, 17.1, "game", "10000@2026-11-08" },
    { 2482, "海加尔山", 88.4, 0.476, 0.279, 75, "黄绿", 279, 0.8, "game", "10000@2026-11-08" },
    { 2521, "泽风岛", 331.8, 0.139, 0.408, 330, "粉红", 408, 40.5, "game", "10000@2026-11-08" },
    { 2548, "河林", 137.6, 0.305, 0.269, 135, "青绿", 269, 11.8, "game", "10000@2026-11-08" },
    { 2652, "辛德拉", 155.9, 0.151, 0.372, 150, "青绿", 372, 3.6, "game", "10000@2026-11-08" },
}

--- 一档阶梯的最终颜色：先按 L* 重定位（色相家族不变），拿不到就退回旧的固定乘数。
local function surfaceColor(t, key, step)
    local srcKey = SURFACE_HUE[key]
    local src = t[srcKey or "edge"] or t.neutral
    local r, g, b = src.r, src.g, src.b
    if not srcKey then
        r, g, b = 1 - (r or 0), 1 - (g or 0), 1 - (b or 0)
    end
    local pr, pg, pb = place(r, g, b, step)
    if not pr then
        local mul = SURFACE_MUL_LEGACY[key]
        return r * mul, g * mul, b * mul
    end
    return pr, pg, pb
end

--- 算出这一套主题的阶梯（每次刷新只算一遍，GetSurface 是 O(1) 读表）；levels / cr 无工具函数时为 nil，正好给 /mui colors 当证据。
local function computeSurface(t)
    local s = { keys = { unpack(SURFACE_KEYS) },
                steps = SURFACE_STEPS, levels = {}, cr = {} }

    for i = 1, #SURFACE_KEYS do
        local key = SURFACE_KEYS[i]
        local r, g, b = surfaceColor(t, key, s.steps[key])
        s[key] = { r = clamp01(r) or 0, g = clamp01(g) or 0, b = clamp01(b) or 0 }
    end

    for i = 1, #SURFACE_KEYS do
        local key = SURFACE_KEYS[i]
        s.levels[key] = lightnessOf(s[key])
    end
    s.cr.panelLost = contrastOf(s.panel, s.lost)
    -- **只是记账，不进闸门**：hover 只比 panel 高几个 L*，CR≈1.07 天然低于 CR_STEP_MIN 1.4；加进 CONTRACT_ROWS 去"修红"等于推高悬停亮度，正文对比度先撑不住。
    s.cr.panelHover = contrastOf(s.panel, s.hover)
    s.cr.lostWeave = contrastOf(s.lost, s.weave)
    s.cr.lostFill = contrastOf(s.lost, s.fill)
    s.cr.panelFill = contrastOf(s.panel, s.fill)

    return s
end

-- ------------------------------------------------------------------ 对比度契约
-- 旧的 1.4 只是 `/mui colors` 的**记账线**，配色本身从不看它：账本只算不透明 RGB 两两比，没算
-- 「压在游戏世界上」那一层（2026-11-15 塔纳利斯离线复算：血条 1.27、正文 2.13 而账本全绿）。
-- 现在它把对比度变成**控制值**：低于线才自动纠偏，达标一个字节不动（河林与多数地图观感不变）。
-- minContrast = 玩家可调的「血条填充 ↔ 背景」最小 CR；阶梯相邻档 / 正文 / 边框按用途固定，不跟着它滑。
local CR_MAX         = 3.0    -- 上限：再高会超出高饱和色相的可达亮度（AtLightness out-of-gamut）
local CR_STEP_MIN    = 1.4    -- 阶梯相邻档（panelHover 是设计上的例外，见 computeSurface）；也是出厂默认
local CR_BARENV      = 1.5    -- fill↔世界环境的撞色线：低于它才触发补色回避
local CR_TEXT        = 4.5    -- 正文↔实际合成底板（WCAG AA 正文）
local CR_TEXT_LOST   = 3.0    -- 正文↔凹槽（lost）稍宽，凹槽不是主阅读面
local CR_EDGE        = 3.0    -- 边框↔底板（1px 发丝线）
local CR_PLATE_ALPHA = 0.35   -- 最透的常见底板（聊天 / 输入区）；按最坏情况算文字
local CR_L_LO, CR_L_HI = 2, 96

-- 批次 1（PLAN-BEAUTY-UPGRADE 2026-12-05）新增的三组控制值。只动参数，不动语言：
local HOVER_DELTA_MIN  = 6    -- hover↔panel **合成后**通道平均差下限（/255，§10「最低可读标准」：低于它悬停不可感知）
local EDGE_ALPHA_LIFT_FROM = 0.55 -- 提案 a 起点：结构线（edge）的常态有效 alpha 口径（记账用）
local EDGE_ALPHA_LIFT_TO   = 0.75 -- 提案 a 第二步：L* 纠偏仍够不到 CR_EDGE 时，边框 alpha 允许抬到这一档
local HUD_PLATE_ALPHA  = 0.92 -- HUD 面档（阶梯既有值，各调用点 bgAlpha=0.92）：提案 b 的起点
local HUD_BORROW_ALPHA = 0.96 -- 提案 b：HUD 面正文 CR < 4.5 的地图允许向上借这一档（阶梯**不新增值**）

-- 注：批次 1 原列的「textFill 按底板面选 bright/neutral」**未落地**（2026-12-05 总控复核撤下）：
-- `textFill` 过去只是账本行，没有任何控件把 neutral 文字压在条填充上（血量数字是 `PercentColor`、
-- 姓名板百分比是 white），实现出来的逐面选择没有消费方；而正文 neutral 已由 enforceContrast ②
-- 对最透底板（0.35）与凹槽都纠到 4.5，逐面再选是重复。真要按面板做逐面文字色，需要补 "panel"
-- 面并逐个调用点接线，属视觉批次，等作者看实物再定。

--- 玩家可调的最小对比控制值：DB 缺项 / 出界就回**出厂默认**（唯一真相在 `Core.lua` 的 `DEFAULTS.theme.minContrast`，1.4 是区间下界），绝不把 nil 传进算术。
function Color:MinContrast()
    local db = ns.DB and ns:DB()
    local v = db and db.theme and db.theme.minContrast
    if type(v) == "number" and v >= CR_STEP_MIN and v <= CR_MAX then return v end
    local d = ns.DEFAULTS and ns.DEFAULTS.theme and ns.DEFAULTS.theme.minContrast
    if type(d) == "number" and d >= CR_STEP_MIN and d <= CR_MAX then return d end
    return CR_STEP_MIN
end

--- 当前区域的环境色（游戏世界的平均色）：RGB + 色相。拿不到回 nil、纠偏整层跳过 —— 宁可沿用旧观感，也不拿猜出来的世界色改全屏。mapID 已过 Secrets.Number；h/s/l 来自我们的数据表，不是机密值。
function Color:Environment()
    if not (LMC and type(LMC.HSLToRGB) == "function") then return nil end
    local _, _, _, h, s, l = self:GetZoneInfo()
    if type(h) ~= "number" or type(s) ~= "number" or type(l) ~= "number" then return nil end
    local ok, r, g, b = pcall(LMC.HSLToRGB, h, s, l)
    if not ok or type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
    -- s / l 随行：solveCR 缓存键（批次 1 第 3 项）要 env 三元组，h/s/l 都来自我们的数据表，不是机密值。
    return { r = clamp01(r) or 0, g = clamp01(g) or 0, b = clamp01(b) or 0, h = h, s = s, l = l }
end

local function atL(c, L)
    local r, g, b = optionalLMC("AtLightness", c.r, c.g, c.b, L)
    if not (r and g and b) then return nil end
    return { r = clamp01(r) or 0, g = clamp01(g) or 0, b = clamp01(b) or 0 }
end

local function crOf(a, b)
    local v = contrastOf(a, b)
    return type(v) == "number" and v or 1
end

--- CIE L* -> 相对亮度 Y（RGBToXYZ 的 Y 就是 WCAG 要的那个）。
local function lumY(c)
    local L = lightnessOf(c)    -- RGBToLab 返回 L,a,b；这里只取第一个
    if type(L) ~= "number" then return nil end
    if L > 8 then return ((L + 16) / 116) ^ 3 end
    return L / 903.3
end

local function lFromY(Y)
    if Y <= 0 then return 0 end
    if Y > 0.008856 then return 116 * (Y ^ (1 / 3)) - 16 end
    return 903.3 * Y
end

--- WCAG CR=(Y亮+0.05)/(Y暗+0.05) 的反解：要让一档颜色对 against 至少 k 该落在哪个 L*；bright 放亮侧。
local function requiredL(against, k, bright)
    local y2 = lumY(against)
    if not y2 then return nil end
    local y1 = bright and (k * (y2 + 0.05) - 0.05) or ((y2 + 0.05) / k - 0.05)
    if y1 < 0 or y1 > 1 then return nil end
    return lFromY(y1)
end

--- 从解析解出发，沿 L* 轴逐档找第一个**同时**满足所有 tests 的落点：AtLightness 在高饱和色相上会 out-of-gamut，解析解那个 L* 未必落得上去。
local function solveCR(c, tests, bright, loL, hiL)
    local start
    for i = 1, #tests do
        local L = requiredL(tests[i].against, tests[i].min, bright)
        if L then
            if start == nil then start = L
            elseif bright then start = math.max(start, L)
            else start = math.min(start, L) end
        end
    end
    if not start then return nil end
    local dir = bright and 1 or -1
    local L = math.max(loL, math.min(hiL, start))
    for _ = 1, 60 do
        local out = atL(c, L)
        if not out then return nil end
        local pass = true
        for i = 1, #tests do
            if crOf(out, tests[i].against) < tests[i].min then
                pass = false
                break
            end
        end
        if pass then return out, L end
        L = L + dir
        if L < loL or L > hiL then break end
    end
    return nil
end

-- ------------------------------------------------------------------ solveCR 结果缓存（批次 1 第 3 项）
-- enforceContrast 一次刷新要对多组约束跑 solveCR（每组最多 60 迭代），而刷新在换图往返、
-- 设置面板的区域预览里会以同一组输入反复发生。缓存键 = 组名 + env 三元组（h/s/l）+ minCR
-- + **实际参与解算的每个数字**（基准色与各 against 色按 3 位小数取整）——env 或主题任何一个
-- 变了键就变，天然取不到错龄结果；换图（env 键变化）整表清空 + 容量上限兜底，不会无限增长。
local solveCache = {}
local solveCacheOrder = {}
local SOLVE_CACHE_MAX = 128
local solveStats = { hits = 0, misses = 0, evictions = 0, mapClears = 0, entries = 0 }

local function roundKey(v)
    if type(v) ~= "number" or v ~= v then return "nil" end
    return string.format("%.3f", v)
end

local function solveCacheKey(tag, c, tests, bright, loL, hiL, env, minCR)
    local parts = { tag, bright and "b" or "d",
                    roundKey(loL), roundKey(hiL),
                    roundKey(env and env.h), roundKey(env and env.s), roundKey(env and env.l),
                    roundKey(minCR),
                    roundKey(c.r), roundKey(c.g), roundKey(c.b) }
    for i = 1, #tests do
        local tst = tests[i]
        parts[#parts + 1] = roundKey(tst.against.r) .. "," .. roundKey(tst.against.g) .. ","
            .. roundKey(tst.against.b) .. ":" .. tostring(tst.min)
    end
    return table.concat(parts, "|")
end

--- 带缓存的 solveCR：结果与 solveCR 完全一致（含失败回 nil 的负缓存，失败也不反复重算）。
-- tag / env / minCR 只用于建键。键里带全部实参指纹，所以**没有时机性失效需求**——
-- 换图清空与容量上限只是为了控内存，不是正确性手段。
local function cachedSolve(tag, c, tests, bright, loL, hiL, env, minCR)
    local key = solveCacheKey(tag, c, tests, bright, loL, hiL, env, minCR)
    local hit = solveCache[key]
    if hit then
        solveStats.hits = solveStats.hits + 1
        if hit.miss then return nil end
        return { r = hit.r, g = hit.g, b = hit.b }, hit.l
    end
    solveStats.misses = solveStats.misses + 1
    local out, L = solveCR(c, tests, bright, loL, hiL)
    solveCache[key] = out and { r = out.r, g = out.g, b = out.b, l = L } or { miss = true }
    solveCacheOrder[#solveCacheOrder + 1] = key
    solveStats.entries = #solveCacheOrder
    if #solveCacheOrder > SOLVE_CACHE_MAX then
        -- 容量兜底：整表清空。键带全指纹，重建只是几轮解算的成本，永远不会取到错龄结果。
        solveStats.evictions = solveStats.evictions + 1
        solveCache = {}
        solveCacheOrder = {}
        solveStats.entries = 0
    end
    return out, L
end

--- 批次 1 探针 / 诊断读数：solveCR 缓存账（表本体，只读约定，别在外面改它）。
function Color:SolveCacheStats()
    return solveStats
end

--- fg 以 alpha 叠在 bg 上：底板是半透明的，只有把游戏世界合成进来才是玩家看到的颜色。
local function composite(fg, alpha, bg)
    return { r = fg.r * alpha + bg.r * (1 - alpha),
             g = fg.g * alpha + bg.g * (1 - alpha),
             b = fg.b * alpha + bg.b * (1 - alpha) }
end

--- 两色的通道平均差（0..255 口径）：悬停 / 禁用「看得出看不出」的实际判据（§10 Δ≥6/255）。
-- CR 在两色几乎重合时天然趋近 1、分辨不了 4/255 和 8/255 的差别，可感知性只能用线性差量。
local function diff255(a, b)
    return (math.abs(a.r - b.r) + math.abs(a.g - b.g) + math.abs(a.b - b.b)) / 3 * 255
end

--- 补色回避：色相转到环境补色侧，L* 与饱和度不动。招牌「反色血条」本就该是环境补色；edge 的 RGB 反相在土黄系环境里会绕回暖棕、正好撞色（塔纳利斯 fill 36° vs env 36°）。
local function complementHue(c, envH)
    if not (LMC and type(LMC.RGBToHSL) == "function" and type(LMC.HSLToRGB) == "function") then return nil end
    local ok, _, s, l = pcall(LMC.RGBToHSL, c.r, c.g, c.b)
    if not ok or type(s) ~= "number" or type(l) ~= "number" then return nil end
    local srcL = lightnessOf(c)
    local ok2, r, g, b = pcall(LMC.HSLToRGB, (envH + 180) % 360, s, l)
    if not ok2 or type(r) ~= "number" or type(g) ~= "number" or type(b) ~= "number" then return nil end
    return atL({ r = r, g = g, b = b }, type(srcL) == "number" and srcL or SURFACE_STEPS.fill)
end

--- 逐组判定行：key / 中文标签 / 各自的线。判定与数值全在这一层算，Core 的 /mui colors 只负责打印与落盘。
local CONTRACT_ROWS = {
    { key = "panelLost",  label = "面板↔空槽", min = CR_STEP_MIN },
    { key = "lostWeave",  label = "空槽↔织纹", min = CR_STEP_MIN },
    { key = "lostFill",   label = "血↔掉血",   min = CR_STEP_MIN },
    -- 这一行的线就是玩家的最小对比控制值（只对被纠偏过的区域生效）。
    { key = "fillEnv",    label = "血↔背景",   min = "dynamic" },
    { key = "textPlate",  label = "正文↔底板", min = CR_TEXT },
    { key = "textLost",   label = "正文↔凹槽", min = CR_TEXT_LOST },
    { key = "edgePanel",  label = "边框↔底板", min = CR_EDGE },
    -- hover 只比 panel 高几个 L*（CR≈1.07），CR 上刻意贴近、不进闸门；但**合成差**已进纠偏（批次 1
    -- 第 1 项：低于 Δ6/255 就沿 L* 推亮 hover），CR 行只负责把「刻意贴近」这件事继续如实记账。
    { key = "panelHover", label = "悬停↔常态", min = nil, note = "刻意贴近，豁免；合成差按 Δ≥6/255 纠偏" },
    -- 禁用档是棘轮约束（批次 1 第 1 项）：基线 = computeSurface 刚算完时的合成差，低于基线才修、
    -- 且**只许压暗**（提亮会让禁用读成"可用"）。CR 行同样只记账。
    { key = "panelDisabled", label = "禁用↔常态", min = nil, note = "棘轮：只许压暗（不许提亮）" },
    -- 纠偏把 fill 抬亮后，压在填充上的血量数字会变糊：全局 neutral 不可能同时适配「暗底板」和「亮血条」，
    -- 所以这一组只如实报数、不判红绿（团队 / 首领框的名字与数值另有黑描边，Groups.lua:271）。
    { key = "textFill",  label = "文字↔血条", min = nil, note = "权衡项：调低控制值可改善" },
}

--- 让整本主题过线，只在低于线时动手。@param s computeSurface 结果；t theme 表（就地改，必须是副本不是 FALLBACK 常量）；env 环境色
local function enforceContrast(s, t, env, minCR)
    local adj = { applied = false, minContrast = minCR, fillHue = false, barFixed = false,
                  hoverFixed = false, hoverUnfixed = false,
                  disabledFixed = false, disabledUnfixed = false,
                  edgeAlphaLifted = false, hudBorrowed = false }
    -- 玩家真正看到的那块窗底：0.96（常规窗底档）× Widget 的通透系数后再合成世界色（河林 ≈0.576）。
    local windowPlate = env and composite(s.panel, 0.96 * (Color.SURFACE_FILL.panel or 1), env) or nil
    -- 禁用档棘轮的**基线**（批次 1 第 1 项）：必须在下面任何纠偏动手之前取——它就是
    -- 「现行灰阶口径」的现状水平（disabled 与 panel 同底板系数合成后的通道平均差 /255）。
    local disabledBaseline = windowPlate
        and diff255(composite(s.disabled, 0.96 * (Color.SURFACE_FILL.panel or 1), env), windowPlate)
        or nil

    -- 老 vendored 副本没有 1.2.0 工具函数：整层静默跳过，回到升级前观感（同 surfaceColor 的降级）。
    local toolsReady = LMC
        and type(LMC.ContrastRatio) == "function"
        and type(LMC.AtLightness) == "function"
        and type(LMC.RGBToLab) == "function"

    if toolsReady and env then
        -- ① 血条：**触发式**。只有填充与世界撞色（CR < CR_BARENV）才修，河林 1.55 整支不进、一个字节不动。
        --    修时先补色回避再亮度兜底：fill 对 env 过玩家控制值、对 lost 过阶梯线，loL 卡在 weave 之上保住
        --    panel<hover<lost<weave<fill；够不到那个 L* 就退回 CR_BARENV 再解。
        local fill = s.fill
        if crOf(fill, env) < CR_BARENV then
            local comp = complementHue(fill, env.h or 0)
            if comp then
                fill = comp
                adj.fillHue = true
            end
            local loL = SURFACE_STEPS.weave + 2
            local bar = cachedSolve("fill", fill, {
                { against = env,   min = minCR },
                { against = s.lost, min = CR_STEP_MIN },
            }, true, loL, CR_L_HI, env, minCR)
            if not bar then
                bar = cachedSolve("fillLoose", fill, {
                    { against = env,   min = CR_BARENV },
                    { against = s.lost, min = CR_STEP_MIN },
                }, true, loL, CR_L_HI, env, minCR)
            end
            if bar then
                adj.fillFrom = lightnessOf(s.fill)
                s.fill = bar
                adj.fillTo = lightnessOf(s.fill)
                adj.barFixed = true
                adj.applied = true
            end
        end

        -- ② 正文：亮环境里引擎把 neutral 压暗（neutralL = 1 - envL），半透明底板却被亮世界抬亮，两边相向
        --    而行 —— 塔纳利斯 2.13 的成因。按**合成后**底板明暗决定推亮/推暗，凹槽一并进约束。
        local plate = composite(s.panel, CR_PLATE_ALPHA, env)
        local neu = { r = t.neutral.r, g = t.neutral.g, b = t.neutral.b }
        if crOf(neu, plate) < CR_TEXT or crOf(neu, s.lost) < CR_TEXT_LOST then
            local plateL = lightnessOf(plate)
            local bright = type(plateL) ~= "number" or plateL < 50
            local txt = cachedSolve("text", neu, {
                { against = plate,  min = CR_TEXT },
                { against = s.lost, min = CR_TEXT_LOST },
            }, bright, CR_L_LO, CR_L_HI, env, minCR)
            if txt then
                adj.textFrom = lightnessOf(neu)
                t.neutral.r, t.neutral.g, t.neutral.b = txt.r, txt.g, txt.b
                adj.textTo = lightnessOf(t.neutral)
                adj.applied = true
            end
        end
        -- **注意顺序**：computeSurface 已用旧 neutral 算过 lost / weave，这里只改文字色、不重算凹槽底色。

        -- ②b HUD 借档（提案 b，批次 1 第 4 项）：0.92 的 HUD 面（追踪框 / 背包 / 名牌底）比常规窗底
        --    更透一档，强光地图上正文会先在这里失守。按**纠偏后**的 neutral 对 HUD 合成板判：
        --    CR < 4.5 → 记 hudBorrowed，消费侧（Widget:Refresh 的 bgAlpha 收口）把 0.92 向上借到 0.96。
        --    阶梯表不新增值，借的是相邻既有档。
        local hudPlate = composite(s.panel, HUD_PLATE_ALPHA * (Color.SURFACE_FILL.panel or 1), env)
        adj.hudBorrowed = crOf(t.neutral, hudPlate) < CR_TEXT

        -- ④ 边框：账本以前拿 edge 比**不透明 panel**（全绿），忽略了窗底半透明、世界会透上来；换合成板后河林
        --    仍达标（零改动），但塔纳利斯 2.75、灰谷 2.61 等暖色地图连"画到全不透明"都过不了 3.0。**按最实
        --    可达成色判**（alpha=1），只在颜色扛不住时推 edge 的 L*（保色相/饱和），不动河林默认。
        local edge = { r = t.edge.r, g = t.edge.g, b = t.edge.b }
        if windowPlate and crOf(edge, windowPlate) < CR_EDGE then
            local plateL = lightnessOf(windowPlate) or 50
            local bright = (lightnessOf(edge) or 0) > plateL
            local fixed = cachedSolve("edge", edge, { { against = windowPlate, min = CR_EDGE } },
                                      bright, CR_L_LO, CR_L_HI, env, minCR)
            if fixed then
                adj.edgeFrom = lightnessOf(edge)
                t.edge.r, t.edge.g, t.edge.b = fixed.r, fixed.g, fixed.b
                if t.primary then
                    t.primary.r, t.primary.g, t.primary.b = fixed.r, fixed.g, fixed.b
                end
                adj.edgeTo = lightnessOf(t.edge)
                adj.applied = true
                -- 提案 a 第二步（批次 1 第 4 项）：L* 已抬到头、对合成窗底仍够不到 CR_EDGE
                -- （高饱和色相 out-of-gamut 的暖色地图），颜色杠杆用尽 → 允许消费侧把结构线
                -- alpha 抬一步（0.55→0.75 口径，Color:EdgeAlphaLift）。
                adj.edgeAlphaLifted = crOf(fixed, windowPlate) < CR_EDGE
            else
                -- L* 整个可达区间都解不出 3.0：alpha 是唯一剩下的杠杆，同样进第二步。
                adj.edgeAlphaLifted = true
            end
        end

        -- ⑤ 悬停可感知性（批次 1 第 1 项，§10「最低可读标准」）：悬停板与常态板各自按真实通透系数
        --    （0.96 窗底 × SURFACE_FILL）合成世界色，通道平均差 < Δ6/255 = 悬停等于不存在。
        --    修法：沿 L* 轴逐档推亮 hover，天花板卡在 lost 之下（panel<hover<lost 阶梯不许破）；
        --    到顶还差就如实记账不硬抬（§10-e 的逐图上探是后续批次的事）。
        local hoverFill = 0.96 * (Color.SURFACE_FILL.hover or 0.55)
        if windowPlate and diff255(composite(s.hover, hoverFill, env), windowPlate) < HOVER_DELTA_MIN then
            local hover = s.hover
            local stepL = lightnessOf(hover) or SURFACE_STEPS.hover
            local hiL = SURFACE_STEPS.lost - 2
            while stepL < hiL do
                stepL = stepL + 1
                local c = atL(hover, stepL)
                if not c then break end
                if diff255(composite(c, hoverFill, env), windowPlate) >= HOVER_DELTA_MIN then
                    adj.hoverFrom = lightnessOf(hover)
                    s.hover = c
                    adj.hoverTo = lightnessOf(s.hover)
                    adj.hoverFixed = true
                    adj.applied = true
                    if s.levels then s.levels.hover = adj.hoverTo end
                    break
                end
            end
            if not adj.hoverFixed then adj.hoverUnfixed = true end
        end

        -- ⑥ 禁用档棘轮（批次 1 第 1 项）：基线在函数开头（任何纠偏动手前）取好。低于基线才修，
        --    且**只许沿 L* 轴向下压暗**（提亮会让禁用控件读成"可用"，是禁止方向）；压到 L* 下限
        --    还差就保持原样。本批其它组都不动 disabled / panel，所以这是一个防回归的棘轮闸
        --    （谁以后在这些组里改了 panel / disabled，这里就兜住），不是常态纠偏路径。
        local disabledFill = 0.96 * (Color.SURFACE_FILL.panel or 1)
        adj.disabledBaseline = disabledBaseline
        local disabledNow = diff255(composite(s.disabled, disabledFill, env), windowPlate)
        if disabledBaseline and disabledNow < disabledBaseline - 0.5 then
            local dis = s.disabled
            local stepL = lightnessOf(dis) or SURFACE_STEPS.disabled
            while stepL - 1 >= CR_L_LO do
                stepL = stepL - 1
                local c = atL(dis, stepL)
                if not c then break end
                if diff255(composite(c, disabledFill, env), windowPlate) >= disabledBaseline - 0.5 then
                    adj.disabledFrom = lightnessOf(dis)
                    s.disabled = c
                    adj.disabledTo = lightnessOf(s.disabled)
                    adj.disabledFixed = true
                    adj.applied = true
                    if s.levels then s.levels.disabled = adj.disabledTo end
                    break
                end
            end
            if not adj.disabledFixed then adj.disabledUnfixed = true end
        end
    end

    -- 账本：改成"玩家看到的那一块"（半透明窗底合成世界后再判），并补上环境相关的几组。
    s.cr.panelLost  = contrastOf(s.panel, s.lost)
    s.cr.lostWeave  = contrastOf(s.lost, s.weave)
    s.cr.lostFill   = contrastOf(s.lost, s.fill)
    s.cr.panelFill  = contrastOf(s.panel, s.fill)
    s.cr.panelHover = contrastOf(s.panel, s.hover)
    s.cr.panelDisabled = contrastOf(s.disabled, s.panel)
    s.cr.fillEnv    = env and contrastOf(s.fill, env) or nil
    s.cr.textPlate  = env and contrastOf(t.neutral, composite(s.panel, CR_PLATE_ALPHA, env)) or nil
    s.cr.textLost   = contrastOf(t.neutral, s.lost)
    s.cr.textFill   = contrastOf(t.neutral, s.fill)
    -- 注：批次 1 原列的「textFill 按底板面选 bright/neutral」未落地（2026-12-05 复核撤下）——
    -- 没有控件把 neutral 文字压在条填充上，逐面选择没有消费方；正文 neutral 已由 ② 纠到 4.5。
    -- 详见文件头常量处的说明。
    -- 边框↔底板：半透明窗底合成世界后再判，和不透明 RGB 两两比不是一回事。
    s.cr.edgePanel  = windowPlate and contrastOf(t.edge, windowPlate) or contrastOf(t.edge, s.panel)
    if s.levels then s.levels.fill = lightnessOf(s.fill) end

    -- 合成差诊断读数（批次 1 第 1 项）：纠偏**之后**的 hover / disabled 对常态板的通道平均差，
    -- /mui colors 与探针都读这两个数判「悬停看得出 / 禁用没被提亮」。
    local hoverFillF = 0.96 * (Color.SURFACE_FILL.hover or 0.55)
    s.hoverDelta255 = (env and windowPlate)
        and diff255(composite(s.hover, hoverFillF, env), windowPlate) or nil
    s.disabledDelta255 = (env and windowPlate)
        and diff255(composite(s.disabled, 0.96 * (Color.SURFACE_FILL.panel or 1), env), windowPlate)
        or nil

    s.minContrast = minCR
    s.environment = env and { r = env.r, g = env.g, b = env.b, h = env.h } or nil
    s.toolsReady  = toolsReady and true or false
    s.adjust      = adj

    s.rows = {}
    for i = 1, #CONTRACT_ROWS do
        local def = CONTRACT_ROWS[i]
        -- 血↔背景：没触发纠偏的按撞色线 1.5 判（河林 1.55 天然过线），被修过的按玩家控制值判（分母跟着下拉变）。
        local limit, note = def.min, def.note
        if def.min == "dynamic" then
            limit = adj.barFixed and minCR or CR_BARENV
            note = adj.barFixed and (string.format("控制值 %.1f", minCR)) or "撞色线"
        end
        local cr = s.cr[def.key]
        s.rows[i] = {
            key = def.key, label = def.label, cr = cr, min = limit,
            ok = limit ~= nil and type(cr) == "number" and cr >= limit or false,
            note = note,
        }
    end
    s.crMin = {}
    for i = 1, #s.rows do
        if s.rows[i].min then s.crMin[s.rows[i].key] = s.rows[i].min end
    end
    return s
end

--- FALLBACK 是模块级常量表：engine-off 时 theme 直接指它，纠偏写 neutral 就会污染常量，下次 Refresh 拿到被改过的颜色。
local function copyTheme(src)
    local out = {}
    for k, v in pairs(src) do
        if type(v) == "table" then
            out[k] = { r = v.r, g = v.g, b = v.b, a = v.a }
        else
            out[k] = v
        end
    end
    return out
end

function Color:HasMonetColor()
    return LMC ~= nil
end

function Color:SetSource(useMonet)
    useMonetColor = useMonet ~= false
    self:Refresh()
end

function Color:GetSource()
    if LMC and useMonetColor then
        return "monet", LMC:GetActiveProfile()
    end
    return "fallback"
end

--- Current zone environment info, for /mui status diagnostics and the config panel's zone preview; nil when the engine is absent.
-- `mapID` 过一道 `Secrets.Number`：本客户端有 Map 类受限窗口，而这个 ID 之后一定要进 `%d` / 表索引 —— 读不出就当"没有区域"整段跳过，比拿机密值格式化后被客户端拦下来好；`name` 来自我们的数据表，不过守卫。
-- @return mapID|nil, zoneName|nil, source|nil, h, s, l
function Color:GetZoneInfo()
    if not LMC or type(LMC.GetMapEnv) ~= "function" then return nil end

    local mapID
    if type(_G.C_Map) == "table" and _G.C_Map.GetBestMapForUnit then
        local ok, id = pcall(_G.C_Map.GetBestMapForUnit, "player")
        if ok then mapID = Secrets.Number(id) end
    end

    local h, s, l, name, source = LMC:GetMapEnv(mapID)
    return mapID, name, source, h, s, l
end

--- 换图失效（批次 1 第 3 项）：env 键（h/s/l）变了就整表清空。缓存键本身带全指纹、不依赖
--- 这一步保正确性，这里只是把内存账跟着换图时点收掉。
local lastEnvKey
local function resetSolveCacheOnEnvChange(env)
    local key = env and string.format("%.3f|%.3f|%.3f", env.h, env.s or 0, env.l or 0) or "noenv"
    if key ~= lastEnvKey then
        if lastEnvKey ~= nil then solveStats.mapClears = solveStats.mapClears + 1 end
        solveCache = {}
        solveCacheOrder = {}
        solveStats.entries = 0
        lastEnvKey = key
    end
end

--- Recompute the cached theme (called at login and on every zone change).
function Color:Refresh()
    local db = ns.DB and ns:DB()
    if db and db.theme and db.theme.useMonetColor ~= nil then
        useMonetColor = db.theme.useMonetColor
    end
    local env = self:Environment()
    resetSolveCacheOnEnvChange(env)
    local minCR = self:MinContrast()

    if not (LMC and useMonetColor) then
        theme = copyTheme(FALLBACK)
        surface = enforceContrast(computeSurface(theme), theme, env, minCR)
        return theme
    end

    local er, eg, eb, ea = LMC:GetCurrentEdgeColor()
    local ar, ag, ab, aa = LMC:GetCurrentAmbientTint()
    local hr, hg, hb = LMC:GetCurrentHighlightWash()
    local nr, ng, nb = LMC:GetCurrentNeutral()

    theme = {
        edge      = { r = er or FALLBACK.edge.r, g = eg or FALLBACK.edge.g, b = eb or FALLBACK.edge.b, a = ea or FALLBACK.edge.a },
        ambient   = { r = ar or FALLBACK.ambient.r, g = ag or FALLBACK.ambient.g, b = ab or FALLBACK.ambient.b, a = aa or FALLBACK.ambient.a },
        highlight = { r = hr or FALLBACK.highlight.r, g = hg or FALLBACK.highlight.g, b = hb or FALLBACK.highlight.b, a = FALLBACK.highlight.a },
        neutral   = { r = nr or FALLBACK.neutral.r, g = ng or FALLBACK.neutral.g, b = nb or FALLBACK.neutral.b, a = FALLBACK.neutral.a },

        health    = FALLBACK.health,
        resource  = FALLBACK.resource,
        danger    = FALLBACK.danger,
        primary   = { r = er or FALLBACK.primary.r, g = eg or FALLBACK.primary.g, b = eb or FALLBACK.primary.b, a = 1 },
    }

    surface = enforceContrast(computeSurface(theme), theme, env, minCR)
    return theme
end

function Color:GetTheme()
    if not theme then
        self:Refresh()
    end
    return theme
end

local function unpackColor(c)
    return c.r, c.g, c.b, c.a
end

function Color:GetEdge()      return unpackColor(self:GetTheme().edge) end
function Color:GetAmbient()   return unpackColor(self:GetTheme().ambient) end
function Color:GetHighlight() return unpackColor(self:GetTheme().highlight) end
function Color:GetNeutral()   return unpackColor(self:GetTheme().neutral) end
function Color:GetHealth()    return unpackColor(self:GetTheme().health) end
function Color:GetResource()  return unpackColor(self:GetTheme().resource) end
function Color:GetDanger()    return unpackColor(self:GetTheme().danger) end
function Color:GetPrimary()   return unpackColor(self:GetTheme().primary) end

--- 亮度阶梯的一层：Color:GetSurface("lost") -> r, g, b。RGB only，不透明度归调用点决定；未知 key 落 panel。
function Color:GetSurface(key)
    if not surface then
        self:Refresh()
    end
    local c = surface[key] or surface.panel
    return c.r, c.g, c.b
end

--- 整本阶梯：每档 L*（levels）、两两对比度（cr）、判定行（rows 自带 min）、控制值（minContrast）与纠偏记录（adjust）。
function Color:Surface()
    if not surface then
        self:Refresh()
    end
    return surface
end

--- 批次 1 第 4 项 a（提案 a）：结构线（edge）alpha 的第二步。L* 纠偏仍够不到 CR_EDGE 时返回
--- EDGE_ALPHA_LIFT_TO / EDGE_ALPHA_LIFT_FROM（0.75/0.55），消费侧（Widget:Refresh 的边框 alpha
--- 收口）拿它乘自己的常态 alpha；常态地图返回 1 —— 一个字节不动。
function Color:EdgeAlphaLift()
    if not surface then
        self:Refresh()
    end
    local adj = surface and surface.adjust
    if adj and adj.edgeAlphaLifted then
        return EDGE_ALPHA_LIFT_TO / EDGE_ALPHA_LIFT_FROM
    end
    return 1
end

--- 批次 1 第 4 项 b（提案 b）：HUD 档 0.92 是否允许向上借 0.96。enforceContrast 按**纠偏后**
--- neutral 对 0.92 HUD 合成板的 CR 判（< 4.5 才借），消费侧是 Widget:Refresh 的 bgAlpha 收口；
--- 阶梯表不新增值，借的是相邻既有档 0.96。
function Color:HudBorrowed()
    if not surface then
        self:Refresh()
    end
    local adj = surface and surface.adjust
    return adj ~= nil and adj.hudBorrowed == true or false
end

--- Generic getter: Color:Get("edge") -> r, g, b, a
function Color:Get(key)
    local entry = self:GetTheme()[key or "edge"] or self:GetTheme().edge
    return unpackColor(entry)
end

-- Only the three signature colours plus the Monet neutral may be spent on chrome: health / resource / danger keep their own UI meaning.
local BORDER_KEYS = { edge = true, ambient = true, highlight = true, neutral = true }

--- Which slot the borders come from: one user setting re-tints every frame at once; a module may still override it per widget with Widget:Theme(..., { borderKey = ... }).  "edge" is the default and the fallback for an unknown value.
function Color:GetBorderKey()
    local db = ns.DB and ns:DB()
    local key = db and db.theme and db.theme.borderKey
    if type(key) == "string" and BORDER_KEYS[key] then return key end
    return "edge"
end

--- The border colour for the current key.  RGB only: every call site picks its own opacity.
function Color:GetBorder()
    local r, g, b = self:Get(self:GetBorderKey())
    return r, g, b
end

function Color:WithAlpha(r, g, b, a, alpha)
    return r, g, b, (a or 1) * (alpha or 1)
end

--- Linear blend between two slots (t = 0 -> from, t = 1 -> to), so a dynamic state can ramp through the Monet palette -- the threat glow goes primary -> danger -> health.
function Color:Blend(from, to, t)
    local a = self:GetTheme()[from] or self:GetTheme().edge
    local b = self:GetTheme()[to] or self:GetTheme().edge
    t = t or 0.5
    return a.r + (b.r - a.r) * t,
           a.g + (b.g - a.g) * t,
           a.b + (b.b - a.b) * t,
           a.a + (b.a - a.a) * t
end

function Color:Hex(r, g, b)
    return ns.Math:RGBToHex(r, g, b)
end

--- Class colour for a class file name ("MAGE", ...); nil when unknown.
function Color:ClassColor(classFile)
    if not classFile then return nil end
    if _G.C_ClassColor and _G.C_ClassColor.GetClassColor then
        local c = _G.C_ClassColor.GetClassColor(classFile)
        if c then return c.r, c.g, c.b end
    end
    local table_ = _G.CUSTOM_CLASS_COLORS or _G.RAID_CLASS_COLORS
    local c = table_ and table_[classFile]
    if c then return c.r, c.g, c.b end
    return nil
end

-- 名字必须带 Unit 前缀（1.60 快照实测：只有 UnitIsGroupLeader / UnitIsGroupAssistant / UnitIsRaidOfficer，没有
-- IsRaidLeader）。三者都是 SecretWhenUnitIdentityRestricted，所以走 Secrets.Bool 不直接真值测试 —— `_G[...]`
-- 动态查名字 api-audit 抓不到，错名的症状是"永不命中、静默返回默认色"。
local ROLE_MARKS = { "UnitIsGroupLeader", "UnitIsGroupAssistant", "UnitIsRaidOfficer" }

--- Vertex colour for role art (Assets/Textures/monet_role_*).  The icons are deliberately GREYSCALE (R==G==B), so
-- this is the only place their hue is decided: leader / assistant get the highlight slot.  The colour marks the
-- ROLE ASSIGNMENT, not the class.  pcall 必须：Forever 客户端 unit token 可能机密，一抛就带崩换肤。
-- Call sites: Groups.UpdateRole (party/raid) and BossFrames.UpdateState.
function Color:RoleTint(unit)
    local marked = false
    if unit then
        for i = 1, #ROLE_MARKS do
            local api = _G[ROLE_MARKS[i]]
            if type(api) == "function" then
                local ok, v = pcall(api, unit)
                -- 真值测试前必须过 Secrets.Bool：受限环境下返回机密布尔，直接 `if v then` 会被拦成 ADDON_ACTION_BLOCKED。
                if ok and Secrets.Bool(v, false) then marked = true break end
            end
        end
    end
    -- RGB only：GetHighlight 是四返回值，透传会让 SetVertexColor 顺手把图标 alpha 改成 0.5 ——
    -- 顶点色 alpha 与 GetAlpha 同一存储，所以截成三个。
    if marked then
        local r, g, b = self:GetHighlight()
        return r, g, b
    end
    return 1, 1, 1
end
