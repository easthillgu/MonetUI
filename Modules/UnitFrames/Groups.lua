-- Modules/UnitFrames/Groups.lua
-- 小队 / 团队框架：暴雪安全头（SecureGroupHeaderTemplate）+ Monet 皮肤。
--
-- 为什么必须用安全头：战斗中"谁被分到哪个按钮"只能由受限环境决定。手写固定 token 的按钮
-- 在战斗里不能改 unit 属性，也就不能压缩空位、不能换人。我们只在头的外面做三件事：
--   1) 建视觉（边、血条、能量、名字、职责图标）——由 initialConfigFunction 的 secure 片段回调进来；
--   2) 读状态（血量 / 能量 / 存活 / 距离）——一律走 Utils/Secrets.lua，秘密值不做算术；
--   3) 摆位置——交给 Utils/Mover.lua（容器是普通框，拖动不受限；里面的头跟着走）。
--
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

local PARTY_UNITS    = 5   -- 自己 + 小队 1..4
local RAID_GROUPS    = 8
local RAID_PER_GROUP = 5
local BORDER         = Widget.BORDER   -- 1px Monet 发丝边（单一来源见 Utils/Widget.lua）

local RANGE_ALPHA    = 0.45
local RANGE_INTERVAL = 0.25

local party        -- { anchor, header, buttons = { ... } }
local raid         -- { anchor, headers = { [1..8] }, buttons = { ... } }
local byUnit = {}
local ticker

local function Config()
    local db = ns:DB()
    return db and db.groupFrames
end

--- 战斗中为真。**优先问 Core 的 `ns:InCombat()`**：本客户端先派发 PLAYER_REGEN_*、之后才翻
--- `InCombatLockdown()`，而 `ns:AfterCombat` 的排空就跑在那次派发里 —— 用原始标志会把
--- "脱战补做"判成"还在战斗"，动作再排回队列，玩家得脱两次战才看到生效。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

-- ---------------------------------------------------------------------------
-- 单位提示（队伍 / 团队按钮）
-- ---------------------------------------------------------------------------
-- 安全头生成的按钮是 SecureUnitButtonTemplate 安全按钮：本客户端的模板不自带 OnEnter
-- tooltip，而**不能**照暴雪 XML 那样往按钮写 OnEnter/OnLeave —— 写脚本槽等于把这个安全按钮
-- 标脏（AGENTS 污染模型）。Widget:UnitTooltip 内部就是 SetScript，这里也不能用。
-- 全部走 Widget:HoverWatch 轮询：回调只收到 frame，内部 VisibilityOf 已挡住 forbidden 框。
-- GameTooltip 的摆位由 Modules/Tooltip 全权接管（TooltipDataProcessor + 每帧摆位），
-- 我们只做 SetOwner → SetUnit → Show，绝不算锚点 / 不写 SetPoint。
local function TipHide()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

local function TipEnter(button)
    -- 再挡一层：安全按钮一受限，IsVisible 直接抛（HoverWatch 的守卫之外，读按钮前先问）。
    if not Widget:Readable(button) then return end

    -- 战斗中的显隐由 Tooltip 模块的全局开关 hideInCombat 统一管（每帧 PlaceTick 里 Hide），
    -- 这里不再单独判 —— 否则两处口径会打架（配置打开"战斗中仍显示"时这里却提前 return）。

    -- unit 是 MapButtons 写在按钮上的普通字段；这里**不读 GetAttribute**（受限时可能机密）。
    -- 值级前置先过 CanRead，身份的可读性再问 CanReadIdentity；SetUnit 另有 pcall 兜底。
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

-- ============================================================================
-- 按钮外观
-- ============================================================================

-- 名字显示（2026-11-23 作者定）：团队框窄版只放得下 3 个字，超长**截前 3 个字**；
-- 小队框维持原样（不截，长名交给 Widget:FitText 缩字号）。
-- 旧口径是"绝不裁字、只缩字号"，窄版 48px 上名字仍会挤成一团，故改为按 nameCap 截。

--- 按钮名字的基础字号（FitText 的 baseSize 用；small 框 9 / 普通 10）。
local function NameBaseSize(small) return small and 9 or 10 end

--- 名字最多几个字：窄团队框 3；小队框仍按原来的宽松上限。
local function NameCap(cfg)
    local wide = (cfg.width or 72) >= 100
    if GetLocale() == "zhCN" then return wide and 7 or 3 end
    return wide and 10 or 3
end

--- UTF-8 安全的前 N 个字截取：本客户端没有 utf8 库，string.sub 按字节会切碎汉字。
-- 只按首字节判该字符占 1..4 字节；非法字节按 1 字节走，不会抛错。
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

--- 按钮模板没带 BackdropTemplate 时的退路：四边各一条 1px 贴图，颜色跟主题走。
-- 正常路径是 Widget:Theme（安全头用逗号模板串，BackdropTemplate 会一起合进来）；
-- 这里只是兜底 —— 万一模板串没合上，也不能让"没边框"成为唯一结果。
-- 四边发丝线的公共骨架（review 2026-10-24 #4）：plain / select 两条构建路径原来各复制了一遍
-- "建 4 条贴图 + 锚四边"，只差宿主与绘制层级；现在共用 BuildEdges，粗细 / 颜色由各自的 Size* 填。
local function BuildEdges(host, drawLayer, subLevel)
    local edges = {}
    for i = 1, 4 do
        local tex = host:CreateTexture(nil, drawLayer, nil, subLevel)
        tex:SetTexture(Media.texture.blank)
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

--- 退路边框的粗细与颜色：粗细是物理像素（换 UI 缩放不变粗），颜色跟主题的 borderKey 走。
--- 物理像素粗细（换 UI 缩放不变粗）：两条横边 SetHeight、两条竖边 SetWidth。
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

-- ============================================================================
-- 选中目标边框
-- ============================================================================

local SELECT_BORDER = 2   -- 物理像素：1px 和按钮自己的边框糊在一起，2px 才一眼分得出来

--- 选中边框的四条边。常驻（建一次），靠顶点色 alpha 显隐：
-- 受保护的按钮在战斗里不能 SetShown / SetAlpha，但改它里面贴图的顶点色随时都行，
-- 所以"谁被选中"这件事在战斗里也能立刻反映，不用等脱战。
-- 建在覆盖层上（StyleButton 保证 overlay 先于它存在）：作为 button 的 region 会被
-- 血条子框架盖住一半，选中这种即时反馈不能发灰。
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
        -- 空的那一半：一层平涂，血条才有体积。subLevel 留默认 0 —— BarWeave 的发丝线也是
        -- BACKGROUND/0 且创建在后，天然压在 lost 之上；这里写 1 会把织纹整条盖住。
        button.lost = Widget:LostBarBG(button.health, 1, 1, 1)
    end
    button.health:SetSize(inner, healthHeight)
    button.health:ClearAllPoints()
    button.health:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    Widget:BarWeave(button.health, { height = healthHeight, alpha = 0.35 })

    -- 治疗预估 / 吸收盾：两条 StatusBar 都从血条填充的右缘往外叠，超出部分由血条裁掉
    --（Pawprint modules/Frames.lua:811-822 的手法）。值全程不做算术，秘密值直接进
    -- SetValue；吸收盾叠在治疗预估的填充右缘之后，预估为 0 时自然贴着血条填充。
    -- 两条都常驻、用值 0 表达"没有"——受保护按钮的子框我们不动显隐，战斗里也安全。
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

--- 文字 / 图标 / 选中边框的承载覆盖层（原 220-229 行）。
local function StyleOverlay(button)
    -- 文字 / 图标 / 选中边框的承载层。WoW 的渲染规则是"子框架盖在父级 region 之上"
    --（本仓 UnitFrames.lua:1068-1071 的冷却数字就踩过这个），所以压在血条上面的东西
    -- 不能是 button 的 region —— 会被血条（button 的子框架）整个糊住。收进一个专用
    -- 覆盖层：层级高于血条、治疗预估、吸收盾，内容随它们一起建。
    if not button.overlay then
        local overlay = CreateFrame("Frame", nil, button)
        overlay:SetAllPoints(button)
        overlay:SetFrameLevel(button.health:GetFrameLevel() + 3)
        button.overlay = overlay
    end
end

--- 能量条（原 231-239 行）。**纯高亮平涂，不用渐变**（玩家 2026-10-30 定）。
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

--- 名字 + 血量文字（原 241-269 行）。
local function StyleTexts(button, cfg, small, inner)
    if not button.name then
        -- white 键：名字压在血条上恒纯白（HUD 语义），硬阴影兜对比度；字号走 NameBaseSize 不动。
        button.name = Widget:Font(button.overlay, NameBaseSize(small), "pixel", "white", "LEFT")
        -- 名字压在血条上：小框放不下一行独立的名字，加硬阴影保证亮色血条上也读得清
        if button.name.SetShadowColor then
            button.name:SetShadowColor(0, 0, 0, 1)
            button.name:SetShadowOffset(1, -1)
        end
        button.name:SetWordWrap(false)
    end
    Widget:SetFont(button.name, NameBaseSize(small), "pixel")
    -- 基础字号留在按钮上：名字缩字（FitText）要"从这一档往下缩"，绝不能拿缩过的当 base。
    button.nameSize = NameBaseSize(small)
    -- 上面那记 SetFont 把名字框的字号打回基准档，FitName 的缩档结果随之失效：清掉排版判据，
    -- 否则下一次 FitName 认为"什么都没变"就整段跳过，长名字会以基准字号溢出而不是缩字号
    -- （Nameplates 的 Layout 里是同款失效处理）。
    button.fitNameText, button.fitNameLimit, button.fitNameSize, button.fitNameBox = nil, nil, nil, nil
    -- 窄版（团队框 48px）放不下"3 字名 + 百分比"：血量文字让位，姓名优先。
    -- 小队框（≥100px）保持原来的右侧血量数字。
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
        if fs.SetShadowColor then
            fs:SetShadowColor(0, 0, 0, 1)
            fs:SetShadowOffset(1, -1)
        end
        button.healthText = fs
    end
    Widget:SetFont(button.healthText, small and 9 or 10, "pixel")
    button.healthText:ClearAllPoints()
    button.healthText:SetPoint("RIGHT", button, "RIGHT", -(BORDER + 3), 0)
    button.healthTextMode = small and "none" or (cfg.healthText or "none")
end

--- 职责图标（原 271-278 行）。
local function StyleRoleIcon(button, small)
    -- 职责图标：三张灰阶自绘图，形状说明职责，颜色说明队长 / 助理（Color:RoleTint）。
    -- 压在右上角、探出 1px 进缝里，不占名字的行宽。
    if not button.role then
        button.role = button.overlay:CreateTexture(nil, "OVERLAY")
        button.role:SetTexture(Media:Texture("monet_role_dps"))
        button.role:SetSize(small and 8 or 9, small and 8 or 9)
        button.role:SetPoint("TOPRIGHT", button, "TOPRIGHT", 1, 1)
    end
end

--- 队长王冠（2026-11-14 接上 `monet_role_leader`）。
---
--- 原来队长的信号只有**颜色**：`Color:RoleTint` 把队长 / 助理 / 指挥统统染成 highlight 档，
--- 三个身份挤在同一个"亮色"里，形状上完全看不出"这是队长"。这里给**队长本人**补一枚王冠，
--- 贴在职责图标左边 —— 助理与指挥不戴（那两个是"职务"，队长才是"身份"）。
--- 尺寸比职责图标小一档（7 / 8px）：名字盒右边只留了 10–12px，王冠再大一点就压到名字尾巴。
local function StyleLeaderIcon(button, small)
    if not button.leader then
        button.leader = button.overlay:CreateTexture(nil, "OVERLAY")
        button.leader:SetTexture(Media:Texture("monet_role_leader"))
        button.leader:SetSize(small and 7 or 8, small and 7 or 8)
        button.leader:SetPoint("RIGHT", button.role, "LEFT", -1, 0)
        button.leader:Hide()
    end
end

--- 建（或重贴）一个单位按钮的外观。可重复调用：只改尺寸和锚点，不重建 region。
--- 本函数只做"顺序 + 组合"，各段实现在上面五个 helper 里。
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
    -- 选中目标边框：四条边常驻、平时 alpha 0，成为当前目标时才点亮（SyncSelection）。
    -- **必须显式初始化 alpha**：BuildEdges 建出来的贴图默认是白色 alpha 1，不主动压掉的话
    -- 每格都像"被选中"（2026-10-25 实机：队伍框开局满屏高亮）。
    EnsureSelectBorder(button)
    SizeSelectBorder(button)
    SetSelected(button, button.selected == true)

    -- 血条 / 能量 / 覆盖层可能是这次重建出来的（新对象 alpha=1）：作废"上次写过的距离档位"，
    -- 否则 SetContentAlpha 会以为已经是 0.45 而跳过，远处的人就永远不淡。
    GetFFD(button).contentAlpha = nil

    -- Clique / 点击施法类插件认这张表；没装也没有副作用。
    -- 走 _G 拿：这个全局在本客户端根本没有，直接写全局名会被静态检查当成"用了一个不存在的全局"。
    local clickcast = _G.ClickCastFrames
    if type(clickcast) == "table" then
        clickcast[button] = true
    end
end

--- 内容整体变淡（距离太远）。受保护的按钮不能 SetAlpha，改它里面的 region。
---
--- **档位没变就不写**：距离扫描每 0.25 秒跑一次，40 人团每拍要给每个可见按钮的 3 个 region
--- 各写一次，而绝大多数时候档位完全一样（≈480 次/秒值相同的 `SetAlpha`）。上次写进去的档位
--- 记在旁表上（AGENTS：不往框体写字段）。`StyleButton` 会清掉它 —— 条可能被重建成新对象，
--- 新对象 alpha 是 1，旁表还留着 0.45 就会让远处的人永远不淡。
local function SetContentAlpha(button, alpha)
    if GetFFD(button).contentAlpha == alpha then return end
    GetFFD(button).contentAlpha = alpha
    if button.health then button.health:SetAlpha(alpha) end
    if button.power then button.power:SetAlpha(alpha) end
    -- 文字与职责图标都收在覆盖层里，淡一次全淡；预估 / 吸收盾是血条的子框，随血条淡
    if button.overlay then button.overlay:SetAlpha(alpha) end
end

-- ============================================================================
-- 状态刷新
-- ============================================================================

local function UnitClassColor(unit)
    local ok, class = pcall(UnitClassBase, unit)
    -- UnitClassBase 被标了 SecretWhenUnitIdentityRestricted：受限时返回机密串，
    -- 而机密串的 type() 照样是 "string"，直接喂给 ClassColor 会在里面的比较/索引上炸。
    -- 先判 issecretvalue 再用（UnitFrames.lua:466 是同一套写法）。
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

--- 名字缩字：占按钮宽最多 70%，超了缩字号、绝不裁字（Widget:FitText 单一入口）。
-- FitText 内部会把 maxWidth 钳到名字框自己的宽度（StyleTexts 里 SetSize 时已给
-- 血量文字留位），所以这里只传 70% 限额。
local function FitName(button, text)
    if not button.name then return end
    text = text or ""
    local limit = (button:GetWidth() or 72) * 0.70
    local size = button.nameSize or 9
    local box = button.nameBoxW
    -- 排版判据全等就整段跳过：FitText 里是 SetFont + SetText + GetStringWidth，外加最坏
    -- 12 档的"缩一号再量一次"循环。UpdateState 挂在 UNIT_HEALTH 上（一次团队掉血 =
    -- 每个按钮一发），而显示名跟血量无关 —— 以前每发都重排一次名字。
    -- **机密值不能进 `==`**（secret-compare 会被拦）：名字或宽度读成机密就不参与判据，
    -- 照原样重跑 FitText（它内部对机密文本走"不测不缩"分支）。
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

    -- Energy is the identity signal in a party frame: colour it by class so a
    -- warrior's rage / rogue's energy / priest's mana read apart at a glance.
    -- (Health deliberately does not use class colour -- see UpdateState.)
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

    -- 同案（2026-10-25 战斗名字）：战斗窗口 UnitName 返回机密串 —— 读到机密就不覆盖
    -- 缓存（保持上一轮明文），绝不让 DisplayName 的 string.find 碰机密值。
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

    -- 队长王冠：`UnitIsGroupLeader` 在受限上下文里可能回**机密布尔**，
    -- 真值测试会被客户端拦成 UNKNOWN() ⇒ 一律走 Secrets.Bool（值级前置）。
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

--- 存活 / 离线 / 主题色：一条事件（UNIT_HEALTH、UNIT_FLAGS、UNIT_CONNECTION）就能全刷。
local function UpdateState(button)
    local unit = button.unit
    if not unit or not UnitExists(unit) then return end

    -- 机密布尔值级前置（同 UpdateRange 2026-10-25 修：issecretvalue 不触发客户端拦截，
    -- 真值测试才触发；机密时落回与 Bool 被拦后默认**逐位一致**的分支）。进战斗的一次
    -- 全池刷新会把这组测试放大成每次 ×4 的拦截波（UpdateState + UpdateHealthText ± 2）。
    -- 每个 API **只调一次**再复用：原来 IsSecret 一遍、Bool 又一遍，同一次刷新里
    -- UnitIsDeadOrGhost / UnitIsConnected 各跑两次（45 个按钮 = 多 90 次单位查询，
    -- 受限窗口里还多一倍被拦的机会）。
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

    if dead or offline then
        button.health:SetStatusBarColor(0.35, 0.35, 0.35)
    else
        -- 配色案（2026-10-25）：小队/团队血条 = monetcolor.edge 的 RGB 反相，
        -- 和玩家/目标的目标同款。职业辨认继续只集中在能量条（UpdatePower）。
        -- 亮度吃 Color 的四级阶梯（fill 档），不自己算反相后的原始值。
        local r, g, b = Color:GetSurface("fill")
        button.health:SetStatusBarColor(r, g, b)
    end

    -- 空槽 = 暗色织纹底（同 UnitFrames 的暗织纹；BarWeave 发丝线叠在其上，:187）。
    -- 原来是 danger 红空槽——那套留给目标框，队伍这边不再用红色暗示"掉血"。
    local lr, lg, lb = Color:GetSurface("lost")
    button.lost:SetVertexColor(lr, lg, lb, 1)
end

-- 血量文字（Pawprint modules/Frames.lua:349-399 的纪律）：
-- plain 值自己算；秘密值不做算术，要么交给客户端的百分比曲线，要么原样喂给
-- SetText / SetFormattedText（C 侧格式化秘密值），写不进去就留空。
local function ShortNum(value)
    if value == nil then return "" end
    if not Secrets.IsSecret(value) then
        local breakUp = _G.BreakUpLargeNumbers
        if breakUp then
            local ok, text = pcall(breakUp, value)
            if ok and text then return text end
        end
        return tostring(value)
    end
    local breakUp = _G.BreakUpLargeNumbers
    if breakUp then
        local ok, text = pcall(breakUp, value)
        if ok then return text end
    end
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

-- 治疗预估 / 吸收盾（Pawprint modules/Frames.lua:447-455 的纪律）：
-- 返回值可以是秘密值 —— 不做比较、不做算术，原样进 SetValue；minmax 的上限同理。
-- 开关关掉 / 单位不存在时写 0，不写 Show/Hide（见 StyleButton 的常驻注释）。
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

    -- 对机密值做布尔测试会被客户端拦下（2026-10-25 13:37 细档实锤：UNKNOWN() 日志族
    -- 99% 的发源就是下面这两行，~5 条/秒持续）。issecretvalue 的**值级判定不触发拦**，
    -- 真值测试才触发 —— 所以先值级判，机密时直接落回"未知"语义（known=nil / near=true，
    -- 与 Bool 被拦后的回退默认**逐位一致**），非机密才做真值测试。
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
end

-- ============================================================================
-- 单位映射
-- ============================================================================

local function MapButtons()
    byUnit = {}

    local function add(list)
        if not list then return end
        for i = 1, #list do
            local button = list[i]
            local unit = button:GetAttribute("unit")
            -- 安全头在受限期可能返回机密 unit：先做值级守卫，再写字段/当表键。
            -- 本次读不到就整颗跳过，保留按钮上次的普通 unit，不把机密值带进任何分支。
            if type(unit) == "string" and Secrets.CanRead(unit) and not Secrets.IsSecret(unit) then
                button.unit = unit
                byUnit[unit] = button
            end
        end
    end

    if party then add(party.buttons) end
    if raid then add(raid.buttons) end
end

--- 谁是当前目标：按钮的 unit 和目标同一个单位就点亮它的边框。
-- 只在上一个/当前选中的按钮变化时才写顶点色 —— 切目标很频繁，但真正变的通常只有两个按钮。
local selectedButton

local function SyncSelection()
    local target

    -- 只看显示着的按钮：团队里小队的那些按钮还在 byUnit 里（unit 已被安全头清空，这里再兜一层）
    -- IsShown 在受限环境下也可能返回机密值，统一过 Secrets.Bool（读不出来按"没显示"）。
    for unit, button in pairs(byUnit) do
        if Secrets.Bool(button:IsShown(), false) then
            -- UnitIsUnit 在受限时返回**机密布尔**（秘密标注 SecretWhenUnitComparisonRestricted，
            -- AGENTS 实机判例）：先值级判，机密就当作"不是"跳过（= Bool 被拦后的 nil 回退分支）。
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
        UpdateState(button)
        UpdateHealthText(button)
        UpdateIncoming(button)
        UpdateAbsorb(button)
    elseif kind == "power" then
        UpdatePower(button)
    elseif kind == "heal" then
        UpdateIncoming(button)
    elseif kind == "absorb" then
        UpdateAbsorb(button)
    elseif kind == "name" then
        UpdateName(button)
        UpdateState(button)
        UpdateHealthText(button)
    else
        UpdateState(button)
        UpdateHealthText(button)
    end
end

-- ============================================================================
-- 安全头
-- ============================================================================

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

local function CreateHeader(name, parent, cfg, count)
    local ok, header = pcall(CreateFrame, "Frame", name, parent, "SecureGroupHeaderTemplate")
    if not ok or not header then return nil end

    local buttons = {}

    -- CallMethod 会把 header 作为 self 传入，所以回调签名必须是 (self, buttonName)；
    -- 少了 self 的话 buttonName 拿到的是 header 本身，_G[header] 恒为 nil，StyleButton 永不执行。
    header.initialConfigFunction = function(self, buttonName)
        local button = _G[buttonName]
        if not button then return end

        StyleButton(button, cfg, (cfg.width or 72) < 100)
        button.nameCap = NameCap(cfg)

        -- 单位提示：initialConfigFunction 每颗按钮只在出生时跑一次，挂这里天然幂等；
        -- StyleButton 会被 Restyle* 反复调用，所以标记也留着，防将来有人把绑定挪过去。
        -- 绝不 SetScript / Widget:UnitTooltip —— 那会污染安全按钮（见 TipEnter 上方注释）。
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
-- 注意：安全头算要建几个按钮的公式是 unitCount - (startingIndex - 1)（SecureGroupHeaders.lua:144），
-- startingIndex 给 1 - count 时，如果预创建那一刻队伍里已经有人（比如在队伍里 /reload），
-- 会多建几个。多出来的按钮一直是隐藏且 unit=nil 的，MapButtons 会跳过，不会画错人。
local function Precreate(header, count)
    header:SetAttribute("startingIndex", 1 - count)
    header:Show()
    header:SetAttribute("startingIndex", 1)
end

--- 受限窗口里名册变过之后的补配：让安全头**重跑一遍** configureChildren。
--- **战斗中进组的白框就是这条缺口的症状**：头在隐藏时收到 GROUP_ROSTER_UPDATE 会跳过更新
--- （SecureGroupHeaders.lua:61 只认 IsVisible），驱动把它点亮时那拍还在受限窗口里 ——
--- configureChildren 对受保护按钮写 `unit` 属性 / SetPoint / Show 全部**静默拒绝**，按钮停在
--- "隐藏 / unit=nil / 空白"；而名册事件此后不再来，我们的错峰补刷（0.05/0.3/1.0s）也全落在
--- 受限窗口里，白框就挂到 reload。
--- 这里不 Show 头（显隐归 state driver），只翻一遍 startingIndex —— 属性变化会触发
--- OnAttributeChanged → SecureGroupHeader_Update（头可见时），解禁后那一拍写入是允许的。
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

-- ============================================================================
-- 暴雪自己的框体
-- ============================================================================

local parked = setmetatable({}, { __mode = "k" })

--- 受保护写入门槛：Combat / Encounter / ChallengeMode / PvPMatch / Chat 延迟，Map 按 1.60.1 实测放行。
local function Restricted()
    if type(ns.CanRunProtectedWork) == "function" then return not ns:CanRunProtectedWork() end
    if type(ns.IsRestricted) == "function" then return ns.IsRestricted() end
    return InCombat()
end

--- Park 的第二段（关鼠标 + 移出屏幕）。这两步在受限窗口里会被无声拒绝，而 `parked`
--- 一旦置位就**再没有人来补** —— 症状是"战斗里 /reload 之后，团队的 backdrop / 选中描边
--- 带着 alpha 0 的根框留在屏幕中间"。所以战斗里只做 alpha（不受保护），几何记进弱键账，
--- 脱战后由 `ns:AfterCombat` 与静音 ticker 各补一次（两边都幂等）。
local geometryPending = setmetatable({}, { __mode = "k" })

local function ParkGeometry(frame)
    if not frame then return end
    if type(frame.ClearAllPoints) == "function" then pcall(frame.ClearAllPoints, frame) end
    if type(frame.SetPoint) == "function" then
        pcall(frame.SetPoint, frame, "TOPLEFT", "UIParent", "BOTTOMRIGHT", 1, -1)
    end
    if type(frame.EnableMouse) == "function" then pcall(frame.EnableMouse, frame, false) end
    if frame.EnableMouseMotion then pcall(frame.EnableMouseMotion, frame, false) end
    geometryPending[frame] = nil
end

--- 补做所有"只做了 alpha"的 Park。返回 false = 还在受限窗口里，留队重试。
local function FlushParkGeometry()
    if Restricted() then return false end
    for frame in pairs(geometryPending) do ParkGeometry(frame) end
    return true
end

--- 藏掉暴雪的团队/小队框。
--- **不写字段、不挂 OnShow 钩子、也不 Hide()**：
---   * 写字段 / HookScript 会把框标脏；
---   * `Hide()` 同样会被算成"插件动过这个受保护框"，之后它自己的
---     `CompactUnitFrame_UpdateHealthColor` 比较机密颜色分量就会抛
---     "attempt to compare local 'oldR' (a secret number value, while execution tainted by 'MonetUI')"。
--- 所以只做 **alpha 0 + 关鼠标**（和 MainActionBar 同一套，那一套实测是干净的），
--- 框体本身保持在显示状态，它的更新逻辑照常跑，不会进"受保护被拒"的分支。
local function Park(frame)
    if not frame or parked[frame] then return end
    parked[frame] = true
    -- 1. alpha 0（保持"仍在显示"的语义，不与自身 Show 拉锯）。alpha 不受保护，
    --    受限窗口里也写得动 —— 视觉上先藏住是最要紧的一步。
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

--- 放开一个框。`Show` 是受保护项：受限窗口里被拒之后 `parked` 已经清掉，也没人会再补，
--- 所以同样排进 `ns:AfterCombat`。alpha 不受保护，当场恢复。
local showPending = setmetatable({}, { __mode = "k" })

local function FlushShowPending()
    if Restricted() then return false end
    for frame in pairs(showPending) do
        showPending[frame] = nil
        pcall(frame.Show, frame)
        -- 归还时要把子框鼠标也开回来（刚才受限窗口里 MuteTree 整段跳过了）。
        MuteChildren(frame, true)
    end
    return true
end

local function Unpark(frame)
    if not frame or not parked[frame] then return end
    parked[frame] = nil
    geometryPending[frame] = nil   -- 还回去了就别再把它搬出屏幕
    pcall(frame.SetAlpha, frame, 1)
    if Restricted() then
        showPending[frame] = true
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("groups-show", FlushShowPending)
        end
        return
    end
    pcall(frame.Show, frame)
end

--- 暴雪的小队/团队框分两组（小队 `PartyFrame` 是新式分离框，团队两组是容器 + 管理器）。
local BLIZZARD_GROUP_FRAMES = {
    party = { "CompactPartyFrame", "PartyFrame" },
    raid  = { "CompactRaidFrameContainer", "CompactRaidFrameManager" },
}

--- 饿事件：框体不再收到 GROUP_ROSTER_UPDATE / UNIT_*，因此不会被再次拉起或刷新。
--- 这是 NDui 的做法，也是三家里唯一不动受保护几何/层级就能"关掉"的路径。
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

--- alpha 0 的成员框仍然占着鼠标:点空地会被当成点单位(选目标/施法)。
--- `EnableMouse` 不受保护、也不写字段,所以只关鼠标是最便宜的修法。
---
--- 层级比看上去深:团队是 容器 → `CompactRaidGroupN` → `CompactRaidGroupNMemberM`,
--- 小队还另有独立全局 `PartyMemberFrameN` / `CompactPartyFrameMemberN`(不一定是容器的子框)。
--- 所以这里**递归**关(深度 4 足够覆盖上述三代),外加显式名单兜底;
--- 成员框是 LoD/进组后才建的,所以 Repark 每次都会重扫(幂等,几十个框的 pcall,可忽略)。
local EXTRA_PARTY_MEMBERS = {}
for i = 1, 5 do
    EXTRA_PARTY_MEMBERS[#EXTRA_PARTY_MEMBERS + 1] = "PartyMemberFrame" .. i
    EXTRA_PARTY_MEMBERS[#EXTRA_PARTY_MEMBERS + 1] = "CompactPartyFrameMember" .. i
end

local function MuteOne(frame, enable)
    if not frame then return end
    -- 受限窗口里**不能**对受保护的成员框 EnableMouse / EnableMouseMotion —— 会被客户端拦成
    -- ADDON_ACTION_BLOCKED（实机 ×984，每秒一条，来自压制 ticker）。战斗里只靠 AlphaTree 的
    -- alpha 0 + 移出屏幕挡视觉；鼠标在脱战后由 1s ticker 补关（那时不受保护）。
    if Restricted() then return end
    if type(frame.EnableMouse) == "function" then pcall(frame.EnableMouse, frame, enable) end
    if type(frame.EnableMouseMotion) == "function" then pcall(frame.EnableMouseMotion, frame, enable) end
end

--- `GetChildren` 返回的是**多返回值**，不是表：老的 `pcall(frame.GetChildren, frame)` 只接到
--- 第一个子框（一个帧对象），随后 `type(kids) ~= "table"` 直接 return —— 递归**从来没发生过**，
--- 归零 alpha 与关鼠标都只作用在根框上（BossFrames 同款 bug，`c2b6b2b` 已修）。
local function ChildrenOf(frame)
    if type(frame.GetChildren) ~= "function" then return nil end
    local ok, kids = ns.Widget:ChildrenOf(frame)
    if not ok or type(kids) ~= "table" then return nil end
    return kids
end

--- 暴雪的紧凑框对很多子件设了 `SetIgnoreParentAlpha(true)`，
--- 所以根框 `SetAlpha(0)` 挡不住它们露出来（空心描边）。
--- 必须逐件归零；归还时统一拉回 1（简单、安全、幂等）。
---
--- **战斗中整段跳过**：这些子件全是受保护框，`SetAlpha` 在战斗里同样会被拦成
--- ADDON_ACTION_BLOCKED；而根框的 alpha 已由 `Park()` 压好，剩下的等脱战后由
--- `StartMuteTicker` 的脏标记补做（PLAYER_REGEN_ENABLED → MarkMuteDirty）。
local AlphaWalk
AlphaWalk = function(frame, alpha, depth)
    if not frame then return end
    if type(frame.SetAlpha) == "function" then pcall(frame.SetAlpha, frame, alpha) end
    -- **贴图 / 字体串也要压**（2026-11-26 判例：点小队成员后"原始队伍位置"冒出一个空心金框）。
    -- 暴雪的选中高亮是**region**（`selectionHighlight` 一类贴图），它们带 SetIgnoreParentAlpha，
    -- 因此父框 alpha 0 完全挡不住它；以前这里只走 GetChildren()，region 一层从来没被归零，
    -- 于是小队框被我们压掉之后，选中时仍会把那条描边画在它自己的原位。
    -- 归零 region 的 alpha 与关鼠标同性质（写的是我们自己的框吗？不是 —— 但这里是"压着不让看"，
    -- 与 AlphaTree 一样只在非受限窗口做，受保护框战斗中写不进去也不强写）。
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

--- 同理：战斗里 `EnableMouse` 对受保护框一律被拒（MuteOne 自己也会早退），
--- 整棵扫下来只剩几百次白 pcall，所以入口直接跳过。
local function MuteTree(frame, enable, depth)
    if not frame or Restricted() then return end
    MuteWalk(frame, enable, depth or 0)
end

local function MuteChildren(frame, enable)
    MuteTree(frame, enable, 0)
    if not enable then return end
    -- 归还时把独立全局成员框一起放开
    for _, name in ipairs(EXTRA_PARTY_MEMBERS) do MuteOne(_G[name], true) end
end

local function ParkGroup(frame)
    Park(frame)            -- alpha 0 + 关鼠标（与 MainActionBar 同一套，不写字段、不 Hide）
    Starve(frame)          -- 饿事件：不再被暴雪自己拉起
    AlphaTree(frame, 0)    -- 递归归零 alpha（绕过 IgnoreParentAlpha 漏网）
    MuteTree(frame, false) -- 整棵子树关鼠标（成员按钮在第三层）
    if frame == _G.CompactPartyFrame or frame == _G.PartyFrame then
        -- 小队的独立成员框不一定是容器的子框
        for _, name in ipairs(EXTRA_PARTY_MEMBERS) do
            MuteOne(_G[name], false)
            AlphaTree(_G[name], 0)
        end
    end
end

local function UnparkGroup(frame)
    if not frame then return end
    Unstarve(frame)
    AlphaTree(frame, 1)    -- 归还：全树拉回 alpha 1
    MuteChildren(frame, true)
    Unpark(frame)
    -- 独立成员框也恢复
    for _, name in ipairs(EXTRA_PARTY_MEMBERS) do
        MuteOne(_G[name], true)
        AlphaTree(_G[name], 1)
    end
end

--- 藏掉暴雪的团队/小队框（`groupFrames.hideBlizzard`）。
---
--- **不 Hide()、不 SetParent、不挂 OnShow、不写字段**：
---   * Hide()/SetParent 会被算成"插件动过这个受保护框"，退出编辑模式时
---     `CompactUnitFrame_UpdateHealthColor` 比较机密颜色分量就会抛
---     "attempt to compare local 'oldR' (a secret number value, while execution tainted by 'MonetUI')"；
---   * 所以只做 **饿事件 + alpha 0 + 关鼠标**：框体仍算"显示"，它自己的更新逻辑照常跑，
---     不写任何属性、不换父，语义上最接近"玩家把它调成透明"。
---
--- 本仓 2026-10 的旧记录里，对 `CompactPartyFrame` 直接 SetAlpha 也复现过上面那条 oldR。
--- 这一版按新方案重试（先饿事件、只有 alpha/鼠标两项）；若退出编辑模式再报，
--- 把 `groupFrames.hideBlizzard` 关掉即可退回到"完全放手"，不需要改代码。
local function SetBlizzardHidden(cfg, partyActive, raidActive)
    local hide = not (cfg and cfg.hideBlizzard == false)
    local groups = BLIZZARD_GROUP_FRAMES

    if not hide then
        for _, name in ipairs(groups.party) do UnparkGroup(_G[name]) end
        for _, name in ipairs(groups.raid)  do UnparkGroup(_G[name]) end
        return
    end

    for _, name in ipairs(groups.party) do
        if partyActive then ParkGroup(_G[name]) else UnparkGroup(_G[name]) end
    end
    for _, name in ipairs(groups.raid) do
        if raidActive then ParkGroup(_G[name]) else UnparkGroup(_G[name]) end
    end
end

--- 子框鼠标 ticker 的**脏标记**（前置声明：ReparkBlizzardGroups 与事件回调都要用它）。
--- 含义="可能长出了新子框 / 刚从战斗里出来 / 压制状态刚变过"，下一次 tick 才值得整树重扫。
local muteDirty = true
local function MarkMuteDirty()
    muteDirty = true
end

--- LoD 补做：`Blizzard_CompactRaidFrames` 可能在登录之后才加载，而且加载时会把框换成新对象
--- （"藏一次 + 盯 OnShow"永远漏），所以三个时机各补一次。
--- Park/Starve 都是幂等的（弱键旁表守卫），重复调用只是两次查表。
local function ReparkBlizzardGroups()
    local cfg = Config()
    if not cfg then return end
    local partyCfg, raidCfg = cfg.party, cfg.raid
    if not partyCfg or not raidCfg then return end
    if type(ns.IsModuleEnabled) == "function" and ns:IsModuleEnabled("GroupFrames") == false then
        return
    end
    SetBlizzardHidden(cfg,
        party ~= nil and partyCfg.enabled ~= false,
        raid ~= nil and raidCfg.enabled ~= false)
    MarkMuteDirty()   -- 刚重扫过一遍整树；LoD/换区后再让 ticker 补一次 LoD 后建的子件
end

--- 受限窗口（战斗为主）里名册变过 → 解禁后补配。
--- **战斗中进组的白框**：头隐藏时收到 GROUP_ROSTER_UPDATE 会跳过更新
--- （SecureGroupHeaders.lua:61 只认 IsVisible），驱动点亮头的那一拍还在受限窗口里，
--- configureChildren 对受保护按钮写 `unit` / SetPoint / Show 全被静默拒绝；此后名册事件
--- 不再来，错峰补刷（rosterChanged 的 0.05/0.3/1.0s）也全落在受限窗口里 —— 白框挂到 reload。
--- 解禁钩子（PLAYER_REGEN_ENABLED / MONETUI_RESTRICTION_CHANGED）跑时**必须再进新 tick**：
--- 脱战派发当拍原始标志仍是旧值 `true`，当场判 Restricted() 会把自己又排回队列
--- （AGENTS 判例：要脱两次战才生效）。C_Timer.After(0) 之后标志已翻，判一次才算数。
local rosterDirty = false
local function ResyncAfterRestriction()
    if not rosterDirty then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end
    C_Timer.After(0, function()
        if Restricted() then return end      -- 仍在别的受限窗口（Map/Chat…）：留脏，等下一次解禁
        rosterDirty = false
        ReconfigureHeader(party and party.header, PARTY_UNITS)
        if raid then
            for group = 1, RAID_GROUPS do
                ReconfigureHeader(raid.headers and raid.headers[group], RAID_PER_GROUP)
            end
        end
        M:RefreshAll()
        ReparkBlizzardGroups()
    end)
end

--- 战斗中进组时打一句**一次性**提示：延迟不是坏了，是客户端禁止在受限窗口里
--- 配置受保护的队伍按钮（见上 ResyncAfterRestriction 注释），脱战瞬间自动填充 ——
--- 不提示的话"进组后框是白的"看起来就像报障（2026-11-12 作者实测后第一反应即是如此）。
--- 一次会话只提一次，不刷屏（AGENTS：警告一次性 print）。
local restrictedRosterNotified = false
local function NotifyRestrictedRoster()
    if restrictedRosterNotified then return end
    restrictedRosterNotified = true
    if type(ns.Print) == "function" then
        ns:Print("战斗中进组：队伍框将在脱战后自动填充（客户端禁止战斗中配置受保护按钮）。")
    end
end

-- ============================================================================
-- 子框鼠标循环静音（补 LoD 漏网）
-- ============================================================================
--- 子框（StatusIcon、Pet 等）是 LoD 后建的，`MuteTree` 跑一次抓不全，所以要有一个
--- 兜底循环。但**不能每秒无条件整树重扫**：递归修好之后，一次重扫 = 几十个框 ×
--- `SetAlpha` / `EnableMouse` / `GetChildren` 的 pcall，每秒数百次；其中受保护框的
--- 写操作还会一条条写进拦截日志（实机 ×984 就是这类"看起来无害的循环"刷出来的）。
---
--- 两档门控：
---   * `muteDirty` —— 事件置脏（Repark / 换区 / LoD 加载 / 脱战 / 进出组），只在脏时扫；
---   * 每 `MUTE_SLOW` 秒兜底扫一次，防"没人置脏但子件是后来才建的"这种漏网。
local MUTE_SLOW = 5
local muteTicker

local function StopMuteTicker()
    if muteTicker then ns.Scheduler:Unregister(muteTicker); muteTicker = nil end
end

local MUTE_ROOTS = { "CompactPartyFrame", "PartyFrame",
                     "CompactRaidFrameContainer", "CompactRaidFrameManager" }

local function StartMuteTicker()
    StopMuteTicker()
    if type(ns.Scheduler) ~= "table" or type(ns.Scheduler.Every) ~= "function" then return end
    local slow = 0
    muteTicker = ns.Scheduler:Every(1000, function()
        slow = slow + 1
        if not muteDirty and slow < MUTE_SLOW then return end
        -- 受限窗口里 SetAlpha / EnableMouse 都会被拒（受保护框），扫了也是白扫 + 刷日志。
        -- 脏标记留着，脱战后那一拍会立刻补做。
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
        -- 小队的独立成员框不一定是容器的子框，整树扫不到，单独补一遍
        -- （战斗中跳过的那一次也在这里补齐）。
        local partyRoot = _G.CompactPartyFrame or _G.PartyFrame
        if partyRoot and parked[partyRoot] then
            for _, name in ipairs(EXTRA_PARTY_MEMBERS) do
                local m = _G[name]
                if m then
                    MuteOne(m, false)
                    AlphaTree(m, 0)
                end
            end
        end
    end, "团队框:暴雪压制轮询")
end

local function StylePartyHeader(header, cfg)
    header:SetAttribute("showParty", true)
    header:SetAttribute("showRaid", false)
    header:SetAttribute("showPlayer", cfg.showPlayer ~= false)
    header:SetAttribute("yOffset", -(cfg.spacing or 2))
    -- 头自己的宽高由安全头按按钮尺寸算（SecureGroupHeaders.lua:251），这里不要抢着设。
end

local function StyleRaidHeader(header, cfg)
    header:SetAttribute("showRaid", true)
    header:SetAttribute("showParty", false)
    header:SetAttribute("showPlayer", true)
    header:SetAttribute("point", "TOP")
    header:SetAttribute("xOffset", 0)
    header:SetAttribute("yOffset", -(cfg.spacing or 2))
    header:SetAttribute("unitsPerColumn", RAID_PER_GROUP)
    header:SetAttribute("maxColumns", 1)
    header:SetAttribute("sortMethod", "NAME")
    -- 宽高由安全头自己按按钮尺寸算（SecureGroupHeaders.lua:251），这里不设。
end

local function BuildParty(cfg)
    local anchor = CreateFrame("Frame", "MonetPartyAnchor", UIParent)
    anchor:SetSize(cfg.width, PartyHeight(cfg))

    local header, buttons = CreateHeader("MonetPartyHeader", anchor, cfg, PARTY_UNITS)
    if not header then
        anchor:Hide()
        return nil
    end

    StylePartyHeader(header, cfg)
    header:SetPoint("TOPLEFT", anchor, "TOPLEFT", 0, 0)
    Precreate(header, PARTY_UNITS)

    party = { anchor = anchor, header = header, buttons = buttons }
    SyncHeaderShown(header, "party")
    return party
end

local function BuildRaid(cfg)
    local anchor = CreateFrame("Frame", "MonetRaidAnchor", UIParent)
    anchor:SetSize(RaidWidth(cfg), RaidHeight(cfg))

    local result = { anchor = anchor, headers = {}, buttons = {} }

    for group = 1, RAID_GROUPS do
        local header, buttons = CreateHeader("MonetRaidGroup" .. group, anchor, cfg, RAID_PER_GROUP)
        if not header then
            anchor:Hide()
            return nil
        end

        StyleRaidHeader(header, cfg)
        header:SetAttribute("groupFilter", tostring(group))
        header:ClearAllPoints()
        -- 组自右向左铺（方向照 Andromeda RaidDirections 的 DOWN_LEFT）：第 1 组贴满块的右缘，
        -- 之后每组把 TOPRIGHT 往左让一个「宽 + 组间距」。每人向下的方向由 StyleRaidHeader 的
        -- point=TOP / yOffset=-spacing 决定。
        header:SetPoint("TOPRIGHT", anchor, "TOPRIGHT", -(group - 1) * (cfg.width + (cfg.groupGap or 8)), 0)

        Precreate(header, RAID_PER_GROUP)

        result.headers[group] = header
        for i = 1, #buttons do result.buttons[#result.buttons + 1] = buttons[i] end
    end

    raid = result
    for group = 1, RAID_GROUPS do SyncHeaderShown(result.headers[group], "raid") end
    return raid
end

--- 尺寸 / 间距变了：脱战重贴所有按钮和头的属性（按钮是受保护的，改属性只能脱战）。
local function RestyleParty(cfg)
    if not party then return end
    party.anchor:SetSize(cfg.width, PartyHeight(cfg))

    local header = party.header
    StylePartyHeader(header, cfg)

    for i = 1, #party.buttons do
        local button = party.buttons[i]
        StyleButton(button, cfg, cfg.width < 100)
        button.nameCap = NameCap(cfg)
    end
end

local function RestyleRaid(cfg)
    if not raid then return end
    raid.anchor:SetSize(RaidWidth(cfg), RaidHeight(cfg))

    for group = 1, RAID_GROUPS do
        local header = raid.headers[group]
        if header then
            StyleRaidHeader(header, cfg)
            header:ClearAllPoints()
            -- 与 BuildRaid 同一口径：组自右向左铺（TOPRIGHT 锚点族，x 取负）。
            header:SetPoint("TOPRIGHT", raid.anchor, "TOPRIGHT",
                -(group - 1) * (cfg.width + (cfg.groupGap or 8)), 0)
        end
    end

    for i = 1, #raid.buttons do
        local button = raid.buttons[i]
        StyleButton(button, cfg, cfg.width < 100)
        button.nameCap = NameCap(cfg)
    end
end

-- ============================================================================
-- 距离扫描
-- ============================================================================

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

-- ============================================================================
-- 模块接口
-- ============================================================================

-- 排队补做时以模块开关的当前状态为准（排队期间可能被停用，别把已经关掉的框又建回来）
local function DesiredState()
    if type(ns.IsModuleEnabled) == "function"
       and ns:IsModuleEnabled("GroupFrames") == false then
        M:SetEnabled(false)
    else
        M:Apply()
    end
end

--- 把锚框的真实状态落进 SavedVariables：探针链路离线时也能从存档读回，
--- 不用玩家口述「框在哪」。只读 Frame 几何与显隐，不改任何框。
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
    --- 头下逐格计数：unit 已挂数 / 显示数（白框诊断用 —— 受限窗口里 configureChildren
    --- 被静默拒绝时，按钮就是"child 在、unit=nil、不显示"）。unit 只做 nil 测试
    --- （机密令牌对 nil 比较是安全口径），绝不进 concat。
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
    local out = {
        when    = date("%Y-%m-%d %H:%M:%S"),
        inGroup = IsInGroup() and true or false,
        inRaid  = IsInRaid() and true or false,
        panel   = { rect = rectOf(panel), shown = shownOf(panel) },
        rows    = {
            { key = "party", rect = rectOf(party and party.anchor),
              shown = shownOf(party and party.anchor),
              point = pointOf(party and party.anchor),
              headerShown = shownOf(party and party.header),
              buttons = buttonCensus(party and party.header) },
            { key = "raid", rect = rectOf(raid and raid.anchor),
              shown = shownOf(raid and raid.anchor),
              point = pointOf(raid and raid.anchor),
              headerShown = shownOf(raid and raid.headers and raid.headers[1]),
              buttons = buttonCensus(raid and raid.headers and raid.headers[1]) },
        },
    }
    db.groupReport = out
    return out
end

--- 2026-11-09 16:33 口径修正：只有团队框贴小地图，小队框回屏幕原位。
--- 8.72 曾把两者都锚到面板；若玩家跑过 `/mui groupframes minimap`，或旧默认值被落过盘，
--- 存档里会留着那组精确坐标（stored 优先于 DEFAULTS，光改默认值救不回来）。
--- 只在"位置精确等于旧默认"时改回，玩家自己拖出来的任何位置都不碰。
local function MigratePartyAnchor(cfg)
    local p = cfg and cfg.party
    local def = ns.DEFAULTS and ns.DEFAULTS.groupFrames and ns.DEFAULTS.groupFrames.party
    if not p or not def then return false end
    if p.point ~= "RIGHT" or p.relativeTo ~= "MonetUIMinimapPanel"
        or p.relativePoint ~= "LEFT" or p.x ~= -14 or p.y ~= 0 then return false end
    p.point, p.relativeTo, p.relativePoint = def.point, def.relativeTo, def.relativePoint
    p.x, p.y = def.x, def.y
    p.fallback = nil
    return true
end

--- 2026-11-28 口径修订（照 Andromeda 的方向）：团队框从**小地图右侧**挪回**左侧**、
--- 组自右向左铺。只在存档**精确等于 11-23 那版默认**（RIGHT 侧 / x=14 / 48 宽 / 组间距 6）
--- 时才迁移；玩家自己拖出来或改过宽度的位置一律不碰（项目惯例）。
local function MigrateRaidAnchor(cfg)
    local r = cfg and cfg.raid
    local def = ns.DEFAULTS and ns.DEFAULTS.groupFrames and ns.DEFAULTS.groupFrames.raid
    if not r or not def then return false end
    if r.point ~= "LEFT" or r.relativeTo ~= "MonetUIMinimapPanel"
        or r.relativePoint ~= "RIGHT" or r.x ~= 14 or r.y ~= 0
        or r.width ~= 48 or r.groupGap ~= 6 then return false end
    r.point, r.relativeTo, r.relativePoint = def.point, def.relativeTo, def.relativePoint
    r.x, r.y = def.x, def.y
    r.width, r.groupGap = def.width, def.groupGap
    if type(def.fallback) == "table" then
        local fb = {}
        for k, v in pairs(def.fallback) do fb[k] = v end
        r.fallback = fb
    else
        r.fallback = nil
    end
    return true
end

function M:Apply()
    local cfg = Config()
    if not cfg then return end

    -- 受保护的框（安全头）在受限窗口里不能建、不能改属性：排队，别硬来。
    -- 门槛用 `Restricted()`（六类），与 `ns:AfterCombat` 的"当场能做"判据同源 —— 守卫判"忙"
    -- 的窗口，排空侧一定不会同步重跑，二者不一致才会互顶成死循环。
    if Restricted() then
        ns:AfterCombat("groupframes-state", DesiredState)
        return
    end

    MigratePartyAnchor(cfg)   -- 旧存档里若烘着"小队也贴小地图"，先纠正回原位置
    MigrateRaidAnchor(cfg)    -- 旧存档里若烘着"团队贴小地图右侧"的 11-23 默认，纠正到左侧
    local partyCfg, raidCfg = cfg.party, cfg.raid
    if not partyCfg or not raidCfg then return end

    if partyCfg.enabled ~= false then
        if not party then BuildParty(partyCfg) end
        if party then
            RestyleParty(partyCfg)
            -- `[group:party]` 在团队里也成立，单靠它会让小队框压在团队框上；
            -- 先判 raid 显式 hide，再判 party show（作者 2026-11-23 要求：在团队中不显示小队）。
            SetDriver(party.header, "[group:raid] hide; [group:party] show; hide", true)
            SyncHeaderShown(party.header, "party")
            party.anchor:Show()
            Mover:Register(party.anchor, "groupParty", {
                group   = "groups",
                label   = "小队框架",
                default = partyCfg,
                store   = function() return partyCfg end,
                isVisible = function()
                    return partyCfg.enabled ~= false and (not IsInRaid()) and IsInGroup() and true or false
                end,
            })
        end
    elseif party then
        SetDriver(party.header, nil, false)
        pcall(party.header.Hide, party.header)
        party.anchor:Hide()
    end

    if raidCfg.enabled ~= false then
        if not raid then BuildRaid(raidCfg) end
        if raid then
            RestyleRaid(raidCfg)
            for group = 1, RAID_GROUPS do
                SetDriver(raid.headers[group], "[group:raid] show; hide", true)
                SyncHeaderShown(raid.headers[group], "raid")
            end
            raid.anchor:Show()
            Mover:Register(raid.anchor, "groupRaid", {
                group   = "groups",
                label   = "团队框架",
                default = raidCfg,
                store   = function() return raidCfg end,
                isVisible = function()
                    return raidCfg.enabled ~= false and IsInRaid() and true or false
                end,
            })
        end
    elseif raid then
        for group = 1, RAID_GROUPS do
            SetDriver(raid.headers[group], nil, false)
            pcall(raid.headers[group].Hide, raid.headers[group])
        end
        raid.anchor:Hide()
    end

    SetBlizzardHidden(cfg,
        party ~= nil and partyCfg.enabled ~= false,
        raid ~= nil and raidCfg.enabled ~= false)

    self:RefreshAll()
    StartTicker()
    StartMuteTicker()   -- 循环静音暴雪子框鼠标（LoD 补网）
    pcall(Report)       -- 落一份锚点账本到 MonetUIDB.groupReport，离线可查；诊断绝不能打断主流程
end

-- 名册变更后的错峰补刷（判例见下面 RegisterEvents 里的注释）：0.05 / 0.3 / 1.0 三拍。
-- 档位表提到模块级 —— 以前每次事件都新建一张 `{ 0.05, 0.3, 1.0 }` 和三个闭包。
local ROSTER_REDELAYS = { 0.05, 0.3, 1.0 }
local rosterChain = nil      -- 正在跑的错峰链；nil = 没有链

--- 排一条错峰链，**同一时刻只允许一条**。
--- 名册事件是成串来的（登录、进本、组队瞬间能连着来十几发），以前每发各排三条
--- `C_Timer.After(全量 RefreshAll)`：十几发 = 几十次"45 个按钮 × 10 项子更新"叠在一起跑，
--- 而后到的链和先到的链做的是同一件事。现在链在跑时再来事件只记一个"链尾再补一轮"，
--- 补刷的判据（"属性配好后的那一拍"）仍然落在最后一次事件之后。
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
        -- RefreshAll 抛错也必须把这条链推进到底：C_Timer 的回调没人 pcall，一抛就断在这里，
        -- 而 `rosterChain` 还指着这条死链 ⇒ 之后每发名册事件都只会被记成 `again=true`，
        -- 错峰补刷整段静默失效到 reload。原来三发独立定时器互不拖累，这是合链带来的新风险。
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
    }

    for event, kind in pairs(unitEvents) do
        EventBus:Register(event, function(_, unit)
            M:UpdateUnit(unit, kind)
        end)
    end

    -- 进组/退组时暴雪会新建（或复活）成员框，鼠标要重新关一遍。
    -- **时序竞态判例（2026-11-02 实机）**：组建瞬间本事件触发时，安全头的
    -- ConfigureChildren 还没跑（属性驱动，晚事件一帧），按钮 unit 未挂、未显示
    -- ——当场刷一遍扑空；之后队友血量/名字不再变，UNIT_* 不再来，框体一直空白
    -- 直到 reload（PLAYER_ENTERING_WORLD → RefreshAll 才补上）。错峰补刷几拍，
    -- 属性配好后的那一拍会真正填充（同一时刻只排一条链，见 ScheduleRosterRestagger）。
    local rosterChanged = function()
        -- 受限窗口里名册变更后，安全头的 configureChildren 全被静默拒绝（见
        -- ResyncAfterRestriction 注释）；记下"欠一次补配"，解禁后由解禁钩子补做。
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
    EventBus:Register("ZONE_CHANGED_NEW_AREA", function() ReparkBlizzardGroups() end)
    EventBus:Register("ADDON_LOADED", function(_, name)
        if name == "Blizzard_CompactRaidFrames" then ReparkBlizzardGroups() end
    end)
    -- 脱战：战斗里被跳过的 alpha / 鼠标压制在这里补做（受保护框战斗中写不了）。
    EventBus:Register("PLAYER_REGEN_ENABLED", function() MarkMuteDirty() end)
    -- 白框补配：受限窗口里名册变过 → 解禁后翻 startingIndex 强制安全头重跑
    -- configureChildren。PLAYER_REGEN_ENABLED 只管 Combat 这一类；MONETUI_RESTRICTION_CHANGED
    -- 是六类限制的统一换边事件（Map/Chat 一类解禁也走它），Core 统一派发。
    EventBus:Register("PLAYER_REGEN_ENABLED", ResyncAfterRestriction)
    EventBus:Register("MONETUI_RESTRICTION_CHANGED", ResyncAfterRestriction)

    -- 选中目标边框：切目标只改四条边的 alpha，战斗里也能立刻跟上。
    -- 点团队成员时暴雪会新建/点亮选中态子件（黄色描边），它们带 IgnoreParentAlpha，
    -- 原先只能等 1s/5s ticker 才被 AlphaTree 归零 —— 当场补压一遍；受限窗口里只置脏。
    EventBus:Register("PLAYER_TARGET_CHANGED", function()
        SyncSelection()
        if Restricted() then MarkMuteDirty() else ReparkBlizzardGroups() end
        -- 选中高亮是**暴雪在那一拍之后才点亮/新建**的 region（贴图），当场那一次复压可能早于它出生；
        -- 补两拍（0.05s / 0.3s）再压一次，避免"空心金框"在屏幕上留到下一个 ticker。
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
    self:RegisterEvents()
    self:Apply()
end

function M:SetEnabled(enabled)
    -- 停用要拆安全头、藏受保护框，同样是受限操作：排队。
    -- Apply / SetEnabled 两条入口想补做的是同一件事"按开关现状落地"，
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
    if party then
        SetDriver(party.header, nil, false)
        pcall(party.header.Hide, party.header)
        party.anchor:Hide()
    end
    if raid then
        for group = 1, RAID_GROUPS do
            SetDriver(raid.headers[group], nil, false)
            pcall(raid.headers[group].Hide, raid.headers[group])
        end
        raid.anchor:Hide()
    end
    SetBlizzardHidden(Config() or {}, false, false)
end

--- 首领框架（Modules/UnitFrames/BossFrames.lua）复用这里的样式件。
--- 它们原本是文件局部函数，BossFrames 的 StyleReady() 因此永远为假、一直走降级皮肤
--- （review 2026-10-29 H18）。导出后由 BossFrames 显式取用。
M.StyleButton = StyleButton
M.NameCap = NameCap
M.UpdateHealthText = UpdateHealthText
M.FrameHeight = FrameHeight

--- 位置命令（2026-11-28 口径，照 Andromeda 的方向）：`minimap` **只**把团队框贴回小地图**左侧**
--- （单位 48 宽、组自右向左铺），小队框一律不动；`defaults` 把两者都恢复默认（小队回屏幕原位、团队贴小地图左侧）。
--- 玩家拖过的位置存在存档里、优先于默认值（项目惯例：不静默改写），所以要显式跑命令才覆盖。
function M:HandleCommand(rest)
    local sub = string.lower(rest or "")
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
    if sub ~= "minimap" and sub ~= "defaults" and sub ~= "reset" then return false end

    local cfg = Config()
    local defaults = ns.DEFAULTS and ns.DEFAULTS.groupFrames
    if not cfg or not defaults then return false end

    -- `minimap` 只动团队；`defaults` 两个都回默认。Mover 的 default 与 store 是同一张表，
    -- 所以 fallback 也必须一起补齐，否则面板不可用时团队会带着左侧的 x=-14 落到屏幕外。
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

ns:Register("GroupFrames", M)
