-- Modules/UnitFrames/UnitFrames.lua
-- Player / target / focus / pet unit frames, slim-bar style.  Bars are fed raw values via Secrets.SetBar;
-- numeric text only once the client confirms the values are readable (see Utils/Secrets.lua).

local ADDON_NAME, ns = ...


-- 旁表标记（见 Core.lua 的 ns:Mark）：不往暴雪的框体上写字段，否则那个框体之后跑的暴雪代码会被判成"被 MonetUI 污染"。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
-- 模块私有的幂等守卫键走 per-module 弱旁表（ns:NewFrameData）；跨文件共享键（weave 等）仍走 Mark/Marked。
local FFD, GetFFD = ns:NewFrameData()
local Secrets = ns.Secrets
local Widget  = ns.Widget
local Color   = ns.Color
local Math    = ns.Math
local Media   = ns.Media
local EventBus = ns.EventBus

local M = { name = "UnitFrames" }

local frames = {}

local UNIT_LABEL = {
    player       = "玩家",
    target       = "目标",
    targettarget = "目标的目标",
    focus        = "焦点",
    pet          = "宠物",
}

-- Build order matters: every frame anchors to one earlier in the list.
local UNITS = { "player", "target", "targettarget", "focus", "pet" }

-- 可见性交给安全环境：这些框是 SecureUnitButtonTemplate，战斗中不能由我们 Show/Hide。
-- 用 state driver 描述"有这个单位就显示"，由客户端受限环境在战斗中自己切换；player 永远存在，所以无条件 show。
local VISIBILITY = {
    player       = "show",
    target       = "[@target,exists] show; hide",
    targettarget = "[@targettarget,exists] show; hide",
    focus        = "[@focus,exists] show; hide",
    pet          = "[@pet,exists] show; hide",
}

--- 换驱动，而不是写显隐：enabled=false 时整块收起。
local function ApplyVisibility(frame, enabled)
    if not frame or type(_G.RegisterStateDriver) ~= "function" then return end
    local condition = enabled and VISIBILITY[frame.unit] or "hide"
    pcall(_G.RegisterStateDriver, frame, "visibility", condition or "hide")
end

-- Name caps, in CHARACTERS and per locale: a Chinese glyph is ~2x as wide as a Latin one at the same size.
local ZH          = GetLocale() == "zhCN"
local NAME_CAP    = ZH and 8 or 10   -- player / target
local NAME_CAP_SM = ZH and 5 or 8    -- targettarget / focus (half-width frames)

-- Text sits above the bar: name "LEFT"|"RIGHT"|"CENTER", level true = beside the name, healthText "LEFT"|"RIGHT".
local TEXT_LAYOUT = {
    player       = { name = "LEFT",   level = true,  healthText = "RIGHT", cap = NAME_CAP    },
    target       = { name = "LEFT",   level = true,  healthText = "RIGHT", cap = NAME_CAP    },
    targettarget = { name = "CENTER", level = false,                       cap = NAME_CAP_SM },
    focus        = { name = "CENTER", level = false,                       cap = NAME_CAP_SM },
    pet          = {},
}

local TEXT_GAP   = Widget.TEXT_GAP   -- gap between the frame's top edge and the text row
-- 兜底字号：真正用的字号由尺寸档位给（见下面的 TextSize：大框架 11 / 一般框架 10）。
local NAME_SIZE  = 10
-- 团队标记：暴雪自带的 4×4 图标表，索引原样交给 SetSpriteSheetCell（允许机密值）；格子数 4 由 `Compat:SetRaidTargetIcon` 自己持有。
local RAID_ICON_SIZE   = 14
local RAID_ICON_SHEET  = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"

-- 暴雪单位框 / 施法条的压制已拆到 Modules/UnitFrames/Blizzard.lua（P5），对外接口 M:SuppressBlizzard / M:HideBlizzardCastBars 与调用点不变。

local function Shared(key)
    local stored = (ns:DB().unitFrames or {})[key]
    if stored ~= nil then return stored end
    return (ns.DEFAULTS.unitFrames or {})[key]
end


--- One setting for one unit: stored value, then per-unit default, then the shared block.
local function Setting(unit, key)
    local stored = (ns:DB().unitFrames or {})[unit]
    local value = stored and stored[key]
    if value ~= nil then return value end
    local fallback = (ns.DEFAULTS.unitFrames or {})[unit]
    value = fallback and fallback[key]
    if value ~= nil then return value end
    return Shared(key)
end

-- 尺寸档位（配置页「单位框架 → 框架尺寸」，**重载生效**）：宽度、条高、字号一起走，避免"宽了但条还薄 / 字还小"的半档。
-- large = 大框架（主框 170 宽、血 6 + 能 2、字 11），normal = 一般框架（原 Andromeda 数值 160 / 4 / 1 / 字 10）。
-- 小框（目标的目标 / 宠物 / 焦点）按同档缩窄；位置不受影响（仍是玩家拖的）。
local SIZE_PRESETS = {
    large  = { width = 170, small = 66, health = 6, power = 2, text = 11 },
    normal = { width = 160, small = 60, health = 4, power = 1, text = 10 },
}
local SMALL_UNITS = { targettarget = true, pet = true, focus = true }

local function SizePreset()
    local stored = (ns:DB().unitFrames or {}).frameSize
    local key = stored or (ns.DEFAULTS.unitFrames or {}).frameSize
    return SIZE_PRESETS[key] or SIZE_PRESETS.large
end

local function UnitGeometry(unit)
    local preset = SizePreset()
    local width = Setting(unit, "width")
    if width == nil then width = SMALL_UNITS[unit] and preset.small or preset.width end
    return width,
           Setting(unit, "health") or preset.health,
           Setting(unit, "power")  or preset.power
end

--- 文字字号跟着档位走：大框架 11px（条厚了之后 10px 压在条上偏小），一般框架仍 10px。
--- 名字 / 等级 / 血量三处共用这一个数；建文字那一刻定死（Mark 记账），改档 /reload 生效。
local function TextSize()
    return SizePreset().text or NAME_SIZE
end

-- ---- 宠物框"悬停 / 选中才显示" ----
-- 显隐仍归 visibility 驱动（SecureUnitButton 战斗里不能 Show/Hide），这里只动 alpha：alpha 0 的帧在客户端眼里照样"显示着"，
-- 鼠标进得来，所以"移上去才浮现"不会把自己锁死；判定一律轮询（绝不往受保护按钮挂脚本），一个框只登记一条稳定回调。
local PET_IDLE_ALPHA = 0

local function Truthy(value) return value and true or false end

--- 宠物是不是"被选中"（当前目标 / 焦点）：`UnitIsUnit` 标着 SecretWhenUnitComparisonRestricted，真值测试会被拦成 UNKNOWN()。
--- **读不出来时按"选中"处理** —— 宁可多显示一条框，也不要凭空把宠物血条藏掉（藏掉等于看不见血量）。
local PET_SELECT_UNITS = { "target", "focus" }   -- 10Hz 轮询每拍调用，常量表放模块级
local function PetSelected()
    if not UnitIsUnit then return false end
    for i = 1, #PET_SELECT_UNITS do
        local got, is = pcall(UnitIsUnit, PET_SELECT_UNITS[i], "pet")
        if got then
            local ok, yes = pcall(Truthy, is)
            if not ok or yes then return true end
        end
    end
    return false
end

local function SetPetAlpha(frame, shown)
    local value = shown and 1 or PET_IDLE_ALPHA
    if GetFFD(frame).petAlpha == value then return end
    -- 只记成功的那个值：受限环境下 SetAlpha 万一被拒，下次轮询还要再试。
    if pcall(frame.SetAlpha, frame, value) then GetFFD(frame).petAlpha = value end
end

--- 宠物框的"悬停 / 选中才显示"只有**一个回调、一个驱动**：以前同一个安全框登记了两遍轮询（HoverWatch 管 alpha，PollWatch 每拍
--- 又把 over 和选中一起算完），现在合成一条、间隔 0.1 秒。回调必须是**模块级稳定引用**（PollWatch 按函数身份去重，现造闭包每回都不相等）。
local PET_HOVER_TICK = 0.1
local petWatchPending = false    -- 登记那一刻读不出来，等限制换边再补装

local function PetHoverPoll(frame)
    if not GetFFD(frame).petHoverOn then return end
    local over = false
    local ok, inside = pcall(frame.IsMouseOver, frame)
    if ok then over = Secrets.Bool(inside, false) end
    SetPetAlpha(frame, over or PetSelected())
end

--- 把宠物框装进轮询（一个框只装一次）。读不出来就**先不挂**（AGENTS：根本读不出来的框不要挂进轮询，
--- 实机一个无名 `ScrollFrame` 全程占着账本、5 秒复检永远检不回来）；等限制换边那一拍再补装。
local function InstallPetWatch(frame)
    if GetFFD(frame).petHoverWatched then
        petWatchPending = false
        return true
    end
    local readable = true
    if Widget and type(Widget.Readable) == "function" then
        readable = Widget:Readable(frame) and true or false
    end
    if not readable then
        petWatchPending = true
        return false
    end
    petWatchPending = false
    GetFFD(frame).petHoverWatched = true
    Widget:PollWatch(frame, PetHoverPoll, PET_HOVER_TICK)
    return true
end

--- 受限窗口换边（脱战 / 出地图 / 解聊天锁…）时补装一次：登记那一刻读不出来不等于永远读不出来。
--- 走 Core 在 `ADDON_RESTRICTION_STATE_CHANGED` 里推的内部事件（与 Utils/Widget.lua 那本"被暂停的框"账同一入口）。
EventBus:Register("MONETUI_RESTRICTION_CHANGED", function()
    if not petWatchPending then return end
    local frame = frames.pet
    if frame and frame.unit == "pet" and GetFFD(frame).petHoverOn then
        InstallPetWatch(frame)
    end
end)

--- 开关只改标记（回调是常驻登记的，轮询里自己看标记，关掉后不会再被拉回 0）。
local function ApplyPetHover(frame, enabled)
    if not frame or frame.unit ~= "pet" then return end
    GetFFD(frame).petHoverOn = enabled and true or false
    if not enabled then
        SetPetAlpha(frame, true)
        return
    end

    InstallPetWatch(frame)

    -- 立刻定一次：鼠标本来就停在框上时不会触发 OnEnter，否则开局是隐形的。
    local over = false
    local ok, inside = pcall(frame.IsMouseOver, frame)
    if ok then over = Secrets.Bool(inside, false) end
    SetPetAlpha(frame, over or PetSelected())
end

local function FrameChrome()
    -- 血条与能量条之间用 1px 独立分隔线。
    return Shared("border") or 1
end

--- 把颜色向白提亮（factor>1）：对每个分量独立 pcall —— 秘密值乘法会抛错，失败就原样返回（照样能上色，只是不提亮）。
--- **能量条也用它**（Modules/UnitFrames/UnitFrames.lua 的 UpdatePowerColor），别当成血条专用就删掉。
local function Brighten(r, g, b, factor)
    if factor <= 1 then return r, g, b end
    local function bump(c)
        local ok, v = pcall(function() return math.min(c * factor, 1) end)
        return ok and v or c
    end
    return bump(r), bump(g), bump(b)
end

--- 职业 / 阵营色（对齐 Andromeda 的 `colors.class` / `colors.reaction`）：
---   玩家取职业色（RAID_CLASS_COLORS），NPC 取 `FACTION_BAR_COLORS[UnitReaction]`（oUF 的 colors.reaction 就是这张表）。
---   阵营色是红→橙→黄→绿的八级梯度，比 UnitSelectionColor 的三档选中色细腻（敌对怪是 0.80,0.30,0.22 橙红而非纯红）；
---   拿不到阵营时回落 UnitSelectionColor，再回落 Monet 的 highlight / danger。
---   **必须定义在 FillColorFor 之前**：FillColorFor 的 "class" 档要调它（local 声明顺序错了会变成全局 nil）。
local function ReactionColor(unit)
    local okP, isPlayer = pcall(UnitIsPlayer, unit)
    if okP and Secrets.Bool(isPlayer, false) then
        local okC, class = pcall(UnitClassBase, unit)
        if okC and type(class) == "string" and not Secrets.IsSecret(class) then
            local r, g, b = Color:ClassColor(class)
            if r then return r, g, b, 1 end
        end
        local r, g, b = Color:GetHighlight()
        return r * 0.88, g * 0.88, b * 0.88, 1
    end
    local okR, reaction = pcall(UnitReaction, unit, "player")
    if okR and type(reaction) == "number" and not Secrets.IsSecret(reaction) then
        local c = _G.FACTION_BAR_COLORS and _G.FACTION_BAR_COLORS[reaction]
        if c and c.r then return c.r, c.g, c.b, 1 end
    end
    local ok, r, g, b = pcall(UnitSelectionColor, unit)
    if ok and r then return r, g, b, 1 end
    return Color:GetDanger()
end

--- The "current" part of a health bar。样式看设置（fillColor）：
---   "inverse" = edge 的 RGB 反相，亮度吃 Color 的四级阶梯（fill 档）—— 玩家 / 目标 / 焦点 / 宠物的默认，与小队/团队格同款；
---   "class" = 职业 / 阵营色（Andromeda 同款：玩家职业色、NPC 阵营色，不做逐单位亮度微调）；
---   "health" = 生命绿；"dark" = 近黑（反相风）；其余（含 "highlight"）= Monet 奶油压暗 20%。
local function FillColorFor(style, unit)
    if style == "inverse" then
        -- edge 由 LibMonetColor 从环境色推出；这里再取一次 RGB 反相得到"edge 的反色"。GetEdge 无机密值，亮度交给阶梯。
        local r, g, b = Color:GetSurface("fill")
        return r, g, b, 1
    elseif style == "class" then
        -- Andromeda 对齐：职业 / 阵营色一律走 ReactionColor（不再用 UnitSelectionColor 三档选中色，
        -- 也不给 target / targettarget 单独提亮 15% —— 那是逐单位特例，与"所有框同一套"相悖）。
        return ReactionColor(unit)
    elseif style == "health" then
        return Color:GetHealth()
    elseif style == "dark" then
        -- 反相风：填充近黑，剩下的血量靠"暗块面积"读；要配 lostColor 的 "light" / "theme25" 才有意义。
        return 0.10, 0.10, 0.10, 1
    end
    -- highlight（player / pet）轻压暗，保留暖色并和空槽拉开亮度。
    local r, g, b = Color:GetHighlight()
    return r * 0.88, g * 0.88, b * 0.88, 1
end

local function FillColor(unit)
    return FillColorFor(Setting(unit, "fillColor"), unit)
end

--- The *missing* part of a health bar: pure background。"weave" = 暗色织纹底（阶梯 lost 档，发丝线叠其上，玩家 / 目标的目标 / 队伍格默认）。
local function LostColorFor(style)
    if style == "weave" then
        local r, g, b = Color:GetSurface("lost")
        return r * 0.82, g * 0.82, b * 0.82, 1
    elseif style == "danger" then
        return Color:GetDanger()
    elseif style == "light" then
        -- 反相风的"亮底"：填充压暗（fillColor = dark）之后，空血这边提亮才读得出血量。
        return 0.60, 0.60, 0.60, 1
    elseif style == "theme25" then
        -- Andromeda 的 bg.multiplier = 0.25：空血带一点同色系的暗调，比纯黑 / 纯红柔和。
        local r, g, b = Color:GetPrimary()
        return r * 0.25, g * 0.25, b * 0.25, 1
    end
    return 0, 0, 0, 1
end

local function LostColor(unit)
    return LostColorFor(Setting(unit, "lostColor"))
end

--- Andromeda 的 HealthColorStyle 五档映射到 MonetUI 的「当前血量 / 损失部分」双条结构
--- （参考 andromeda/src/modules/unitframe/elements/health.lua，只读借鉴语义，代码独立实现）：
---   monet                = 沿用逐组 fillColor / lostColor（默认，不动玩家既有配色）
---   opaque-dark          = 1 不透明深色 + 浅灰空槽
---   opaque-class         = 2 不透明职业 / 阵营色
---   opaque-gradient      = 3 不透明血量百分比渐变
---   transparent-class    = 4 反色透明：当前血量半透明暗色，损失部分职业 / 阵营色
---   transparent-gradient = 5 反色透明：当前血量半透明暗色，损失部分血量百分比渐变
local TRANSPARENT_FILL = { 0.10, 0.10, 0.10, 0.45 }
local OPAQUE_DARK_FILL = { 0.10, 0.10, 0.10, 1 }
local OPAQUE_DARK_LOST = { 0.60, 0.60, 0.60, 1 }

--- 血量百分比渐变：红 → 琥珀 → 绿（三段色标，语义沿用 Andromeda 的 red→yellow→green）。
--- 2027-01-01 简洁化精修：端点从 (1,0,0)→(1,0.7,0)→(0.7,1,0) 收到 (0.86,0.22,0.20)→(0.90,0.66,0.22)→(0.28,0.72,0.38) ——
--- 满血不再是刺眼的荧光黄绿，三段都是低饱和印刷色，压在深色底板上更耐看；语义（低红高绿）不变。
--- pct 为 nil 时按满血处理。
local GRAD_LOW, GRAD_MID, GRAD_HIGH = { 0.86, 0.22, 0.20 }, { 0.90, 0.66, 0.22 }, { 0.28, 0.72, 0.38 }
local function GradientColor(pct)
    pct = pct or 1
    local a, b, t
    if pct <= 0.5 then
        a, b, t = GRAD_LOW, GRAD_MID, pct * 2
    else
        a, b, t = GRAD_MID, GRAD_HIGH, (pct - 0.5) * 2
    end
    return a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, 1
end

--- 把 ReactionColor / GradientColor / LostColorFor 的 (r,g,b,a) 多返回值收成一张表。
--- Lua 的 `return f(), g()` 里 f() 会被截断成 1 个值；StyleColors 必须给调用点两个**表**。
local function RGBA(r, g, b, a)
    return { r, g, b, a }
end

--- oUF 的 `bg.multiplier`（Andromeda 在 CreateHealthBar 里设 0.25）：不透明档的空槽 = 主色 × 0.25，
--- 是同色系暗底，不是固定灰。机密值读不出时回落黑，绝不拿机密值做乘法。
local function Dim(c, mu)
    local r, g, b = Secrets.Number(c[1]), Secrets.Number(c[2]), Secrets.Number(c[3])
    if not r or not g or not b then return RGBA(0, 0, 0, 1) end
    return RGBA(r * mu, g * mu, b * mu, 1)
end

--- 风格覆盖色：返回 fill、lost 两组 RGBA 表；默认（monet）或未知风格返回 nil 走逐组配置。
--- 选择风格是**覆盖计算**、不改写逐组存档，切回「Monet 默认」立刻恢复玩家原本的配色。
local function StyleColors(unit, pct)
    local style = Shared("healthStyle")
    if not style or style == "monet" then return nil end
    if style == "opaque-dark" then
        return OPAQUE_DARK_FILL, OPAQUE_DARK_LOST
    elseif style == "opaque-class" then
        local c = RGBA(ReactionColor(unit))
        return c, Dim(c, 0.25)
    elseif style == "opaque-gradient" then
        local c = RGBA(GradientColor(pct))
        return c, Dim(c, 0.25)
    elseif style == "transparent-class" then
        return TRANSPARENT_FILL, RGBA(ReactionColor(unit))
    elseif style == "transparent-gradient" then
        return TRANSPARENT_FILL, RGBA(GradientColor(pct))
    end
    return nil
end

local function IsTransparentStyle()
    local style = Shared("healthStyle")
    return style == "transparent-class" or style == "transparent-gradient"
end

--- 血量 ≤30% 时填充转危险红。血量在受限窗口可能是机密数：Secrets.Number 读不出来就保留上一次的判定（不拿机密值做比较），判定记在旁表、只在跨越阈值时重涂。
local LOW_HEALTH_AT = 0.30

--- **低血量转红预警开关（Andromeda 对齐，默认关）**。
--- Andromeda / oUF 的血条颜色优先级是：离线 → 不可点击 → 威胁 → 职业 → 选中 → 阵营 → 平滑渐变 → 默认色，
--- **没有"血量阈值"这一项** —— 血条颜色只由「风格档 + 单位类型」决定。
--- 我们原先给单位框（玩家 / 目标 / 焦点 / 宠物）单独加了 ≤30% 转红，小队 / 团队 / 首领框没有，
--- 于是目标框与队伍框在同一套规则下还差这一条。对齐 Andromeda 后统一关掉：所有框同一套逻辑。
--- 想恢复旧观感：改成 true 即可（单位框 / 小队 / 团队 / 首领框会一视同仁地转红）。
local LOW_HEALTH_ALERT = false

--- 单位框的"原配色"：从该单位的逐组设置算出来（默认反相填充 + 暗织纹空槽 —— 与小队 / 团队 / 首领框同源）。
--- 走统一引擎后，单位框与队伍框的差别只剩这一份 base（风格档可覆盖）。
local function UnitBase(unit)
    local fr, fg, fb, fa = FillColor(unit)
    local lr, lg, lb, la = LostColor(unit)
    return {
        fill  = { fr, fg, fb, fa or 1 },
        lost  = { lr, lg, lb, la or 1 },
        weave = Setting(unit, "lostColor") == "weave",
    }
end

--- 配置面板的小色块用：**和真正上色走同一套函数**（面板上看到的就是条上的颜色）；unit 只影响"职业色"那一支。
function M:PreviewColor(kind, value, unit)
    -- 风格覆盖时色块跟着条上的真实颜色走，不显示被覆盖的逐组配置色。
    local fill, lost = StyleColors(unit or "player", 1)
    local c = fill and ((kind == "lost") and lost or fill)
    if c then return c[1], c[2], c[3], c[4] or 1 end
    if kind == "lost" then
        return LostColorFor(value)
    end
    return FillColorFor(value, unit or "player")
end

local function LostColorEffective(frame)
    local _, lost = StyleColors(frame.unit, GetFFD(frame).healthPct)
    if lost then return lost[1], lost[2], lost[3], lost[4] or 1 end
    return LostColor(frame.unit)
end

--- Andromeda `PostUpdateHealth` 的 useOverlay：4/5 档给当前血量那条叠 VERTICAL 渐变
--- （职业 / 阵营色 → 黑）。Andromeda 原值是 0.45 / 0.25，但它的 statusbar 剖面贴图是 198→254 的近白灰度，
--- 我们的细条剖面是 112→240 且条高只有 4px，原值叠上去实测整条发黑（12-27 实机像素：y82-86 全在 20–30 灰）。
--- 提亮三处：主色 alpha 0.95、黑端 0.55、主色向白抬 20%（暗色阵营色不会再压成灰）。
--- 退出透明档用白→白恒等渐变抹掉，不新建材质、不动几何。
--- **作用对象是"条"不是"框"**：小队 / 团队 / 首领框共用同一段渐变逻辑（幂等键挂在条上，跨文件通用）。
local OVERLAY_ALPHA     = 0.95
local OVERLAY_END_ALPHA = 0.55
local OVERLAY_LIFT      = 0.20
local function ApplyStyleGradient(bar, unit, low)
    local active = false
    if not bar then return active end
    local tex = bar.GetStatusBarTexture and bar:GetStatusBarTexture()
    if not tex or type(tex.SetGradient) ~= "function" then return active end
    local style = Shared("healthStyle") or "monet"
    local key = style .. "|none"
    local top
    if IsTransparentStyle() then
        local r, g, b
        if low then
            r, g, b = Color:GetDanger()
        else
            r, g, b = ReactionColor(unit)
        end
        r, g, b = Secrets.Number(r), Secrets.Number(g), Secrets.Number(b)
        if r and g and b then
            local lift = OVERLAY_LIFT
            top = CreateColor(r + (1 - r) * lift, g + (1 - g) * lift, b + (1 - b) * lift, OVERLAY_ALPHA)
            key = string.format("%s|%.3f,%.3f,%.3f%s", style, r, g, b, low and "|low" or "")
            active = true
        end
    end
    -- 幂等键挂在**条**上（ns:Mark 弱旁表，跨文件通用）：单位框 / 小队 / 团队 / 首领框共用这一段。
    if Marked(bar, "styleGradient") == key then return active end
    Mark(bar, "styleGradient", key)
    local bottom
    if top then
        bottom = CreateColor(0, 0, 0, OVERLAY_END_ALPHA)
    else
        -- 2027-01-01 简洁化精修：非透明档也铺一层很轻的纵向柔光（顶白 → 底 74% 灰）。
        -- 贴图本身是平涂，这一笔等价于 Andromeda 血条上的 VERTICAL gloss，但只有 26% 的幅度 —— 条体有体积，颜色不吃偏。
        top = CreateColor(1, 1, 1, 1)
        bottom = CreateColor(0.74, 0.74, 0.74, 1)
    end
    tex:SetGradient("VERTICAL", top, bottom)
    return active
end

--- 织纹浓度统一口径（单位框 / 小队 / 团队 / 首领框）：
---   暗织纹空槽 0.20 / 实色空槽 0.15 / 反色透明 0.10（半透明血条上叠织纹会糊掉血线）。
local WEAVE_ALPHA             = 0.20
local WEAVE_ALPHA_PLAIN       = 0.15
local WEAVE_ALPHA_TRANSPARENT = 0.10

local function WeaveAlpha(isWeave)
    if IsTransparentStyle() then return WEAVE_ALPHA_TRANSPARENT end
    return isWeave and WEAVE_ALPHA or WEAVE_ALPHA_PLAIN
end

--- 队 / 团队 / 首领框的"原配色"：反相填充（主题阶梯）+ 暗织纹空槽 —— 与单位框的 inverse + weave 同源。
local function GroupBaseColors()
    local r, g, b = Color:GetSurface("fill")
    local lr, lg, lb = Color:GetSurface("lost")
    return { fill = { r, g, b, 1 }, lost = { lr * 0.82, lg * 0.82, lb * 0.82, 1 }, weave = true }
end

--- **统一上色入口**：玩家 / 目标 / 焦点 / 宠物框，小队 / 团队 / 首领框走同一条路。
---   风格覆盖（六档）→ 无覆盖时用 base（原配色）→ 透明档叠纵向渐变 + 织纹浓度同步。
--- @param bar     StatusBar
--- @param lost    空槽底 Texture（可 nil）
--- @param unit    单位 token（职业 / 阵营色按它取）
--- @param pct     血量比例 0..1（可 nil）
--- @param base    { fill = RGBA, lost = RGBA, weave = bool } 原配色
--- @param opts    { noStyle = bool, low = bool }
---                noStyle = 忽略风格覆盖（死亡 / 离线灰化走这条）；
---                low     = 低血量转危险红（默认关，见 LOW_HEALTH_ALERT）。
local function PaintHealth(bar, lost, unit, pct, base, opts)
    if not bar then return end
    opts = opts or {}
    local noStyle = opts.noStyle
    local sf, sl
    if not noStyle then sf, sl = StyleColors(unit, pct) end
    local fill = sf or (base and base.fill)
    local lostColor = sl or (base and base.lost)
    -- 低血量预警（默认关）：填充整条转危险红；透明档只换色不抬 alpha，保住「透明血条」的观感。
    if opts.low and not noStyle then
        local r, g, b = Color:GetDanger()
        local a = (sf and (sf[4] or 1)) or 1
        fill = { r, g, b, a }
    end
    -- 透明档的填充颜色由贴图上的 VERTICAL 渐变承载：SetStatusBarColor 会把渐变冲成平涂
    -- （引擎里两者写同一份顶点色，后调的那个赢 —— 12-27 像素实验），所以渐变生效时绝不能再写平涂。
    -- 顺序上先定渐变、再决定要不要平涂：ApplyStyleGradient 返回 true = 渐变正接管填充。
    -- （若先 SetStatusBarColor 再 ApplyStyleGradient，幂等键命中时跳过 SetGradient，颜色就停在平涂。）
    -- noStyle（死亡 / 离线灰化）会反过来抹掉渐变，必须作废幂等键：复活后下一次上色才会重新叠。
    local gradient = false
    if not noStyle then
        gradient = ApplyStyleGradient(bar, unit, opts.low)
    else
        Mark(bar, "styleGradient", nil)
    end
    if fill and not gradient then
        bar:SetStatusBarColor(fill[1], fill[2], fill[3], fill[4] or 1)
    end
    if lost and lostColor then
        lost:SetVertexColor(lostColor[1], lostColor[2], lostColor[3], lostColor[4] or 1)
    end
    -- 织纹浓度跟着档位走（Widget:BarWeaveDensity 自己记账，这里只判是否要重写）。
    local alpha = WeaveAlpha(base and base.weave)
    if Marked(bar, "weaveDensity") ~= alpha then
        Widget:BarWeaveDensity(bar, alpha)
    end
end

--- 织纹浓度跟着"空槽样式"走：这层 45° 布纹（monet_stripe_weave）画在 BACKGROUND、创建在空槽色之后，alpha 0.85 时会把实色空槽
--- （高亮红 / 浅灰 / 黑 / 主题 25%）压成灰褐，看着就像"没生效"。**必须两个入口都调**（建框那次读到的可能是默认值）。
--- 浓度口径统一走 WeaveAlpha（暗织纹 0.20 / 实色 0.15 / 反色透明 0.10），与小队 / 团队 / 首领框同一份。
local function ApplyWeaveDensity(frame)
    if not frame.health then return end
    local isWeave = Setting(frame.unit, "lostColor") == "weave"
    local alpha = WeaveAlpha(isWeave)
    if GetFFD(frame).weaveAlpha == alpha then return end
    GetFFD(frame).weaveAlpha = alpha
    ns.Widget:BarWeaveDensity(frame.health, alpha)
end

--- 单位框上色：**与小队 / 团队 / 首领框同一个 Paint**（风格覆盖 + 原配色 + 织纹浓度 + 透明档渐变）。
--- 目标框 / 焦点 / 玩家 / 宠物不再各写一套颜色逻辑 —— 队伍框怎么算，这里就怎么算。
local function UpdateHealthColor(frame)
    local ffd = GetFFD(frame)
    PaintHealth(frame.health, frame.healthLost, frame.unit, ffd.healthPct, UnitBase(frame.unit),
        { low = LOW_HEALTH_ALERT and ffd.lowHealth == true })

    -- Separator: pure black is invisible against the near-black background -- tint it with the border colour.
    local sep = frame.healthSeparator
    if sep then
        local r, g, b = Color:GetBorder()
        sep:SetColorTexture(r, g, b, 0.55)
    end
end

local function RefreshLowHealth(frame, current, maximum)
    local c, m = Secrets.Number(current), Secrets.Number(maximum)
    local low, pct
    if c and m and m > 0 then
        low = (c / m) <= LOW_HEALTH_AT
        pct = c / m
    else
        low = GetFFD(frame).lowHealth == true
    end
    local ffd = GetFFD(frame)
    local style = Shared("healthStyle")
    local gradient = style == "opaque-gradient" or style == "transparent-gradient"
    local pctChanged = pct ~= nil and pct ~= ffd.healthPct
    if pct then ffd.healthPct = pct end
    if ffd.lowHealth == low and not (gradient and pctChanged) then return end
    ffd.lowHealth = low
    -- 渐变档要按新血量比例重画；其余档位只有"低血量转红"会变（默认已关 ⇒ 不必重涂）。
    if gradient or LOW_HEALTH_ALERT then
        UpdateHealthColor(frame)
    end
end

--- Dead, ghost or disconnected?  Plain booleans; Secrets.Bool guards a hiding build.
local function IsUnavailable(unit)
    if not UnitExists(unit) then return false end
    if Secrets.Bool(UnitIsDeadOrGhost(unit), false) then return true end
    return not Secrets.Bool(UnitIsConnected(unit), true)
end

--- Grey the bars via the client's desaturation: it keeps working while values are hidden.
local function UpdateDesaturation(frame)
    local grey = IsUnavailable(frame.unit)

    if frame.health then frame.health:SetStatusBarDesaturated(grey) end
    if frame.power  then frame.power:SetStatusBarDesaturated(grey)  end

    -- Pips empty out on death anyway; greying keeps the player frame consistent.
    local pips = frame.classPower and frame.classPower.pips
    if pips then
        for i = 1, #pips do
            pips[i]:SetStatusBarDesaturated(grey)
        end
    end

    -- A dead unit shows the *missing* overlay end to end; plain textures aren't desaturated, so grey it by hand.
    local lost = frame.healthLost
    if lost then
        if grey then
            local r, g, b = Color:GetNeutral()
            lost:SetVertexColor(r, g, b, 1)
        else
            lost:SetVertexColor(LostColorEffective(frame))
        end
    end

    -- 这里每次都跑（血量事件 / Apply / 主题刷新），所以织纹浓度必须在这里定，见 ApplyWeaveDensity。
    ApplyWeaveDensity(frame)
end

local function UpdateBarLook(frame)
    UpdateHealthColor(frame)
    UpdateDesaturation(frame)
end

-- Power type can change at runtime (shapeshift/vehicle); unknown tokens fall through to the client colour.
local POWER_COLOR = {
    MANA           = { 0.20, 0.50, 0.90 },
    RAGE           = { 0.85, 0.20, 0.20 },
    FOCUS          = { 0.85, 0.45, 0.15 },
    ENERGY         = { 0.90, 0.85, 0.25 },
    COMBO_POINTS   = { 0.85, 0.35, 0.55 },
    RUNES          = { 0.45, 0.75, 0.85 },
    RUNIC_POWER    = { 0.30, 0.80, 0.90 },
    SOUL_SHARDS    = { 0.55, 0.35, 0.85 },
    LUNAR_POWER    = { 0.35, 0.45, 0.90 },
    HOLY_POWER     = { 0.95, 0.90, 0.55 },
    ALTERNATE      = { 0.55, 0.80, 0.35 },
    MAELSTROM      = { 0.25, 0.60, 0.95 },
    CHI            = { 0.60, 0.95, 0.85 },
    INSANITY       = { 0.55, 0.25, 0.75 },
    BURNING_EMBERS = { 0.90, 0.45, 0.10 },
    DEMONIC_FURY   = { 0.60, 0.35, 0.80 },
    ARCANE_CHARGES = { 0.35, 0.65, 0.95 },
    FURY           = { 0.80, 0.25, 0.55 },
    PAIN           = { 0.90, 0.50, 0.10 },
    ESSENCE        = { 0.45, 0.75, 0.85 },
}

local function UpdatePowerColor(frame)
    local unit = frame.unit
    local bar = frame.power
    -- 目标的目标没有能量条，而这个函数被 Apply 遍历所有框时无条件调用：不早退就会抛 "attempt to index field 'power' (a nil value)"。
    if not bar then return end
    -- player / target / targettarget 的能量条提亮，和压暗后的血条拉开层次；自己的条再高一档（血条统一暗奶油色，唯一的亮点就是能量）。
    local brighten = (unit == "player") and 1.45
                  or ((unit == "target" or unit == "targettarget") and 1.25 or 1)

    if Setting(unit, "powerColor") == "theme" then
        local r, g, b = Color:GetResource()
        r, g, b = Brighten(r, g, b, brighten)
        bar:SetStatusBarColor(r, g, b)
        return
    end

    -- 职业色：默认玩家与友方玩家都按职业认，机密 class token 退回能量类型色（"type" 仍可由玩家在设置里选）。
    if Setting(unit, "powerColor") == "class" or (unit ~= "player" and UnitIsPlayer(unit)) then
        local classFile = UnitClassBase(unit)
        if type(classFile) == "string" and not Secrets.IsSecret(classFile) then
            local cr, cg, cb = Color:ClassColor(classFile)
            if cr then
                cr, cg, cb = Brighten(cr, cg, cb, brighten)
                bar:SetStatusBarColor(cr, cg, cb)
                return
            end
        end
    end

    -- Guard so a client that hides the token never hands us a secret table key.
    local _, token, r, g, b = UnitPowerType(unit)
    local tuned = (type(token) == "string" and not Secrets.IsSecret(token))
                  and POWER_COLOR[token] or nil
    if tuned then
        local tr, tg, tb = Brighten(tuned[1], tuned[2], tuned[3], brighten)
        bar:SetStatusBarColor(tr, tg, tb)
        return
    end

    local nr, ng, nb = Secrets.Number(r), Secrets.Number(g), Secrets.Number(b)
    if nr and ng and nb and (nr + ng + nb) > 0 then
        nr, ng, nb = Brighten(nr, ng, nb, brighten)
        bar:SetStatusBarColor(nr, ng, nb)
        return
    end

    local cr, cg, cb = Color:GetResource()
    cr, cg, cb = Brighten(cr, cg, cb, brighten)
    frame.power:SetStatusBarColor(cr, cg, cb)
end

-- 职业资源小格已拆到 Modules/UnitFrames/ClassPower.lua（P5）：M.classpower.*

--- The interpolation to hand to the client: nil means "snap straight to it" (a saved preference).
local function Smoothing()
    if Shared("smoothBars") == false then return nil end
    return Secrets.SMOOTH
end

--- Health-percentage ramp with explicit stops; a red-to-green lerp passes through muddy brown.
local HEALTH_RAMP = {
    { at = 1.00, r = 0.40, g = 0.88, b = 0.42 },
    { at = 0.60, r = 0.94, g = 0.86, b = 0.36 },
    { at = 0.30, r = 0.95, g = 0.58, b = 0.24 },
    { at = 0.00, r = 0.94, g = 0.26, b = 0.26 },
}

local function PercentColor(pct)
    if pct < 0 then pct = 0 elseif pct > 1 then pct = 1 end
    for i = 1, #HEALTH_RAMP - 1 do
        local high, low = HEALTH_RAMP[i], HEALTH_RAMP[i + 1]
        if pct >= low.at then
            local span = high.at - low.at
            local t = span > 0 and (pct - low.at) / span or 0
            return low.r + (high.r - low.r) * t,
                   low.g + (high.g - low.g) * t,
                   low.b + (high.b - low.b) * t
        end
    end
    local last = HEALTH_RAMP[#HEALTH_RAMP]
    return last.r, last.g, last.b
end

local function StringWidth(fs)
    if not fs or type(fs.GetStringWidth) ~= "function" then return 0 end
    local ok, w = pcall(fs.GetStringWidth, fs)
    if not ok then return 0 end
    return Secrets.Number(w) or 0
end

-- 目标框级别标签（Andromeda 同款首领判定：worldboss 或骷髅级 level==-1 都算首领，
-- 解决无限服副本首领 classification 返回 elite + level -1 被只写成普通等级的问题）。
-- 文案格式：普通 lv60；精英 lv62+；稀有 lv61R；稀有精英 lv63+R；首领 lv63+B / 骷髅级 lv??+B。
local UF_CLASS_TIERS = {
    elite     = { suffix = "+",  r = 1.00, g = 0.80, b = 0.24 },
    rare      = { suffix = "R",  r = 0.38, g = 0.78, b = 1.00 },
    rareelite = { suffix = "+R", r = 1.00, g = 0.64, b = 0.22 },
    boss      = { suffix = "+B", r = 1.00, g = 0.32, b = 0.26 },
}

local function LevelTierFor(unit, level)
    local ok, classification = pcall(UnitClassification, unit)
    if ok and type(classification) == "string" and not Secrets.IsSecret(classification) then
        if classification == "worldboss" or level == -1 then return UF_CLASS_TIERS.boss end
        return UF_CLASS_TIERS[classification]
    end
    if level == -1 then return UF_CLASS_TIERS.boss end
    return nil
end

local function UpdateName(frame)
    local unit = frame.unit
    if not UnitExists(unit) then return end

    -- Colouring follows identity, so it is refreshed here: the pet frame still needs its bar coloured.
    UpdateBarLook(frame)

    local nameText = frame.name
    if not nameText then return end   -- pet frames carry no text

    -- 目标的目标是自己时显示 ">☆<"（☆ 中国红 #DE2910）。**UnitIsUnit 在本客户端标注机密**（战斗窗返回机密布尔）：
    -- 明文判定可用才显示，判定是机密就用真名；机密布尔不真值测试、不缓存上一次判定。
    if unit == "targettarget" then
        local okSelf, isSelf = pcall(UnitIsUnit, unit, "player")
        if okSelf and not Secrets.IsSecret(isSelf) and isSelf then
            nameText:SetText(">|cffde2910☆|r<")
            local r, g, b = Color:GetEdge()
            nameText:SetTextColor(r, g, b, 1)
            return  -- targettarget 没有 level / 血量文本，直接收
        end
    end

    -- 本客户端战斗窗口 UnitName 返回的就是**机密字符串**（名牌能显示名字，是因为它把机密串原样 SetText 进显示控件：机密值可展示、不可读）。
    -- 策略：明文 → 职业色 + 名字优先官方缩写（Ambiguate 去服务器后缀、SetTextToFit 按宽度缩写），仍超宽才 FitText 缩字号；
    -- 机密串 → 官方 SetTextToFit 允许机密串，不量宽 / 不派生 / 不比较，底色退主题 neutral；读不到 → frame.label。
    local okName, name = pcall(UnitName, unit)
    local rawName = okName and type(name) == "string" and name or nil
    local secretName = rawName ~= nil and Secrets.IsSecret(rawName)
    local classFile
    if rawName ~= nil and not secretName then
        local okClass, _, class = pcall(UnitClass, unit)
        if okClass and type(class) == "string" and not Secrets.IsSecret(class) then
            classFile = class
        end
    end
    -- 先写等级 + 阶级后缀、再量 levelW 排名字：旧版先 StringWidth(level) 后才 SetText 新等级，
    -- 切到精英/首领目标的首拍会用上一只的窄宽量名字，标签变长后与名字/百分比重叠。
    local levelFs = frame.level
    if levelFs then
        local level = Secrets.Number(UnitLevel(unit))
        local tier = LevelTierFor(unit, level)
        local lvLabel
        if level and level > 0 then
            lvLabel = "lv" .. level
        elseif level == -1 then
            lvLabel = "lv??"
        else
            lvLabel = ""
        end
        if lvLabel ~= "" and tier then
            lvLabel = lvLabel .. tier.suffix
        end
        local ffd = GetFFD(frame)
        if ffd.levelLabel ~= lvLabel then
            ffd.levelLabel = lvLabel
            levelFs:SetText(lvLabel)
        end
        local lr, lg, lb
        if tier then
            lr, lg, lb = tier.r, tier.g, tier.b
        else
            lr, lg, lb = Color:GetNeutral()
        end
        if type(lr) == "number" and not Secrets.IsSecret(lr)
            and (ffd.levelR ~= lr or ffd.levelG ~= lg or ffd.levelB ~= lb) then
            ffd.levelR, ffd.levelG, ffd.levelB = lr, lg, lb
            levelFs:SetTextColor(lr, lg, lb, 1)
        end
    end

    -- 规则：名字最多占框宽 70%，超长先用官方 API 缩写，仍超宽才缩字号（Widget:FitText 的 preferAbbrev）；
    -- frame.nameCap 仍由布局登记但不再读。名字与 level / 血量文字同占框顶那行左右分列：这两段占的宽不够留 30% 时再收。
    -- 机密串交给 SetTextToFit 的允许机密分支（不测宽不缩字）。
    do
        local W = frame:GetWidth() or 160
        local maxW = W * 0.70
        local levelW  = StringWidth(frame.level)
        local healthW = StringWidth(frame.healthText)
        if levelW + healthW > 0 then
            maxW = math.min(maxW, W - levelW - healthW - 6)
        end
        Widget:FitText(nameText, rawName or frame.label, maxW, Marked(frame, "textSize") or NAME_SIZE, nil, 6, nil, true)
    end

    local r, g, b = Color:ClassColor(classFile)
    if not r then
        -- 机密窗口里的名字没有职业信息：给主题中性色，底边不误导。
        if secretName then
            r, g, b = Color:GetNeutral()
        else
            r, g, b = Color:GetEdge()
        end
    end
    nameText:SetTextColor(r, g, b, 1)
end

local function UpdateHealthBar(frame)
    local unit = frame.unit
    if not UnitExists(unit) then return end

    local current, maximum = UnitHealth(unit), UnitHealthMax(unit)
    Secrets.SetBar(frame.health, current, maximum, Smoothing())
    RefreshLowHealth(frame, current, maximum)
    UpdateDesaturation(frame)
    return current, maximum
end

--- 文本部分从 UpdateHealth 拆出来，供同帧脏标记合并：血条填充每拍立刻走，文字下一帧统一刷一次。
local function UpdateHealthText(frame, current, maximum)
    local unit = frame.unit
    if not UnitExists(unit) then return end
    local healthText = frame.healthText
    if not healthText then return end -- pet frames carry no text
    if current == nil then current, maximum = UnitHealth(unit), UnitHealthMax(unit) end

    -- 机密安全缩写优先：原始值（含机密）直传 C 侧 AbbreviateNumbers（快照 [允许污染代码传机密]），
    -- 返回可能是机密字符串 ⇒ SetFormattedText，不 Lua concat。目标框保持百分比（既有设计）。
    local NF = ns.NumberFormat
    local shown
    if unit == "target" then
        shown = Secrets.FormatHealthPercent(healthText, unit, current, maximum)
    else
        local a, b = NF.Abbrev(current), NF.Abbrev(maximum)
        if a ~= nil and b ~= nil then
            shown = pcall(healthText.SetFormattedText, healthText, "%s / %s", a, b)
        end
    end

    if not shown then
        -- 缩写不可用（API 缺失 / 写入被拒）：退回普通算术，再退百分比曲线。
        -- **不要拿 C_Secrets 的健康预测当门**：实测它和真实值不一致（副本内预测允许读取但 UnitHealth 是机密）。
        local c, m = Secrets.Number(current), Secrets.Number(maximum)
        if c and m and m > 0 then
            if unit == "target" then
                shown = pcall(healthText.SetText, healthText, math.round(c / m * 100) .. "%")
            else
                -- 优先走官方 AbbreviateNumbers（NF.Abbrev），缺 API 才退回 Math:ShortNumber 纯 Lua。
                local ac, am = NF.Abbrev(c), NF.Abbrev(m)
                if ac ~= nil and am ~= nil then
                    shown = pcall(healthText.SetText, healthText, ac .. " / " .. am)
                else
                    local style = (ns:DB().numberFormat == "cn") and "cn" or nil
                    shown = pcall(healthText.SetText, healthText, Math:ShortNumber(c, 1, style) .. " / "
                        .. Math:ShortNumber(m, 1, style))
                end
            end
        else
            shown = Secrets.FormatHealthPercent(healthText, unit, current, maximum)
        end
    end

    -- 上色仍需普通比值；机密时跳过（保留上次颜色）。
    if Setting(unit, "textColorByPercent") ~= false then
        local c, m = Secrets.Number(current), Secrets.Number(maximum)
        if c and m and m > 0 then
            healthText:SetTextColor(PercentColor(c / m))
        end
    end

    if not shown then healthText:SetText("") end
end

--- 立即全刷（RefreshUnit / Apply / 切目标走这条）。
local function UpdateHealth(frame)
    local current, maximum = UpdateHealthBar(frame)
    UpdateHealthText(frame, current, maximum)
end

-- 同帧脏标记合并（ShestakUI/oUF 的 stringsToUpdate 思路）：一帧里连着来的 UNIT_HEALTH /
-- UNIT_MAXHEALTH / UNIT_NAME_UPDATE 只把框标脏，下一帧统一刷一次文本。
-- 血条填充、低血预警、去饱和仍每拍立刻走；贵的 FitText / SetFormattedText 合并。
local pendingText = setmetatable({}, { __mode = "k" })   -- frame -> { health = true, name = true }

local function FlushText(frame)
    local bits = pendingText[frame]
    if not bits then return end
    pendingText[frame] = nil
    if not Secrets.Bool(frame:IsShown(), false) then return end
    if bits.health then UpdateHealthText(frame) end
    if bits.name then UpdateName(frame) end
end

local function MarkTextDirty(frame, kind)
    local bits = pendingText[frame]
    if not bits then
        bits = {}
        pendingText[frame] = bits
    end
    bits[kind] = true
    ns.Scheduler:Coalesce(frame, FlushText)
end

local function UpdatePower(frame)
    local unit = frame.unit
    -- 配色案：目标的目标没有能量条（frame.power == nil），整条路径短路。
    if not frame.power or not UnitExists(unit) then return end

    Secrets.SetBar(frame.power, UnitPower(unit), UnitPowerMax(unit), Smoothing())
    UpdatePowerColor(frame)
    UpdateDesaturation(frame)

    -- Hide a bar the unit simply does not have (e.g. a rogue with 0 max energy).
    local maximum = Secrets.Number(UnitPowerMax(unit))
    frame.power:SetShown(maximum == nil or maximum > 0)
end

-- 施法条已拆到 Modules/UnitFrames/CastBar.lua（P5）：M.castbar.*

-- 光环子系统已拆到 Modules/UnitFrames/Auras.lua（P5）：接口 M.auras.EnsureTargetAuras / M.auras.RebuildTargetAuras
-- （内部样式经 ns.AuraButtonStyle / ns.PrepareAuraStyle 供 BuffFrame 复用）。

-- 内部表共享给 Auras.lua（它在 .toc 里紧随本文件加载）。
M.frames = frames
M.Shared = Shared
M.Setting = Setting

-- 职业资源色 token 表（ClassPower.lua 也要用；原样共享，不改语义）。
M.POWER_COLOR = POWER_COLOR

-- 血条配色统一引擎（Groups.lua 共用）：风格覆盖、原配色、织纹浓度、透明档渐变都在这一份。
-- 小队 / 团队框因此与单位框（玩家 / 目标 / 焦点 / 宠物）走完全相同的算法。
M.HealthStyle = {
    StyleColors   = StyleColors,
    IsTransparent = IsTransparentStyle,
    ReactionColor = ReactionColor,
    GradientColor = GradientColor,
    WeaveAlpha    = WeaveAlpha,
    Paint         = PaintHealth,
    GroupBase     = GroupBaseColors,
    UnitBase      = UnitBase,
    -- 低血量转红预警（Andromeda 对齐后默认关）。要恢复旧观感：把 LOW_HEALTH_ALERT 改 true 即可。
    LowAlert      = LOW_HEALTH_ALERT,
    LowThreshold  = LOW_HEALTH_AT,
    -- 低血量判定（供小队 / 团队 / 首领框共用同一份阈值与开关）
    IsLow         = function(pct)
        return LOW_HEALTH_ALERT and pct ~= nil and pct <= LOW_HEALTH_AT
    end,
}

--- 摆好一个单位框。位置读写统一交给 Utils/Mover.lua：归一落点、网格/互相吸附、战斗锁、依赖顺序都在那边。
local function PositionFrame(frame)
    if not frame then return end
    ns.Mover:Apply(frame.unit)
end


-- The border doubles as a live signal: the colour runs through Widget:SetBorderState so theme refresh re-applies it.

--- Threat glow colours via the Monet palette: 1 primary, 2 blend, 3 danger, 4 tanking -> health (holding it is "safe").
local function ThreatBorder(status)
    if status == 4 then return Color:GetHealth() end
    if status == 3 then return Color:GetDanger() end
    if status == 2 then return Color:Blend("primary", "danger", 0.6) end
    return Color:GetPrimary()
end

--- The colour the state layer (LibMonetColor-Anim-1.0) last delivered: the BASE of the border -- hover and threat paint
--- over it and hand it back when they are done, so the state tint is never lost.
local function RestoreDynamicBorder(frame)
    if not frame then return end
    local c = frame.monetColor
    if c then
        Widget:SetBorderState(frame, c.r, c.g, c.b, c.a)
    else
        Widget:SetBorderState(frame, nil)
    end
end

--- Paint the state layer's colour -- unless hover or threat currently owns the border.
local function ApplyDynamicBorder(frame)
    if not frame or frame.monetBorderOverride then return end
    local c = frame.monetColor
    if not c then return end
    Widget:SetBorderState(frame, c.r, c.g, c.b, c.a)
end

--- Re-evaluate the threat glow. Secret status: keep a still-true glow until PLAYER_REGEN_ENABLED (no raise/clear).
local function UpdateThreat(frame)
    if not Shared("threatGlow") then return end

    -- UnitThreatSituation 返回 nil 有两种含义：机密值（受限环境）→ 保留上次状态、等 PLAYER_REGEN_ENABLED；
    -- 普通 nil → 客户端压根没有威胁信息，此时必须**清掉**红边（否则 threatStatus 停在 3、override 一直是 true，红边再也不消失）。
    local raw = UnitThreatSituation(frame.unit)
    if raw ~= nil and Secrets.IsSecret(raw) then return end
    local status = Secrets.Number(raw) or 0

    frame.threatStatus = status
    if status > 0 then
        -- The threat owns the border until it ends.
        frame.monetBorderOverride = true
        local r, g, b, a = ThreatBorder(status)
        Widget:SetBorderState(frame, r, g, b, a)
    elseif not Widget:IsMouseOver(frame) then
        -- Drop the glow; the state layer's colour is the base again.
        frame.monetBorderOverride = false
        RestoreDynamicBorder(frame)
    end
end

--- Hover: a soft halo outside the frame (not a hard stroke). Entered = show, left = hide; the secure frame is
--- observed by Widget:HoverWatch, so no scripts and no border-state writes on it.
local function HoverBorder(frame, enter)
    if not Shared("hoverGlow") then return end
    if frame.threatStatus and frame.threatStatus > 0 then return end
    local hl = Marked(frame, "ufGlow")
    if not hl then return end
    if enter then
        -- The theme colour may have moved (zone / palette): repaint gradients + corner caps on entry.
        local paint = Marked(frame, "ufGlowPaint")
        if paint then pcall(paint) end
        pcall(hl.Show, hl)
    else
        pcall(hl.Hide, hl)
    end
end

local function UnitTipHide()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

local function UnitTipEnter(frame)
    if not Widget:Readable(frame) then UnitTipHide(); return end

    local unit = frame.unit
    if type(unit) ~= "string" or not Secrets.CanRead(unit) or Secrets.IsSecret(unit)
       or not Secrets.CanReadIdentity(unit) then
        UnitTipHide()
        return
    end

    local tip = _G.GameTooltip
    if not tip then return end
    if not pcall(tip.SetOwner, tip, frame, "ANCHOR_RIGHT") then UnitTipHide(); return end
    if not pcall(tip.SetUnit, tip, unit) then UnitTipHide(); return end
    pcall(tip.Show, tip)
end

-- Stable module-level callbacks: HoverWatch de-duplicates by identity and sends its leave edge on visibility change.
local function UnitHoverEnter(frame)
    UnitTipEnter(frame)
    HoverBorder(frame, true)
    local glow = Marked(frame, "ufGlow")
    if glow then pcall(glow.Show, glow) end
end

local function UnitHoverLeave(frame)
    UnitTipHide()
    HoverBorder(frame, false)
    local glow = Marked(frame, "ufGlow")
    if glow then pcall(glow.Hide, glow) end
end

--- The state layer (LibMonetColor-Anim-1.0) drives the border colour (combat brightening, entry flash, low-health red,
--- out-of-combat dimming, rest tint): the layer judges the state, this module only paints what it is handed.
local function RegisterDynamicBorders()
    local Anim = ns:GetAnim()
    if not Anim then return end
    for _, unit in ipairs(UNITS) do
        local frame = frames[unit]
        if frame and not frame.monetBorder then
            frame.monetBorder = Anim:RegisterColorSink(function(r, g, b, a)
                frame.monetColor = { r = r, g = g, b = b, a = a }
                ApplyDynamicBorder(frame)
            end, {
                -- The border slot follows the user's choice (edge / ambient / highlight / neutral) per repaint.
                base = function() return Color:GetBorderKey() end,
                pulse = true,
            })
        end
    end
end

local function BuildUnitBars(frame, border, width, healthHeight, powerHeight, showPower)
    local health = Widget:Bar(frame, width - border * 2, healthHeight)
    health:SetPoint("TOPLEFT", frame, "TOPLEFT", border, -border)
    health:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -border, -border)

    -- The *missing* part: a plain texture behind the fill, tinted by UpdateHealthColor.
    local lost = Widget:LostBarBG(health, 1, 1, 1)

    -- The ground the bar sits on: the Monet canvas weave (created after `lost`, so over it but under the fill).
    Widget:BarWeave(health, { alpha = 0.35 })

    -- B1 血条刻度线（25/50/75%）：几何取建条参数（配置里的普通数字，零帧几何读取），开关读配置总闸。
    -- 默认单位框血条 4px < 10px 门控，这里传了也不会画；配置把条高调到 ≥10px 才出现。
    Widget:BarTicks(health, { width = width - border * 2, height = healthHeight })

    -- 1px separator between health and power, tinted with the border colour: a black line vanishes on near-black
    -- background. （目标的目标没有能量条：这一行整个跳过，frame.power 保持 nil，后面的调用都有 nil 守卫。）
    local separator, power
    if showPower then
        separator = health:CreateTexture(nil, "OVERLAY")
        separator:SetHeight(1)
        separator:SetPoint("TOPLEFT", health, "BOTTOMLEFT", 0, 0)
        separator:SetPoint("TOPRIGHT", health, "BOTTOMRIGHT", 0, 0)
        local sr, sg, sb = Color:GetBorder()
        separator:SetColorTexture(sr, sg, sb, 0.55)

        -- 能量条：**纯高亮平涂**，不用渐变。传显式材质后 Widget:Bar 不叠运行时渐变、不按高度换剖面 —— 顶点色就是资源色。
        power = Widget:Bar(frame, nil, nil, "monet_barfill")
        power:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", border, border)
        power:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -border, border)
        power:SetHeight(powerHeight)
        power:SetStatusBarColor(Color:GetResource())

        Widget:BarWeave(power)
    end

    frame.health = health
    frame.healthLost = lost
    frame.healthSeparator = separator
    frame.power = power
end

-- 名字 / 等级 / 血量百分比三处文本（位置与有无由 TEXT_LAYOUT 决定）。
local function BuildUnitTexts(frame, unit)
    local layout = TEXT_LAYOUT[unit] or {}
    frame.nameCap = layout.cap
    -- 字号按尺寸档位取（大框架 11 / 一般框架 10），名字、等级、血量三处**必须同一个数**，
    -- 否则同一行会一大一小；UpdateName 的 FitText 也从 Mark 里读回它。
    local textSize = TextSize()
    Mark(frame, "textSize", textSize)

    -- New layout: [Name(LEFT)] ...... [2px] [Health%] [2px] [Level(RIGHT)]

    if layout.name then
        frame.name = Widget:Font(frame, textSize, "pixel", "edge",
            layout.name == "CENTER" and "CENTER" or layout.name)
        if layout.name == "LEFT" then
            frame.name:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, TEXT_GAP)
        elseif layout.name == "RIGHT" then
            frame.name:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, TEXT_GAP)
        else
            frame.name:SetPoint("BOTTOM", frame, "TOP", 0, TEXT_GAP)
        end
    end

    if layout.name and layout.level then
        frame.level = Widget:Font(frame, textSize, "pixel", "neutral", "RIGHT")
        frame.level:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, TEXT_GAP)
    end

    if layout.healthText then
        -- white 键：血量数字恒纯白、不随主题变（HUD 数字语义）；字号跟档位走（与名字同一颗）。
        frame.healthText = Widget:Font(frame, textSize, "pixel", "white", "RIGHT")
        -- Health% sits 2px left of Level (or right of Name if no Level); the level must exist first.
        if frame.level then
            frame.healthText:SetPoint("RIGHT", frame.level, "LEFT", -2, 0)
        elseif frame.name then
            frame.healthText:SetPoint("LEFT", frame.name, "RIGHT", 2, 0)
        else
            frame.healthText:SetPoint("BOTTOMRIGHT", frame, "TOPRIGHT", 0, TEXT_GAP)
        end
    end
end

-- 收尾：主题 / 轮询提示与悬停边框 / 拖动登记 / 位置记忆。
local function FinishUnitFrame(frame, unit, position, border)
    -- 12-12 亮度：底衬走 `fillFull`（不再乘 SURFACE_FILL.panel 0.60），落地 1.0 实底。
    -- 小面积板换来的是"条与底"的对比，不像整面窗底那样吃掉通透感。
    Widget:Theme(frame, { thickness = border, bgAlpha = 1, fillFull = true })

    -- Hover halo: **four analytic gradient edges + four textured corners** (2026-12-12). Why this shape:
    --   ① A 9-slice edgeFile either slices mid-band (bright teeth) or, when band == edgeSize, shows the
    --      texture's quantised ramp plus a stair-stepped distance field on the diagonals.
    --   ② Four full-width SetGradient strips are smooth but must overlap at the corners, and 1-(1-a)²
    --      makes all four corners brighter. Keeping them apart leaves gaps.
    --   ③ So: edges are analytic (pixel-continuous, no steps), corners are the texture's 12×12 corner
    --      region (a distance field — never doubled, never broken). The texture ramp is linear, i.e. the
    --      same curve as the gradients, so the two meet without a bright or dark seam.
    -- Geometry: reach 9px outside the frame; strips span only the middle (corners are 9×9 caps);
    -- brightest (0.90) against the frame, fading linearly to 0 at the outer edge.
    -- Drawn one level below the frame and mouse-transparent: secure clicks / right-click menus unaffected.
    do
        local REACH = 9
        local tex = Media:Texture("monet_soft_outline")
        if tex then
            local glow = CreateFrame("Frame", nil, frame)
            glow:SetPoint("TOPLEFT", frame, "TOPLEFT", -REACH, REACH)
            glow:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", REACH, -REACH)
            pcall(glow.EnableMouse, glow, false)
            pcall(glow.SetFrameLevel, glow, math.max(0, frame:GetFrameLevel() - 1))

            local white = Media.texture.blank
            local function Strip()
                local t = glow:CreateTexture(nil, "ARTWORK")
                -- 这四条边随后走 SetGradient 画渐变；SetColorTexture 在 SetGradient 路径下不出图，必须保留白底贴图。
                t:SetTexture(white)
                return t
            end
            local top, bottom, left, right = Strip(), Strip(), Strip(), Strip()
            top:SetPoint("TOPLEFT", glow, "TOPLEFT", REACH, 0)
            top:SetPoint("TOPRIGHT", glow, "TOPRIGHT", -REACH, 0)
            top:SetHeight(REACH)
            bottom:SetPoint("BOTTOMLEFT", glow, "BOTTOMLEFT", REACH, 0)
            bottom:SetPoint("BOTTOMRIGHT", glow, "BOTTOMRIGHT", -REACH, 0)
            bottom:SetHeight(REACH)
            left:SetPoint("TOPLEFT", glow, "TOPLEFT", 0, -REACH)
            left:SetPoint("BOTTOMLEFT", glow, "BOTTOMLEFT", 0, REACH)
            left:SetWidth(REACH)
            right:SetPoint("TOPRIGHT", glow, "TOPRIGHT", 0, -REACH)
            right:SetPoint("BOTTOMRIGHT", glow, "BOTTOMRIGHT", 0, REACH)
            right:SetWidth(REACH)

            -- Corner caps: SetTexCoord(left, right, top, bottom); each cap's outer corner is a texture corner.
            local UV = 12 / 64
            local CAPS = {
                { "TOPLEFT",     0,       UV,    0,       UV    },
                { "TOPRIGHT",    1 - UV,  1,     0,       UV    },
                { "BOTTOMLEFT",  0,       UV,    1 - UV,  1     },
                { "BOTTOMRIGHT", 1 - UV,  1,     1 - UV,  1     },
            }
            local caps = {}
            for i = 1, 4 do
                local c = CAPS[i]
                local t = glow:CreateTexture(nil, "ARTWORK")
                t:SetTexture(tex)
                t:SetSize(REACH, REACH)
                t:SetTexCoord(c[2], c[3], c[4], c[5])
                t:SetPoint(c[1], glow, c[1], 0, 0)
                caps[i] = t
            end

            -- Repainted on every hover entry so a palette change is picked up without a reload.
            -- SetGradient endpoint order on this client: VERTICAL min is the BOTTOM, HORIZONTAL min the LEFT.
            local function paint()
                local r, g, b = Color:GetEdge()
                local A = 0.90
                if type(CreateColor) == "function" then
                    local clear, solid = CreateColor(r, g, b, 0), CreateColor(r, g, b, A)
                    pcall(top.SetGradient, top, "VERTICAL", solid, clear)      -- solid on the frame side
                    pcall(bottom.SetGradient, bottom, "VERTICAL", clear, solid)
                    pcall(left.SetGradient, left, "HORIZONTAL", clear, solid)
                    pcall(right.SetGradient, right, "HORIZONTAL", solid, clear)
                else
                    for _, t in ipairs({ top, bottom, left, right }) do
                        pcall(t.SetVertexColor, t, r, g, b, A * 0.55)
                    end
                end
                for i = 1, 4 do pcall(caps[i].SetVertexColor, caps[i], r, g, b, A) end
            end
            paint()
            Mark(frame, "ufGlow", glow)
            Mark(frame, "ufGlowPaint", paint)
            glow:Hide()
        end
    end
    -- SecureUnitButtonTemplate 不写 OnEnter/OnLeave：提示与边框统一走轮询；Mouse 必须打开才能悬停，显隐只由 driver 控制。
    frame:EnableMouse(true)
    Widget:HoverWatch(frame, UnitHoverEnter, UnitHoverLeave)

    -- 拖动 / 吸附 / 位置记忆统一走 Utils/Mover.lua（默认位置是调用方给的 position 表）。
    ns.Mover:Register(frame, unit, {
        group   = "unitframes",
        label   = UNIT_LABEL[unit] or unit,
        default = position,
        store   = function() return ns:DB().unitFrames[unit] end,
    })

    frame.position = position
    ApplyVisibility(frame, true)
end

local function CreateUnitFrame(unit, position)
    local border = FrameChrome()
    local width, healthHeight, powerHeight = UnitGeometry(unit)
    -- 目标的目标不画能量条 / 分隔线，血条吸收这两行，占满原来的"血 + 分隔 + 能量"总高（框体总高不变）。
    local showPower = true
    if unit == "targettarget" then
        showPower = false
        healthHeight = healthHeight + 1 + powerHeight
        powerHeight = 0
    end
    -- No split: health + 1px separator + power
    local height = border * 2 + healthHeight + (showPower and (1 + powerHeight) or 0)

    -- 安全单位按钮：左键 = 选中（设为目标），右键 = 弹单位菜单；两个模板写在同一条串里实测可用。
    -- 不在框体写 OnEnter/OnLeave/OnUpdate；提示与悬停边框由 Widget:HoverWatch 轮询。
    local frame = Widget:CreateFrame("MonetUI" .. unit:gsub("^%l", string.upper) .. "Frame",
        UIParent, width, height, "SecureUnitButtonTemplate, BackdropTemplate", "CheckButton")
    frame.unit = unit
    frame.label = UNIT_LABEL[unit] or unit

    -- 单位按钮的契约：unit + *type1(target) + *type2(togglemenu)，全部在创建时设好（登录时不在战斗中），之后战斗里不再改。
    pcall(frame.SetAttribute, frame, "unit", unit)
    pcall(frame.SetAttribute, frame, "*type1", "target")
    pcall(frame.SetAttribute, frame, "*type2", "togglemenu")
    pcall(frame.RegisterForClicks, frame, "AnyUp")

    BuildUnitBars(frame, border, width, healthHeight, powerHeight, showPower)

    -- The class resource hangs under the player frame only; it owns Blizzard's class power.
    if unit == "player" then
        M.classpower.CreateClassPower(frame)
    end
    if unit == "player" or unit == "target" then
        M.castbar.CreateCastBar(frame)
    end

    UpdateBarLook(frame)

    BuildUnitTexts(frame, unit)

    -- 暴雪只在目标 / 焦点 / 目标的目标上画团队标记；图标挂在框体右上之外，不遮名字，也不和目标光环抢位置。
    if unit == "target" or unit == "focus" or unit == "targettarget" then
        local size = Media:SnapUnit(RAID_ICON_SIZE)
        local raidIcon = frame:CreateTexture(nil, "OVERLAY", nil, 2)
        raidIcon:SetTexture(RAID_ICON_SHEET)
        raidIcon:SetSize(size, size)
        raidIcon:SetPoint("BOTTOMLEFT", frame, "TOPRIGHT", 4, TEXT_GAP)
        raidIcon:Hide()
        frame.raidIcon = raidIcon
    end

    FinishUnitFrame(frame, unit, position, border)

    return frame
end

function M:GetFrame(unit)
    return frames[unit]
end

function M:UpdateUnit(unit, kind, powerType)
    local frame = frames[unit]
    if not frame then return end

    -- **施法事件不拿框显隐当门**（2026-12-16 修）：1.60 的 `IsShown` 标了 SecretReturnsForAspect(Shown)，
    -- 战斗 / 受限窗口里是机密布尔 —— `Secrets.Bool(x, false)` 读不动就落回 false，
    -- 于是每次 UNIT_SPELLCAST_START / CHANNEL_UPDATE 都当成 STOP 走 HideCast，玩家 / 目标三角整段不出现。
    -- 单位不在时 `CastInfo` 自身返回 nil，`UpdateCast` 内部会 HideCast 收尾，不需要这层前置门。
    if kind == "cast" then
        if M.castbar then M.castbar.UpdateCast(frame) end
        return
    end

    -- IsShown 在 1.60 标了 SecretReturnsForAspect（Shown），受限时会是机密值：用 Secrets.Bool 兜。
    if not Secrets.Bool(frame:IsShown(), false) then return end
    if kind == "health" then
        UpdateHealthBar(frame)
        MarkTextDirty(frame, "health")
    elseif kind == "power" then
        UpdatePower(frame)
        -- Only the resource's own power type is worth a refresh (energy ticks all the time).
        if M.classpower.ClassPowerIn(frame, powerType) then
            M.classpower.UpdateClassPower(frame)
        end
    else
        MarkTextDirty(frame, "name")
    end
end

--- 团队标记：设置门在这里，贴图逻辑（索引原样交给客户端、机密值不比较）在 `Utils/Compat.lua:SetRaidTargetIcon`，姓名板同款。
local function UpdateRaidIcon(frame)
    local tex = frame.raidIcon
    if not tex then return end
    if Shared("showRaidIcon") == false then tex:Hide(); return end
    ns.Compat:SetRaidTargetIcon(tex, frame.unit)
end

--- Show / hide a frame for the unit and refresh all of its parts（显隐由 visibility 驱动，这里只把内容刷成当前单位的值）。
local function RefreshUnit(unit)
    local frame = frames[unit]
    if not frame then return end
    -- 立即全刷会覆盖所有字段，清掉同帧攒着的脏标记，免得下一帧重复刷一次。
    pendingText[frame] = nil
    if not UnitExists(unit) then
        -- 单位没了：顺手把威胁状态清掉，否则下次显形会先亮一圈旧红边（targettarget 尤其常见）。
        frame.threatStatus = nil
        if frame.monetBorderOverride then
            frame.monetBorderOverride = false
            RestoreDynamicBorder(frame)
        end
        -- 施法条也要收：这块框可能马上被换给另一个单位，留着的三角会"挂"在新目标上。
        if M.castbar then M.castbar.HideCast(frame) end
        if frame.raidIcon then frame.raidIcon:Hide() end
        return
    end

    UpdateHealth(frame)
    UpdatePower(frame)
    M.classpower.UpdateClassPower(frame)
    UpdateName(frame)
    UpdateRaidIcon(frame)
    UpdateThreat(frame)
    -- 施法条跟着一起对齐：框重新出现时（切目标 / 登录 / 换区域）按"现在真的在打什么"摆，不依赖下一次施法事件。
    if M.castbar then M.castbar.UpdateCast(frame) end
    -- A fresh target means a fresh aura list; lift (or re-stack) it above our bar.
    if unit == "target" and M.auras then M.auras.EnsureTargetAuras(frame) end
end

function M:UpdateAll()
    for _, unit in ipairs(UNITS) do
        RefreshUnit(unit)
    end
end

--- 颜色类设置改了要立刻看得到：重涂血条 / 损失部分 / 能量条 / 分隔线，再刷一遍数值（颜色是建框时一次性涂的，只跑 UpdateAll 不会重涂）。
function M:Apply()
    for _, frame in pairs(frames) do
        UpdateHealthColor(frame)
        UpdatePowerColor(frame)
        -- B1 刻度线开关：只 Show / Hide 既有刻度（几何沿用建条时存下的配置数字，零帧几何读取；
        -- 刻度是 region 不是 frame，region 的显隐不受战斗受限窗口管）。
        if frame.health then Widget:BarTicks(frame.health) end
        -- 施法条样式 / 条高 / 倒计时开关：重摆我们自己的普通子框后由下方 UpdateAll 重刷状态，免 /reload。
        if M.castbar and M.castbar.LayoutCastBar then M.castbar.LayoutCastBar(frame) end
    end
    -- 宠物框的"悬停 / 选中才显示"也在这里落地：配置面板改勾立刻生效，不用 /reload。
    ApplyPetHover(frames.pet, Shared("petHover") ~= false)
    self:UpdateAll()
end

--- 血条配色自查（`/mui lost`）：一眼看出是**样式没落地**（style 还是 weave / DB 没存上）还是**落地了但被盖住**（weaveAlpha 仍 0.85）。
function M:DebugLost()
    for _, unit in ipairs(UNITS) do
        local frame = frames[unit]
        local style = Setting(unit, "lostColor")
        local r, g, b = LostColor(unit)
        local weave = frame and frame.health and Marked(frame.health, "weave")
        local function alphaOf()
            if not weave then return "nil" end
            local ok, value = pcall(weave.GetAlpha, weave)
            if ok and value then return ("%.2f"):format(value) end
            return "?"
        end
        local before = alphaOf()
        -- 幂等：现场再算一次。跑完 alpha 变了 = 平时的刷新路径没走到 ApplyWeaveDensity。
        if frame then ApplyWeaveDensity(frame) end
        ns:Print(("%s：风格 %s　样式 %s　空槽色 %.2f/%.2f/%.2f　织纹 %s → %s　mark=%s　frame.unit=%s")
            :format(unit, tostring(Shared("healthStyle")), tostring(style), r or -1, g or -1, b or -1,
                before, alphaOf(), tostring(frame and GetFFD(frame).weaveAlpha), tostring(frame and frame.unit)))
    end
end

local UNIT_EVENTS = {
    UNIT_HEALTH               = "health",
    UNIT_MAXHEALTH            = "health",
    UNIT_POWER_UPDATE         = "power",
    UNIT_MAXPOWER             = "power",
    UNIT_DISPLAYPOWER         = "power",
    UNIT_NAME_UPDATE          = "name",
    UNIT_CONNECTION           = "name",
    UNIT_LEVEL                = "name",
    UNIT_CLASSIFICATION_CHANGED = "name",
    UNIT_SPELLCAST_START      = "cast",
    UNIT_SPELLCAST_STOP       = "cast",
    UNIT_SPELLCAST_FAILED     = "cast",
    UNIT_SPELLCAST_INTERRUPTED = "cast",
    UNIT_SPELLCAST_DELAYED    = "cast",
    UNIT_SPELLCAST_CHANNEL_START = "cast",
    UNIT_SPELLCAST_CHANNEL_UPDATE = "cast",
    UNIT_SPELLCAST_CHANNEL_STOP = "cast",
    UNIT_SPELLCAST_INTERRUPTIBLE = "cast",
    UNIT_SPELLCAST_NOT_INTERRUPTIBLE = "cast",
}

-- Factory: the loop variable must not be captured directly.
local function MakeUnitHandler(kind)
    return function(_, changedUnit, ...)
        M:UpdateUnit(changedUnit, kind, ...)
    end
end

local function MakeThreatHandler()
    return function(_, changedUnit)
        local frame = frames[changedUnit]
        if frame and Secrets.Bool(frame:IsShown(), false) then UpdateThreat(frame) end
    end
end

function M:RegisterEvents()
    -- B 方案：布局由引擎的 flow layout 负责，不再需要抢回子帧

    for unit in pairs(frames) do
        for event, kind in pairs(UNIT_EVENTS) do
            EventBus:RegisterUnit(event, unit, MakeUnitHandler(kind))
        end
        -- This client carries the classic-era name; retail's UNIT_THREAT_SITUATION_CHANGED would fail registration.
        EventBus:RegisterUnit("UNIT_THREAT_SITUATION_UPDATE", unit, MakeThreatHandler())
    end

    EventBus:Register("PLAYER_TARGET_CHANGED", function()
        RefreshUnit("target")
        RefreshUnit("targettarget")
    end)

    -- 标记变化事件没有单位载荷，重刷一遍受支持的框即可。
    EventBus:Register("RAID_TARGET_UPDATE", function() M:UpdateAll() end)

    EventBus:Register("UNIT_TARGET", function(_, unit)
        if unit == "target" then RefreshUnit("targettarget") end
    end)

    EventBus:Register("PLAYER_ENTERING_WORLD", function() M:UpdateAll() end)
    EventBus:Register("GROUP_ROSTER_UPDATE", function() M:UpdateAll() end)
    EventBus:Register("PLAYER_REGEN_ENABLED", function()
        -- 战斗中被拦的容器重建 / 开关排队都由 ns:AfterCombat 在更早的统一排空里做掉。
        M:UpdateAll()
    end)
    -- Death / resurrection: the bars grey out and come back.
    EventBus:Register("PLAYER_DEAD", function() M:UpdateAll() end)
    EventBus:Register("PLAYER_ALIVE", function() M:UpdateAll() end)
    EventBus:Register("PLAYER_UNGHOST", function() M:UpdateAll() end)
    EventBus:Register("MONETUI_RESTRICTION_CHANGED", function() M:UpdateAll() end)
    EventBus:Register("MONETUI_THEME_CHANGED", function()
        -- **不重建引擎容器**：重建后那批按钮被我们碰过，引擎在战斗里再写它们就被记成 MonetUI → ADDON_ACTION_BLOCKED UNKNOWN()。
        -- 代价：目标 / 焦点光环的边框颜色保持创建时那一套，/reload 后跟新主题（见 BuffFrame 同款注释）。
        -- 这里必须走 `M:Apply()` 而不是 `M:UpdateAll()`：颜色是建框时一次性涂的，UpdateAll 只刷数值与去饱和；Apply 末尾自带 UpdateAll。
        M:Apply()
    end)
    -- Blizzard_RaidUI 是 LoD 包：加载后补上 RaidGroupButton* 缺失的安全点击属性。
    EventBus:Register("ADDON_LOADED", function(_, name)
        if name == "Blizzard_RaidUI" then M:FixBlizzardRaidButtons() end
    end)
end

local function CanInitialize()
    local managed = type(ns.CanRunProtectedWork) == "function"
    if managed and not ns:CanRunProtectedWork() then return false end
    if not managed and type(ns.IsRestricted) == "function" and ns:IsRestricted() then return false end
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return false end
    return not (type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player") == true)
end

function M:Initialize()
    if not CanInitialize() then
        ns:AfterCombat("unitframes-initialize", function()
            if not ns:IsModuleEnabled("UnitFrames") then return end
            ns:InitializeModule("UnitFrames")
        end)
        return false
    end

    for _, unit in ipairs(UNITS) do
        local default = ns.DEFAULTS.unitFrames[unit]
        frames[unit] = CreateUnitFrame(unit, default)
        PositionFrame(frames[unit])
    end

    if ns:DB().unitFrames.hideBlizzard then
        self:SuppressBlizzard(true)
    end

    -- 宠物框默认"悬停 / 选中才显示"（配置可关，见 ApplyPetHover）。
    ApplyPetHover(frames.pet, Shared("petHover") ~= false)

    -- 暴雪的施法条：这一套自己画，暴雪那条藏掉。
    self:HideBlizzardCastBars(true)

    -- The state layer paints the borders; without it the theme slot is used.
    RegisterDynamicBorders()

    self:RegisterEvents()
    self:FixBlizzardRaidButtons()
    self:UpdateAll()

    -- 位置兜底：Initialize 是"先摆位、再注册 visibility 驱动"，轮到 `targettarget` 时 `target` 可能还没布局，那一拍会落到 fallback；
    -- 所有驱动注册完的下一帧再重贴一次整组（Mover.ApplyOne 自带战斗守卫，重贴读 store() 不抹玩家拖动；整段 pcall）。
    local function ReapplyPositions()
        pcall(function() ns.Mover:ApplyGroup("unitframes") end)
    end
    if type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function" then
        pcall(_G.C_Timer.After, 0, ReapplyPositions)
    else
        ReapplyPositions()
    end
end

--- 安全单位按钮的显隐：走 visibility 驱动（战斗中不能由我们 SetShown）。
local function ApplyEnabled(enabled)
    for _, frame in pairs(frames) do
        ApplyVisibility(frame, enabled)
        -- A hidden module must not keep the state layer's ticker running.
        if frame.monetBorder and frame.monetBorder.SetEnabled then
            frame.monetBorder:SetEnabled(enabled and true or false)
        end
    end
end

function M:SetEnabled(enabled)
    -- 模块整个关掉：暴雪的施法条还回去（我们自己那条也没了）。
    self:HideBlizzardCastBars(not enabled)

    -- 显隐本身是受保护操作：不在战斗当场做，在战斗排队到脱战（ns:AfterCombat）。
    ns:AfterCombat("unitframes-enabled", function()
        ApplyEnabled(enabled)
        -- 容器随模块一起没了 = 光环补扫这一组没有活可干：让账本退场、ticker 该摘就摘。条目不删
        -- （引擎按钮的 initializeFrame 只进来一次），重新打开时 EnsureTargetAuras 会把这一组标回在场。
        if M.auras and M.auras.SetFitMounted then M.auras.SetFitMounted(enabled and true or false) end
        -- 重新开启时 UpdateAll -> RefreshUnit -> EnsureTargetAuras 会把容器显示回来。
        if enabled then self:UpdateAll() end
    end)
end

ns:Register("UnitFrames", M)
