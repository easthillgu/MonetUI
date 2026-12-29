-- Utils/Media.lua — font / texture registry.  Every asset ships inside Assets/.
-- NOTE: the paths are built from ADDON_NAME so the addon folder must stay named "MonetUI".

local ADDON_NAME, ns = ...

local Media = {}
ns.Media = Media

local ASSET = "Interface\\AddOns\\" .. ADDON_NAME .. "\\Assets\\"

Media.asset        = ASSET
Media.fontsDir     = ASSET .. "Fonts\\"
Media.texturesDir  = ASSET .. "Textures\\"

-- 字体双轨制：按**字号**换字体与渲染标志，Media:FontFor / FlagsFor / EffectiveFlags / ShadowFor 是唯一漏斗
-- （字号、字体、描边、阴影必须同源解析，否则小字号塞楷体会发虚、大字号描边会发毛）。
--   ≤13px 点阵苹方（PingFangPixel）+ OUTLINE, MONOCHROME 硬边：楷体小字号 + AA 实机发虚（2026-10-28 判例）；
--        **无授权声明**，只许私有包携带（NOTICE.md 记档），转公开前必须处理。
--   >13px 大字轨（Nowar）：矢量字体抗锯齿才舒展；**不套 OUTLINE/THICKOUTLINE** —— 1px/2px 硬描边在
--        抗锯齿矢量字与非整数 UI 缩放下会发毛、粗糊（2026-12-27 修正）。可读性改走 Andromeda 的做法：
--        FontOutline=false + SetShadowColor(0,0,0,1) + SetShadowOffset(2,-2)，字面保持干净。
--   cooldown 键例外：任何字号都用 super-effective 自己的字体。键与字体一一对应，未知键回落 pixel。
--- 大字轨字体：**有愛銳方 UI GB18030 Condensed Medium**（Nowar，SIL OFL 1.1，见 OFL-Nowar.txt）。
-- 2026-12-11 玩家指定换掉霞鹜文楷。必须随包携带，**不能引用游戏根目录 Fonts\**：
-- 实测 `SetFont("Fonts\\2.ttf")` 在本客户端不报错但拿不到字体（宽度与默认字体一致，GetFileIDFromPath 返回 nil），
-- 只有 Interface\AddOns\ 下的文件才认。这几个数字是 1.60.1 · 71346 实测。
Media.font = {
    -- 正文默认字体：点阵苹方（12px 网格，12 号字最清晰）。键名与字体必须一一对应（2026-11-01 玩家定）。
    pixel    = ASSET .. "Fonts\\Pingfangpixel.ttf",
    -- 大字轨。键名是"轨道"不是字体名（换成有爱后仍叫 large，别再写 wenkai 免得两处漂）。
    large    = ASSET .. "Fonts\\Nowar-UI-GB18030.ttf",
    cooldown = ASSET .. "Fonts\\super-effective.ttf",
    -- 小图标字形（关闭 / 最大最小化 / 四向箭头与三角 / 加减 / 勾选 / 单选 / 面板展开）。
    -- 单色轮廓从 tools/regen-textures.js 的 64px 几何生成，统一由 Widget:IconGlyph 调用。
    icon     = ASSET .. "Fonts\\MonetIcons.ttf",
}

-- 图标名字 → 图标字体码位（PUA U+E001..U+E012，直接写 UTF-8 字节避免源码里出现不可见字符）。
Media.iconGlyph = {
    close         = "\238\128\129",
    maximize      = "\238\128\130",
    minimize      = "\238\128\131",
    chevron_up    = "\238\128\132",
    chevron_down  = "\238\128\133",
    chevron_left  = "\238\128\134",
    chevron_right = "\238\128\135",
    tri_up        = "\238\128\136",
    tri_down      = "\238\128\137",
    tri_left      = "\238\128\138",
    tri_right     = "\238\128\139",
    plus          = "\238\128\140",
    minus         = "\238\128\141",
    panel_toggle  = "\238\128\142",
    check         = "\238\128\143",
    radio         = "\238\128\144",
    chevron_lt_minus = "\238\128\145",
    chevron_rt_plus  = "\238\128\146",
}
-- 语义别名：收起 / 展开 = 左折线带 - / 右折线带 +；四向方向统一走折线 V，实心三角只保留显式 tri_* 名字。
Media.iconGlyph.collapse = Media.iconGlyph.chevron_lt_minus
Media.iconGlyph.expand   = Media.iconGlyph.chevron_rt_plus
Media.iconGlyph.up       = Media.iconGlyph.chevron_up
Media.iconGlyph.down     = Media.iconGlyph.chevron_down
Media.iconGlyph.left     = Media.iconGlyph.chevron_left
Media.iconGlyph.right    = Media.iconGlyph.chevron_right

--- 图标名字 → 字体字符串（nil = 不认识的 name）。
function Media:GlyphText(name)
    return name and self.iconGlyph[name] or nil
end

-- 小字轨（≤13px）与大字轨用同一批标志位；小字轨复用 Media.font.pixel，不再单独存一份路径（两处不许漂）。

-- 默认口径哨兵：EffectiveFlags 看到 nil / fontFlags / outlineFlags 就按字号换挡；这两个常量本身不是最终 flags。
Media.fontFlags = "OUTLINE"
Media.outlineFlags = "OUTLINE"

-- 大字轨（>13px）：无描边（""），可读性由 Media.largeShadow 兜底，避免硬描边在矢量字上发毛。
Media.largeFontFlags = ""

-- 小字轨（≤13px）标志：点阵苹方 + 硬边。
Media.smallFlags = "OUTLINE, MONOCHROME"

-- 小字轨强调档（物品格角标 / 任务标等压着图标的小字）：像素字没有 BOLD，THICKOUTLINE 就是它的加粗。
Media.emphasisFlags = "THICKOUTLINE, MONOCHROME"

-- 大字轨阴影（Andromeda FontOutline=false 的 THICK 档：纯黑 + 2,-2）。字段用 x/y 命名，和 SetShadowOffset 对齐。
Media.largeShadow = { x = 2, y = -2, r = 0, g = 0, b = 0, a = 1 }

--- 字体政策阈值（2026-11-01 玩家定，2026-12-28 收紧到 13）：**≤13px 走点阵苹方（硬边），>13px 走大字轨（无硬描边，抗锯齿 + 阴影）**；冷却时间是唯一例外。SnapSize 地板 10，exact 模式可到 8。
Media.sizeThreshold = 13

--- Snap a font size onto the 12px step (and a sane floor; 10px stays valid for compact unit frame text).
-- 网格原为像素字而设，矢量字体后不再是硬约束，但全项目字号统一取整，位置与行高才不会因为某个下拉选项跳一档。
function Media:SnapSize(size)
    size = tonumber(size) or 12
    if size <= 10 then return 10 end
    return math.max(12, math.floor((size + 6) / 12) * 12)
end

--- The physical screen height, or nil when the client cannot report it (one source of truth for Mult() and the pinned scale table).
function Media:ScreenHeight()
    if not _G.GetPhysicalScreenSize then return nil end
    local ok, _, height = pcall(_G.GetPhysicalScreenSize)
    if not ok or type(height) ~= "number" or height <= 0 then return nil end
    return height
end

--- The size of ONE physical screen pixel in UI units ("mult"): N * Media:Mult() stays exactly N physical pixels at any resolution / UI scale.
-- 1 物理px = UIParent 高（UI 单位）/ physH，这是唯一直接反映"引擎此刻按多少缩放画"的数。
-- **GetEffectiveScale 问不得**：本客户端标着 SecretReturnsForAspect，返回机密数、无法参与算术；GetHeight()
-- 是普通数字（实测 1200.00），和 physH 一起就能反推有效缩放。它唯一的弱点是别的插件重排 UIParent 会变
-- （本机已核查无插件 SetScale/SetSize），仍留 0.2..3 区间兜底。
-- **effective scale ≠ uiScale CVar**（1.60.1 build 71139 实测：2560x1440 下 uiScale 0.5333 → 1 单位 1.2px、
-- uiScale 1 → 1.875px，即 ≈1.875 × uiScale 且有**下限 1.2**），所以 Andromeda / ElvUI 那类
-- `(768/physH)/uiScale` 会把 1.2 报成 1.0，每根 1 单位边框实际画成 1.2px —— CVar 公式只留作读不到高度时的兜底。
-- SnapUnit 里**故意没有** "m == 1 就原样返回" 的捷径：19.37 仍要吸到 19，否则永远落不到网格上。
--- 真实计算（只在缓存失效后跑一次）。
local multCache
local function ComputeMult(media)
    local physH = media:ScreenHeight()

    -- 1) 量出来的那条：UIParent 的高度（UI 单位）。它反映的是**有效缩放**，不受 CVar 与它的偏差影响；
    --    UIParent:GetHeight() 不是机密值，可以安全参与运算。
    local UIP = _G.UIParent
    if UIP and physH then
        local okHeight, height = pcall(UIP.GetHeight, UIP)
        if okHeight and type(height) == "number" and height == height and height > 0 then
            local measured = height / physH
            -- 仅仅防"UIParent 被别的插件重排过"这类离谱读数：0.2..3 覆盖 uiScale 3~0.33 的有效范围。
            if measured >= 0.2 and measured <= 3 then return measured end
        end
    end

    -- 2) 兜底：老的 CVar 算式（没有任何可量读数时至少保留 scale 部分）。
    local raw
    local CVar = _G.C_CVar and _G.C_CVar.GetCVar
    if CVar then
        local ok, value = pcall(CVar, "uiScale")
        if ok then raw = value end
    end
    if raw == nil and _G.GetCVar then
        local ok, value = pcall(_G.GetCVar, "uiScale")
        if ok then raw = value end
    end
    -- tonumber 包在 pcall 里：机密字符串 CVar 会抛，而这是全仓每根边框的主路径。
    local okNum, scale = pcall(tonumber, raw)
    if not okNum or not scale or scale ~= scale or scale <= 0 then return 1 end
    -- 离谱读数回落到 1（= uiScale 1.0，最常见的那档）。
    if scale < 0.1 or scale > 6 then return 1 end

    -- 没有分辨率：至少保留 scale 部分，不要返回错的像素尺寸。
    if not physH then return 1 / scale end

    return (768 / physH) / scale
end

--- 缓存：Mult() 被每个吸附尺寸调用；只在 UI 缩放 / 分辨率变化时失效（事件注册在文件尾部）。
function Media:Mult()
    if multCache == nil then
        multCache = ComputeMult(self)
    end
    return multCache
end

--- 缩放 / 分辨率变了就把缓存丢掉（下一次 Mult 重新读）。
function Media:InvalidateMult()
    multCache = nil
end

--- Snap a length onto the pixel grid (nearest multiple of Media:Mult()).
-- 宽度对但两条边落在像素中间照样发虚，所以全 UI 的尺寸都要过这一关；ElvUI 截断、Andromeda 取整，我们取整。
function Media:SnapUnit(x)
    local n = tonumber(x)
    if not n or n == 0 then return x end
    local m = Media:Mult()
    return m * math.round(n / m)
end

-- The pinned UI scale per common resolution: uiScale = 768 * pixelsPerUnit / screenHeight（精确值）。**但只有
-- "有效缩放 == uiScale"的客户端才成立**：本客户端把有效缩放卡在 1.2 下限（1440p 写 0.5333 得到 1 unit =
-- 1.2px），所以这些值只是"贴着下限的那一档"，真实像素网格一律按 Mult() 量出来的有效缩放算。
-- Entries are best-first: the UI-scale slider stops at 0.65, so a value under it can be clamped away.  UIParent
-- 本身不能缩（GetEffectiveScale 是机密），只有 uiScale CVar 这根杠杆（Core.lua 的 ApplyAutoScale）。
Media.scalePresets = {
    [1080] = { { scale = 768 / 1080,     pixels = 1 },
               { scale = 768 * 2 / 1080, pixels = 2 } },
    [1440] = { { scale = 768 / 1440,     pixels = 1 },
               { scale = 768 * 2 / 1440, pixels = 2 } },
    [2160] = { { scale = 768 * 2 / 2160, pixels = 2 },
               { scale = 768 * 3 / 2160, pixels = 3 } },
}

--- The pinned scale for the current resolution (名义值；本客户端下限会把 1:1 抬成 1.2px), nil when not pinned.
-- @return scale, pixelsPerUnit
function Media:PinnedScale()
    local height = self:ScreenHeight()
    if not height then return nil end
    local presets = self.scalePresets[height]
    if not presets then return nil end
    return presets[1].scale, presets[1].pixels
end

Media.texture = {
    blank     = "Interface\\Buttons\\WHITE8X8",
    statusbar = "Interface\\TargetingFrame\\UI-StatusBar",
    mask      = "Interface\\CharacterFrame\\TempPortraitAlphaMask",
    ring      = "Interface\\Minimap\\MiniMap-TrackingBorder",
    glow      = "Interface\\SpellActivationOverlay\\IconAlertAnts",

    -- Self-drawn alpha mask (tools/svg/minimap_rect_mask.svg, export `node tools/svg-to-tga.js`); a mask is
    -- authored at its frame's native size and applied 1:1, so 1 mask px = 1 UI unit.
    -- 256x256 keeps the middle 190px band (rows 33..222) → 256x190 rectangle；裁掉的正是圆图"废弃的四角"。
    -- 四角半径 0（面板边框是方的）；band 距面板 4 UI 单位，碰不到 2 单位边框。
    minimapRect = ASSET .. "Textures\\minimap_rect_mask",

    -- Self-drawn UI textures, generated by tools/regen-textures.js（node-canvas/Cairo）。交付格式 **BLP2 优先**
    -- （`node tools/tga-to-blp.js <file.tga>`，raw3 无压缩 + **完整 mip 链**）：TGA 源在 Assets-src（进 git、
    -- 不发行），BLP 在 Assets/Textures（进游戏）；audit-pixels.js 审的是源。Media 键不带扩展名，
    -- 由引擎自行解析。edgeFile 的唯一客户仍走 blank/直角（本引擎对 edgeFile 连 RAW3 BLP 也渲染破碎）。
    -- 没有 mip 的贴图一旦被缩小显示，1px 线条会丢、会闪（对照表 node tools/make-blp-compare.js）。
    -- audit-pixels.js 强制下面两条规矩：
    -- 1) MATTE：每个 alpha=0 像素必须是纯白 (255,255,255)。客户端建 mip / 滤波会把边缘色拖进可见区，
    --    黑衬会在每个图标四周留黑边；白衬乘任何 tint 仍是那个 tint。
    -- 2) STENCIL 必须无色相：引擎做 贴图 × 顶点色，烤进贴图的色相会落进最终颜色（#fffcf6 曾让边框少
    --    3.5% 蓝、把蓝主题的金色关闭钮弄浑）。凡被 SetVertexColor / SetBackdropBorderColor 碰到的都须纯白
    --    或纯灰；role 图标是灰阶，因为它们的色相是运行期状态信号（队长/助理）。
    --
    -- 故意不中性的四件（别顺手"统一"掉）：monet_close_hover 的金色**就是**悬停信号（ADD tint 在深色边框上
    -- 看不见）；monet_win_maximize 的金色标题栏说"这是个窗口"；monet_brush_stroke 五个平涂色块就是油画
    -- 笔触（渐变会插出第三、四种颜色）；monet_corner 同样只调透明度。

    -- status bar fill: a FLAT tintable base colour, the volume comes from Widget:BarGradient at runtime
    -- along the bar's axis -- one 16x16 square serves any bar height and either orientation (texture = material).
    ["monet_barfill"]      = ASSET .. "Textures\\monet_barfill",

    -- 剖面渐变填充（64x64，竖轴：顶暗 → 中下亮 → 底缘收边），纯灰模具、无 alpha。竖向 v 轴被 StatusBar
    -- 映射到条高，任何高度的条得到同一条剖面；走这条路径**不要再叠 Widget:BarGradient**（会双倍压暗）。
    ["monet_barfill_gradient"] = ASSET .. "Textures\\monet_barfill_gradient",

    -- 细条剖面（64x64，竖轴，**上亮下暗的单向**）：4–6px 的条上整条渐变只剩 4 个台阶，看不出体积，
    -- 单向剖面压到 4 行仍是一条"顶亮底暗"的带子。Widget:Bar 按高度自动选它（<= THIN_BAR_MAX）。
    ["monet_barfill_thin"] = ASSET .. "Textures\\monet_barfill_thin",

    -- bar ground (Widget:BarWeave): 64x64, one-direction 45° hairlines, tiled 1 texel = 1 physical pixel
    -- so the angle never stretches with the bar width.
    ["monet_stripe_weave"] = ASSET .. "Textures\\monet_stripe_weave",

    ["monet_close_normal"]  = ASSET .. "Textures\\monet_close_normal",
    ["monet_close_hover"]   = ASSET .. "Textures\\monet_close_hover",
    ["monet_close_push"]    = ASSET .. "Textures\\monet_close_push",
    ["monet_win_minimize"]  = ASSET .. "Textures\\monet_win_minimize",
    ["monet_win_maximize"]  = ASSET .. "Textures\\monet_win_maximize",
    -- 窗口右上角的**斜箭头**：与 close 三态同一口径（64px 画布、字形跨度 0.75、笔画 0.125、圆头端帽），
    -- maximize 指向右上、minimize 指向左下；纯白模具，运行期 SetVertexColor 染主题边框色（悬停抬 highlight）。
    -- ⚠ 和上面那两张 `monet_win_*` 不是一回事：那是标题栏装饰，这两张是按钮字形。
    ["monet_maximize_arrow"] = ASSET .. "Textures\\monet_maximize_arrow",
    ["monet_minimize_arrow"] = ASSET .. "Textures\\monet_minimize_arrow",

    ["monet_check"]         = ASSET .. "Textures\\monet_check",
    ["monet_radio"]         = ASSET .. "Textures\\monet_radio",
    -- 箭头：**只有一张，朝上**。down / left / right 一律由 `Widget:Arrow(tex, dir)` 在运行期
    -- 转出来（up↔down 走 SetTexCoord 双轴镜像，left/right 走 SetRotation），不要再加新键。
    ["monet_chevron_up"]      = ASSET .. "Textures\\monet_chevron_up",
    -- 下拉按钮专用粗 V（0.2×size 笔画，比 chevron 粗近一倍，专治小下拉钮箭头看不见）：32×16、纯白染色模具。
    ["monet_dropdown_caret"]  = ASSET .. "Textures\\monet_dropdown_caret",
    -- 三角火花（16×8 纯白模具，整张图只提供 alpha）：**尖端在贴图边缘**（up = 顶边，down = 底边），
    -- 摆放时把那条边锚在能量条下沿 / 经验线上就是"尖端精确顶住"。
    ["monet_spark_up"]      = ASSET .. "Textures\\monet_spark_up",
    ["monet_spark_down"]    = ASSET .. "Textures\\monet_spark_down",

    -- 插件图标（睡莲，.toc IconTexture 同一张）：128×128 **整图烘焙彩色**，不是染色模具 ——
    -- 只调 alpha，绝不 SetVertexColor（引擎是 贴图 × 顶点色 相乘，会把池水的深绿洗掉）。
    ["monet_addon_icon"]    = ASSET .. "Textures\\monet_addon_icon",

    -- 进出战斗提示的剑 / 盾：无色相灰阶模具，运行期 SetVertexColor 染主题色（Toast.lua 的进出战斗横幅）。
    ["monet_combat_sword"]  = ASSET .. "Textures\\monet_combat_sword",
    ["monet_combat_shield"] = ASSET .. "Textures\\monet_combat_shield",

    -- role icons: art is DELIBERATELY GREYSCALE (R==G==B), all hue comes from Color:RoleTint() at the call
    -- site (leader / assistant = highlight slot).  Do not bake a semantic colour in: one file per state, no gain.
    ["monet_role_tank"]     = ASSET .. "Textures\\monet_role_tank",
    ["monet_role_heal"]     = ASSET .. "Textures\\monet_role_heal",
    ["monet_role_dps"]      = ASSET .. "Textures\\monet_role_dps",
    -- 复古组队窗的向导 / 队长图标。
    ["monet_role_leader"]   = ASSET .. "Textures\\monet_role_leader",
    -- 复古组队窗 browse 页两颗小功能钮（原图标被 Strip 压掉后的自绘补件）。
    ["monet_refresh"]       = ASSET .. "Textures\\monet_refresh",
    ["monet_options"]       = ASSET .. "Textures\\monet_options",

    ["monet_brush_stroke"]  = ASSET .. "Textures\\monet_brush_stroke",
    ["monet_corner"]        = ASSET .. "Textures\\monet_corner",

    -- 256x1 hairline: one opaque row, so it reads as a hairline only at SetHeight(1); taller it becomes a band.
    ["monet_hairline"]      = ASSET .. "Textures\\monet_hairline",

    -- 滚动条（细线风）：轨道 = 8x64 的 1px 竖线；把手 = 8x64 的 3px 竖条，都按覆盖率光栅化（和 weave 同一套）。
    ["monet_scrollbar_track"] = ASSET .. "Textures\\monet_scrollbar_track",
    ["monet_scrollbar_thumb"] = ASSET .. "Textures\\monet_scrollbar_thumb",

    -- 小地图内的三个 3:4 按钮图标（追踪 / 插件收纳 / 难度）：纯白模具，颜色全在运行期由 SetVertexColor 染
    -- （追踪=中性、收纳=边缘色、难度=副本难度色）；底板是 Widget:Theme 画的同一块 15×20 平边框。
    ["monet_map_tracking"]    = ASSET .. "Textures\\monet_map_tracking",
    ["monet_map_compartment"] = ASSET .. "Textures\\monet_map_compartment",
    ["monet_map_difficulty"]  = ASSET .. "Textures\\monet_map_difficulty",

    -- 背包 / 银行标题行工具钮（32×32 实心剪影）：纯白无色相模具，运行期染 bright 档
    -- （深底板上 edge 会读成"禁用"，同 BankHeadButton 文字色）。
    ["monet_tool_sort"]       = ASSET .. "Textures\\monet_tool_sort",
    ["monet_tool_deposit"]    = ASSET .. "Textures\\monet_tool_deposit",
    ["monet_tool_slots"]      = ASSET .. "Textures\\monet_tool_slots",

    -- 高频通用图标（Aurora 方角线稿，64px 画布 / 3px 笔画 / 方头端帽 / 尖角连接）：纯白模具，色相全靠运行期
    -- SetVertexColor。跨度约占画布 35-40%（24 UI 按钮里实显约 9 UI 字形 + 1.1px 笔画）。
    ["monet_search"]          = ASSET .. "Textures\\monet_search",
    ["monet_lock"]            = ASSET .. "Textures\\monet_lock",
    ["monet_trash"]           = ASSET .. "Textures\\monet_trash",
    ["monet_plus"]            = ASSET .. "Textures\\monet_plus",
    ["monet_minus"]           = ASSET .. "Textures\\monet_minus",
    ["monet_warning"]         = ASSET .. "Textures\\monet_warning",
    ["monet_info"]            = ASSET .. "Textures\\monet_info",
    ["monet_gear"]            = ASSET .. "Textures\\monet_gear",
    ["monet_panel_toggle"]    = ASSET .. "Textures\\monet_panel_toggle",

    -- 圆形内容按钮两件套（消费者 Skin:RoundIconButton）：圆井运行期染近黑，圆环染主题边框色（悬停抬 bright、
    -- 选中染主色）。两张都是 STENCIL 模具，图里只许有 alpha（audit-pixels 强制）；侧页签族不吃这两张。
    ["monet_round_well"]      = ASSET .. "Textures\\monet_round_well",
    ["monet_round_ring"]      = ASSET .. "Textures\\monet_round_ring",

    -- 柔光外沿（2026-12-12 自绘，tools/regen-textures.js 的 drawSoftOutline）：64×64、外沿带 12px、
    -- alpha 由外边缘 0 线性升到内沿 1 的纯白模具。消费者是单位框的**悬停光环角块**（四角用它取 12×12
    -- 角区、9×9 铺开；边条走 SetGradient 解析渐变，两者剖面同为线性所以接缝无坎）。
    -- 注意：**新增 .blp 必须完全重启客户端**索引才认（/reload 不重建文件索引）。
    ["monet_soft_outline"]    = ASSET .. "Textures\\monet_soft_outline",
}

--- Resolve a font key to a path (unknown keys fall back to the pixel font).
function Media:Font(key)
    return self.font[key] or self.font.pixel
end

--- 字体政策（`FontFor` 是唯一执行点）：**冷却时间**是唯一例外，任何字号都用 `Media.font.cooldown`（Super
--- Effective）；**≤ 13px** → Pingfangpixel 硬边；**> 13px** → 大字轨（本机是有爱字体，回落文楷）+ 抗锯齿。
--- 即**字号说了算，key 不再决定字体**（`FontFor("large", 10)` 照样给点阵苹方），保留 key 参数只为 cooldown 例外
--- 与"钉死字体"的口子。
function Media:FontFor(key, size)
    size = tonumber(size) or 12
    if key == "cooldown" then return self.font.cooldown end
    if key == "icon" then return self.font.icon end
    if size > self.sizeThreshold then return self.font.large end
    return self.font.pixel
end

--- 双轨漏斗②：按字号解析渲染标志（≤13px 点阵硬边；>13px 矢量无描边，靠阴影）。
--- keepThin 是旧形参（旧版用来压住 ≥24px 的 THICKOUTLINE）：新政策下大字轨本来就不带描边，保留只为兼容旧调用。
function Media:FlagsFor(size, keepThin)
    size = tonumber(size) or 12
    if size > self.sizeThreshold then return self.largeFontFlags end
    return self.smallFlags
end

--- 双轨漏斗③：传"默认口径"（fontFlags / outlineFlags）或不传时按字号换挡；显式自定义 flags 尊重调用方。
function Media:EffectiveFlags(flags, size)
    if flags == nil or flags == self.fontFlags or flags == self.outlineFlags then
        return self:FlagsFor(size)
    end
    return flags
end

--- 双轨漏斗④：解析后的 flags 里带 OUTLINE 的文字不加阴影（硬边 + 阴影会发糊）；其余走大字轨 2,-2 黑阴影。
function Media:ShadowFor(flags, size)
    if type(flags) == "string" and string.contains(flags, "OUTLINE") then return nil end
    return self.largeShadow
end

--- 提示框文字专用政策（标题 / 正文 / 小字统一）：整段压在游戏画面上，全部固定 12px 点阵苹方 +
--- 硬边描边；不混用 13px 正文 / 16px 矢量标题（像素字落在非 12 整格会发虚、矢量标题叠阴影发糊）。
Media.tooltipSize = 12

--- Resolve a texture key to a path (unknown keys fall back to the blank texture).
function Media:Texture(key)
    return self.texture[key] or self.texture.blank
end

-- Mult() 的缓存只在缩放 / 分辨率变化时失效。用 EventBus（懒注册，事件名不被本客户端认时静默跳过）。
do
    local EventBus = ns.EventBus
    if EventBus then
        for _, event in ipairs({ "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
            EventBus:Register(event, function() Media:InvalidateMult() end)
        end
    end
end

--- 登录一次性关掉 UseSlug：它是渲染层的后处理开关，开着时点阵字会被再加工一遍，硬边就发虚。
-- 只写一次、只写这一个 CVar；顺序按本仓口径 —— 先走 Utils/CVar 的唯一实现（自带 locked/readonly 守卫），
-- 写不进去再退回 ConsoleExec（部分渲染项走 SetCVar 不落地，控制台命令更直接），最后才裸调 SetCVar。
-- 本客户端认不出这条 CVar 时不再 ConsoleExec（避免登录喷一行"未知命令"），只留一次静默 pcall。
do
    local frame = CreateFrame("Frame")
    frame:RegisterEvent("PLAYER_LOGIN")
    frame:SetScript("OnEvent", function(self)
        self:UnregisterEvent("PLAYER_LOGIN")
        local CVar = ns.CVar
        local known = (CVar and CVar.Exists and CVar.Exists("UseSlug")) and true or false
        local ok = false
        if known and CVar.Write then
            ok = CVar.Write("UseSlug", "0", { verify = false })
        end
        if not ok and known and _G.ConsoleExec then
            ok = pcall(_G.ConsoleExec, "UseSlug 0")
        end
        if not ok and _G.C_CVar and _G.C_CVar.SetCVar then
            pcall(_G.C_CVar.SetCVar, "UseSlug", "0")
        end
    end)
end
