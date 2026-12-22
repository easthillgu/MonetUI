-- Modules/Skins/Character.lua
-- The character sheet and the inspect sheet: window, side tabs and sub panels (paper doll, reputation, currency, skills, PvP) are plated; item/slot icons are never touched (SkinButtonsIn skips buttons that carry an icon).

local ADDON_NAME, ns = ...

local M     = ns.Skins
local Skin  = ns.Skin
local Widget = ns.Widget
local Media = ns.Media

-- 1.60 实测：`CharacterFrameTab1..3` 在本客户端不存在，真正的页签是 `CharacterFrameTabIndicators`
-- 容器**运行期**建的子件（点名会漏）⇒ 只点容器名，整棵子树走 deep 扫。
local CHARACTER_TAB_WIDGET = "CharacterFrameTabIndicators"

local CHARACTER_PANELS = {
    "ReputationFrame", "TokenFrame",
}

-- 装备格单独一档：`slotInfo` 给每格挂等级数字 + 冷却遮罩 + 耐久（11-27 作者点名）+ 附魔角标（12-09 批次 A2）；
-- 声望 / 货币 / 检视 / 商人一律不开。
local PAPERDOLL_PANEL = {
    panel = { bgAlpha = 0.96 }, deep = true,
    -- inventory：装备槽不写 .link/.itemID，物品键要取 GetInventoryItemLink("player", slot)（仅此一档）。
    slotInfo = { ilvl = true, cd = true, dura = true, inventory = true, enchant = true },
}

local INSPECT_TABS = { "InspectFrameTab1", "InspectFrameTab2" }

-- `InspectTalentFrame` 在本客户端不存在（天赋已折成独立系统）⇒ 只留纸娃娃 + PVP 两页。
local INSPECT_PANELS = { "InspectPaperDollFrame", "InspectPVPFrame" }

-- 子面板不剥标题/关闭：只剥自己的原美术 + 挂底衬 + 扫直接子控件（懒建件由 Dress 显示时再扫）。
local SUB_PANEL = { panel = { bgAlpha = 0.96 }, deep = true }

-- **漏斗在 `ns.Skin` 上，不在本模块 `M`**：`ns.Skins` 只导出 Panel/Dress/HookShow，`M:Need` / `M:Mark`
-- 是 nil，写成 `M:` 会抛错让 `SkinCharacter` 整条中断。肖像压方形已上收到窗口档（M:SkinWindow →
-- Skin:SquarePortrait），这里不再自己找 CharacterFramePortrait。

-- 1.60 角色窗 GetRegions()=0，装饰在子帧：走每趟都写的 FadeAtlasBackdrop(..., 0)。
local FADE_CHARACTER_ATLAS = {
    "ui%-character%-info",          -- UI-Character-Info-* 全族：General-BG / Stat-BG / ScrollLine×7 / StatTab×4
    "common%-sidetab$", "common%-sidetab%-hover", "common%-sidetab%-mask",
    "common%-framedivider",         -- 两栏之间的金色分隔线
    "common%-insideframe",          -- 统计框那圈金边
    "_ui%-frame%-innertoptile", "_ui%-frame%-toptilestreaks",
    -- 整窗 1330x1044 的 BACKGROUND 金属大底（最外圈棕金边），技能页名单已收同条；递归 8 层扫得到。
    "gamepad%-uiframemetal",
    -- 11-14 全量普查补漏的装饰族：AzeriteArmor-CharacterInfo-*（护甲边框光晕）/ GearEnchant*（附魔光环）/
    -- Nzoth 腐化紫光 / PvP 侧栏与转服记录底 —— 都是纯装饰，图标与数值不受影响。
    "azeritearmor%-characterinfo%-",
    "gearenchant",
    "nzoth%-charactersheet%-item%-glow",
    "pvpqueue%-sidebar%-honorbar%-background",
    "transfer%-log%-background",
}
local SWAP_CHARACTER_ATLAS = {
    -- 侧边钮统一 = 收藏窗的美化（Skin:Tab 下划线），选中金框由 Skin:SideTabArt 压掉 ⇒ swap 留空。
}
local TINT_CHARACTER_ATLAS = {
}

-- 1.60 实机：20 个装备槽全在，19 个带 `BorderFrame` 斜角底板（`CharacterAmmoSlot` 是裸 ItemButton）；
-- 只压子框，图标由 `Skin:IconWidget` 的方边接住。
local EQUIPMENT_SLOTS = {
    "CharacterHeadSlot", "CharacterNeckSlot", "CharacterShoulderSlot", "CharacterBackSlot",
    "CharacterChestSlot", "CharacterShirtSlot", "CharacterTabardSlot", "CharacterWristSlot",
    "CharacterHandsSlot", "CharacterWaistSlot", "CharacterLegsSlot", "CharacterFeetSlot",
    "CharacterFinger0Slot", "CharacterFinger1Slot", "CharacterTrinket0Slot", "CharacterTrinket1Slot",
    "CharacterMainHandSlot", "CharacterSecondaryHandSlot", "CharacterRangedSlot", "CharacterAmmoSlot",
}

-- 六颗侧页签（1.60 实机 54×54，SidePanelTabButtonMixin）：统一走 `Skin:SideTabArt`。
local CHARACTER_MODE_TABS = {
    "CharacterFrameModeTab1", "CharacterFrameModeTab2", "CharacterFrameModeTab3",
    "CharacterFrameModeTab4", "CharacterFrameModeTab5", "CharacterFrameModeTab6",
}

-- 纸娃娃顶部 tex:374155（ARTWORK）单独点名压 α0；FadePlainBackdrops 只收 BACKGROUND/BORDER。
-- hits（可选）：命中件记进发现期清单，之后每拍只重写这几张（见 StyleCharacterArt 的缓存段）。
local function PressCharacterTitleBand(host, d, hits)
    if not host or d > 3 then return end
    local okR, regs = pcall(function() return { host:GetRegions() } end)
    if okR and regs then
        for i = 1, #regs do
            local reg = regs[i]
            pcall(function()
                if reg:GetObjectType() ~= "Texture" then return end
                local okT, tx = pcall(reg.GetTexture, reg)
                if not (okT and tx == 374155) then return end
                local w, h = 0, 0
                pcall(function() w, h = reg:GetWidth() or 0, reg:GetHeight() or 0 end)
                if w > 300 and h > 20 and h < 60 then
                    Skin:FadeHold(reg)
                    if hits then hits[#hits + 1] = { reg = reg, kind = "fade0" } end
                end
            end)
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(host)
    if okC and kids then
        for i = 1, #kids do PressCharacterTitleBand(kids[i], d + 1, hits) end
    end
end

-- 美术趟的「发现一次、之后只重写命中件」缓存（2026-12-22）。
-- 旧写法每 1 秒重跑三趟递归（FadeAtlasBackdrop ×2 + FadePlainBackdrops，深 8 层）+ 一轮标题带递归，
-- 而它要解决的事只是"暴雪把 alpha 抬回去"。现在：发现期把命中贴图收进 artCache，
-- 之后每拍只对这几张 SetAlpha（几十次写，不遍历整棵树）。
-- 重新发现：Apply、窗口 Show、主题变更、20 秒兜底（LoD 换件 / 运行期后建的子件）。
local ART_RESCAN = 20
local artCache, artNextScan, artDirty = nil, 0, true

local function DiscoverCharacterArt()
    local f = Skin:Need("CharacterFrame")
    if not f then return end
    local hits = {}
    -- fadePatterns 传空表：纯淡出交给下面那趟 fade 名单，两趟职责不重叠。
    Skin:StyleAtlasBackdrop(f, {}, SWAP_CHARACTER_ATLAS, TINT_CHARACTER_ATLAS, nil, hits)
    Skin:FadeAtlasBackdrop(f, FADE_CHARACTER_ATLAS, nil, 0, hits)
    -- 只收「认不出名字」的数字 fileID 大贴图（Aurora HidePaneArt 的两层粒度）。
    Skin:FadePlainBackdrops(f, { depth = 1, minSize = 120, collect = hits })
    -- 纸娃娃模型场景的 4 张拼图背景（131105/106/107/108）在 CharacterModelScene（d2），
    -- 上面 depth=1 扫不到 ⇒ 点名 scene 单跑一趟 depth=0，不碰模型本身与我们的 skinPlate。
    local pd = Skin:Need("PaperDollFrame")
    if pd then
        local scene = pd.CharacterModelScene
        if scene then
            Skin:FadePlainBackdrops(scene, { depth = 0, minSize = 120, collect = hits })
        end
        -- 标题横带 tex:374155 压掉（ARTWORK，FadePlainBackdrops 收不到）。
        PressCharacterTitleBand(pd, 0, hits)
    end
    -- 标题下补发丝线（HeaderRule 自带 key 早退；11-17 作者拍板）。
    local title = Skin:AdoptTopTitle(f)
    if title and Widget and Widget.HeaderRule then
        Widget:HeaderRule(f, title, { pad = 8, gap = 3 })
    end
    -- 装备槽 BorderFrame 与侧页签都属于"暴雪会抬 alpha"的一类，但对象数量固定（20 / 6）：
    -- 发现期各存一份稳定引用，之后每拍直接写它们，不再按名字查一遍。
    local slots = {}
    for i = 1, #EQUIPMENT_SLOTS do
        local slot = Skin:Need(EQUIPMENT_SLOTS[i])
        local bf = slot and slot.BorderFrame
        if bf and type(bf.SetAlpha) == "function" then
            pcall(bf.SetAlpha, bf, 0)
            slots[#slots + 1] = bf
        end
    end
    local tabs = {}
    for i = 1, #CHARACTER_MODE_TABS do
        local tab = Skin:Need(CHARACTER_MODE_TABS[i])
        if tab then
            pcall(Skin.SideTabArt, Skin, tab, 1)
            tabs[#tabs + 1] = tab
        end
    end
    artCache = { regions = hits, slots = slots, tabs = tabs }
end

local function StyleCharacterArt()
    local f = Skin:Need("CharacterFrame")
    if not f then return end
    local now = GetTime() or 0
    if artDirty or not artCache or now >= artNextScan then
        artDirty = false
        artNextScan = now + ART_RESCAN
        DiscoverCharacterArt()
        return
    end
    Skin:ReassertCollected(artCache.regions)
    local slots = artCache.slots
    for i = 1, #slots do pcall(slots[i].SetAlpha, slots[i], 0) end
    -- 六颗侧页签：幂等，重复进来只是 Skin:Tab 的标记早退。
    local tabs = artCache.tabs
    for i = 1, #tabs do pcall(Skin.SideTabArt, Skin, tabs[i], 1) end
end

-- Show / 主题变更 → 下一拍整趟重新发现（稳定引用：M:HookShow 按函数身份去重）。
local function CharacterArtDirty()
    artDirty = true
    StyleCharacterArt()
end

-- EventBus:Register **不按身份去重**（Utils/EventBus.lua:106 直接 append）⇒ 自己守一个一次性标记。
local artThemeHooked = false
local function HookArtTheme()
    if artThemeHooked then return end
    artThemeHooked = true
    local bus = ns.EventBus
    if bus and type(bus.Register) == "function" then
        bus:Register("MONETUI_THEME_CHANGED", CharacterArtDirty)
    end
end

-- ---------------------------------------------------------------------------
-- 声望面板的条与材质（1.60：ReputationFrame 的滚动行是 WowScrollBoxList 懒建的，
-- `SweepDeep` 的 3 秒补扫对"行里的 ColoredProgressBar"够不到：ExtrasIn 只递归 3 层且
-- 行按钮在 ScrollBox 内更深 ⇒ 必须点名一条稳定轮询，按可见行补条）。
--
-- 这一档只做四件事，全幂等、全在我们自己的贴图/背板上：
--   ① `ColoredBarDetail` 给每根条换剖面材质 + 槽底织纹（暴雪的顶点色/Mask 原样留着）；
--   ② 行名的字号档（正文 12 / 分组头 section 12 edge）；
--   ③ 百分比数字档（caption 10 neutral）；
--   ④ 条的暴雪 atlas 底（`common-stat-bar-BG`）由 `ColoredBar` 剥掉，这里只补纠回。
-- 不写暴雪对象字段、不挂脚本槽、不重建行：全是可见期幂等重涂。
local REP_BAR_OPTS = { fillKey = "monet_barfill_gradient", weave = 0.14 }

--- 声望 / 技能共用的条档：剥 chrome → 换剖面 → 槽底织纹 → 数字字号。两页的条都是同一模板
--- （ColoredProgressBarTemplate），差别只在语义色由暴雪自己写（阵营色 / 技能白），我们一律不接管。
local function StyleColoredBar(bar, opts, textTier)
    if not bar then return end
    pcall(Skin.ColoredBar, Skin, bar)
    pcall(Skin.ColoredBarDetail, Skin, bar, opts)
    local text = bar.Text
    if text and type(text.SetFont) == "function" then
        pcall(Skin.TextTier, Skin, text, textTier)
    end
end

local function StyleReputationBar(bar, isStanding)
    StyleColoredBar(bar, REP_BAR_OPTS, isStanding and "body" or "caption")
end

local function StyleReputationRow(row)
    if not row then return end
    local ok, content = pcall(function() return row.Content end)
    if not ok or not content then return end
    local okB, bar = pcall(function() return content.ReputationBar end)
    if okB then StyleReputationBar(bar, false) end
    local okN, name = pcall(function() return content.Name end)
    if okN and name and type(name.SetFont) == "function" then
        pcall(Skin.TextTier, Skin, name, "body")
    end
end

local function StyleReputationRows()
    local rf = Skin:Need("ReputationFrame")
    if not rf then return end
    local detail = rf.ReputationDetailFrame
    if detail and detail.StandingBar then StyleReputationBar(detail.StandingBar, true) end
    local box = rf.ScrollBox
    if box and type(box.ForEachFrame) == "function" then
        pcall(box.ForEachFrame, box, StyleReputationRow)
    end
end

-- ---------------------------------------------------------------------------
-- 技能页的条（1.60 文档，SkillsFrame.xml / SkillsFrame.lua）：滚动行是同一个 WowScrollBoxList
-- （`SkillsEntryTemplate` → `Content.SkillsBar`，声明成 `<StatusBar>` 继承 `ColoredProgressBarTemplate`），
-- 右栏详情 `SkillDetailFrame.RankBar` 是同一模板的常驻件 ⇒ 行同样是懒建，必须点名轮询，靠深扫追不上。
-- 与声望的唯一差别是语义色：`UpdateBarColor(WHITE_FONT_COLOR)` 恒白，剖面乘出来就是主题灰，
-- 不需要像阵营那样保留红→绿→蓝；我们也**不写** Fill 顶点色（写了会被暴雪每次 Initialize 顶回去）。
local SKILL_BAR_OPTS = { fillKey = "monet_barfill_gradient", weave = 0.14 }

local function StyleSkillRow(row)
    if not row then return end
    local ok, content = pcall(function() return row.Content end)
    if not ok or not content then return end
    local okB, bar = pcall(function() return content.SkillsBar end)
    if okB and bar then StyleColoredBar(bar, SKILL_BAR_OPTS, "caption") end
    -- 行名：分组头（SkillsHeaderTemplate）没有 Content，名字由折叠档那条路处理；这里只管技能行 / 子头。
    local okN, name = pcall(function() return content.Name end)
    if okN and name and type(name.SetFont) == "function" then
        pcall(Skin.TextTier, Skin, name, "body")
    end
end

local function StyleSkillRows()
    local sf = Skin:Need("SkillsFrame")
    if not sf then return end
    local detail = sf.SkillDetailFrame
    if detail and detail.RankBar then StyleColoredBar(detail.RankBar, SKILL_BAR_OPTS, "body") end
    local box = sf.ScrollBox
    if box and type(box.ForEachFrame) == "function" then
        pcall(box.ForEachFrame, box, StyleSkillRow)
    end
end

-- ---------------------------------------------------------------------------
-- 角色窗各 tab 的折叠 / 展开与选择控件（11-14 作者点名：声望 / 技能分组头、右栏开关、
-- 各页里的勾选钮都没穿上）。三者都走 `Skin:DisclosureButton`：暴雪运行期会改 +/- 图标的
-- atlas，所以只压底图 / 高亮、给方向图标染主题色，不碰它的 atlas 与脚本。
-- ① 声望 / 技能滚动行：`HeaderTemplate` 整行是折叠钮（StateIcon = plus/minus）；
--    `SubHeaderTemplate.ToggleCollapseButton` 是独立子钮（NormalTexture = campaign_headericon_*）；
-- ② 右栏开关：`CharacterFrame.RightPaneToggleButton`，箭头是 file 贴图、每趟被暴雪 SetTexture 换向；
-- ③ 选择钮：各子面板里的 CheckButton / RadioButton，按对象类型认脸走既有 CheckButton / RadioButton 档。
local DISCLOSURE_PANELS = { "ReputationFrame", "SkillsFrame" }
local CHOICE_PANELS = {
    "PaperDollFrame", "ReputationFrame", "SkillsFrame", "TokenFrame",
}

-- 选择钮（CheckButton / RadioButton）：**只按对象类型认脸**，所以「整树走一遍 depth 6 × 4 个面板」
-- 是唯一发现手段 —— 2026-12-22 改成发现一次缓存、之后不再走树：
--   发现期把命中的钮存成稳定引用（Skin:* 自带旁表标记，重涂只是标记早退）；
--   重新发现的条件是面板显示（切 tab 才新生内容）/ 10 秒兜底。2 秒轮询因此变成两三次标记查询。
local CHOICE_RESCAN = 10
local choiceCache, choiceDirty, choiceNextScan = nil, true, 0

local function StyleChoiceButtons()
    local now = GetTime() or 0
    if not choiceDirty and choiceCache and now < choiceNextScan then return end
    choiceDirty = false
    choiceNextScan = now + CHOICE_RESCAN
    local hits = {}
    for i = 1, #CHOICE_PANELS do
        local panel = Skin:Need(CHOICE_PANELS[i])
        if panel then
            Skin:WalkFrames(panel, { depth = 6 }, function(frame)
                local ok, kind = pcall(frame.GetObjectType, frame)
                if not ok then return end
                if kind == "CheckButton" then
                    pcall(Skin.CheckButton, Skin, frame, { bgAlpha = 0.55 })
                    hits[#hits + 1] = frame
                    return "stop"
                elseif kind == "RadioButton" then
                    pcall(Skin.RadioButton, Skin, frame, { bgAlpha = 0.55 })
                    hits[#hits + 1] = frame
                    return "stop"
                end
            end)
        end
    end
    choiceCache = hits
end

-- 面板显示 = 内容可能刚建出来（切 tab / 首次展开）⇒ 置脏并当场发现一趟。
-- 稳定引用：HookShow 按函数身份去重，StyleDisclosureRows 每 2 秒重跑也不会多挂。
local function ChoiceShowRefresh()
    choiceDirty = true
    StyleChoiceButtons()
end

--- 1.60 有 `ScrollUtil.AddAcquiredFrameCallback`（Shared/Scroll/ScrollUtil.lua:35，官方注册点，
--- 不是 hooksecurefunc、不写暴雪方法槽）：行获取 / 回收换件当拍就通知我们，替代逐行深扫。
--- NDui（CharacterFrame.lua:270-322）同型做法。回调里只排下一拍，重涂以我们自己的环境跑；
--- 方向图标换向仍由 `Skin:DisclosureButton` 挂的贴图 post-hook 当场纠回。
local function StyleDisclosureRow(row)
    if not row then return end
    local toggle = row.ToggleCollapseButton
    if toggle then
        -- 子头：小钮自己就是折叠开关，名字在 Content.Name。
        pcall(Skin.DisclosureButton, Skin, toggle, { bgAlpha = 0.5 })
    elseif row.StateIcon then
        -- 分组头：整行是折叠钮，plus/minus 在 StateIcon。
        pcall(Skin.DisclosureButton, Skin, row, { bgAlpha = 0.5 })
    end
    local name = row.Name
    if not name and row.Content then name = row.Content.Name end
    if name and type(name.SetFont) == "function" then
        pcall(Skin.TextTier, Skin, name, row.StateIcon and "section" or "body")
    end
end

--- 官方行获取通知（`ScrollUtil.AddAcquiredFrameCallback`，Shared/Scroll/ScrollUtil.lua:35，官方注册点，
--- 不是 hooksecurefunc、不写暴雪方法槽）：行获取 / 回收换件当拍就通知我们。
--- 2026-12-22：从"折叠行专用"抽成通用版，声望 / 技能页的行也走这一条 —— 三页原来各挂一条 1 秒
--- `ForEachFrame` 全表重涂，现在新行当拍就穿皮，轮询只剩低频兜底。
--- 回调里只排下一拍，重涂以我们自己的环境跑。
local function afterRow(fn, row)
    local after = _G.C_Timer and _G.C_Timer.After
    if after then pcall(after, 0, function() fn(row) end)
    else fn(row) end
end

local function InstallAcquired(panel, onRow, key)
    local box = panel and panel.ScrollBox
    if not box or type(box.ForEachFrame) ~= "function" then return end
    if ns:Marked(box, key) then return end
    local su = _G.ScrollUtil
    if not (su and type(su.AddAcquiredFrameCallback) == "function") then return end
    ns:Mark(box, key, true)
    -- **两种签名必须都认**（1.60 ScrollUtil.lua:35-46）：`iterateExisting=true` 那批走
    -- `ForEachFrame(fn)` ⇒ fn(frame, elementData)；此后 acquire 走 fn(owner, frame, elementData, new)。
    -- 只按 acquire 写法收第二个参数，会把打开面板时**已在位的行全跳过**（首批 elementData 不是按钮）。
    local function OnRow(a, b)
        -- 首批 `ForEachFrame(callback)` ⇒ a = frame；acquire `callback(o, frame, ...)` ⇒ a = owner = box。
        -- **不能按 GetObjectType 择参**：box 自己也是 script object，那样 acquire 全选中 box、行永远漏穿。
        local row = (a == box) and b or a
        if not row or type(row.GetObjectType) ~= "function" then return end
        afterRow(onRow, row)
    end
    su.AddAcquiredFrameCallback(box, OnRow, box, true)
end

-- 右栏开关（`CharacterFrame.RightPaneToggleButton`，22×22）的方向箭头：本 build 上那支 file 贴图
--- 读出来是空白的（按钮在、框里什么都没有），而且 `UpdateRightPaneToggleButton` 每趟还 `SetTexture`
--- 换向 —— 跟它抢那张图没意义（下一趟就被顶回）。改成自己画一支：零材质顶点三角（Widget:Shape），
--- 方向由 `Widget:Arrow` 改画形状（up/down/left/right），方向读右栏自己的显隐。
--- 暴雪那张图整张让位（`opts.ownArrow`），否则两份箭头会叠在一起。
local RIGHT_ARROW_SIZE = 10

local function StyleRightPaneArrow(toggle, host)
    if not toggle then return end

    local arrow = ns:Marked(toggle, "rightPaneArrow")
    if not arrow then
        arrow = toggle:CreateTexture(nil, "OVERLAY")
        if not arrow then return end
        arrow:SetSize(RIGHT_ARROW_SIZE, RIGHT_ARROW_SIZE)
        arrow:SetPoint("CENTER", toggle, "CENTER", 0, 0)
        Widget:Shape(arrow, "up", { span = 0.9 })
        ns:Mark(toggle, "rightPaneArrow", arrow)
        -- 右栏显隐一变就当拍翻向：`RightPaneHost` 不是受保护框，钩它的 OnShow/OnHide 只读显隐。
        if host and type(host.HookScript) == "function" then
            local function Flip() StyleRightPaneArrow(toggle, host) end
            pcall(host.HookScript, host, "OnShow", Flip)
            pcall(host.HookScript, host, "OnHide", Flip)
        end
    end

    -- 每趟重染：主题换色跟得上（2 秒轮询的频率，够用，不用另挂 OnTheme 记账）。
    local r, g, b = Widget:PaletteColor("edge")
    if r then pcall(arrow.SetVertexColor, arrow, r, g, b, 1) end

    local shown = false
    if host and type(host.IsShown) == "function" then
        local okS, v = pcall(host.IsShown, host)
        shown = (okS and v) and true or false
    end
    -- 右栏展开 ⇒ 指右（点了往右收）；收起 ⇒ 指左（点了拉回来）。
    pcall(Widget.Arrow, Widget, arrow, shown and "right" or "left")
end

local function StyleDisclosureRows()
    for i = 1, #DISCLOSURE_PANELS do
        local panel = Skin:Need(DISCLOSURE_PANELS[i])
        if panel then InstallAcquired(panel, StyleDisclosureRow, "disclosureAcquired") end
        -- 详情面板的常驻勾选（"显示所有阵营"之类）不在滚动行里，统一交给选择钮档。
    end
    local cf = Skin:Need("CharacterFrame")
    if cf then
        local rightToggle = Skin:Need("CharacterFrameRightPaneToggleButton") or cf.RightPaneToggleButton
        if rightToggle then
            pcall(Skin.DisclosureButton, Skin, rightToggle, { bgAlpha = 0.6, ownArrow = true })
            pcall(StyleRightPaneArrow, rightToggle, cf.RightPaneHost)
        end
    end
    StyleChoiceButtons()
end

local function SkinCharacter()
    M:Dress("CharacterFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 }, portrait = true })
    -- `M:SkinWindow` 按 `<name>CloseButton` 运行期拼出关闭钮，静态扫描看不到那次查找 ⇒ 显式登记一次。
    Skin:Need("CharacterFrameCloseButton")
    -- 肖像由 Dress(..., { window = true }) 那一步统一压方形。
    M:Dress(CHARACTER_TAB_WIDGET, { deep = true })
    M:Dress(CHARACTER_PANELS, SUB_PANEL)
    M:Dress("PaperDollFrame", PAPERDOLL_PANEL)
    -- 剥信息栏底图 + 美化侧页签（与专业窗共用 Skin:StyleAtlasBackdrop）。
    StyleCharacterArt()
    local cf = Skin:Need("CharacterFrame")
    -- 1s 只重写"发现期命中的那几十张"（ReassertCollected），不再遍历整棵树；
    -- 整趟重新发现由 Show / 主题变更 / 20 秒兜底触发（Aurora 同处是 0.5s OnUpdate，因为它每拍都全扫）。
    if cf then
        Widget:PollWatch(cf, StyleCharacterArt, 1)
        M:HookShow(cf, CharacterArtDirty)
    end
    HookArtTheme()
    -- 声望 / 技能行：新行由 ScrollUtil acquired 回调当拍穿皮，轮询只做 3 秒兜底（原来 1 秒全表 ForEachFrame）。
    local rf = Skin:Need("ReputationFrame")
    if rf then
        StyleReputationRows()
        InstallAcquired(rf, StyleReputationRow, "repRowAcquired")
        Widget:PollWatch(rf, StyleReputationRows, 3)
    end
    -- 技能页同型：懒建行 + 右栏详情条（SkillsFrame 只在技能 tab 上可见）。
    local sf = Skin:Need("SkillsFrame")
    if sf then
        StyleSkillRows()
        InstallAcquired(sf, StyleSkillRow, "skillRowAcquired")
        Widget:PollWatch(sf, StyleSkillRows, 3)
    end
    -- 折叠 / 选择控件：行内穿皮已交给 ScrollUtil acquired 回调 + 贴图 post-hook；这条 2s 轮询
    -- 只发现新生的 ScrollBox（LoD 面板）并补右栏开关 / 选择钮（选择钮本身走缓存，见上方）。
    StyleDisclosureRows()
    if cf then Widget:PollWatch(cf, StyleDisclosureRows, 2) end
    -- 切 tab = 新内容：页签按钮自己会 Show 对应面板，按面板显示置脏比等 2 秒拍更准也更快。
    for i = 1, #CHOICE_PANELS do
        local panel = Skin:Need(CHOICE_PANELS[i])
        if panel then M:HookShow(panel, ChoiceShowRefresh) end
    end
end

local function SkinInspect()
    M:Dress("InspectFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 }, portrait = true })
    M:Dress(INSPECT_TABS, { as = "tab" })
    M:Dress(INSPECT_PANELS, SUB_PANEL)
end

M:Panel("character", {
    label = "角色界面",
    group = "角色",
    apply = SkinCharacter,
    frames = {
        "CharacterFrame", "CharacterFrameCloseButton",
        CHARACTER_TAB_WIDGET,
        -- 名单与取用路径同源（CHARACTER_MODE_TABS）。
        "CharacterFrameModeTab1", "CharacterFrameModeTab2", "CharacterFrameModeTab3",
        "CharacterFrameModeTab4", "CharacterFrameModeTab5", "CharacterFrameModeTab6",
        "PaperDollFrame", "ReputationFrame", "SkillsFrame", "TokenFrame",
        "CharacterFrameRightPaneToggleButton",
    },
})

M:Panel("inspect", {
    label = "观察 / 装备对比",
    group = "角色",
    apply = SkinInspect,
    frames = {
        "InspectFrame", "InspectFrameCloseButton",
        "InspectFrameTab1", "InspectFrameTab2",
        "InspectPaperDollFrame", "InspectPVPFrame",
    },
})
