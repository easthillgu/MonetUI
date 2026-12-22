-- Modules/Skins/Collections.lua
-- Collections (mounts / pets / toys / heirlooms / appearances), the achievement window and the adventure guide.  Journal rows are item buttons, so they are skipped by SkinButtonsIn; only chrome (filters, search boxes, tabs, scroll bars) is restyled.
-- 统一入口 M:Dress：名字过 Skin:Need 记账，缺哪个 `/mui skins diagnose` 就报哪个。

local ADDON_NAME, ns = ...

local M    = ns.Skins
local Skin = ns.Skin
-- `Widget` 必须显式取：直接写 `Widget:...` 时它是**全局 nil**，Apply 中途抛错而静态审计全过。
local Widget = ns.Widget
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

-- 1.60 只有 1..5：`CollectionsJournalTab6` 不存在（幻化是 `WardrobeCollectionFrame`，不占第 6 页签）。
local COLLECTIONS_TABS = {
    "CollectionsJournalTab1", "CollectionsJournalTab2", "CollectionsJournalTab3",
    "CollectionsJournalTab4", "CollectionsJournalTab5",
}

-- `CampsitesJournal` 本客户端没有这个名字（营地日志在 1.60 折进了地图侧）。
local COLLECTIONS_PANELS = {
    "MountJournal", "PetJournal", "ToyBox", "HeirloomsJournal",
    "WardrobeCollectionFrame",
}

-- 只有这三个搜索框有实名：`CollectionsJournalSearchBox` / `ToyBoxSearchBox` 在 1.60 不存在（`TabSystem`
-- 的运行期子件，由窗口侧 deep 扫接住）。
local COLLECTIONS_SEARCH = {
    "MountJournalSearchBox", "PetJournalSearchBox", "WardrobeCollectionFrameSearchBox",
}

-- 摘掉全部 5 个 `*FilterButton`（实机实名不存在）：筛选下拉是 `parentKey` 下的运行期控件，`deep` 已覆盖。

-- 侧页签走 `tabs =`（Skin:Tab），55×54 的不规则侧页签不能卷进圆形件。
-- 外观页部位导航钮（真圆钮）**切到外观页才建**（WardrobeItemsCollectionMixin:CreateSlotButtons），
-- 点名办不到 ⇒ 显示期补扫接住（挂在 WCF 下两层匿名框里，深度 4 够）。RoundButtonMode 只剩
-- navslot / specring 两个圆形模式。
local function RoundCollections()
    local wcf = Skin:Need("WardrobeCollectionFrame")
    if wcf then Skin:RoundButtonsIn(wcf, { depth = 4 }) end
end

local function SkinCollections()
    M:Dress("CollectionsJournal", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, rule = true, tabs = COLLECTIONS_TABS,
        -- 宠物页三块内容区（独立全局名）：左列表 / 右宠物卡 / 卡内详情，挂窗口级 wells 走 Skin:Well。
        wells = {
            PetJournalLeftInset = { weave = 0.08 },
            PetJournalRightInset = { weave = 0.08 },
            PetJournalPetCardInset = { weave = 0.08 },
        },
    })
    -- 子面板：剥原美术 + 挂底衬 + 深扫（收藏格子带图标，会被跳过）；行是切页才建的，deep 的可见期补扫负责。
    M:Dress(COLLECTIONS_PANELS, { panel = { bgAlpha = 0.96 }, deep = true })
    M:Dress(COLLECTIONS_SEARCH, { as = "editbox" })
    RoundCollections()
    -- 窗口每次打开补扫一趟（LoD 包重建 / 部位钮懒建都能接住；幂等）。
    local cj = Skin:Need("CollectionsJournal")
    if cj then M:HookShow(cj, RoundCollections) end
end

-- 法术书 / 天赋页：本客户端只有 `PlayerSpellsFrame` + CloseButton + ClearButton（外加 `PlayerSpellsMicroButton`）。
-- 旧名 `SpellBookFrame` 在本客户端**不存在**（只有按钮 `SpellbookMicroButton`），是零售 12.x 的名字。
-- 页签 `PlayerSpellsTab1..4` 与两个搜索框同样没有实名，是 `TabSystem` 的运行期子件，由窗口侧 `deep` 接住。
local PLAYERSPELLS_BUTTONS = { "PlayerSpellsFrameCloseButton", "PlayerSpellsFrameClearButton" }

-- **羊皮纸 / 天赋背景 / 行底衬递归剥**：`spellbook-list-backplate`（α0.65）与 `spellbook-item-backplate`（α0.25）
-- 是为羊皮纸配的，羊皮纸一剥就成深底上的脏暗云；天赋页的背景族挂在匿名子帧上（Strip 不递归、deep 只扫按钮）。
-- 只压这些**认得出的背景 atlas**，不碰图标 / 动画遮罩（`talents-animations-mask` / `specart` 保留）。
local SPELLBOOK_BACKDROP_ATLAS = {
    "spellbook%-list%-backplate", "spellbook%-item%-backplate",
    "talent%-background", "talents%-background",
    "talents%-inner%-frame", "talents%-heroclass%-backplate",
    -- 窗体边框件（`!UI-Frame-LeftTile/RightTile`、`_UI-Frame-Bot`、`_UI-Frame-TopTileStreaks`、
    -- 搜索框的 `common-search-border-middle`）；内容类（节点框 / Spinner）一律不碰。
    "!ui%-frame", "_ui%-frame", "common%-search%-border",
    "gamepad%-uiframemetal",
}
-- 页底（羊皮纸）**不归零**：照 EUI 口径留 0.1 淡纸 —— 全 0 会让整页纯黑、丢掉"书"的感觉。
local SPELLBOOK_PAGE_ATLAS = { "spellbook%-page" }
-- 天赋节点下的方形投影（实机 54 个常显 α1，挂在天赋按钮 BACKGROUND 层）：暴雪 `UpdateVisualState`
-- 会抬回 α，所以传显式 alpha=0 走「每趟都写」通道。`.` = Lua 模式任意字符，一个模式盖住所有模式。
local TALENT_SHADOW_ATLAS = { "talents%-node.-shadow" }

-- 模块级稳定引用：M:HookShow / Widget:PollWatch 都按引用去重，在 Apply 里现造闭包会每次多挂一条。
--- 法术书 / 天赋页的"全暗化"一趟：剥背景 + 提亮为浅底配的深色字 + 压掉页内装饰纹样。
-- 四处 alpha 扫描的「发现期缓存」（2026-12-22）：3 趟 `FadeAtlasBackdrop`（深 8 层）+ 1 趟
-- `FadePlainBackdrops` 是这段最贵的部分，而它们要解决的只是"暴雪把 alpha 抬回去"。
-- 命中贴图收进 sbFadeCache，兜底拍只重写这几张；30 秒或事件/Show 置脏时整趟重新发现（切页新生件）。
local SB_FADE_RESCAN = 30
local sbFadeCache, sbFadeDirty, sbFadeNextScan = nil, true, 0

local function DarkenSpellbookBackdrops(f)
    local now = GetTime() or 0
    if sbFadeDirty or not sbFadeCache or now >= sbFadeNextScan then
        sbFadeDirty = false
        sbFadeNextScan = now + SB_FADE_RESCAN
        local hits = {}
        -- 三趟全走「每趟都写」通道（显式 alpha；`0` 在 Lua 是真值 ⇒ 走 SetAlpha 不走 Fade）。
        Skin:FadeAtlasBackdrop(f, SPELLBOOK_BACKDROP_ATLAS, nil, 0, hits)
        Skin:FadeAtlasBackdrop(f, SPELLBOOK_PAGE_ATLAS, nil, 0.1, hits)
        Skin:FadeAtlasBackdrop(f, TALENT_SHADOW_ATLAS, nil, 0, hits)
        -- Aurora `HidePagedSpellsBackgrounds` 的两层粒度，但只收认不出名字的数字 fileID 大底板（实机 35 张）。
        -- 层门只约束那道纯 alpha 通道：`FadeAtlasBackdrop` 不分层、只认 atlas 字符串。
        Skin:FadePlainBackdrops(f, { depth = 1, minSize = 120, collect = hits })
        sbFadeCache = hits
        return
    end
    Skin:ReassertCollected(sbFadeCache)
end

local function DarkenSpellbookPage()
    local f = Skin:Need("PlayerSpellsFrame")
    if not f then return end
    DarkenSpellbookBackdrops(f)
    Skin:BrightenDarkText(f)
    -- EUI 口径的字段通道（比按 atlas 认更稳，名字与 `EllesmereUIBlizzardSkin_WindowPacks.lua` 同源）。
    local sb = f.SpellBookFrame
    if sb then
        for _, key in ipairs({ "BookBGLeft", "BookBGRight", "BookBGHalved" }) do
            local t = sb[key]
            if t and t.SetAlpha then pcall(t.SetAlpha, t, 0.1) end
        end
        for _, key in ipairs({ "TopBar", "BookCornerFlipbook", "Bookmark" }) do
            local t = sb[key]
            -- Bookmark 是"当前页签书签"，EUI 保留它；这里只压 TopBar / 翻书角。
            if key ~= "Bookmark" and t and t.SetAlpha then pcall(t.SetAlpha, t, 0) end
        end
    end
    -- 法术格美术（backplate / 金环归零 / 图标方角裁切）—— 只碰格子，不动页签。
    Skin:SpellbookItemArt(f)
    -- 天赋节点美术（talents-node-square-* 方框归零）—— 切页才懒建，同走这条复涂。
    Skin:TalentNodeArt(f)
    -- 法术书翻页钮（◄ ►）：压暴雪贴图 + 补我们的箭头，每趟复涂兜住换页抬回的 alpha。
    Skin:SpellbookPageArrows(f)
    -- 页签：只做纯文字页签。`CategoryTabSystem`（那排分类图标）**整档不碰** —— 实机判定它在展开/收回
    -- 两种布局下都被法术网格压住、图标不可见，换皮无收益却可能把图标压没（`TabSystemArt` 也会跳过带 Icon 的页签）。
    Skin:TabSystemArt(f.tabSystem or f.TabSystem)
    -- 标题：字段通道认不到（挂在匿名子帧上），按几何认领后排成我们的样式 + 一条发丝线。
    local title = Skin:AdoptTopTitle(f)
    if title and not Marked(f, "topTitleRule") and ns.Widget and ns.Widget.HeaderRule then
        Widget:HeaderRule(f, title, { pad = 8, gap = 3 }) -- TAINT-OK: 只读标题矩形，线是我们自己的
        Mark(f, "topTitleRule", true)
    end
    -- 右上角那颗 ↗ / ↙：法术书**没有** `MaximizeMinimizeFrame` 容器，两颗直接挂在窗口下且 LoD 打开时才建。
    Skin:WatchMaximizeMinimize(f)
end

-- 法术书 / 天赋页顶部的**形状分流**（圆的按圆的、方的按方的）：方形书页签（44×32）→ `Skin:BookTabsIn`；
-- 圆形专精徽章（48×48 Frame）→ `Skin:RoundButtonsIn`（剥暴雪金环 + 圆井）。两者都匿名、切页懒建。
local function StyleSpellFrameTabs()
    local psf = Skin:Need("PlayerSpellsFrame")
    if not psf then return end
    Skin:BookTabsIn(psf, { depth = 4 })
    Skin:RoundButtonsIn(psf, { depth = 4 })
end

-- 下拉（筛选等）：实机 3 颗匿名现代 DropdownButton，LoD + 切页新生，按 atlas 认脸补底板 + V 形。
--- 2026-12-04 缓存化：`DropdownsIn` 走**深度 8** 的整树扫（实机单次 7.4ms、0.2 秒一拍 = 3.7ms/s，
--- 比它换皮的那 3 颗按钮本身贵两个数量级）。首扫把命中按钮记下来，之后只重刷这几颗。
--- 暴雪在**点击展开那拍**会新建 ARTWORK 态箭头（alpha=1），所以节拍必须保持 0.2 秒 —— 缓存化只是
--- 把"扫全树"换成"刷 3 颗"，不降频。重建（切页 / LoD）由 HookShow 置脏 + 30 秒兜底重扫接住。
local SPELL_DROPDOWNS = nil
local SPELL_DROPDOWNS_DIRTY = true
local spellDropdownNextScan = 0
local SPELL_DD_RESCAN = 30
local SPELL_DD_OPTS = {}   -- 重放用的空 opts：不要每拍新建表

local function StyleSpellDropdowns()
    local psf = Skin:Need("PlayerSpellsFrame")
    if not psf then return end
    local now = GetTime() or 0
    if SPELL_DROPDOWNS_DIRTY or not SPELL_DROPDOWNS or now >= spellDropdownNextScan then
        local hits = {}
        Skin:DropdownsIn(psf, { depth = 8, collect = hits })
        SPELL_DROPDOWNS = hits
        SPELL_DROPDOWNS_DIRTY = false
        spellDropdownNextScan = now + SPELL_DD_RESCAN
        return
    end
    local list = SPELL_DROPDOWNS
    for i = 1, #list do
        pcall(Skin.DropdownButtonArt, Skin, list[i], SPELL_DD_OPTS)
    end
end

--- 慢档（暗化 + 顶部两族）：原来两路各 0.5 秒独立全树扫（合计 2.43s / 24 分钟）。
--- 切分类 / 学新法术 / 换天赋都会发下面这几个事件，改成**事件立即重涂 + 2 秒兜底**：
--- 响应比原来的 0.5 秒更快（事件那拍就做），常态成本降到 1/4。
local spellArtDirty = true
local spellArtNextFull = 0
--- 兜底 4 秒（2026-12-04 账本：`Collections.lua:215` 单次 4.07ms、147 次 / 0.60s ≈ 3.2ms/s）。
--- 事件已经覆盖"学新法术 / 切专精 / 换天赋"，兜底只负责"切页时才出生的行"，4 秒足够（开着法术书时才有成本）。
local SPELL_ART_FALLBACK = 4

local function SpellArtSlow()
    local now = GetTime() or 0
    if not spellArtDirty and now < spellArtNextFull then return end
    spellArtDirty = false
    spellArtNextFull = now + SPELL_ART_FALLBACK
    DarkenSpellbookPage()
    StyleSpellFrameTabs()
end

local function InvalidateSpellArt()
    spellArtDirty = true
    sbFadeDirty = true
end
M:OnEvent("SPELLS_CHANGED", InvalidateSpellArt)
M:OnEvent("PLAYER_TALENT_UPDATE", InvalidateSpellArt)
M:OnEvent("TRAIT_CONFIG_UPDATED", InvalidateSpellArt)
M:OnEvent("PLAYER_SPECIALIZATION_CHANGED", InvalidateSpellArt)

-- HookShow 的回调必须是**稳定引用**（引擎按函数身份去重）：现造闭包会在每次 Show 多挂一条。
local function SpellShowRepaint()
    spellArtDirty = true
    sbFadeDirty = true
    SpellArtSlow()
end
local function DropdownShowRepaint()
    SPELL_DROPDOWNS_DIRTY = true
    StyleSpellDropdowns()
end

local function SkinPlayerSpells()
    -- `PlayerSpellsFramePortrait`（62×62）+ 那张 58×58 CircleMask 是本客户端留下的暴雪原样 ⇒ 补 portrait。
    M:Dress("PlayerSpellsFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true, portrait = true,
    })
    M:Dress(PLAYERSPELLS_BUTTONS, { as = "button" })
    -- 英雄天赋选择弹窗（天赋流程的一环）。
    M:Dress("HeroTalentsSelectionDialog", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true,
    })
    -- 羊皮纸 / 行底衬 / 天赋背景：Apply 一趟 + Show 重涂 + 事件/兜底重涂兜住"切页才出生的行"（切分类、学新法术都不发 Show）。
    DarkenSpellbookPage()
    local frame = Skin:Need("PlayerSpellsFrame")
    M:HookShow(frame, SpellShowRepaint)
    -- 0.2 秒拍子上只判一个 bool（成本 ~1µs）；真正干活由事件置脏或 2 秒兜底触发。
    if frame then Widget:PollWatch(frame, SpellArtSlow, 0.2) end
    -- 顶部两族：Apply + 每次显示补扫（LoD 重建）—— 之后并进慢档，不再单独挂一路。
    StyleSpellFrameTabs()
    -- 下拉按钮：周期 0.2s —— 暴雪在**点击展开那拍**新建一张 ARTWORK 态箭头 alpha=1，0.5s 会漏出可见一段；
    -- 菜单打开期间另有 System.lua 的 0.1s 复压兜底。
    StyleSpellDropdowns()
    if frame then
        M:HookShow(frame, DropdownShowRepaint)
        Widget:PollWatch(frame, StyleSpellDropdowns, 0.2)
    end
end

local ACHIEVEMENT_TABS = { "AchievementFrameTab1", "AchievementFrameTab2" }

local ACHIEVEMENT_PANELS = {
    "AchievementFrameCategories", "AchievementFrameAchievements", "AchievementFrameSummary",
}

-- 摘掉四个点名（实机实名不存在）：两个 `*Container` 是 `HyperText`/`ScrollBox` 的运行期容器，
-- 筛选与搜索框挂在 `TabSystem` 里；列表/分类/统计三块已 `noPanel + deep` 覆盖。

local function SkinAchievements()
    M:Dress("AchievementFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, tabs = ACHIEVEMENT_TABS,
        -- 统计页的原生承托底：纯剥离不挂板，与 ACHIEVEMENT_PANELS 的 noPanel 同一纪律。
        wells = { AchievementFrameStatsBG = { panel = false, weave = 0.08 } },
    })
    -- 只剥原美术、不另挂底衬：成就列表要贴着窗口自己的背景读，多一层板子会把行距压脏。
    M:Dress(ACHIEVEMENT_PANELS, { noPanel = true, deep = true })
end

local ENCOUNTER_TABS = { "EncounterJournalTab1", "EncounterJournalTab2", "EncounterJournalTab3" }

-- 副本选择列表 + 首领页签按钮：同样只剥原美术，内容（首领图标、正文）不动。
local ENCOUNTER_PANELS = {
    "EncounterJournalInstanceSelect", "EncounterJournalBossButton1",
    "EncounterJournalBossButton2", "EncounterJournalBossButton3",
}

local function SkinEncounterJournal()
    M:Dress("EncounterJournal", { window = true, inset = true, panel = { bgAlpha = 0.96 }, rule = true, tabs = ENCOUNTER_TABS })
    M:Dress(ENCOUNTER_PANELS, { noPanel = true, deep = true })
end

M:Panel("playerspells", {
    label = "天赋 / 技能书",
    group = "收藏",
    apply = SkinPlayerSpells,
    frames = {
        "PlayerSpellsFrame", PLAYERSPELLS_BUTTONS, "HeroTalentsSelectionDialog",
    },
})

M:Panel("collections", {
    label = "收藏（坐骑 / 宠物 / 玩具 / 幻化）",
    group = "收藏",
    apply = SkinCollections,
    frames = {
        "CollectionsJournal", "CollectionsJournalCloseButton",
        COLLECTIONS_TABS, COLLECTIONS_PANELS, COLLECTIONS_SEARCH,
    },
})

M:Panel("achievements", {
    label = "成就",
    group = "收藏",
    apply = SkinAchievements,
    frames = {
        "AchievementFrame", "AchievementFrameCloseButton",
        ACHIEVEMENT_TABS, ACHIEVEMENT_PANELS,
    },
})

M:Panel("encounterjournal", {
    label = "冒险指南",
    group = "收藏",
    apply = SkinEncounterJournal,
    frames = {
        "EncounterJournal", "EncounterJournalCloseButton",
        ENCOUNTER_TABS, ENCOUNTER_PANELS,
    },
})

-- 幻化：Blizzard_Transmog 是 AllowLoad: Game（不限 game-type），本客户端有幻化；装备格带图标，深扫自动跳过。
local function SkinTransmog()
    M:Dress("TransmogFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })
end

M:Panel("transmog", {
    label = "幻化",
    group = "收藏",
    apply = SkinTransmog,
    addons = { Blizzard_Transmog = true },
    frames = { "TransmogFrame", "TransmogFrameCloseButton" },
})

-- 试衣间：camelot 在 UIPanels_Game 里带 DressUpFramesOverrides.lua（本客户端专属名单）；3D 模型区是内容，不动。
local function SkinDressUp()
    -- Link / 外观切换挂在帧的成员上（不是全局名），点路径同样能查，缺了只是账本上一行 ✗。
    M:Dress("DressUpFrame", {
        window = true,
        inset = true, -- DressUpFrameInset（实机 2026-11-02 枚举确认）
        panel = { bgAlpha = 0.96 },
        rule = true,
        -- `DressUpFrame.ToggleOutfitDetailsButton` 在本客户端不存在 ⇒ 摘掉。
        buttons = {
            "DressUpFrameResetButton", "DressUpFrameCancelButton",
            "DressUpFrame.LinkButton",
        },
    })
end

M:Panel("dressup", {
    label = "试衣间",
    group = "收藏",
    apply = SkinDressUp,
    frames = {
        "DressUpFrame", "DressUpFrameCloseButton",
        "DressUpFrameResetButton", "DressUpFrameCancelButton",
        "DressUpFrame.LinkButton",
    },
})
