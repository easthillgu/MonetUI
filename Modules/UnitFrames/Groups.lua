-- Modules/UnitFrames/Groups.lua
-- 小队 / 团队框架：暴雪安全头（SecureGroupHeaderTemplate）+ Monet 皮肤。
-- 战斗中"谁被分到哪个按钮"只能由受限环境决定；我们只在头的外面做三件事：建视觉、读状态（Secrets，秘密值不算术）、摆位置（Mover）。
-- 改属性（尺寸 / 间距 / 显隐驱动 / 显隐头本身）都只能脱战做，战斗里排队到 PLAYER_REGEN_ENABLED。

local ADDON_NAME, ns = ...

local Secrets  = ns.Secrets
local Widget   = ns.Widget
local Color    = ns.Color
-- 模块私有的幂等守卫键走 per-module 弱旁表（ns:NewFrameData）。
local FFD, GetFFD = ns:NewFrameData()
local Media    = ns.Media
local Math     = ns.Math
local EventBus = ns.EventBus
local Mover    = ns.Mover

local M = { name = "GroupFrames" }
local Blizzard = ns:GetModule("UnitFrames")

local PARTY_UNITS    = 5   -- 自己 + 小队 1..4
local RAID_GROUPS    = 8
local RAID_PER_GROUP = 5
local BORDER         = Widget.BORDER   -- 1px Monet 发丝边（单一来源见 Utils/Widget.lua）

local RANGE_ALPHA    = 0.45
local RANGE_INTERVAL = 0.25

-- 两种形态（小队 / 团队）共用一条路径，运行时状态按 kind 收在这一张表里：
--   live.party = { anchor, headers = { [1] }, buttons = { ... } }
--   live.raid  = { anchor, headers = { [1..8] }, buttons = { ... } }
-- 以前的 `local party` / `local raid` 是两份几乎逐字相同的 Build / Restyle / Enable / Disable，
-- 改一处忘另一处；现在差异全部收进下面的 KINDS 描述表。
local live = {}
local byUnit = {}
local ticker

local function Config()
    local db = ns:DB()
    return db and db.groupFrames
end

--- 战斗中为真。**优先问 Core 的 `ns:InCombat()`**：本客户端先派发 PLAYER_REGEN_* 再翻 `InCombatLockdown()`，用原始标志会把"脱战补做"判成"还在战斗"。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

-- ---- 单位提示（队伍 / 团队按钮） ----
-- 安全头按钮是 SecureUnitButtonTemplate：不能写 OnEnter/OnLeave 脚本槽（= 污染安全按钮，Widget:UnitTooltip 内部也是 SetScript），
-- 全走 Widget:HoverWatch 轮询；GameTooltip 的摆位由 Modules/Tooltip 接管，这里只 SetOwner → SetUnit → Show，不写 SetPoint。
local function TipHide()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

--- EUI `_ResolveTooltipMode` 的轻量版：只管**我们自己的队伍/团队按钮**，
--- 不改全局 Tooltip 模块（光标跟随 / 小地图贴边仍归那里）。三档：
--- always 总是显示 / outOfCombat 脱战显示（默认）/ never 不显示。
--- 战斗中弹出的队友提示会盖住队伍格，又和光标提示互相顶，是"鼠标错乱"的常见来源。
local function TooltipAllowed(button)
    local cfg = Config()
    local kind = ns:Marked(button, "groupKind") or "party"
    local section = cfg and cfg[kind]
    local mode = section and section.tooltipMode
    if mode ~= "always" and mode ~= "outOfCombat" and mode ~= "never" then
        mode = "outOfCombat"   -- 老存档没有这个键：按默认档，不改玩家其余习惯
    end
    if mode == "never" then return false end
    if mode == "outOfCombat" and InCombat() then return false end
    return true
end

local function TipEnter(button)
    -- 再挡一层：安全按钮一受限，IsVisible 直接抛（HoverWatch 的守卫之外，读按钮前先问）。
    if not Widget:Readable(button) then return end
    if not TooltipAllowed(button) then TipHide(); return end

    -- 战斗显隐由 Tooltip 模块的 hideInCombat 统一管（每帧 PlaceTick），这里再判会和配置打架。

    -- unit 是 MapButtons 写的普通字段，这里**不读 GetAttribute**（受限时可能机密）；值级先过 CanRead，身份再问 CanReadIdentity。
    local unit = button.unit
    if not unit or not Secrets.CanRead(unit) or not Secrets.CanReadIdentity(unit) then
        TipHide()
        return
    end

    local tip = _G.GameTooltip
    if not tip then return end
    if not pcall(tip.SetOwner, tip, button, "ANCHOR_RIGHT") then TipHide(); return end
    if not pcall(tip.SetUnit, tip, unit) then TipHide(); return end
    pcall(tip.Show, tip)
end

local function TipLeave()
    TipHide()
end

--- 一个按钮的高度：上下边 + 血条 + 1px 分隔 + 能量条（没有能量条就不留分隔）。
local function FrameHeight(cfg)
    local power = cfg.power or 0
    return BORDER * 2 + (cfg.health or 16) + (power > 0 and (1 + power) or 0)
end

local function PartyHeight(cfg)
    return PARTY_UNITS * FrameHeight(cfg) + (PARTY_UNITS - 1) * (cfg.spacing or 2)
end

local function RaidHeight(cfg)
    return RAID_PER_GROUP * FrameHeight(cfg) + (RAID_PER_GROUP - 1) * (cfg.spacing or 2)
end

local function RaidWidth(cfg)
    return RAID_GROUPS * cfg.width + (RAID_GROUPS - 1) * (cfg.groupGap or 8)
end

-- ===== 形态描述表 =====
-- 小队 / 团队只差"布局描述"：一张表 + 一条构建 / 重贴 / 启停路径。思路与 EllesmereUI 的团队框模块一致
-- （`ns.RF_*` 那一族按设置分流复用同一套 frame 代码，不写两份几乎一样的实现各自漂移）。
-- **表里只放差异**：列数、每列几个人、驱动 snippet、锚点摆法、旧存档指纹；其余全走同一份代码。
-- 帧名（anchor / header 前缀）是 `/mui skins diagnose` 与 check-frame-list 的判据，不随重构改。
local KINDS = {
    party = {
        anchorName   = "MonetPartyAnchor",
        headerPrefix = "MonetPartyHeader",
        headers      = 1,
        perHeader    = PARTY_UNITS,
        -- `[group:party]` 在团队里也成立，单靠它会让小队框压在团队框上：先判 raid 显式 hide，再判 party show。
        driverOn     = "[group:raid] hide; [group:party] show; hide",
        moverKey     = "groupParty",
        moverLabel   = "小队框架",
        showPlayer   = function(cfg) return cfg.showPlayer ~= false end,
        inUse        = function() return (not IsInRaid()) and IsInGroup() and true or false end,
        placeHeader  = function(header, _, anchor)
            header:ClearAllPoints()
            header:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
        end,
        -- 旧存档里烘着"小队也贴小地图面板左侧"那组精确坐标（stored 优先于 DEFAULTS，光改默认值救不回来）
        legacy       = { point = "RIGHT", relativeTo = "MonetUIMinimapPanel", relativePoint = "LEFT", x = -14, y = 0 },
    },
    raid = {
        anchorName   = "MonetRaidAnchor",
        headerPrefix = "MonetRaidGroup",
        headers      = RAID_GROUPS,
        perHeader    = RAID_PER_GROUP,
        driverOn     = "[group:raid] show; hide",
        moverKey     = "groupRaid",
        moverLabel   = "团队框架",
        sortMethod   = "NAME",
        showPlayer   = function() return true end,
        inUse        = function() return IsInRaid() and true or false end,
        -- 组自右向左铺（照 Andromeda RaidDirections 的 DOWN_LEFT）：第 1 组贴满块右缘，之后每组把 TOPRIGHT
        -- 往左让一个「宽 + 组间距」；每人向下的方向由 StyleHeader 的 point=TOP / yOffset=-spacing 决定。
        placeHeader  = function(header, group, anchor, cfg)
            header:ClearAllPoints()
            header:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", -(group - 1) * (cfg.width + (cfg.groupGap or 8)), 0)
        end,
        -- 旧存档里烘着"团队贴小地图右侧"的 11-23 默认
        legacy       = { point = "LEFT", relativeTo = "MonetUIMinimapPanel", relativePoint = "RIGHT",
                         x = 14, y = 0, width = 48, groupGap = 6 },
    },
}
local KIND_ORDER = { "party", "raid" }

--- 一块框的整体尺寸：宽高都从这一处算（两种形态只有列数 / 行数不同）。
local function GroupWidth(kind, cfg)
    if kind == "raid" then return RaidWidth(cfg) end
    return cfg.width
end

local function GroupHeight(kind, cfg)
    if kind == "raid" then return RaidHeight(cfg) end
    return PartyHeight(cfg)
end

--- 某一块"现在是不是我们接管着"（SetBlizzardHidden 的判据）。放在这里而不是 Apply 旁边：
--- ReparkBlizzardGroups 等更早的调用点也要用，local function 写在后面会被解析成全局 nil。
local function KindReady(kind)
    local cfg = Config()
    if not (cfg and cfg[kind]) then return false end
    return live[kind] ~= nil and cfg[kind].enabled ~= false
end

-- ===== 按钮外观 =====

-- 名字显示：窄团队框只放得下 3 个字，超长截前 3 个字（旧口径"只缩不裁"在 48px 上仍挤成一团）；小队框交给 FitText 缩字号。

--- 按钮名字的基础字号（FitText 的 baseSize 用；small 框 9 / 普通 10）。
local function NameBaseSize(small) return small and 9 or 10 end

--- 名字最多几个字：窄团队框 3；小队框仍按原来的宽松上限。
local function NameCap(cfg)
    local wide = (cfg.width or 72) >= 100
    if GetLocale() == "zhCN" then return wide and 7 or 3 end
    return wide and 10 or 3
end

--- UTF-8 安全截取前 N 个字：本客户端没有 utf8 库，string.sub 按字节会切碎汉字。
local function HeadChars(text, limit)
    if type(text) ~= "string" or limit == nil then return text end
    local out, count, i, n = {}, 0, 1, #text
    while i <= n and count < limit do
        local b = string.byte(text, i)
        local step = 1
        if b >= 0xF0 then step = 4
        elseif b >= 0xE0 then step = 3
        elseif b >= 0xC0 then step = 2 end
        out[#out + 1] = string.sub(text, i, math.min(i + step - 1, n))
        i = i + step
        count = count + 1
    end
    return table.concat(out)
end

--- 退路边框：四边各一条 1px 贴图（模板没带 BackdropTemplate 时的兜底；正常路径是 Widget:Theme）。
--- plain / select 两条构建路径共用本函数，只差宿主与绘制层级，粗细 / 颜色由各自的 Size* 填。
local function BuildEdges(host, drawLayer, subLevel)
    local edges = {}
    for i = 1, 4 do
        local tex = host:CreateTexture(nil, drawLayer, nil, subLevel)
        tex:SetColorTexture(1, 1, 1, 1)
        edges[i] = tex
    end
    edges[1]:SetPoint("TOPLEFT")
    edges[1]:SetPoint("TOPRIGHT")
    edges[2]:SetPoint("BOTTOMLEFT")
    edges[2]:SetPoint("BOTTOMRIGHT")
    edges[3]:SetPoint("TOPLEFT")
    edges[3]:SetPoint("BOTTOMLEFT")
    edges[4]:SetPoint("TOPRIGHT")
    edges[4]:SetPoint("BOTTOMRIGHT")
    return edges
end

local function PlainBorder(button)
    if button.monetEdges then return button.monetEdges end

    button.monetEdges = BuildEdges(button, "BORDER", 0)
    return button.monetEdges
end

--- 退路边框粗细：物理像素（换 UI 缩放不变粗）—— 两条横边 SetHeight、两条竖边 SetWidth；颜色跟主题 borderKey 走。
local function SizeEdges(edges, thickness)
    if not edges then return end
    edges[1]:SetHeight(thickness)
    edges[2]:SetHeight(thickness)
    edges[3]:SetWidth(thickness)
    edges[4]:SetWidth(thickness)
end

local function SizePlainBorder(button)
    local edges = button.monetEdges
    if not edges then return end

    SizeEdges(edges, BORDER * Media:Mult())

    local r, g, b = Color:GetBorder()
    for i = 1, 4 do edges[i]:SetVertexColor(r, g, b, 1) end
end

-- ===== 选中目标边框 =====

local SELECT_BORDER = 2   -- 物理像素：1px 和按钮自己的边框糊在一起，2px 才一眼分得出来

--- 选中边框：四条边常驻（建一次），靠顶点色 alpha 显隐 —— 受保护按钮战斗中不能 SetShown / SetAlpha，改它里面贴图的顶点色随时都行。
--- 建在覆盖层上（StyleButton 保证 overlay 先存在）：作为 button 的 region 会被血条子框架盖住一半。
local function EnsureSelectBorder(button)
    if button.selectEdges then return button.selectEdges end

    button.selectEdges = BuildEdges(button.overlay or button, "OVERLAY", 7)
    return button.selectEdges
end

--- 粗细按物理像素走（换 UI 缩放不变粗）。
local function SizeSelectBorder(button)
    SizeEdges(button.selectEdges, SELECT_BORDER * Media:Mult())
end

--- 点亮 / 熄灭。颜色是主题的 highlight，主题一换由 RefreshAll 重刷。
local function SetSelected(button, selected)
    local edges = button.selectEdges
    if not edges then return end

    local r, g, b = Color:GetHighlight()
    local alpha = selected and 1 or 0
    for i = 1, 4 do edges[i]:SetVertexColor(r, g, b, alpha) end

    button.selected = selected and true or false
end

--- 血条 + 治疗预估 / 吸收盾。
local function StyleHealthBars(button, inner, healthHeight)
    if not button.health then
        button.health = Widget:Bar(button, inner, healthHeight)
        -- 空的那一半：一层平涂。subLevel 留默认 0 —— BarWeave 的发丝线也是 BACKGROUND/0 且创建在后，写 1 会盖住织纹。
        button.lost = Widget:LostBarBG(button.health, 1, 1, 1)
    end
    button.health:SetSize(inner, healthHeight)
    button.health:ClearAllPoints()
    button.health:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    -- 12-12 亮度：织纹 0.35 → 0.20，和单位框同口径（织纹是空槽一侧的提亮源，压低它才留得住填充对比）。
    Widget:BarWeave(button.health, { height = healthHeight, alpha = 0.20 })

    -- B1 血条刻度线（25/50/75%）：几何 = inner / healthHeight（配置数字），开关读配置总闸。
    -- 本函数被 RestyleKind（小队 / 团队）反复调用，所以配置开关改了
    -- 走 RefreshGroups 就能跟着显隐；条高 <10px 时 helper 自己不建。
    Widget:BarTicks(button.health, { width = inner, height = healthHeight })

    -- 治疗预估 / 吸收盾：两条 StatusBar 从血条填充的右缘往外叠，超出部分由血条裁掉（Pawprint modules/Frames.lua:811-822）。
    -- 值全程不做算术，秘密值直接进 SetValue；两条都常驻、用 0 表达"没有"（受保护按钮的子框不动显隐，战斗里也安全）。
    if not button.incoming then
        local fill = button.health:GetStatusBarTexture()
        local incoming = CreateFrame("StatusBar", nil, button.health)
        incoming:SetPoint("TOPLEFT", fill, "TOPRIGHT")
        incoming:SetPoint("BOTTOMLEFT", fill, "BOTTOMRIGHT")
        incoming:SetStatusBarTexture(Media:Texture("monet_barfill"))
        incoming:SetMinMaxValues(0, 1)
        incoming:SetValue(0)
        button.incoming = incoming

        local absorb = CreateFrame("StatusBar", nil, button.health)
        absorb:SetPoint("TOPLEFT", incoming:GetStatusBarTexture(), "TOPRIGHT")
        absorb:SetPoint("BOTTOMLEFT", incoming:GetStatusBarTexture(), "BOTTOMRIGHT")
        absorb:SetStatusBarTexture(Media:Texture("monet_barfill"))
        absorb:SetMinMaxValues(0, 1)
        absorb:SetValue(0)
        button.absorb = absorb

        button.health:SetClipsChildren(true)
    end
    button.incoming:SetWidth(inner)
    button.absorb:SetWidth(inner)
    -- 主题色（血条填充同源）的低透明度延伸 = 治疗预估；吸收盾用白叠层区分
    local ir, ig, ib = Color:GetPrimary()
    button.incoming:SetStatusBarColor(ir, ig, ib, 0.45)
    button.absorb:SetStatusBarColor(1, 1, 1, 0.3)
end

--- 文字 / 图标 / 选中边框的承载覆盖层。
local function StyleOverlay(button)
    -- 子框架盖在父级 region 之上（UnitFrames.lua:1068-1071 的冷却数字踩过这个），压在血条上面的东西不能是 button 的 region
    --（会被血条子框架整个糊住）：收进一个专用覆盖层，层级高于血条 / 治疗预估 / 吸收盾。
    if not button.overlay then
        local overlay = CreateFrame("Frame", nil, button)
        overlay:SetAllPoints(button)
        overlay:SetFrameLevel(button.health:GetFrameLevel() + 3)
        button.overlay = overlay
    end
end

--- 能量条：**纯高亮平涂，不用渐变**。
local function StylePowerBar(button, inner, powerHeight)
    if powerHeight > 0 then
        if not button.power then button.power = Widget:Bar(button, inner, powerHeight, "monet_barfill") end
        button.power:SetSize(inner, powerHeight)
        button.power:ClearAllPoints()
        button.power:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", BORDER, BORDER)
        button.power:Show()
    elseif button.power then
        button.power:Hide()
    end
end

--- 名字 + 血量文字。
local function StyleTexts(button, cfg, small, inner)
    if not button.name then
        -- white 键：名字压在血条上恒纯白（HUD 语义），硬阴影兜对比度；字号走 NameBaseSize 不动。
        -- 阴影走 Widget:TextShadow（旁表 customShadow）：之后 SetFont / FitText 重设字体时仍会保留。
        button.name = Widget:Font(button.overlay, NameBaseSize(small), "pixel", "white", "LEFT")
        Widget:TextShadow(button.name, 1, -1)
        button.name:SetWordWrap(false)
    end
    Widget:SetFont(button.name, NameBaseSize(small), "pixel")
    -- 基础字号留在按钮上：名字缩字（FitText）要"从这一档往下缩"，绝不能拿缩过的当 base。
    button.nameSize = NameBaseSize(small)
    -- 上面那记 SetFont 把字号打回基准档，FitName 的缩档失效：清掉排版判据，否则下一次 FitName 整段跳过、长名字以基准字号溢出。
    button.fitNameText, button.fitNameLimit, button.fitNameSize, button.fitNameBox = nil, nil, nil, nil
    -- 窄版（48px）放不下"3 字名 + 百分比"：血量文字让位、姓名优先；小队框（≥100px）保留右侧血量数字。
    local textReserve = (not small and (cfg.healthText or "none") ~= "none") and 32 or 0
    local nameBoxW = inner - 6 - (small and 10 or 12) - textReserve
    button.nameBoxW = nameBoxW   -- FitText 的 boxWidth：自动宽度字串不能用 GetWidth 猜（见 Widget:FitText 注）
    button.name:SetSize(nameBoxW, small and 11 or 13)
    button.name:ClearAllPoints()
    button.name:SetPoint("LEFT", button, "LEFT", BORDER + 3, 0)

    -- 血量文字：压在血条右侧。none 模式也建好（只写空串），切模式不用重建 region。
    if not button.healthText then
        -- white 键：血量数字恒纯白、不随主题变（HUD 数字语义）；9/10 功能字号不动。
        local fs = Widget:Font(button.overlay, small and 9 or 10, "pixel", "white", "RIGHT")
        Widget:TextShadow(fs, 1, -1)
        button.healthText = fs
    end
    Widget:SetFont(button.healthText, small and 9 or 10, "pixel")
    button.healthText:ClearAllPoints()
    button.healthText:SetPoint("RIGHT", button, "RIGHT", -(BORDER + 3), 0)
    button.healthTextMode = small and "none" or (cfg.healthText or "none")
end

--- 职责图标。
local function StyleRoleIcon(button, small)
    -- 三张灰阶自绘图：形状说明职责，颜色说明队长 / 助理（Color:RoleTint）；压在右上角、探出 1px 进缝，不占名字行宽。
    if not button.role then
        button.role = button.overlay:CreateTexture(nil, "OVERLAY")
        button.role:SetTexture(Media:Texture("monet_role_dps"))
        button.role:SetPoint("TOPRIGHT", button, "TOPRIGHT", 1, 1)
        if button.role.SetDrawLayer then button.role:SetDrawLayer("OVERLAY", 3) end
    end
    local size = small and 10 or 11
    button.role:SetSize(size, size)
end

--- 队长王冠（monet_role_leader）：原来队长的信号只有颜色（RoleTint 把队长 / 助理 / 指挥染成同一档 highlight），形状上看不出身份。
--- 只给队长本人，贴在职责图标左边（助理 / 指挥是"职务"不戴）；尺寸小一档（7/8px），再大就压到名字尾巴。
local function StyleLeaderIcon(button, small)
    if not button.leader then
        button.leader = button.overlay:CreateTexture(nil, "OVERLAY")
        button.leader:SetTexture(Media:Texture("monet_role_leader"))
        button.leader:SetSize(small and 7 or 8, small and 7 or 8)
        button.leader:SetPoint("RIGHT", button.role, "LEFT", -1, 0)
        button.leader:Hide()
    end
end

-- ===== 光环（debuff）/ 就绪检查 / 团队标记 =====
-- 玩家框 / 目标框的光环走引擎 AuraContainer（Auras.lua）；团队框是几十颗安全按钮，一帧建几十个容器
-- 不划算也不必（引擎生产件不外包）。这里自绘一排小图标，读 `C_UnitAuras.GetAuraDataByIndex`。
-- 纪律：读值一律 pcall（受限 / 机密时客户端**直接抛**），抛了就当"没有"；比较一律 `Secrets.IsSecret` 前置。

--- 驱散类型 → 自绘 1px 边的颜色（不引暴雪 atlas；形状语言和边框同源）。键收英文与中文两种叫法。
local DISPEL_COLOR = {
    Magic   = { 0.28, 0.55, 0.95 }, ["魔法"] = { 0.28, 0.55, 0.95 },
    Curse   = { 0.58, 0.32, 0.88 }, ["诅咒"] = { 0.58, 0.32, 0.88 },
    Disease = { 0.66, 0.50, 0.22 }, ["疾病"] = { 0.66, 0.50, 0.22 },
    Poison  = { 0.30, 0.72, 0.34 }, ["中毒"] = { 0.30, 0.72, 0.34 },
}
local RIM_NEUTRAL = { 0.20, 0.20, 0.20 }

local function DebuffCount(cfg, small)
    local n = cfg and cfg.debuffCount
    if type(n) ~= "number" then n = small and 1 or 3 end
    return math.max(0, math.min(math.floor(n), 8))
end

local function DebuffSize(cfg, small)
    local s = cfg and cfg.debuffSize
    if type(s) ~= "number" then s = small and 10 or 12 end
    return math.max(6, math.min(math.floor(s), 24))
end

--- 一排 debuff 图标：**右下角起、往左排**，压着血条下缘。名字左对齐且最多 3 / 7 个字，
--- 右端一定空着，所以这一排不会和名字抢位置（42 条实机排布见 HANDOFF 里团队框那张图）。
--- slot 只增不减：受保护按钮的子件不在战斗里新建；重建只改尺寸 / 锚点。
local function StyleDebuffs(button, cfg, small)
    local count = DebuffCount(cfg, small)
    local size  = DebuffSize(cfg, small)
    local slots = button.debuffSlots
    if not slots then
        slots = {}
        button.debuffSlots = slots
    end

    for i = 1, count do
        local slot = slots[i]
        if not slot then
            slot = CreateFrame("Frame", nil, button.overlay)
            slot.rim = slot:CreateTexture(nil, "BACKGROUND")
            slot.rim:SetAllPoints(slot)
            slot.rim:SetColorTexture(RIM_NEUTRAL[1], RIM_NEUTRAL[2], RIM_NEUTRAL[3], 1)
            slot.icon = slot:CreateTexture(nil, "ARTWORK")
            slot.icon:SetPoint("TOPLEFT", slot, "TOPLEFT", 1, -1)
            slot.icon:SetPoint("BOTTOMRIGHT", slot, "BOTTOMRIGHT", -1, 1)
            local n = Widget:Font(slot, small and 7 or 8, "pixel", "white", "RIGHT", "OVERLAY")
            n:SetPoint("BOTTOMRIGHT", slot, "BOTTOMRIGHT", 1, -1)
            Widget:TextShadow(n, 1, -1)
            slot.count = n
            slot:Hide()
            slots[i] = slot
        end

        pcall(slot.SetSize, slot, size, size)
        slot:ClearAllPoints()
        local power = cfg and cfg.power or 0
        local yoff = BORDER + ((power > 0) and (power + 1) or 0) + 1
        if i == 1 then
            slot:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -(BORDER + 1), yoff)
        else
            slot:SetPoint("RIGHT", slots[i - 1], "LEFT", -1, 0)
        end
        -- 层数走 exact：7/8px 不能被 SnapSize 夹到 10（图标本身才 10px 高）
        Widget:SetFont(slot.count, small and 7 or 8, "pixel", nil, true)
    end

    -- 配置把数量调小：多出来的槽藏掉（不销毁 —— 受保护框的子件别拆）
    for i = count + 1, #slots do pcall(slots[i].Hide, slots[i]) end
end

--- 读一次 debuff 并落到那一排 slot 上。**整条读链都在 pcall 里**：本客户端受限时
--- `GetAuraDataByIndex` 对插件直接抛，抛一次就整排收掉（宁可少显示，不留旧图）。
local function UpdateDebuffs(button)
    local slots = button.debuffSlots
    if not slots then return end
    local cfg = Config()
    local unit = button.unit
    local maxSlots = #slots
    local api = _G.C_UnitAuras
    local getIndex = api and api.GetAuraDataByIndex
    local shown = 0

    if cfg and cfg.showDebuffs ~= false and unit and UnitExists(unit) and getIndex then
        for i = 1, 40 do
            if shown >= maxSlots then break end
            local ok, aura = pcall(getIndex, unit, i, "HARMFUL")
            if not ok or aura == nil then break end
            if not Secrets.IsSecret(aura) then
                local slot = slots[shown + 1]
                -- icon 可能是机密句柄：SetTexture 抛就停（这一拍不显示新的）
                if not pcall(slot.icon.SetTexture, slot.icon, aura.icon) then break end
                shown = shown + 1

                local dn = aura.dispelName
                local c = (type(dn) == "string" and Secrets.CanRead(dn)) and DISPEL_COLOR[dn] or nil
                c = c or RIM_NEUTRAL
                pcall(slot.rim.SetColorTexture, slot.rim, c[1], c[2], c[3], 1)

                -- 层数：">1 才写"。比较 / tostring 遇到机密会抛 ⇒ 全包在 pcall 里，失败就当没有。
                local okCount, txt = pcall(function()
                    local a = aura.applications
                    if a and a > 1 then return tostring(a) end
                    return ""
                end)
                pcall(slot.count.SetText, slot.count, okCount and txt or "")
                pcall(slot.Show, slot)
            end
        end
    end

    for i = shown + 1, maxSlots do
        if Secrets.Bool(slots[i]:IsShown(), false) then pcall(slots[i].Hide, slots[i]) end
    end
end

--- 就绪检查：状态由 `GetReadyCheckStatus(unit)` 给（"ready" / "notready" / "waiting"）。
--- 用暴雪**团队版** atlas（小号、无背景阴影那套），尺寸按框走 12 / 14 —— 48 宽的团队格上再大就盖掉名字。
local READY_ATLAS = {
    ready    = _G.READY_CHECK_READY_TEXTURE_RAID or "UI-LFG-ReadyMark-Raid",
    notready = _G.READY_CHECK_NOT_READY_TEXTURE_RAID or "UI-LFG-DeclineMark-Raid",
    waiting  = _G.READY_CHECK_WAITING_TEXTURE_RAID or "UI-LFG-PendingMark-Raid",
}

local function StyleReadyCheck(button, cfg, small)
    if type(_G.GetReadyCheckStatus) ~= "function" then return end
    if not button.ready then
        button.ready = button.overlay:CreateTexture(nil, "OVERLAY", nil, 2)
        button.ready:Hide()
    end
    local size = small and 12 or 14
    pcall(button.ready.SetSize, button.ready, size, size)
    button.ready:ClearAllPoints()
    button.ready:SetPoint("CENTER", button.health, "CENTER", 0, 0)
end

local function UpdateReadyCheck(button)
    local tex = button.ready
    if not tex then return end
    local unit = button.unit
    local cfg = Config()

    local status
    if cfg and cfg.showReadyCheck ~= false and unit and UnitExists(unit) then
        local ok, s = pcall(_G.GetReadyCheckStatus, unit)
        -- 状态可能是机密串（type() 照样 "string"）：读不了就按"没有状态"处理，绝不比较
        if ok and s ~= nil and type(s) == "string" and Secrets.CanRead(s) then status = s end
    end
    local atlas = status and READY_ATLAS[status]
    if not atlas then
        if Secrets.Bool(tex:IsShown(), false) then pcall(tex.Hide, tex) end
        return
    end
    if tex.atlas ~= atlas then
        if not pcall(tex.SetAtlas, tex, atlas, false) then return end
        tex.atlas = atlas
    end
    pcall(tex.Show, tex)
end

--- 团队标记（骷髅 / 星星…）：贴左上角，和右上角的职责图标对称。
local function StyleRaidMark(button, cfg, small)
    if not button.raidMark then
        button.raidMark = button.overlay:CreateTexture(nil, "OVERLAY", nil, 2)
        button.raidMark:Hide()
    end
    local size = small and 10 or 12
    pcall(button.raidMark.SetSize, button.raidMark, size, size)
    button.raidMark:ClearAllPoints()
    button.raidMark:SetPoint("TOPLEFT", button, "TOPLEFT", -1, 1)
end

local function UpdateRaidMark(button)
    local tex = button.raidMark
    if not tex then return end
    local unit = button.unit
    local index
    if unit and Secrets.Bool(UnitExists(unit), false) and type(_G.GetRaidTargetIndex) == "function" then
        local ok, i = pcall(_G.GetRaidTargetIndex, unit)
        if ok and i and not Secrets.IsSecret(i) then index = i end
    end
    if not index then
        tex.index = nil
        if Secrets.Bool(tex:IsShown(), false) then pcall(tex.Hide, tex) end
        return
    end
    if tex.index ~= index then
        local ok = pcall(tex.SetTexture, tex, "Interface\\TargetingFrame\\UI-RaidTargetingIcon_" .. index)
        if not ok then return end
        tex.index = index
    end
    pcall(tex.Show, tex)
end

--- 建（或重贴）一个单位按钮的外观：只改尺寸和锚点，不重建 region；只做"顺序 + 组合"，各段实现在上面各 helper 里。
local function StyleButton(button, cfg, small)
    local width, height = cfg.width, FrameHeight(cfg)
    button:SetSize(width, height)

    if button.SetBackdrop then
        Widget:Theme(button, { thickness = BORDER, bgAlpha = 0.9 })
    else
        PlainBorder(button)
        SizePlainBorder(button)
    end

    local inner = width - BORDER * 2
    local healthHeight = cfg.health or 16
    local powerHeight = cfg.power or 0

    StyleHealthBars(button, inner, healthHeight)
    StyleOverlay(button)
    StylePowerBar(button, inner, powerHeight)
    StyleTexts(button, cfg, small, inner)
    StyleRoleIcon(button, small)
    StyleLeaderIcon(button, small)
    -- 只有本模块建的队伍按钮长这些（CreateHeader 里打了 groupButton 标；BossFrames 复用 StyleButton 但不该有）
    if ns:Marked(button, "groupButton") then
        StyleDebuffs(button, cfg, small)
        StyleReadyCheck(button, cfg, small)
        StyleRaidMark(button, cfg, small)
    end
    -- 选中边框：四条边常驻、平时 alpha 0，成为当前目标才点亮（SyncSelection）。
    -- **必须显式初始化 alpha**：BuildEdges 建出来的贴图默认白色 alpha 1，不主动压掉每格都像"被选中"。
    EnsureSelectBorder(button)
    SizeSelectBorder(button)
    SetSelected(button, button.selected == true)

    -- 血条 / 能量 / 覆盖层可能是这次重建出来的（新对象 alpha=1）：作废距离档位，否则远处的人永远不淡。
    GetFFD(button).contentAlpha = nil

    -- Clique / 点击施法类插件认这张表；走 _G 拿（本客户端没这个全局，直接写全局名会被静态检查报）。
    local clickcast = _G.ClickCastFrames
    if type(clickcast) == "table" then
        clickcast[button] = true
    end
end

--- 内容整体变淡（距离太远）：受保护按钮不能 SetAlpha，改它里面的 region。
--- **档位没变就不写**：距离扫描每 0.25s 一拍，40 人团几乎每次档位都一样；上次档位记在旁表（不往框体写字段），StyleButton 会清掉它。
local function SetContentAlpha(button, alpha)
    if GetFFD(button).contentAlpha == alpha then return end
    GetFFD(button).contentAlpha = alpha
    if button.health then button.health:SetAlpha(alpha) end
    if button.power then button.power:SetAlpha(alpha) end
    -- 文字与职责图标都收在覆盖层里，淡一次全淡；预估 / 吸收盾是血条的子框，随血条淡
    if button.overlay then button.overlay:SetAlpha(alpha) end
end

-- ===== 状态刷新 =====

local function UnitClassColor(unit)
    local ok, class = pcall(UnitClassBase, unit)
    -- UnitClassBase 标了 SecretWhenUnitIdentityRestricted：受限时返回机密串，而机密串的 type() 仍是 "string"，
    -- 直接喂 ClassColor 会在里面的比较 / 索引上炸 —— 先判 issecretvalue 再用（UnitFrames.lua:466 是同一套写法）。
    if ok and type(class) == "string" and not Secrets.IsSecret(class) then
        local r, g, b = Color:ClassColor(class)
        if r then return r, g, b end
    end
    return Color:GetHealth()
end

local function DisplayName(button)
    local raw = button.unitName or ""
    local dash = string.find(raw, "-", 1, true)
    if dash then raw = string.sub(raw, 1, dash - 1) end
    -- 只截显示串，不改缓存的 button.unitName（UnitIsUnit / tooltip 仍要全名）。
    return HeadChars(raw, button.nameCap)
end

--- 名字缩字：占按钮宽最多 70%，超了缩字号、绝不裁字（Widget:FitText 单一入口；框宽在 StyleTexts 里已给血量文字留位）。
local function FitName(button, text)
    if not button.name then return end
    text = text or ""
    local limit = (button:GetWidth() or 72) * 0.70
    local size = button.nameSize or 9
    local box = button.nameBoxW
    -- 排版判据全等就整段跳过：FitText 是 SetFont + SetText + GetStringWidth 外加最坏 12 档"缩一号再量"循环，
    -- 而 UpdateState 挂在 UNIT_HEALTH 上（一次团队掉血 = 每按钮一发），显示名跟血量无关。
    -- **机密值不能进 `==`**（secret-compare 会被拦）：名字或宽度读成机密就不参与判据，照原样重跑 FitText。
    local plain = not Secrets.IsSecret(text)
        and type(limit) == "number" and not Secrets.IsSecret(limit)
        and type(size) == "number" and not Secrets.IsSecret(size)
    if plain and button.fitNameText == text and button.fitNameLimit == limit
        and button.fitNameSize == size and button.fitNameBox == box then
        return
    end
    if plain then
        button.fitNameText, button.fitNameLimit = text, limit
        button.fitNameSize, button.fitNameBox = size, box
    else
        button.fitNameText, button.fitNameLimit, button.fitNameSize, button.fitNameBox = nil, nil, nil, nil
    end
    Widget:FitText(button.name, text, limit, size, nil, 6, box)
end

local function UpdateHealth(button)
    local unit = button.unit
    if not unit or not UnitExists(unit) then return end
    Secrets.SetBar(button.health, UnitHealth(unit), UnitHealthMax(unit), Secrets.SMOOTH)
end

local function UpdatePower(button)
    local unit = button.unit
    if not button.power or not unit or not UnitExists(unit) then return end

    -- Energy is the identity signal: class colour here (health deliberately does not -- see UpdateState).
    local r, g, b = UnitClassColor(unit)
    button.power:SetStatusBarColor(r, g, b)

    local maximum = UnitPowerMax(unit)
    Secrets.SetBar(button.power, UnitPower(unit), maximum, Secrets.SMOOTH)

    -- 没有这种资源的单位（盗贼满能量、战士 0 怒气）就别留一条空带子
    local plain = Secrets.Number(maximum)
    button.power:SetShown(plain == nil or plain > 0)
end

local function UpdateName(button)
    local unit = button.unit
    if not unit or not UnitExists(unit) then return end

    -- 战斗窗口 UnitName 返回机密串：读到机密就不覆盖缓存（保持上一轮明文），绝不让 DisplayName 的 string.find 碰机密值。
    local ok, name = pcall(UnitName, unit)
    if ok and type(name) == "string" and not Secrets.IsSecret(name) then
        button.unitName = name
    end
    FitName(button, DisplayName(button))
end

local function UpdateRole(button)
    local unit = button.unit
    if not unit or not UnitExists(unit) then return end

    local ok, role = pcall(UnitGroupRolesAssigned, unit)
    local key = "monet_role_dps"
    -- 受限时这个 API 会返回**机密串**（`type()` 照样是 "string"），先 CanRead 再比较。
    if ok and Secrets.CanRead(role) then
        if role == "TANK" then
            key = "monet_role_tank"
        elseif role == "HEALER" then
            key = "monet_role_heal"
        end
    end
    button.role:SetTexture(Media:Texture(key))

    local r, g, b = Color:RoleTint(unit)
    button.role:SetVertexColor(r, g, b)

    -- 队长王冠：UnitIsGroupLeader 受限时可能回机密布尔，真值测试会被拦成 UNKNOWN() ⇒ 一律走 Secrets.Bool。
    local leader = false
    local okL, isLeader = pcall(UnitIsGroupLeader, unit)
    if okL then leader = Secrets.Bool(isLeader, false) end
    if button.leader then
        if leader then
            button.leader:Show()
            -- 与职责图标同一套语言：队长 = highlight 档。
            local hr, hg, hb = Color:GetHighlight()
            button.leader:SetVertexColor(hr, hg, hb)
        else
            button.leader:Hide()
        end
    end
end

--- 血量比例（0..1）：走官方 UnitHealthPercent（无曲线时返回 0..1）；机密值读不到时沿用上一次
--- （与单位框同口径 —— 渐变档在战斗里不能跳色）。
local function HealthFraction(button, unit)
    local ffd = GetFFD(button)
    local ok, pct = pcall(UnitHealthPercent, unit, true)
    local frac = ok and Secrets.Number(pct) or nil
    if frac then
        ffd.healthPct = frac
        return frac
    end
    return ffd.healthPct
end

--- 存活 / 离线 / 主题色：一条事件（UNIT_HEALTH、UNIT_FLAGS、UNIT_CONNECTION）就能全刷。
local function UpdateState(button)
    local unit = button.unit
    if not unit or not UnitExists(unit) then return end

    -- 机密布尔走值级前置（issecretvalue 不触发拦截，真值测试才触发；机密时落回与 Bool 被拦后默认逐位一致的分支）。
    -- 每个 API **只调一次**再复用：原来 IsSecret 一遍、Bool 又一遍，一次刷新里各跑两次（45 个按钮 = 多 90 次单位查询）。
    local deadRaw = UnitIsDeadOrGhost(unit)
    local dead
    if not Secrets.IsSecret(deadRaw) then
        dead = Secrets.Bool(deadRaw)
    end
    local connRaw = UnitIsConnected(unit)
    local offline
    if Secrets.IsSecret(connRaw) then
        -- 连接状态未知 → 按在线处理（= Bool 默认 true）
        offline = false
    else
        offline = not Secrets.Bool(connRaw, true)
    end

    if offline then
        FitName(button, "离线")
    elseif dead then
        FitName(button, "死亡")
    else
        FitName(button, DisplayName(button))
    end

    -- 上色走单位框那一套统一引擎（Modules/UnitFrames/UnitFrames.lua 的 M.HealthStyle）：
    -- 风格档（unitFrames.healthStyle 六档）对小队 / 团队同样生效，原配色 = 反相填充 + 暗织纹空槽。
    local style = Blizzard.HealthStyle
    local pct = HealthFraction(button, unit)
    if style then
        local base = style.GroupBase()
        -- 低血量预警走引擎那份开关与阈值（Andromeda 对齐后默认关）。
        local low = type(style.IsLow) == "function" and style.IsLow(pct) or false
        if dead or offline then
            -- 死亡 / 离线：填充灰、空槽保持原色（不走风格覆盖），与今天的观感一致。
            style.Paint(button.health, button.lost, unit, pct,
                { fill = { 0.35, 0.35, 0.35, 1 }, lost = base.lost, weave = base.weave }, { noStyle = true })
        else
            style.Paint(button.health, button.lost, unit, pct, base, { low = low })
        end
        return
    end

    -- 引擎缺席（老版本模块表）时的兜底：与统一引擎之前的写法逐字一致。
    if dead or offline then
        button.health:SetStatusBarColor(0.35, 0.35, 0.35)
    else
        -- 配色：小队/团队血条 = monetcolor.edge 的 RGB 反相（Color:GetSurface("fill") 吃四级阶梯，与玩家框同款）；职业辨认只在能量条。
        local r, g, b = Color:GetSurface("fill")
        button.health:SetStatusBarColor(r, g, b)
    end

    -- 空槽 = 暗色织纹底（同 UnitFrames 的暗织纹，BarWeave 发丝线叠在其上）；不用 danger 红（那套留给目标框）。
    local lr, lg, lb = Color:GetSurface("lost")
    button.lost:SetVertexColor(lr * 0.82, lg * 0.82, lb * 0.82, 1)
end

-- 血量文字（Pawprint modules/Frames.lua:349-399 的纪律）：秘密值不做算术。
-- 缩写优先（NumberFormat，C 侧吃机密）→ 千分位全值 → 原样交给 SetText；返回可能是机密字符串，不 concat。
local function ShortNum(value)
    if value == nil then return "" end
    local abbr = ns.NumberFormat.Abbrev(value)
    if abbr ~= nil then return abbr end
    local full = ns.NumberFormat.Full(value)
    if full ~= nil then return full end
    if not Secrets.IsSecret(value) then return tostring(value) end
    return value
end

local function HealthPercent(unit, current, maximum)
    local c, m = Secrets.Number(current), Secrets.Number(maximum)
    if c and m and m > 0 then return c / m * 100 end
    local constants = _G.CurveConstants
    if _G.UnitHealthPercent and constants and constants.ScaleTo100 then
        local ok, pct = pcall(UnitHealthPercent, unit, true, constants.ScaleTo100)
        if ok and (Secrets.IsSecret(pct) or pct ~= nil) then return pct end
    end
end

local function UpdateHealthText(button)
    local fs = button.healthText
    if not fs then return end

    local mode = button.healthTextMode or "none"
    local unit = button.unit
    if mode == "none" or not unit or not UnitExists(unit) then
        fs:SetText("")
        return
    end

    -- 死亡 / 离线时名字行已经在报状态,血量文字让位(值级前置同 UpdateState)
    local dead
    if not Secrets.IsSecret(UnitIsDeadOrGhost(unit)) then
        dead = Secrets.Bool(UnitIsDeadOrGhost(unit))
    end
    local offline
    if Secrets.IsSecret(UnitIsConnected(unit)) then
        offline = false
    else
        offline = not Secrets.Bool(UnitIsConnected(unit), true)
    end
    if dead or offline then
        fs:SetText("")
        return
    end

    local current, maximum = UnitHealth(unit), UnitHealthMax(unit)
    if mode == "percent" then
        local pct = HealthPercent(unit, current, maximum)
        if pct == nil or not pcall(fs.SetFormattedText, fs, "%.0f%%", pct) then
            fs:SetText("")
        end
    else -- "value"
        if not pcall(fs.SetText, fs, ShortNum(current)) then
            fs:SetText("")
        end
    end
end

-- 同帧脏标记合并（团队 40 颗按钮：一帧里 UNIT_HEALTH/UNIT_FLAGS 扎堆时，FitName 的
-- GetStringWidth + SetFormattedText 原来每颗每事件各跑一遍）。血条/预估/吸收立刻走，
-- 名字/状态/血量文字合到下一帧只刷一次，且只刷还可见的按钮。
local pending = setmetatable({}, { __mode = "k" })   -- button -> { name=, state=, healthText= }

local function FlushButton(button)
    local bits = pending[button]
    if not bits then return end
    pending[button] = nil
    if not Secrets.Bool(button:IsShown(), false) then return end
    if bits.name then UpdateName(button) end
    if bits.state then UpdateState(button) end
    if bits.healthText then UpdateHealthText(button) end
end

local function MarkButtonDirty(button, name, state, healthText)
    local bits = pending[button]
    if not bits then
        bits = {}
        pending[button] = bits
    end
    if name then bits.name = true end
    if state then bits.state = true end
    if healthText then bits.healthText = true end
    ns.Scheduler:Coalesce(button, FlushButton)
end

-- 治疗预估 / 吸收盾（Pawprint modules/Frames.lua:447-455 的纪律）：返回值可以是秘密值 —— 不比较、不算术，
-- 原样进 SetValue（minmax 上限同理）；关掉 / 单位不存在时写 0，不写 Show/Hide（见 StyleButton 的常驻注释）。
local function UpdateIncoming(button)
    local bar = button.incoming
    if not bar then return end

    local cfg = Config()
    local unit = button.unit
    if not _G.UnitGetIncomingHeals or not unit or not UnitExists(unit)
       or (cfg and cfg.showIncomingHeals == false) then
        pcall(bar.SetValue, bar, 0)
        return
    end

    local value = UnitGetIncomingHeals(unit)
    if not Secrets.IsSecret(value) and not value then value = 0 end
    pcall(bar.SetMinMaxValues, bar, 0, UnitHealthMax(unit))
    pcall(bar.SetValue, bar, value)
end

local function UpdateAbsorb(button)
    local bar = button.absorb
    if not bar then return end

    local cfg = Config()
    local unit = button.unit
    if not _G.UnitGetTotalAbsorbs or not unit or not UnitExists(unit)
       or (cfg and cfg.showAbsorbs == false) then
        pcall(bar.SetValue, bar, 0)
        return
    end

    local value = UnitGetTotalAbsorbs(unit)
    if not Secrets.IsSecret(value) and not value then value = 0 end
    pcall(bar.SetMinMaxValues, bar, 0, UnitHealthMax(unit))
    pcall(bar.SetValue, bar, value)
end

local function UpdateRange(button)
    local unit = button.unit
    if not unit or unit == "player" or not UnitExists(unit) then
        SetContentAlpha(button, 1)
        return
    end

    local ok, inRange, checked = pcall(UnitInRange, unit)
    if not ok then
        SetContentAlpha(button, 1)
        return
    end

    -- 对机密值做布尔测试会被客户端拦下（UNKNOWN() 日志族的主要发源）。issecretvalue 的值级判定不触发拦截，
    -- 所以先值级判，机密时落回"未知"语义（known=nil / near=true，与 Bool 被拦后的回退默认逐位一致）。
    local known, near
    if not Secrets.IsSecret(checked) then known = Secrets.Bool(checked) end
    if Secrets.IsSecret(inRange) then
        near = true
    else
        near = Secrets.Bool(inRange, true)
    end
    SetContentAlpha(button, (known and not near) and RANGE_ALPHA or 1)
end

local function RefreshButton(button)
    UpdateName(button)
    UpdateHealth(button)
    UpdatePower(button)
    UpdateRole(button)
    UpdateState(button)
    UpdateHealthText(button)
    UpdateIncoming(button)
    UpdateAbsorb(button)
    UpdateRange(button)
    UpdateDebuffs(button)
    UpdateReadyCheck(button)
    UpdateRaidMark(button)
end

-- ===== 单位映射 =====

local function MapButtons()
    byUnit = {}

    local function add(list)
        if not list then return end
        for i = 1, #list do
            local button = list[i]
            local unit = button:GetAttribute("unit")
            -- 安全头在受限期可能返回机密 unit：先做值级守卫再写字段 / 当表键；读不到就整颗跳过，保留上次的普通 unit。
            if type(unit) == "string" and Secrets.CanRead(unit) and not Secrets.IsSecret(unit) then
                button.unit = unit
                byUnit[unit] = button
            end
        end
    end

    for _, kind in ipairs(KIND_ORDER) do
        local state = live[kind]
        if state then add(state.buttons) end
    end
end

--- 谁是当前目标：按钮的 unit 和目标同一个单位就点亮它的边框；只在选中按钮变化时才写顶点色（切目标很频繁）。
local selectedButton

local function SyncSelection()
    local target

    -- 只看显示着的按钮（团队里小队的那些按钮还在 byUnit 里）；IsShown 受限时可能是机密值，统一过 Secrets.Bool。
    for unit, button in pairs(byUnit) do
        if Secrets.Bool(button:IsShown(), false) then
            -- UnitIsUnit 受限时返回机密布尔（SecretWhenUnitComparisonRestricted）：先值级判，机密就当"不是"。
            local ok, same = pcall(UnitIsUnit, unit, "target")
            if ok and not Secrets.IsSecret(same) and Secrets.Bool(same) then
                target = button
                break
            end
        end
    end

    if target == selectedButton then return end

    if selectedButton then SetSelected(selectedButton, false) end
    selectedButton = target
    if selectedButton then SetSelected(selectedButton, true) end
end

--- 名册变了：按钮的归属可能整体换了，先重映射再把每个可见按钮刷一遍。
function M:RefreshAll()
    MapButtons()
    for _, button in pairs(byUnit) do
        -- 退路边框的颜色跟着主题走（走 Widget:Theme 的按钮没有 monetEdges，这里是空转）
        SizePlainBorder(button)
        SizeSelectBorder(button)
        pending[button] = nil   -- 立即全刷覆盖一切，清掉攒着的脏标记
        if Secrets.Bool(button:IsShown(), false) then RefreshButton(button) end
    end

    -- 名册一动，目标可能换到别的按钮上；主题一换，选中色也要重上
    SyncSelection()
end

function M:UpdateUnit(unit, kind)
    local button = unit and byUnit[unit]
    if not button or not Secrets.Bool(button:IsShown(), false) then return end

    if kind == "health" then
        -- 血条填充的右缘动了，预估 / 吸收盾的锚点与上限都要跟着重算
        UpdateHealth(button)
        UpdateIncoming(button)
        UpdateAbsorb(button)
        MarkButtonDirty(button, false, true, true)
    elseif kind == "power" then
        UpdatePower(button)
    elseif kind == "heal" then
        UpdateIncoming(button)
    elseif kind == "aura" then
        UpdateDebuffs(button)
    elseif kind == "ready" then
        UpdateReadyCheck(button)
    elseif kind == "mark" then
        UpdateRaidMark(button)
    elseif kind == "absorb" then
        UpdateAbsorb(button)
    elseif kind == "name" then
        MarkButtonDirty(button, true, true, true)
    else
        MarkButtonDirty(button, false, true, true)
    end
end

-- ===== 安全头 =====

--- secure 片段：建按钮时在受限环境里设尺寸和点击属性，最后回 Lua 建视觉。
local function SecureInit(width, height)
    return ([[
    self:SetWidth(%d)
    self:SetHeight(%d)
    self:SetAttribute("*type1", "target")
    self:SetAttribute("*type2", "togglemenu")
    self:GetParent():CallMethod("initialConfigFunction", self:GetName())
]]):format(width, height)
end

local function CreateHeader(name, parent, cfg, count, kind)
    local ok, header = pcall(CreateFrame, "Frame", name, parent, "SecureGroupHeaderTemplate")
    if not ok or not header then return nil end

    local buttons = {}

    -- CallMethod 把 header 作为 self 传入，回调签名必须是 (self, buttonName)；少了 self 时 _G[buttonName] 恒 nil，StyleButton 永不执行。
    header.initialConfigFunction = function(self, buttonName)
        local button = _G[buttonName]
        if not button then return end

        -- 队伍的装饰件（debuff 一排 / 就绪确认 / 团队标记）只给**本模块建的按钮**：
        -- 旁表打标，不往安全按钮写字段。
        ns:Mark(button, "groupButton", true)
        ns:Mark(button, "groupKind", kind)   -- 提示模式按小队 / 团队各自设置走；旁表，不写安全按钮字段
        StyleButton(button, cfg, (cfg.width or 72) < 100)
        button.nameCap = NameCap(cfg)

        -- 单位提示：initialConfigFunction 每颗按钮只在出生时跑一次，挂这里天然幂等（StyleButton 会被 Restyle* 反复调用）。
        -- 绝不 SetScript / Widget:UnitTooltip —— 会污染安全按钮（见 TipEnter 上方注释）。
        if not ns:Marked(button, "unitTip") then
            ns:Mark(button, "unitTip", true)   -- 旁表去重，绝不往安全按钮写字段
            Widget:HoverWatch(button, TipEnter, TipLeave)
        end

        if not button.monetListed then
            button.monetListed = true
            buttons[#buttons + 1] = button
        end
    end

    header:SetAttribute("template", "SecureUnitButtonTemplate,BackdropTemplate")
    header:SetAttribute("initialConfigFunction", SecureInit(cfg.width, FrameHeight(cfg)))
    header:SetAttribute("showSolo", false)
    header:SetAttribute("showPlayer", true)
    header:SetAttribute("unitsPerColumn", count)
    header:SetAttribute("maxColumns", 1)
    header:SetAttribute("point", "TOP")
    header:SetAttribute("xOffset", 0)
    header:SetAttribute("yOffset", -(cfg.spacing or 2))

    return header, buttons
end

--- 预创建：脱战时把全部按钮物化出来，否则战斗中第一次换人建不出新按钮。
-- 安全头建几个按钮 = unitCount - (startingIndex - 1)：startingIndex 给 1 - count 时会多建（如队伍里 /reload），
-- 多出来的按钮一直隐藏且 unit=nil，MapButtons 会跳过。
local function Precreate(header, count)
    header:SetAttribute("startingIndex", 1 - count)
    header:Show()
    header:SetAttribute("startingIndex", 1)
end

--- 受限窗口里名册变过之后的补配：翻一遍 startingIndex，逼安全头解禁后重跑 configureChildren。
--- **战斗中进组的白框就是这条缺口**：头隐藏时收到 GROUP_ROSTER_UPDATE 会跳过更新（SecureGroupHeaders.lua:61 只认 IsVisible），
--- 而 configureChildren 对受保护按钮写 `unit` 属性 / SetPoint / Show 全部静默拒绝；名册事件此后不再来，白框就挂到 reload。
local function ReconfigureHeader(header, count)
    if not header then return end
    header:SetAttribute("startingIndex", 1 - count)
    header:SetAttribute("startingIndex", 1)
end

--- 显隐驱动：开/关都只换这一条，别让"停用后又被驱动点亮"。
local function SetDriver(header, snippet, on)
    if not header then return end
    if on then
        pcall(RegisterAttributeDriver, header, "state-visibility", snippet)
    else
        pcall(UnregisterAttributeDriver, header, "state-visibility")
    end
end

--- 头和它的按钮能不能显示，跟当前队伍形态对齐（驱动只负责之后的切换）。
local function SyncHeaderShown(header, kind)
    if not header then return end
    local shown
    if kind == "raid" then
        shown = IsInRaid() and true or false
    else
        shown = (not IsInRaid()) and IsInGroup() and true or false
    end
    pcall(header.SetShown, header, shown)
end

-- ===== 暴雪自己的框体 =====

local parked = setmetatable({}, { __mode = "k" })

--- 受保护写入门槛：Combat / Encounter / ChallengeMode / PvPMatch / Chat 延迟，Map 按 1.60.1 实测放行。
local function Restricted()
    if type(ns.CanRunProtectedWork) == "function" then return not ns:CanRunProtectedWork() end
    if type(ns.IsRestricted) == "function" then return ns.IsRestricted() end
    return InCombat()
end

--- Park 的第二段（关鼠标 + 藏起来）：受限窗口里会被无声拒绝，而 parked 一旦置位就再没有人来补。
--- 所以战斗里只做 alpha（不受保护），几何记进弱键账，脱战后由 `ns:AfterCombat` 与静音 ticker 各补一次（两边都幂等）。
local geometryPending = setmetatable({}, { __mode = "k" })

--- 隐藏沉箱：**换父**（EllesmereUI 口径，`EllesmereUIRaidFrames.lua:933-984`）。
--- 为什么不用"alpha 0 + 锚点搬到屏幕外"：那个方案的正确性完全押在"锚点不被别人改写"上，
--- 而 EditMode 的 `ApplySystemAnchor` 每次进副本 / 换区都会重贴锚点 —— 顶回来之后 alpha 0 还在，
--- 框就变成"看不见但吃鼠标"的一块，鼠标扫过右下角（本 UI 的小地图就在那儿）会跳出队友提示。
--- 换父之后这条因果链断掉：祖先隐藏 ⇒ 子树既不可见、也收不到鼠标，EditMode 怎么改锚点都无所谓。
local parkSink
local originalParent = setmetatable({}, { __mode = "k" })

local function GroupSink()
    if parkSink then return parkSink end
    if type(CreateFrame) ~= "function" then return nil end
    local ok, frame = pcall(CreateFrame, "Frame", "MonetUIGroupParkSink", _G.UIParent)
    if not ok or not frame then return nil end
    pcall(frame.SetAllPoints, frame, _G.UIParent)
    pcall(frame.EnableMouse, frame, false)
    pcall(frame.Hide, frame)
    parkSink = frame
    return parkSink
end

--- 把根框挪到沉箱底下。**受保护框的 SetParent 在战斗中会被拒**，所以调用方必须先过 `Restricted()`。
--- @return boolean 是否已经处于"沉箱底下"
local function DetachToSink(frame)
    local sink = GroupSink()
    if not sink then return false end
    local okP, parent = pcall(frame.GetParent, frame)
    if not okP then return false end
    if parent == sink then return true end
    if not originalParent[frame] then originalParent[frame] = parent or false end
    if type(frame.SetParent) ~= "function" then return false end
    local okS = pcall(frame.SetParent, frame, sink)
    return okS == true
end

--- 把根框还回原来的父帧（模块关掉 / 恢复暴雪框时用）。
local function Reattach(frame)
    local prior = originalParent[frame]
    if not prior then return true end
    if Restricted() then return false end
    pcall(frame.SetParent, frame, prior)
    originalParent[frame] = nil
    return true
end

local function ParkGeometry(frame)
    if not frame then return end
    -- 1. 换父到隐藏沉箱（真正的"看不见 + 不吃鼠标"）。
    local detached = DetachToSink(frame)
    -- 2. 兜底：沉箱建不出来 / 换父被拒时，仍旧关鼠标（alpha 由 Park/静音 ticker 负责）。
    if type(frame.EnableMouse) == "function" then pcall(frame.EnableMouse, frame, false) end
    if frame.EnableMouseMotion then pcall(frame.EnableMouseMotion, frame, false) end
    -- 3. 锚点也顺手压平：给"沉箱建不出来"的那条退路留一个不占屏幕的位置（幂等、代价为零）。
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, "TOPLEFT", "UIParent", "BOTTOMRIGHT", 1, -1)
    end
    if detached then geometryPending[frame] = nil end
end

--- 补做所有"只做了 alpha"的 Park。返回 false = 还在受限窗口里，留队重试。
local function FlushParkGeometry()
    if Restricted() then return false end
    for frame in pairs(geometryPending) do ParkGeometry(frame) end
    return true
end

--- 停靠还成不成立：我们的锚点唯一，就是 `TOPLEFT = UIParent 的 BOTTOMRIGHT + (1,-1)`。
--- **暴雪自己会把锚点顶回去**：EditMode 的 `ApplySystemAnchor`（`EditModeSystemTemplates.lua:367`）
--- 先 `ClearAllPoints` 再按布局 `SetPoint`，换区 / 进出副本 / 布局刷新都会跑一遍。被顶回来之后我们压的
--- alpha 0 还留在原地 —— 玩家看到的就是"框看不见，悬停有提示、点击能选中"（2026-12-06 副本里实测）。
--- 判据读**锚点本身**，不读 `GetLeft()`：后者返回的是"物理像素 ÷ 该框自身有效缩放"，
--- 和 `UIParent:GetRight()`（÷ UI 缩放）不是同一把尺子，UI 缩放 ≠ 1 时会每秒误判成"被顶回来"。
--- 读不到（隐藏 / 机密 / forbidden）**一律当"丢了"**：以前这里当"没法判断 → 不动手"，前提是
--- "看不见的框本来就收不到鼠标" —— 2026-12-22 的报障把这个前提推翻了：alpha 0 的框照样吃鼠标，
--- 鼠标没关成功时**悬停那片空白就跳出队友提示**（提示贴在那颗不可见按钮的右边 = 本 UI 的
--- 右下角小地图那一带）。重压一次只是 ClearAllPoints + SetPoint 两个幂等写入，代价远小于误判。
local function ParkedGeometryLost(frame)
    if type(frame.GetNumPoints) ~= "function" or type(frame.GetPoint) ~= "function" then return false end
    local okN, n = pcall(frame.GetNumPoints, frame)
    if not okN or type(n) ~= "number" or not Secrets.CanRead(n) then return true end
    local ui = _G.UIParent
    if not ui then return false end
    if n ~= 1 then return true end          -- 被加了第二个锚点 = 已经不是我们那套了
    local okP, anchor, relativeTo, relativePoint = pcall(frame.GetPoint, frame, 1)
    if not okP or type(anchor) ~= "string" or not Secrets.CanRead(anchor) then return true end
    if relativeTo ~= ui then return true end
    if type(relativePoint) ~= "string" or not Secrets.CanRead(relativePoint) then return true end
    if relativePoint ~= "BOTTOMRIGHT" then return true end
    -- 锚点、参照框、参照点都对上就是我们的那一个（x=1 / y=-1 只影响贴边 1px，不值得再读）。
    return anchor ~= "TOPLEFT"
end

--- 藏掉暴雪的团队/小队框。**不写字段、不挂 OnShow 钩子、也不 Hide()**：这些都会把框标脏，
--- 之后它自己的 CompactUnitFrame_UpdateHealthColor 比较机密颜色分量就会抛
--- "attempt to compare local 'oldR' (a secret number value…)"。所以只做 **alpha 0 + 关鼠标**（同 MainActionBar，实测干净）。
local function Park(frame)
    if not frame or parked[frame] then return end
    parked[frame] = true
    -- 1. alpha 0（保持"仍在显示"的语义，不与自身 Show 拉锯）：alpha 不受保护，受限窗口里也写得动。
    pcall(frame.SetAlpha, frame, 0)
    -- 2./3. 关鼠标 + 移出屏幕：受限窗口里一律被拒，交给脱战后补。
    if Restricted() then
        geometryPending[frame] = true
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("groups-park-geometry", FlushParkGeometry)
        end
        return
    end
    ParkGeometry(frame)
end

--- 前向声明：`FlushShowPending` 在下面（归还时要把子框鼠标开回来），定义在 AlphaTree/MuteTree 之后。
--- 写成 `local function` 放在后面会让这里的 `MuteChildren` 编译成**全局查找**（运行期 nil，`wuxian check` 报 unresolved 就是这个）。
local MuteChildren

--- 放开一个框：`Show` 是受保护项，受限窗口里被拒之后 parked 已清、没人再补，所以同样排进 `ns:AfterCombat`；alpha 不受保护，当场恢复。
local showPending = setmetatable({}, { __mode = "k" })

local function FlushShowPending()
    if Restricted() then return false end
    for frame in pairs(showPending) do
        showPending[frame] = nil
        Reattach(frame)              -- 换父被拒的那一瞬记过账：这里还回原父帧
        pcall(frame.Show, frame)
        -- 归还时要把子框鼠标也开回来（刚才受限窗口里 MuteTree 整段跳过了）。
        MuteChildren(frame, true)
    end
    return true
end

local function Unpark(frame)
    if not frame or not parked[frame] then return end
    parked[frame] = nil
    geometryPending[frame] = nil   -- 还回去了就别再把它搬进沉箱
    pcall(frame.SetAlpha, frame, 1)
    if Restricted() then
        showPending[frame] = true
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("groups-show", FlushShowPending)
        end
        return
    end
    Reattach(frame)
    pcall(frame.Show, frame)
end

--- 暴雪的小队/团队框分两组（小队 `PartyFrame` 是新式分离框，团队两组是容器 + 管理器）。
local BLIZZARD_GROUP_FRAMES = {
    party = { "CompactPartyFrame", "PartyFrame" },
    raid  = { "CompactRaidFrameContainer", "CompactRaidFrameManager" },
}

--- 饿事件：框体不再收到 GROUP_ROSTER_UPDATE / UNIT_*（NDui 做法，三家里唯一不动受保护几何 / 层级就能"关掉"的路径）。
--- **不可逆**：Blizzard 自己注册的事件在插件侧补不回来，还原只能靠 /reload。
local starved = setmetatable({}, { __mode = "k" })
local warnedReload = false

local function Starve(frame)
    if not frame or starved[frame] then return end
    starved[frame] = true
    pcall(frame.UnregisterAllEvents, frame)
end

local function Unstarve(frame)
    if not frame or not starved[frame] then return end
    starved[frame] = nil
    if not warnedReload then
        warnedReload = true
        if type(ns.Print) == "function" then
            ns:Print("暴雪团队/小队框的事件需要在 /reload 之后才会重新注册。")
        end
    end
end

--- **成员框判据（1.60.1 / 71309 实机判据，两类成员框都要挡住）**
--- ① 团队/紧凑框成员 = `CompactUnitFrame`，带 `optionTable`（`CompactUnitFrame.lua:319` 写的，容器没有）；
--- ② 新式小队框成员 = `PartyMemberFrame`（`Mainline/PartyMemberFrame.lua`），**没有** `optionTable`，
---    但 `UnitFrame_Initialize` 给它写了字符串单位令牌 `self.unit`（容器没有这个字段）。
--- 判据只读字段、不比较、不进字符串（机密串的 `type()` 照样返回 "string"，这里只判类型，安全）。
--- 放在 `MuteOne` / `AlphaWalk` 之前：它们是同一节内的后续使用者，声明晚一行就成了运行期全局 nil。
local function IsMemberFrame(frame)
    if type(frame) ~= "table" then return false end
    if frame.optionTable ~= nil then return true end
    return type(frame.unit) == "string"
end

local function MuteOne(frame, enable)
    if not frame then return end
    -- 成员框只处理鼠标，不碰 alpha/region。受限窗口里对受保护成员框
    -- EnableMouse 会被拒，因此仍由 ParkGeometry 把整棵原生框移出屏幕，
    -- 脱离限制后再由 ticker 补关鼠标。
    if Restricted() then return end
    if type(frame.EnableMouse) == "function" then pcall(frame.EnableMouse, frame, enable) end
    if type(frame.EnableMouseMotion) == "function" then pcall(frame.EnableMouseMotion, frame, enable) end
end

--- `GetChildren` 返回的是**多返回值**不是表：老的 `pcall(frame.GetChildren, frame)` 只接到第一个子框，
--- `type(kids) ~= "table"` 直接 return —— 递归**从来没发生过**（BossFrames 同款 bug，`c2b6b2b` 已修）。
local function ChildrenOf(frame)
    if type(frame.GetChildren) ~= "function" then return nil end
    local ok, kids = ns.Widget:ChildrenOf(frame)
    if not ok or type(kids) ~= "table" then return nil end
    return kids
end

--- 暴雪紧凑框对很多子件设了 `SetIgnoreParentAlpha(true)`，根框 `SetAlpha(0)` 挡不住（空心描边），必须逐件归零；
--- 归还时统一拉回 1（简单、安全、幂等）。
--- **战斗中整段跳过**：子件全是受保护框，SetAlpha 同样被拦；根框 alpha 已由 `Park()` 压好，剩下的等脱战后 ticker 脏标记补做。
--- **成员框一个字节都不写**（2026-12-06 / 1.60.1 · 71309 实机判据）：写一次就把它标成 MonetUI 的，之后它自己的
--- `CompactUnitFrame_UpdateStatusText`（:1112 算血量百分比）/ `_GetRangeAlpha`（:1065 出界布尔）/ `_UpdateHealthColor`
--- （:698 比较 `oldR`）读到机密值就全变成 "blocked because of taint from MonetUI" 的 **Lua 错误**，一进副本刷两百条。
--- 新式小队框成员（`PartyMemberFrame`，另一套 `UnitFrame` 血条）同理：被写过之后它自己的
--- `UnitFrameHealthBar_Update`（`Mainline/UnitFrame.lua:814` 比较 `maxValue`、`:263` 治疗吸收）、`UnitFrameManaBar_Update`
--- （`:964`）、`TextStatusBar.lua:110`、`PartyMemberFrame.lua:31` 在副本里逐条抛（11:42–11:43 实测 92 条 / 2 分钟）。
--- 藏它们只靠 `Park()` 给容器的 alpha 0 + 整棵子树移出屏幕（几何），不动成员自己的 alpha / region / 鼠标。
local AlphaWalk
AlphaWalk = function(frame, alpha, depth)
    if not frame or IsMemberFrame(frame) then return end
    if type(frame.SetAlpha) == "function" then pcall(frame.SetAlpha, frame, alpha) end
    -- **贴图 / 字体串也要压**（点小队成员后"原始队伍位置"会冒出一个空心金框）：暴雪的选中高亮是 region，
    -- 带 SetIgnoreParentAlpha，只走 GetChildren() 永远归零不到；与 AlphaTree 同性质，只在非受限窗口做。
    if type(frame.GetRegions) == "function" then
        local ok, regions = pcall(function() return { frame:GetRegions() } end)
        if ok and type(regions) == "table" then
            for i = 1, #regions do
                local region = regions[i]
                if region and type(region.SetAlpha) == "function" then
                    pcall(region.SetAlpha, region, alpha)
                end
            end
        end
    end
    if depth >= 4 then return end
    local kids = ChildrenOf(frame)
    if not kids then return end
    for i = 1, #kids do AlphaWalk(kids[i], alpha, depth + 1) end
end

local function AlphaTree(frame, alpha, depth)
    if not frame or Restricted() then return end
    AlphaWalk(frame, alpha, depth or 0)
end

local MuteWalk
MuteWalk = function(frame, enable, depth)
    if not frame then return end
    MuteOne(frame, enable)
    if depth >= 4 then return end
    local kids = ChildrenOf(frame)
    if not kids then return end
    for i = 1, #kids do MuteWalk(kids[i], enable, depth + 1) end
end

--- 同理：战斗里 EnableMouse 对受保护框一律被拒（MuteOne 自己也早退），整棵扫只剩几百次白 pcall，入口直接跳过。
local function MuteTree(frame, enable, depth)
    if not frame or Restricted() then return end
    MuteWalk(frame, enable, depth or 0)
end

MuteChildren = function(frame, enable)
    MuteTree(frame, enable, 0)
end

--- 容器是 `UIParent` 的孩子，成员框全是它的池化子框（`Mainline/PartyFrame.lua:20`：
--- `CreateFramePool("BUTTON", self, "PartyMemberFrameTemplate")`），`CompactPartyFrame` 本身也是
--- `PartyFrame` 的孩子（`Shared/CompactPartyFrame.lua:5`）⇒ 搬容器即搬全部成员。
--- 1.60 源码里**没有** `PartyMemberFrameN` / `CompactPartyFrameMemberN` 这类具名全局（`framexml-source` 核过），
--- 旧的显式名单兜底已删：成员框一个字节都不写，只靠容器。
local function ParkGroup(frame)
    Park(frame)            -- alpha 0 + 关鼠标（与 MainActionBar 同一套，不写字段、不 Hide）
    Starve(frame)          -- 饿事件：不再被暴雪自己拉起
    AlphaTree(frame, 0)    -- 递归归零 alpha（成员框由 IsMemberFrame 挡住，不写）
    MuteTree(frame, false) -- 整棵子树关鼠标（成员框同样跳过）
end

local function UnparkGroup(frame)
    if not frame then return end
    Unstarve(frame)
    AlphaTree(frame, 1)    -- 归还：全树拉回 alpha 1
    MuteChildren(frame, true)
    Unpark(frame)
end

--- 藏掉暴雪的团队/小队框（`groupFrames.hideBlizzard`）：只做 **饿事件 + alpha 0 + 关鼠标**，不 Hide()、不 SetParent、
--- 不挂 OnShow、不写字段（理由见上面的 Park）。框体仍算"显示"，语义上最接近"玩家把它调成透明"。
--- 若退出编辑模式再报 oldR 比较错，把 `groupFrames.hideBlizzard` 关掉即可退回"完全放手"，不需要改代码。
local function SetBlizzardHidden(cfg, partyActive, raidActive)
    -- 实际的暴雪框体处理集中在 UnitFrames/Blizzard.lua；这里保留兼容入口，
    -- 让 Apply/SetEnabled 的旧调用点不再直接遍历暴雪对象。
    if Blizzard and type(Blizzard.ReapplyBlizzardGroupFrames) == "function" then
        Blizzard:ReapplyBlizzardGroupFrames()
    end
end

--- 子框鼠标 ticker 的**脏标记**（前置声明：ReparkBlizzardGroups 与事件回调都要用它）。
local muteDirty = true
local function MarkMuteDirty()
    muteDirty = true
end

--- LoD 补做：Blizzard_CompactRaidFrames 可能在登录后才加载，且加载时会把框换成新对象（"藏一次 + 盯 OnShow"永远漏）。
--- Park/Starve 都幂等（弱键旁表守卫），三个时机各补一次只是两次查表。
local function ReparkBlizzardGroups()
    if Blizzard and type(Blizzard.ReapplyBlizzardGroupFrames) == "function" then
        Blizzard:ReapplyBlizzardGroupFrames()
        return
    end
    local cfg = Config()
    if not cfg then return end
    if not cfg.party or not cfg.raid then return end
    if type(ns.IsModuleEnabled) == "function" and ns:IsModuleEnabled("GroupFrames") == false then
        return
    end
    SetBlizzardHidden(cfg, KindReady("party"), KindReady("raid"))
    MarkMuteDirty()   -- 刚重扫过一遍整树；LoD/换区后再让 ticker 补一次 LoD 后建的子件
end

-- 编辑模式完成一次布局提交后，会在同一轮里重新锚定根框、重建部分成员
-- 装饰和选中高亮。事件本身早于所有延迟创建完成，所以分三拍复核；只做
-- 已有的幂等 ParkGroup 路径，不碰编辑模式驱动/管理器，也不写暴雪对象字段。
local function ReparkAfterEditMode()
    ReparkBlizzardGroups()
    if type(_G.C_Timer) ~= "table" or type(_G.C_Timer.After) ~= "function" then return end
    _G.C_Timer.After(0, ReparkBlizzardGroups)
    _G.C_Timer.After(0.1, ReparkBlizzardGroups)
    _G.C_Timer.After(0.5, ReparkBlizzardGroups)
end

--- 受限窗口（战斗为主）里名册变过 → 解禁后补配（白框症状见 ReconfigureHeader）。
--- 解禁钩子跑时**必须再进新 tick**：脱战派发当拍原始标志仍是旧值 true，当场判 Restricted() 会把自己又排回队列
--- （要脱两次战才生效）；C_Timer.After(0) 之后标志已翻，判一次才算数。
local rosterDirty = false
local function ResyncAfterRestriction()
    if not rosterDirty then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    C_Timer.After(0, function()
        if Restricted() then return end      -- 仍在别的受限窗口（Map/Chat…）：留脏，等下一次解禁
        rosterDirty = false
        for _, kind in ipairs(KIND_ORDER) do
            local state = live[kind]
            if state then
                local perHeader = KINDS[kind].perHeader
                for group = 1, #state.headers do
                    ReconfigureHeader(state.headers[group], perHeader)
                end
            end
        end
        M:RefreshAll()
        ReparkBlizzardGroups()
    end)
end

--- 战斗中进组打一句**一次性**提示：延迟不是坏了，是客户端禁止在受限窗口里配置受保护的队伍按钮，
--- 脱战瞬间自动填充；不提示的话"进组后框是白的"看起来就像报障。一次会话只提一次。
local restrictedRosterNotified = false
local function NotifyRestrictedRoster()
    if restrictedRosterNotified then return end
    restrictedRosterNotified = true
    if type(ns.Print) == "function" then
        ns:Print("战斗中进组：队伍框将在脱战后自动填充（客户端禁止战斗中配置受保护按钮）。")
    end
end

-- ===== 子框鼠标循环静音（补 LoD 漏网） =====
--- 子框（StatusIcon、Pet 等）是 LoD 后建的，MuteTree 跑一次抓不全，要兜底循环；但**不能每秒无条件整树重扫**：
--- 一次 = 几十个框 × SetAlpha / EnableMouse / GetChildren 的 pcall，还会刷拦截日志。两档门控：`muteDirty`（事件置脏）+ 每 `MUTE_SLOW` 秒兜底一次。
local MUTE_SLOW = 5
local muteTicker

local function StopMuteTicker()
    if muteTicker then ns.Scheduler:Unregister(muteTicker); muteTicker = nil end
end

local MUTE_ROOTS = { "CompactPartyFrame", "PartyFrame",
                     "CompactRaidFrameContainer", "CompactRaidFrameManager" }

--- 每秒复核一次"搬出屏幕"还成不成立（4 个根框 × 一次 GetNumPoints/GetPoint，代价可忽略）。
--- 只认 `parked` 且不在待补账里的框：待补的由下面那次 flush 搬，不重复写。
--- **每拍都无条件重压一次几何**（幂等：ClearAllPoints + SetPoint + EnableMouse(false)，4 个框）：
--- 判据读不出时我们只能猜，而"猜错"的代价是玩家在右下角那片空白上悬停，跳出一个队友提示
--- （2026-12-22 报障）。重压一次的代价是两个幂等写入，比误判便宜得多。
local repress = {}                        -- 根框名 → "判定丢了"的次数（诊断用，逐拍计数）

local function ReassertParkedGeometry()
    for _, name in ipairs(MUTE_ROOTS) do
        local f = _G[name]
        if f and parked[f] and not geometryPending[f] then
            if ParkedGeometryLost(f) then repress[name] = (repress[name] or 0) + 1 end
            -- 无条件重压：判据读不出时只能猜，而猜错的代价（右下角空白处悬停跳出队友提示）
            -- 比两个幂等写入贵得多。
            ParkGeometry(f)
        end
    end
end

--- 每个根框的现状（一行一条）。诊断命令与自动落盘共用这一份，免得两处各写一遍而语义漂移。
local function ParkRows()
    -- 真正的暴雪框压制已搬去 Blizzard.lua；这里旧 Park()/parked 表是死代码，
    -- 读它只会报"藏起 0"。优先用那边的只读实况，失败才退回旧账。
    if type(Blizzard.BlizzardGroupAudit) == "function" then
        local ok, rows = pcall(Blizzard.BlizzardGroupAudit, Blizzard)
        if ok and type(rows) == "table" and #rows > 0 then
            for i = 1, #rows do rows[i] = "  " .. rows[i] end
            return rows
        end
    end
    local rows = {}
    for _, name in ipairs(MUTE_ROOTS) do
        local f = _G[name]
        if not f then
            rows[#rows + 1] = ("  %-26s 不存在（LoD 还没加载）"):format(name)
        else
            local okA, rawA = pcall(f.GetAlpha, f)
            local alpha = okA and Secrets.Number(rawA) or nil
            local n, pt = "?", "读不出"
            if type(f.GetNumPoints) == "function" then
                local okN, rawN = pcall(f.GetNumPoints, f)
                if okN then n = tostring(Secrets.Number(rawN) or "?") end
            end
            if type(f.GetPoint) == "function" then
                local okP, p, r, rp = pcall(f.GetPoint, f, 1)
                if okP and p and not Secrets.IsSecret(p) and not Secrets.IsSecret(rp) then
                    pt = tostring(p) .. "→" .. tostring(rp)
                end
            end
            local left = "读不出"
            if type(f.GetLeft) == "function" then
                local okL, rawL = pcall(f.GetLeft, f)
                local v = okL and Secrets.Number(rawL) or nil
                if v then left = ("%.0f"):format(v) end
            end
            local parentName = "读不出"
            if type(f.GetParent) == "function" then
                local okP, p = pcall(f.GetParent, f)
                if okP then
                    if p == parkSink then
                        parentName = "沉箱(MonetUIGroupParkSink)"
                    elseif p and type(p.GetName) == "function" then
                        local okN2, pn = pcall(p.GetName, p)
                        parentName = (okN2 and pn) or "（无名）"
                    else
                        parentName = p and "（无名）" or "nil"
                    end
                end
            end
            rows[#rows + 1] = ("  %-26s 父帧=%s｜parked=%s｜alpha=%s｜锚点=%s（%s 个）｜left=%s｜判定丢了 %d 次"):format(
                name, parentName, tostring(parked[f] == true), alpha and ("%.2f"):format(alpha) or "读不出",
                pt, n, left, repress[name] or 0)
        end
    end
    return rows
end

--- 停靠现状落盘（每 15 秒、只在变化时写）：进副本被 EditMode 顶回去这件事，
--- 报障方不需要在场取证 —— 玩一趟 + /reload，读 WTF 的 `groupParkAuto` 就知道。
local parkSig, parkTick = nil, 0
local function PersistPark()
    local ok, db = pcall(function() return ns:DB() end)
    if not ok or type(db) ~= "table" then return end
    local rows = ParkRows()
    local sig = table.concat(rows, "\n")
    if sig == parkSig then return end
    parkSig = sig
    db.groupParkAuto = {
        when  = (_G.date and _G.date("%Y-%m-%d %H:%M:%S")) or nil,
        inRaid = (_G.IsInRaid and _G.IsInRaid()) and true or false,
        inGroup = (_G.IsInGroup and _G.IsInGroup()) and true or false,
        inst = (_G.IsInInstance and _G.IsInInstance()) and true or false,
        rows  = rows,
    }
end

local function StartMuteTicker()
    StopMuteTicker()
    if type(ns.Scheduler) ~= "table" or type(ns.Scheduler.Every) ~= "function" then return end
    local slow = 0
    muteTicker = ns.Scheduler:Every(1000, function()
        slow = slow + 1
        -- 停靠复核**每拍都做**（脏标记那套管的是"子件鼠标"，管不了"锚点被暴雪顶回去"）。
        -- 受限窗口里不写受保护几何，留着解禁后由这里补。
        if not Restricted() then ReassertParkedGeometry() end
        -- 停靠现状落盘：15 拍一次（≈15 秒），写盘自带"内容没变就不写"的门。
        parkTick = parkTick + 1
        if parkTick >= 15 then parkTick = 0; PersistPark() end
        if not muteDirty and slow < MUTE_SLOW then return end
        -- 受限窗口里 SetAlpha / EnableMouse 都会被拒（受保护框），扫了白扫 + 刷日志；脏标记留着，脱战后那一拍补做。
        if Restricted() then return end
        -- 战斗中只做了 alpha 的那批框（Park 的几何被拒）：这里补搬一次。
        for frame in pairs(geometryPending) do ParkGeometry(frame) end
        muteDirty = false
        slow = 0
        for _, name in ipairs(MUTE_ROOTS) do
            local f = _G[name]
            if f and parked[f] then
                AlphaTree(f, 0)
                MuteTree(f, false)
            end
        end
        -- 成员框不再单独补扫：它们是容器的池化子框（见 ParkGroup 上方），整树扫已覆盖，且成员一个字节都不写。
    end, "团队框:暴雪压制轮询")
end

--- 头的属性：两种形态共用一份（party 比 raid 少 sortMethod，由 KINDS 表的可选字段决定）。
--- 头自己的宽高由安全头按按钮尺寸算（SecureGroupHeaders.lua:251），这里绝不抢着设。
local function StyleHeader(kind, header, cfg)
    local spec = KINDS[kind]
    header:SetAttribute("showParty", kind == "party")
    header:SetAttribute("showRaid", kind == "raid")
    header:SetAttribute("showPlayer", spec.showPlayer(cfg))
    header:SetAttribute("point", "TOP")
    header:SetAttribute("xOffset", 0)
    header:SetAttribute("yOffset", -(cfg.spacing or 2))
    header:SetAttribute("unitsPerColumn", spec.perHeader)
    header:SetAttribute("maxColumns", 1)
    if spec.sortMethod then header:SetAttribute("sortMethod", spec.sortMethod) end
end

--- 建一块（小队 = 1 个头，团队 = 8 个头）。帧名与属性写法沿用重构前的逐字口径。
local function BuildKind(kind, cfg)
    local spec = KINDS[kind]
    local anchor = CreateFrame("Frame", spec.anchorName, UIParent)
    anchor:SetSize(GroupWidth(kind, cfg), GroupHeight(kind, cfg))

    local state = { anchor = anchor, headers = {}, buttons = {} }

    for group = 1, spec.headers do
        local name = (spec.headers > 1) and (spec.headerPrefix .. group) or spec.headerPrefix
        local header, buttons = CreateHeader(name, anchor, cfg, spec.perHeader, kind)
        if not header then
            anchor:Hide()
            return nil
        end

        StyleHeader(kind, header, cfg)
        if spec.headers > 1 then header:SetAttribute("groupFilter", tostring(group)) end
        spec.placeHeader(header, group, anchor, cfg)
        Precreate(header, spec.perHeader)
        SyncHeaderShown(header, kind)

        state.headers[group] = header
        for i = 1, #buttons do state.buttons[#state.buttons + 1] = buttons[i] end
    end

    live[kind] = state
    return state
end

--- 尺寸 / 间距变了：脱战重贴所有按钮和头的属性（按钮是受保护的，改属性只能脱战）。
local function RestyleKind(kind, cfg)
    local state = live[kind]
    if not state then return end
    local spec = KINDS[kind]

    state.anchor:SetSize(GroupWidth(kind, cfg), GroupHeight(kind, cfg))
    for group = 1, spec.headers do
        local header = state.headers[group]
        if header then
            StyleHeader(kind, header, cfg)
            spec.placeHeader(header, group, state.anchor, cfg)
        end
    end

    for i = 1, #state.buttons do
        local button = state.buttons[i]
        StyleButton(button, cfg, cfg.width < 100)
        button.nameCap = NameCap(cfg)
    end
end

-- ===== 距离扫描 =====

local function StopTicker()
    if ticker then
        ns.Scheduler:Unregister(ticker)
        ticker = nil
    end
end

local function StartTicker()
    StopTicker()
    if type(ns.Scheduler) ~= "table" or type(ns.Scheduler.Every) ~= "function" then return end
    ticker = ns.Scheduler:Every(RANGE_INTERVAL * 1000, function()
        for _, button in pairs(byUnit) do
            if Secrets.Bool(button:IsShown(), false) then UpdateRange(button) end
        end
    end, "团队框:距离扫描")
end

-- ===== 模块接口 =====

-- 排队补做时以模块开关的当前状态为准（排队期间可能被停用，别把已经关掉的框又建回来）
local function DesiredState()
    if type(ns.IsModuleEnabled) == "function"
       and ns:IsModuleEnabled("GroupFrames") == false then
        M:SetEnabled(false)
    else
        M:Apply()
    end
end

--- 把锚框的真实状态落进 SavedVariables（探针链路离线时也能从存档读回）：只读 Frame 几何与显隐，不改任何框。
local function Report()
    local db = ns:DB()
    if not db then return nil end

    local function rectOf(frame)
        if not frame then return "missing" end
        local ok, left, bottom, width, height = pcall(frame.GetRect, frame)
        if not ok or type(left) ~= "number" or type(bottom) ~= "number"
            or type(width) ~= "number" or type(height) ~= "number" then return "ERR" end
        return string.format("%d,%d %dx%d", left, bottom, width, height)
    end
    local function shownOf(frame)
        if not frame then return false end
        local ok, shown = pcall(frame.IsShown, frame)
        return ok and shown and true or false
    end
    local function pointOf(frame)
        if not frame then return "-" end
        local ok, point, rel, rp, x, y = pcall(frame.GetPoint, frame, 1)
        if not ok then return "ERR" end
        local name = "-"
        if rel then
            local okName, got = pcall(rel.GetName, rel)
            name = (okName and got) or tostring(rel)
        end
        return string.format("%s -> %s:%s (%s,%s)", tostring(point), tostring(name),
            tostring(rp), tostring(x), tostring(y))
    end
    --- 头下逐格计数：unit 已挂数 / 显示数（白框诊断用）。unit 只做 nil 测试，绝不进 concat。
    local function buttonCensus(header)
        if not header then return "-" end
        local kids = ChildrenOf(header)
        if not kids then return "-" end
        local total, assigned, shown = #kids, 0, 0
        for _, b in ipairs(kids) do
            local okA, unit = pcall(b.GetAttribute, b, "unit")
            if okA and unit ~= nil then assigned = assigned + 1 end
            local okS, s = pcall(b.IsShown, b)
            if okS and s then shown = shown + 1 end
        end
        return string.format("children=%d unit=%d shown=%d", total, assigned, shown)
    end

    local panel = _G.MonetUIMinimapPanel
    local rows = {}
    for _, kind in ipairs(KIND_ORDER) do
        local state = live[kind]
        local anchor  = state and state.anchor
        local header  = state and state.headers and state.headers[1]
        rows[#rows + 1] = {
            key         = kind,
            rect        = rectOf(anchor),
            shown       = shownOf(anchor),
            point       = pointOf(anchor),
            headerShown = shownOf(header),
            buttons     = buttonCensus(header),
        }
    end
    local out = {
        when    = date("%Y-%m-%d %H:%M:%S"),
        inGroup = IsInGroup() and true or false,
        inRaid  = IsInRaid() and true or false,
        panel   = { rect = rectOf(panel), shown = shownOf(panel) },
        rows    = rows,
    }
    db.groupReport = out
    return out
end

--- 迁移（两种形态共用）：只有"位置**精确等于**旧默认"时才改回，玩家自己拖出来的任何位置都不碰（项目惯例）。
--- 旧指纹在 KINDS[kind].legacy：小队 = 12-22 之前那套"贴小地图面板左侧"；团队 = 11-23 那套"贴小地图右侧"。
local function MigrateAnchor(cfg, kind)
    local spec = KINDS[kind]
    local current = cfg and cfg[kind]
    local def = ns.DEFAULTS and ns.DEFAULTS.groupFrames and ns.DEFAULTS.groupFrames[kind]
    local legacy = spec.legacy
    if not current or not def or not legacy then return false end

    for key, value in pairs(legacy) do
        if current[key] ~= value then return false end
    end

    current.point, current.relativeTo, current.relativePoint = def.point, def.relativeTo, def.relativePoint
    current.x, current.y = def.x, def.y
    if legacy.width then current.width, current.groupGap = def.width, def.groupGap end
    if type(def.fallback) == "table" then
        local fb = {}
        for k, v in pairs(def.fallback) do fb[k] = v end
        current.fallback = fb
    else
        current.fallback = nil
    end
    return true
end

--- 停一块：摘驱动 → 藏头 → 藏锚框（两种形态同一条）。
--- **先声明后赋值**：EnableKind 里要调它，写成 `local function` 会把对它的引用变成全局 nil
--- （静态闸门抓不到，只在运行到那一刻抛 attempt to index global）。
local DisableKind

--- 起一块（小队 / 团队同一条路）：建 → 重贴 → 装驱动 → 注册 Mover。
local function EnableKind(kind, cfg)
    local spec = KINDS[kind]
    if cfg.enabled == false then return DisableKind(kind) end

    if not live[kind] then live[kind] = BuildKind(kind, cfg) end
    local state = live[kind]
    if not state then return end

    RestyleKind(kind, cfg)
    for group = 1, spec.headers do
        local header = state.headers[group]
        SetDriver(header, spec.driverOn, true)
        SyncHeaderShown(header, kind)
    end
    state.anchor:Show()

    -- store 闭包拿的是**同一个 cfg 表**（Config() 返回的是 db.groupFrames 本体），
    -- 所以这里的 enabled 判据永远读到最新值，不会烘住某一次 Apply 的快照。
    Mover:Register(state.anchor, spec.moverKey, {
        group     = "groups",
        label     = spec.moverLabel,
        default   = cfg,
        store     = function() return cfg end,
        isVisible = function() return cfg.enabled ~= false and spec.inUse() end,
    })
end

DisableKind = function(kind)
    local state = live[kind]
    if not state then return end
    for group = 1, #state.headers do
        local header = state.headers[group]
        SetDriver(header, nil, false)
        pcall(header.Hide, header)
    end
    state.anchor:Hide()
end

function M:Apply()
    local cfg = Config()
    if not cfg then return end

    -- 受保护的框（安全头）在受限窗口里不能建、不能改属性：排队。门槛用 `Restricted()`（六类），
    -- 与 `ns:AfterCombat` 的"当场能做"判据同源 —— 守卫判"忙"的窗口排空侧一定不会同步重跑，不一致才会互顶成死循环。
    if Restricted() then
        ns:AfterCombat("groupframes-state", DesiredState)
        return
    end

    if not cfg.party or not cfg.raid then return end

    for _, kind in ipairs(KIND_ORDER) do
        MigrateAnchor(cfg, kind)      -- 旧存档里烘着旧默认时才纠正，拖过的位置不碰
        EnableKind(kind, cfg[kind])
    end

    SetBlizzardHidden(cfg, KindReady("party"), KindReady("raid"))

    self:RefreshAll()
    StartTicker()
    StartMuteTicker()   -- 循环静音暴雪子框鼠标（LoD 补网）
    pcall(Report)       -- 落一份锚点账本到 MonetUIDB.groupReport，离线可查；诊断绝不能打断主流程
end

-- 名册变更后的错峰补刷：0.05 / 0.3 / 1.0 三拍（档位表提到模块级，不再每次事件新建表和闭包）。
local ROSTER_REDELAYS = { 0.05, 0.3, 1.0 }
local rosterChain = nil      -- 正在跑的错峰链；nil = 没有链

--- 排一条错峰链，**同一时刻只允许一条**：名册事件成串来，以前每发各排三条全量 RefreshAll，十几发叠在一起跑，
--- 而后到的链和先到的链做的是同一件事。链在跑时再来事件只记"链尾再补一轮"，补刷判据仍落在最后一次事件之后。
local function ScheduleRosterRestagger()
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    if rosterChain then
        rosterChain.again = true
        return
    end
    local chain = { index = 1, again = false, reported = false }
    rosterChain = chain

    local function tick()
        if rosterChain ~= chain then return end
        -- RefreshAll 抛错也必须把链推进到底：C_Timer 回调没人 pcall，一抛就断，而 `rosterChain` 还指着这条死链，
        -- 之后每发名册事件都只被记成 `again=true`，错峰补刷整段静默失效到 reload。
        local ok, err = pcall(M.RefreshAll, M)
        if not ok and not chain.reported then
            chain.reported = true
            print("|cffff6b6b[MonetUI]|r 团队框名册补刷失败（同一条链只提示一次）: " .. tostring(err))
        end
        if chain.index < #ROSTER_REDELAYS then
            chain.index = chain.index + 1
            C_Timer.After(ROSTER_REDELAYS[chain.index], tick)
            return
        end
        if chain.again then
            -- 链跑完之前又来了名册事件：重开一轮（而不是把它的三拍叠在这条链上）
            chain.again = false
            chain.index = 1
            C_Timer.After(ROSTER_REDELAYS[1], tick)
            return
        end
        rosterChain = nil
    end

    C_Timer.After(ROSTER_REDELAYS[1], tick)
end

function M:RegisterEvents()
    local unitEvents = {
        UNIT_HEALTH       = "health",
        UNIT_MAXHEALTH    = "health",
        UNIT_POWER_UPDATE = "power",
        UNIT_MAXPOWER     = "power",
        UNIT_DISPLAYPOWER = "power",
        UNIT_NAME_UPDATE  = "name",
        UNIT_CONNECTION   = "state",
        UNIT_FLAGS        = "state",
        UNIT_HEAL_PREDICTION       = "heal",
        UNIT_ABSORB_AMOUNT_CHANGED = "absorb",
        UNIT_AURA                  = "aura",
    }

    for event, kind in pairs(unitEvents) do
        EventBus:Register(event, function(_, unit)
            M:UpdateUnit(unit, kind)
        end)
    end

    -- 就绪检查：开始 / 单人确认 / 结束三路。结束（含超时）时暴雪自己也是靠 READY_CHECK_FINISHED 收图标，
    -- 所以这里不需要另开轮询：图标只在事件之间**变身**，不会留在屏幕上过期。
    local function RefreshReadyAll()
        for _, button in pairs(byUnit) do UpdateReadyCheck(button) end
    end
    EventBus:Register("READY_CHECK", RefreshReadyAll)
    EventBus:Register("READY_CHECK_FINISHED", RefreshReadyAll)
    EventBus:Register("READY_CHECK_CONFIRM", function(_, unit)
        M:UpdateUnit(unit, "ready")
    end)

    -- 团队标记（骷髅 / 星星…）：一条事件刷全部，按钮不多、图标只换贴图。
    EventBus:Register("RAID_TARGET_UPDATE", function()
        for _, button in pairs(byUnit) do UpdateRaidMark(button) end
    end)

    -- 进组/退组时暴雪会新建（或复活）成员框，鼠标要重新关一遍。
    -- **时序竞态**：本事件触发时安全头的 ConfigureChildren 还没跑（属性驱动，晚事件一帧），当场刷新扑空；
    -- 且之后队友血量 / 名字不再变，UNIT_* 不再来，框体一直空白到 reload —— 错峰补刷几拍才填得上。
    local rosterChanged = function()
        -- 受限窗口里名册变更后 configureChildren 全被静默拒绝（见 ResyncAfterRestriction）：记下"欠一次补配"。
        if Restricted() then
            rosterDirty = true
            NotifyRestrictedRoster()
        end
        M:RefreshAll()
        ReparkBlizzardGroups()
        ScheduleRosterRestagger()
    end
    EventBus:Register("GROUP_ROSTER_UPDATE", rosterChanged)
    EventBus:Register("GROUP_JOINED", rosterChanged)
    -- 暴雪的框是 LoD + 会被换成新对象：进世界 / 换区 / 该包加载时都补一次压制。
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        M:RefreshAll()
        ReparkBlizzardGroups()
    end)
    -- 脱战：战斗里被跳过的 alpha / 鼠标压制在这里补做（受保护框战斗中写不了）。
    EventBus:Register("PLAYER_REGEN_ENABLED", function() MarkMuteDirty() end)
    -- 白框补配：受限窗口里名册变过 → 解禁后翻 startingIndex 强制安全头重跑 configureChildren。
    -- PLAYER_REGEN_ENABLED 只管 Combat 一类；MONETUI_RESTRICTION_CHANGED 是六类限制的统一换边事件。
    EventBus:Register("PLAYER_REGEN_ENABLED", ResyncAfterRestriction)
    EventBus:Register("MONETUI_RESTRICTION_CHANGED", ResyncAfterRestriction)

    -- 选中目标边框：切目标只改四条边的 alpha，战斗里也能立刻跟上。
    -- 点团队成员时暴雪会新建 / 点亮选中态子件（黄色描边，带 IgnoreParentAlpha），当场补压一遍；受限窗口里只置脏。
    EventBus:Register("PLAYER_TARGET_CHANGED", function()
        SyncSelection()
        if Restricted() then MarkMuteDirty() else ReparkBlizzardGroups() end
        -- 选中高亮是**暴雪在那一拍之后才点亮 / 新建**的 region：补两拍（0.05s / 0.3s）再压一次，免得"空心金框"留到下一个 ticker。
        if type(_G.C_Timer) == "table" and type(_G.C_Timer.After) == "function" then
            for _, delay in ipairs({ 0.05, 0.3 }) do
                pcall(_G.C_Timer.After, delay, function()
                    if Restricted() then MarkMuteDirty() else ReparkBlizzardGroups() end
                end)
            end
        end
    end)

    -- 战斗里排队的补做已交给 ns:AfterCombat（Core 统一注册 PLAYER_REGEN_ENABLED 排空）。

    EventBus:Register("MONETUI_THEME_CHANGED", function() M:RefreshAll() end)
end

function M:Initialize()
    if Blizzard and type(Blizzard.ConfigureBlizzardGroupFrames) == "function" then
        Blizzard:ConfigureBlizzardGroupFrames({
            state = function()
                local cfg = Config() or {}
                local partyCfg, raidCfg = cfg.party, cfg.raid
                local enabled = not (type(ns.IsModuleEnabled) == "function" and ns:IsModuleEnabled("GroupFrames") == false)
                local hide = cfg.hideBlizzard ~= false
                return enabled, hide,
                    partyCfg and partyCfg.enabled ~= false,
                    raidCfg and raidCfg.enabled ~= false
            end,
        })
    end
    self:RegisterEvents()
    self:Apply()
end

function M:SetEnabled(enabled)
    -- 停用要拆安全头、藏受保护框，同样是受限操作：排队。Apply / SetEnabled 两条入口想补做的是同一件事，
    -- 所以共用一个 key（ns:AfterCombat 按 key 去重；DesiredState 读实时状态，任何顺序都对）。
    if Restricted() then
        ns:AfterCombat("groupframes-state", DesiredState)
        return
    end

    if enabled then
        self:Apply()
        StartMuteTicker()   -- 循环静音暴雪子框鼠标（LoD 补网）
        return
    end

    StopMuteTicker()        -- 模块停用：不再关子框鼠标
    StopTicker()
    for _, kind in ipairs(KIND_ORDER) do DisableKind(kind) end
    SetBlizzardHidden(Config() or {}, false, false)
end

-- 导出供测试 / 其它单位框样式复用（都是文件局部函数的显式出口）。
M.StyleButton = StyleButton
M.NameCap = NameCap
M.UpdateHealthText = UpdateHealthText
M.FrameHeight = FrameHeight

--- `/mui groupframes mouse`：把"鼠标错乱"的两条现场并到一条命令里 ——
--- ① 被我们藏起来的暴雪组队框：是不是真在沉箱下、根框鼠标有没有关掉、几何补做是否还欠账；
--- ② Tooltip 模块的交叉账：GameTooltip 锚点数 / 写失败账 / 最近是谁开的提示。
--- 判据印成结论（几个还吃鼠标、有没有零锚点），不让玩家对着裸数字猜。
local function MouseReport()
    -- 同上：真实压制状态在 Blizzard.lua，旧 parked 表读不到任何东西。
    ns:Print("[mui groupframes] 鼠标现场（暴雪原生框实况）：")
    local rows = ParkRows()
    for i = 1, #rows do ns:Print(rows[i]) end

    local tooltip = (type(ns.GetModule) == "function") and ns:GetModule("Tooltip") or nil
    if not tooltip or type(tooltip.MouseAudit) ~= "function" then
        ns:Print("  提示框交叉账：Tooltip 模块未加载")
        return
    end
    local ok, a = pcall(tooltip.MouseAudit, tooltip)
    if not ok or type(a) ~= "table" then
        ns:Print("  提示框交叉账：读不出")
        return
    end
    ns:Print(string.format("  提示框：锚点=%s｜锚点数=%s｜写失败 %d 次/%d 种（最近=%s）｜战斗关闭=%s",
        tostring(a.anchor), tostring(a.anchorCount), a.anchorFailN or 0, a.anchorFailKinds or 0,
        tostring(a.lastAnchorError or "无"), tostring(a.hideInCombat)))
    if a.anchorCount == 0 then
        ns:Print("  ⇒ 提示框零锚点，本客户端会画在屏幕左上角（每帧看门狗应已强制重贴）。")
    end
    local owners = a.owners or {}
    if #owners == 0 then
        ns:Print("  提示 owner 账本：空（本次会话还没出过提示）")
    else
        ns:Print(string.format("  提示 owner 账本（最近 %d 条，最新在前）：", #owners))
        for i = 1, #owners do ns:Print("    " .. tostring(owners[i])) end
    end
end

--- 位置命令：`minimap` **只**把团队框贴回小地图左侧（48 宽、组自右向左铺），小队框不动；`defaults` 两者都恢复默认。
--- 玩家拖过的位置存在存档里、优先于默认值，所以要显式跑命令才覆盖。
--- `/mui groups parked`：暴雪那几个"被藏起来"的队伍/团队框现在到底在哪儿、还吃不吃鼠标。
--- 为什么值得单独一条：它们是 **alpha 0 + 搬出屏幕**，不看这个命令你永远不知道
--- EditMode 的 `ApplySystemAnchor` 有没有在进副本时把锚点顶回去（顶回去 = 透明的框回到
--- 屏幕右下角、小地图那一带，悬停那片空白就跳出队友提示）。
local function ParkReport()
    ns:Print("[mui groupframes] 被藏起来的暴雪组队框：")
    local rows = ParkRows()
    for i = 1, #rows do ns:Print(rows[i]) end
    ns:Print("  判读：锚点变成非 TOPLEFT→BOTTOMRIGHT(UIParent) 或 left 落回屏幕内 = 被 EditMode 顶回去了（透明但可能吃鼠标）。")
end

function M:HandleCommand(rest)
    local sub = string.lower(rest or "")
    if sub == "parked" or sub == "park" then
        ParkReport()
        return true
    end
    if sub == "mouse" then
        MouseReport()
        return true
    end
    -- 通用命令框架提示里写的是 `diagnose`，这里连 `status` / `diag` 一起收（三个都进同一份报告）。
    if sub == "status" or sub == "diag" or sub == "diagnose" then
        local okReport, r = pcall(Report)
        if not okReport then r = nil end
        local panel = r and r.panel
        ns:Print(string.format("[mui groupframes] 组队=%s 团队=%s 小地图面板=%s(%s)",
            tostring(r and r.inGroup), tostring(r and r.inRaid),
            tostring(panel and panel.rect), tostring(panel and panel.shown)))
        if r then
            for i = 1, #r.rows do
                local row = r.rows[i]
                ns:Print(string.format("  %s: %s shown=%s header=%s | %s | %s", row.key,
                    row.rect, tostring(row.shown), tostring(row.headerShown), row.point,
                    tostring(row.buttons)))
            end
        end
        ns:Print("  账本已写入 MonetUIDB.groupReport")
        return true
    end
    -- `/mui groupframes auras`：光环 / 确认 / 标记到底显示成什么样。印刷时**把判据印成结论**
    -- （数量 + 状态 + 当前配置），不让人对着一堆裸数字猜；机密 unit 令牌不进 format。
    if sub == "auras" or sub == "aura" or sub == "ready" then
        local live, printed = 0, 0
        for unit, button in pairs(byUnit) do
            if Secrets.Bool(button:IsShown(), false) then
                live = live + 1
                local debuffs = 0
                local slots = button.debuffSlots
                if slots then
                    for i = 1, #slots do
                        if Secrets.Bool(slots[i]:IsShown(), false) then debuffs = debuffs + 1 end
                    end
                end
                local ready = (button.ready and button.ready.atlas) or "-"
                local mark = (button.raidMark and button.raidMark.index and tostring(button.raidMark.index)) or "-"
                if printed < 12 then
                    printed = printed + 1
                    local label = (type(unit) == "string" and Secrets.CanRead(unit)) and unit or "(机密)"
                    ns:Print(string.format("  %s: debuff=%d ready=%s mark=%s", label, debuffs, ready, mark))
                end
            end
        end
        local cfg = Config() or {}
        local p, r = cfg.party or {}, cfg.raid or {}
        ns:Print(string.format("[mui groupframes] 显示中按钮=%d（上面最多印 12 行）", live))
        ns:Print(string.format("  小队: showDebuffs=%s size=%s count=%s readyCheck=%s tooltip=%s",
            tostring(p.showDebuffs ~= false), tostring(p.debuffSize), tostring(p.debuffCount),
            tostring(p.showReadyCheck ~= false), tostring(p.tooltipMode or "outOfCombat")))
        ns:Print(string.format("  团队: showDebuffs=%s size=%s count=%s readyCheck=%s tooltip=%s",
            tostring(r.showDebuffs ~= false), tostring(r.debuffSize), tostring(r.debuffCount),
            tostring(r.showReadyCheck ~= false), tostring(r.tooltipMode or "outOfCombat")))
        return true
    end

    if sub ~= "minimap" and sub ~= "defaults" and sub ~= "reset" then return false end

    local cfg = Config()
    local defaults = ns.DEFAULTS and ns.DEFAULTS.groupFrames
    if not cfg or not defaults then return false end

    -- `minimap` 只动团队；`defaults` 两个都回默认。fallback 必须一起补齐，否则面板不可用时团队会带着左侧 x=-14 落到屏幕外。
    local keys = (sub == "minimap") and { "raid" } or { "party", "raid" }
    local moved = 0
    for _, key in ipairs(keys) do
        local target, def = cfg[key], defaults[key]
        if target and def then
            target.point = def.point
            target.relativeTo = def.relativeTo
            target.relativePoint = def.relativePoint
            target.x, target.y = def.x, def.y
            if key == "raid" then
                target.width, target.groupGap = def.width, def.groupGap
            end
            if type(def.fallback) == "table" then
                local fb = {}
                for k, v in pairs(def.fallback) do fb[k] = v end
                target.fallback = fb
            else
                target.fallback = nil
            end
            moved = moved + 1
        end
    end
    if moved == 0 then return false end

    if Mover and type(Mover.Apply) == "function" then
        pcall(function() Mover:Apply() end)
    end
    if sub == "minimap" then
        ns:Print("[mui groupframes] 团队框已贴回小地图左侧（间隔 14、垂直中心对齐、单位 48 宽、组自右向左）；小队框保持原位")
    else
        ns:Print("[mui groupframes] 已恢复默认：小队框回屏幕原位，团队框贴小地图左侧（单位 48 宽、组自右向左）")
    end
    return true
end

--- 这个框（或它的某个祖先）是不是"被我们停靠掉的暴雪队伍/团队框"？
--- **给 Tooltip 模块用**（`Modules/Tooltip/Tooltip.lua` 的幽灵框守卫）：从停靠框上开出来的提示
--- 一律是幽灵（那块地方看不见却在吃鼠标）。为什么要这条：原来的守卫只认"owner 的 alpha 读得出且 = 0"，
--- 而实例里 `GetAlpha()` 常常是**机密值**（`Secrets.Number` 拿不到 → 判不出来 → 提示照出）。
--- 2026-12-22 报障「小地图下方仍然露出队友提示」就是从这个缺口漏出去的。
function M:IsParkedOwner(frame)
    if not frame then return false end
    -- 真正的压制状态在 Blizzard.lua（这里的 parked/parkSink 是迁移后的死代码）。
    if Blizzard and type(Blizzard.IsParkedOwner) == "function" then
        local ok, verdict = pcall(Blizzard.IsParkedOwner, Blizzard, frame)
        if ok then return verdict end
    end
    local sink = parkSink
    local node = frame
    for _ = 1, 8 do
        if not node then return false end
        if sink and node == sink then return true end
        if parked[node] then return true end
        local okP, parent = pcall(node.GetParent, node)
        if not okP then return false end
        node = parent
    end
    return false
end

ns:Register("GroupFrames", M)
