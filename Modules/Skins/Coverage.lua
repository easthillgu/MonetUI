-- Modules/Skins/Coverage.lua
-- 覆盖对齐（2027-01-01）：Aurora 在《无限》1.60（camelot）有皮、而 MonetUI 一直没铺的几扇窗。
-- 选型口径 = camelot TOC 真加载（不是只有 mainline 的空名）+ 本服玩家能打开 + 不碰资料片残留
--   （盟约 / 艾泽里特 / 要塞 / 爬塔 / 考古 等在 camelot 根本没有内容，铺了也是空转，不在本轮）。
--   pvp             战场计分板 / 结算（PVPMatchScoreboard、PVPMatchResults —— camelot 专属字段名，见下）
--   playerchoice    剧情选择框（PlayerChoiceFrame，LoD：Blizzard_PlayerChoice）
--   iteminteraction 物品交互窗（ItemInteractionFrame，LoD：Blizzard_ItemInteractionUI）
--   tutorial        新手提示框（TutorialFrame，FrameXML 登录即建）
--
-- 写法纪律（与 AGENTS「污染模型」同口径）：
--   · 只写我们自己的框 / 暴雪的框只压 α 与字体（Fade / FadeHold / Strip / TextTier），不往暴雪对象写字段；
--   · 池化 / 机密数据路径（PVP 的 ScrollBox 行、PlayerChoice 的选项池）只**读**枚举，不给行和它的父框挂任何东西。
--   · 这四档都**不声明 `addons`**：两扇 LoD 窗（PlayerChoice / ItemInteraction）在包到达时由
--     Skins.lua 的 `loosePass`（未声明 addons 的档在每次 ADDON_LOADED 后重放）接住；PVPMatch 是
--     LoadOnDemand: 0，登录就在。声明 addons 会把「名字/加载时序稍有出入」变成整档永不启动，
--     而 frames 不存在时 Apply 本来就会廉价早退。

local ADDON_NAME, ns = ...

local M      = ns.Skins
local Skin   = ns.Skin
local Widget = ns.Widget

local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

-- ===========================================================================
-- pvp —— 战场计分板 / 结算（Blizzard_PVPMatch，camelot 版 XML 的字段名与正式服不同）
-- ===========================================================================
-- Camelot 版（Blizzard_PVPMatch\Camelot\PVPMatch*.xml）：
--   PVPMatchResults    : CloseButton / HeaderContainer.Text / NineSlice /
--                        content{ scrollCategories(+StoneBg) / scrollBox / scrollBar /
--                                 tabContainer.tabGroup.tab1..3 } / buttonContainer.leaveButton
--                        （页签全局名 PVPScoreFrameTab1..3）
--   PVPMatchScoreboard : ClosePanelButton / HeaderContainer.Text / NineSlice /
--                        Content{ ScrollCategories / ScrollBox / ScrollBar / TabContainer..Tab1..3 }
--                        （页签全局名 PVPScoreboardTab1..3）
-- ⚠ taint：这两张面板的 ScrollBox 是 WowScrollBoxList（TableBuilder），行数据来自带**机密值**的
--   C_PvP 取数（荣誉 / 征服等级），要求整条填表链在无污染的执行里跑。所以：
--   · 绝不往 ScrollBox 本体或其父框写任何东西（不装背板、不记旁表、不换行皮）；
--   · 不走 M:Dress —— Dress 的 SweepChrome 是 depth 4，会一路走进池化行去写 α；
--     这里 chrome 只压到 depth 1（窗本体 + 直接子框），scrollCategories 单独 depth 0 补一趟。
local PVP_TABS = {
    "PVPScoreFrameTab1", "PVPScoreFrameTab2", "PVPScoreFrameTab3",
    "PVPScoreboardTab1", "PVPScoreboardTab2", "PVPScoreboardTab3",
}

--- 一张 PVP 面板的壳：剥自己那层美术 → 挂底衬 → 标题 / 关闭钮 / 滚动条 / 底部按钮 → chrome(depth 1)。
local function StylePvpWindow(frame, title, close, bar, leave, body)
    Skin:Strip(frame)
    Skin:Panel(frame, { bgAlpha = 0.96 })
    Skin:HidePortraits(frame)
    if title then Skin:TextTier(title, "title") end
    if close then Skin:CloseButton(close) end
    if bar then pcall(Skin.ScrollBar, Skin, bar) end
    if leave then M:Dress(leave, { as = "button" }) end
    Skin:FadeChrome(frame, { depth = 1 })
    if body then Skin:FadeChrome(body, { depth = 1 }) end
    if body then
        local cats = body.scrollCategories or body.ScrollCategories
        if cats then Skin:FadeChrome(cats, { depth = 0 }) end
    end
end

--- Results 每次显示补一趟（稳定引用：ShowWatch 与 Apply 共用同一个函数）。
local function PvpResultsOnShow(frame)
    if not M.active or not frame then return end
    local body = frame.content
    StylePvpWindow(frame,
        frame.HeaderContainer and frame.HeaderContainer.Text,
        frame.CloseButton,
        body and body.scrollBar,
        frame.buttonContainer and frame.buttonContainer.leaveButton,
        body)
end

--- Scoreboard 每次显示补一趟（字段名大小写与 Results 不同：Content / ScrollBar）。
local function PvpScoreboardOnShow(frame)
    if not M.active or not frame then return end
    local body = frame.Content
    StylePvpWindow(frame,
        frame.HeaderContainer and frame.HeaderContainer.Text,
        frame.ClosePanelButton,
        body and body.ScrollBar,
        nil,
        body)
end

local function SkinPvp()
    local results = Skin:Need("PVPMatchResults")
    if results then
        PvpResultsOnShow(results)
        Widget:ShowWatch(results, PvpResultsOnShow)
    end
    local scoreboard = Skin:Need("PVPMatchScoreboard")
    if scoreboard then
        PvpScoreboardOnShow(scoreboard)
        Widget:ShowWatch(scoreboard, PvpScoreboardOnShow)
    end
    for i = 1, #PVP_TABS do
        local tab = Skin:Need(PVP_TABS[i])
        if tab then pcall(Skin.Tab, Skin, tab) end
    end
end

M:Panel("pvp", { label = "战场计分 / 结算", group = "系统", apply = SkinPvp,
    frames = { "PVPMatchResults", "PVPMatchScoreboard", PVP_TABS } })

-- ===========================================================================
-- playerchoice —— 剧情选择框（PlayerChoiceFrame）
-- ===========================================================================
-- 窗口壳走 window 档：Strip 会压掉 NineSlice / BorderOverlay / GridDivider（帧自己的 region），
-- SkinWindow 接住 CloseButton（frame.CloseButton）；标题在 frame.Title.Text 上（Title 是容器不是字体串）。
-- 选项条目 / 选项按钮是 FramePoolCollection 池化懒建的（PlayerChoiceNormalOptionTemplate 等），
-- 不 hook 暴雪的 SetupFrame（池 / 管理器一律不钩），改成可见期 1 秒一趟从池接口读枚举补皮。

--- 选项条目上的装饰贴图字段：暴雪每次 Setup 都会重设，走 FadeHold 每趟复检 α0。
local function FadeChoiceOptionArt(opt)
    if opt.Background then Skin:FadeHold(opt.Background) end
    if opt.ArtworkBorder then Skin:FadeHold(opt.ArtworkBorder) end
    if opt.Artwork then Skin:FadeHold(opt.Artwork) end
    if opt.Header and opt.Header.Ribbon then Skin:FadeHold(opt.Header.Ribbon) end
    if opt.SubHeader and opt.SubHeader.BG then Skin:FadeHold(opt.SubHeader.BG) end
end

--- 选项条目：压原装饰 → 挂我们自己的底衬（一次）→ 池里的选项按钮逐个换成我们的按钮（一次）。
local function StyleChoiceOption(opt)
    if not opt or not Widget:Readable(opt) then return end
    FadeChoiceOptionArt(opt)
    if not Marked(opt, "skinPlate") then
        Mark(opt, "skinPlate", true)
        Skin:Panel(opt, { bgAlpha = 0.92 })
    end
    local container = opt.OptionButtonsContainer
    local pool = container and container.buttonFramePool
    if pool and type(pool.EnumerateActive) == "function" then
        pcall(function()
            for entry in pool:EnumerateActive() do
                local btn = entry and entry.Button
                if btn and not Marked(btn, "choiceBtn") then
                    Mark(btn, "choiceBtn", true)
                    M:Dress(btn, { as = "button" })
                end
            end
        end)
    end
end

local function ForEachChoiceOption(pools, tpl)
    if type(tpl) ~= "string" or tpl == "" then return end
    pcall(function()
        for opt in pools:EnumerateActiveByTemplate(tpl) do
            StyleChoiceOption(opt)
        end
    end)
end

--- 选项池补皮（稳定引用，PollWatch 1 秒一趟，只在窗口可见时跑）。
local function ChoiceOptionPass(frame)
    if not M.active or not frame then return end
    local pools = frame.optionPools
    if not pools or type(pools.EnumerateActiveByTemplate) ~= "function" then return end
    -- 普通版与网格版两个模板名（暴雪按 textureKit / 布局二选一，这里两个都读，不撞的那个枚举为空）。
    local tpl = frame.optionFrameTemplate
    ForEachChoiceOption(pools, tpl)
    local grid = frame.optionFrameTemplateGrid
    if grid ~= tpl then ForEachChoiceOption(pools, grid) end
end

--- 窗口每次显示补一趟：暴雪 SetupFrame 会把这几张装饰图重新铺回来（稳定引用）。
local function PlayerChoiceOnShow(frame)
    if not M.active or not frame then return end
    if frame.BorderOverlay then Skin:FadeHold(frame.BorderOverlay) end
    if frame.Background then Skin:FadeHold(frame.Background) end
    if frame.BorderLayerModelScene then Skin:FadeHold(frame.BorderLayerModelScene) end
    local header = frame.Header
    if header and header.Texture then Skin:FadeHold(header.Texture) end
    local title = frame.Title
    if title then
        if title.Left then Skin:FadeHold(title.Left) end
        if title.Right then Skin:FadeHold(title.Right) end
        if title.Middle then Skin:FadeHold(title.Middle) end
        if title.Text then Skin:TextTier(title.Text, "title") end
    end
end

--- 倒计时小框每次显示补一趟（稳定引用）：压 BGShadow 装饰图、TimerText 走 title 档。
local function PlayerChoiceTimerOnShow(frame)
    if not M.active or not frame then return end
    if frame.BGShadow then Skin:FadeHold(frame.BGShadow) end
    if frame.TimerText then Skin:TextTier(frame.TimerText, "title") end
end

local function SkinPlayerChoice()
    local frame = Skin:Need("PlayerChoiceFrame")
    if not frame then return end
    -- deep 关掉：选项条目是池化帧（不是直接子层按钮，deep 也够不着），由 ChoiceOptionPass 从池接口补。
    M:Dress(frame, {
        window = true, inset = false, panel = { bgAlpha = 0.96 },
        deep = false, templates = false, icons = false,
    })
    PlayerChoiceOnShow(frame)
    Widget:ShowWatch(frame, PlayerChoiceOnShow)
    Widget:PollWatch(frame, ChoiceOptionPass, 1)
    -- 倒计时小框（PlayerChoiceTimeRemaining，同属 Blizzard_PlayerChoice，独立于主窗）：
    -- BGShadow 是 atlas ui-frame-cypherchoice-countdownshadow（装饰，不是内容图标）→ FadeHold 每趟压回；
    -- TimerText 走 title 档。暴雪只在切换选项池时重铺这两张，主窗 ShowWatch 里一并复检不够稳，
    -- 单独再挂一次 ShowWatch（稳定引用）。
    local timer = Skin:Need("PlayerChoiceTimeRemaining")
    if timer then
        PlayerChoiceTimerOnShow(timer)
        Widget:ShowWatch(timer, PlayerChoiceTimerOnShow)
    end
end

M:Panel("playerchoice", { label = "剧情选择框", group = "系统", apply = SkinPlayerChoice,
    frames = { "PlayerChoiceFrame", "PlayerChoiceTimeRemaining" } })

-- ===========================================================================
-- iteminteraction —— 物品交互窗（ItemInteractionFrame，PortraitFrameTemplate）
-- ===========================================================================
-- 字段：Bg / Inset / TitleContainer.TitleText / CloseButton / NineSlice（模板自带）；
--       ItemSlot（Button + .Icon，图标档铺平）/ ButtonFrame.ActionButton（MagicButtonTemplate）/
--       ButtonFrame.ButtonBorder·ButtonBottomBorder（ButtonFrame 自己的 region）。
--- 物品交互窗换肤入口（不是 C_ItemInteraction.GetItemInteractionInfo 的重复实现：这里只做界面换肤）。
-- official-api: ok - 纯皮肤函数，与 C_ItemInteraction 的取数 API 无关（helper-api-gate 按名字相似度误报）
local function SkinItemInteraction()
    local frame = Skin:Need("ItemInteractionFrame")
    if not frame then return end
    M:Dress(frame, { window = true, inset = false, panel = { bgAlpha = 0.96 }, deep = true })
    local bar = frame.ButtonFrame
    if bar then
        Skin:Strip(bar)
        if bar.ActionButton then M:Dress(bar.ActionButton, { as = "button" }) end
    end
end

M:Panel("iteminteraction", { label = "物品交互窗", group = "系统", apply = SkinItemInteraction,
    frames = { "ItemInteractionFrame" } })

-- ===========================================================================
-- tutorial —— 新手提示框（TutorialFrame，FrameXML 登录即建）
-- ===========================================================================
-- 帧自己的 region 就是那整套 9-slice 装饰（TutorialFrameTop/Bottom/Left1..30/Right1..30/Mouse*/Arrow*），
-- Strip 的 region 趟一次压完；标题 / 正文 / 关闭钮 / 滚动框 / 翻页箭头逐个点名。
-- deep 关掉：翻页钮是"图在文件贴图上的箭头钮"，走 deep 会被通用按钮档铺成文字按钮。
local function SkinTutorial()
    local frame = Skin:Need("TutorialFrame")
    if not frame then return end
    M:Dress(frame, {
        window = true, inset = false, panel = { bgAlpha = 0.96 },
        deep = false, templates = false, icons = false,
    })
    local title = Skin:Need("TutorialFrameTitle")
    if title then Skin:TextTier(title, "title") end
    local body = Skin:Need("TutorialFrameText")
    if body then Skin:TextTier(body, "body") end
    local okay = Skin:Need("TutorialFrameOkayButton")
    if okay then M:Dress(okay, { as = "button" }) end
    local scroll = Skin:Need("TutorialFrameTextScrollFrame")
    if scroll then pcall(Skin.ScrollFrame, Skin, scroll) end
    Skin:PageArrow(Skin:Need("TutorialFramePrevButton"), "left")
    Skin:PageArrow(Skin:Need("TutorialFrameNextButton"), "right")
end

M:Panel("tutorial", { label = "新手提示框", group = "系统", apply = SkinTutorial,
    frames = {
        "TutorialFrame", "TutorialFrameTitle", "TutorialFrameText", "TutorialFrameOkayButton",
        "TutorialFrameTextScrollFrame", "TutorialFramePrevButton", "TutorialFrameNextButton",
    } })

-- ===========================================================================
-- 第二轮覆盖（2027-01-01 晚）：无人引用清单里"1.60 真会显示、且没被别的模块接管"的缺失补齐
-- ===========================================================================
-- 先核对"不用补"的（与动作条同性质，不重复美化）：
--   · 已被其它模块接管 / 隐藏：ContainerFrameCombinedBags（Bags.lua 停车）；
--   · 不存在 / 不可见：EditModeImportLayoutLinkDialog（XML 注释块内）、StatusUIFrame /
--     TutorialPointerFrame / NPETutorialPointerFrame（virtual 模板）、PrivateRaidBossEmoteFrameAnchor
--     （PrivateWarningText 锚点）、MovePadFrame 与 Gamepad*（移动端 / 手柄）、Commentator /
--     EventTrace / BehavioralMessagingDetails / DeclensionFrame（非 PC / 开发 / 俄语区）；
--   · 资料片残留（1.60 无内容）：其余 30 余个；DeadlyDebuffFrame / ExternalDefensivesFrame 依赖现代
--     光环元数据与 CVar externalDefensivesEnabled，1.60 不触发，不补。
-- 下面补的是真缺口：coinpickup / timertracker / clickbinding / quickkeybind / nameplatestutorial /
-- centerwidget / encounterbar / multicast / nativehud（区域名 · 团队警告 · 追踪导航 · 耐久纸娃娃）。

--- 读 FontString 现有字号、只换字体家族 / 主题色（大字号字幕各客户端字号不同，不写死档位）。
--- @param colorKey nil = 取档位颜色；false = 不动颜色（保留暴雪写的动态色）
local function RestyleFont(fs, tier, colorKey, sizeOverride)
    if not fs or type(fs.SetFont) ~= "function" then return end
    local size = sizeOverride
    if not size and type(fs.GetFont) == "function" then
        local ok, _path, got = pcall(fs.GetFont, fs)
        if ok and type(got) == "number" and got > 0 then size = got end
    end
    local t = Skin.TEXT[tier or "body"] or Skin.TEXT.body
    local key = colorKey
    if key == nil then key = t.color end
    if key == false then key = nil end
    Skin:Font(fs, size or t.size, "pixel", nil, key)
end

-- ---------------------------------------------------------------------------
-- coinpickup —— 金币拾取窗（CoinPickupFrame：Blizzard_FrameXML 登录即建）
-- ---------------------------------------------------------------------------
-- 172×96：整张 UI-MoneyFrame 底图是帧自己的 region（Strip 区域趟压掉）；金币图标是 atlas
-- coin-gold / coin-silver（内容图标豁免，不会被剥成空白）；左右调整钮是 16×16 文件箭头 → PageArrow；
-- 确认 / 取消是 UIPanelButtonTemplate → button 档。
local function SkinCoinPickup()
    local frame = Skin:Need("CoinPickupFrame")
    if not frame then return end
    Skin:Strip(frame)
    Skin:Panel(frame, { bgAlpha = 0.96 })
    local text = Skin:Need("CoinPickupText")
    if text then Skin:TextTier(text, "body") end
    local okay = Skin:Need("CoinPickupOkayButton")
    if okay then M:Dress(okay, { as = "button" }) end
    local cancel = Skin:Need("CoinPickupCancelButton")
    if cancel then M:Dress(cancel, { as = "button" }) end
    Skin:PageArrow(Skin:Need("CoinPickupLeftButton"), "left")
    Skin:PageArrow(Skin:Need("CoinPickupRightButton"), "right")
end

M:Panel("coinpickup", { label = "金币拾取窗", group = "系统", apply = SkinCoinPickup,
    frames = { "CoinPickupFrame", "CoinPickupText", "CoinPickupOkayButton", "CoinPickupCancelButton",
        "CoinPickupLeftButton", "CoinPickupRightButton" } })

-- ---------------------------------------------------------------------------
-- timertracker —— 倒计时条（TimerTracker：Blizzard_FrameXML 登录即建、setAllPoints 常显）
-- ---------------------------------------------------------------------------
-- 子帧是运行期由 TimerTracker 自己 CreateFrame 出来的（TimerTrackerTimer1..N，模板 StartTimerBar）：
--   · child.bar 是 StatusBar：黑底贴图 / UI-CastingBar-Border 边框贴图 / bar.timeText 都在它身上；
--   · 大号倒计时数字与 GO 贴图是功能美术，保留。
-- 不钩 TimerTracker 的脚本槽：1 秒一趟 PollWatch，按 Widget:ChildrenInto 的复用缓冲枚举子帧，
-- 新条第一次见到时补皮（幂等标记 timerBarSkinned）。
local timerKids = {}
local timerBarRegions = {}
local function StyleTimerBar(child)
    if not child or Marked(child, "timerBarSkinned") then return end
    local bar = child.bar
    if not bar or type(bar.SetStatusBarTexture) ~= "function" then return end
    Mark(child, "timerBarSkinned", true)
    Widget:StatusBar(bar)
    local rn = Widget:RegionsInto(bar, timerBarRegions)
    for i = 1, rn do
        local r = timerBarRegions[i]
        if r and type(r.SetTexture) == "function" and type(r.SetFont) ~= "function"
            and not Skin.IsContentIcon(r) then
            Skin:Fade(r)
        end
    end
    if bar.timeText then Skin:TextTier(bar.timeText, "caption") end
end

local function TimerTrackerPass(frame)
    if not M.active or not frame then return end
    local n = Widget:ChildrenInto(frame, timerKids)
    for i = 1, n do StyleTimerBar(timerKids[i]) end
end

local function SkinTimerTracker()
    local frame = Skin:Need("TimerTracker")
    if not frame then return end
    TimerTrackerPass(frame)
    Widget:PollWatch(frame, TimerTrackerPass, 1)
end

M:Panel("timertracker", { label = "倒计时条", group = "系统", apply = SkinTimerTracker,
    frames = { "TimerTracker" } })

-- ---------------------------------------------------------------------------
-- clickbinding —— 点击绑定窗（ClickBindingFrame，Blizzard_ClickBindingUI，LoD）
-- ---------------------------------------------------------------------------
-- PortraitFrameTemplate 窗口：壳走 window 档（deep / templates / icons 全关 —— 列表是 WowScrollBoxList，
-- 行是池化按钮 + 图标，深扫会一路写进池化行）。逐项点名：三颗按钮 / 悬停施法勾选 / 悬停施法键下拉 /
-- MinimalScrollBar / 列表底衬（TooltipBackdropTemplate：自己的 NineSlice 剥掉后挂我们的凹槽底）。
-- 行（ClickBindingLineTemplate）里的文字与图标留给暴雪，不给池化行走任何写调用。
-- LoD：不声明 addons，靠 Skins.lua loosePass 在 Blizzard_ClickBindingUI 到达后重放。
local function SkinClickBinding()
    local frame = Skin:Need("ClickBindingFrame")
    if not frame then return end
    M:Dress(frame, {
        window = true, panel = { bgAlpha = 0.96 },
        deep = false, templates = false, icons = false,
    })
    if frame.SaveButton then M:Dress(frame.SaveButton, { as = "button" }) end
    if frame.AddBindingButton then M:Dress(frame.AddBindingButton, { as = "button" }) end
    if frame.ResetButton then M:Dress(frame.ResetButton, { as = "button" }) end
    if frame.EnableMouseoverCastCheckbox then Skin:CheckButton(frame.EnableMouseoverCastCheckbox) end
    if frame.MouseoverCastKeyDropdown then Skin:Dropdown(frame.MouseoverCastKeyDropdown) end
    if frame.ScrollBar then pcall(Skin.ScrollBar, Skin, frame.ScrollBar) end
    local bg = frame.ScrollBoxBackground
    if bg then
        Skin:Strip(bg)
        Skin:Panel(bg, { bgAlpha = 0.9 })
    end
end

M:Panel("clickbinding", { label = "点击绑定窗", group = "系统", apply = SkinClickBinding,
    frames = { "ClickBindingFrame" } })

-- ---------------------------------------------------------------------------
-- quickkeybind —— 快速按键模式窗（QuickKeybindFrame，Blizzard_QuickKeybind，登录即建、protected）
-- ---------------------------------------------------------------------------
-- 暴雪 Dialog 模板：frame.BG（DialogBorderTemplate：Bg 贴图 + NineSlice）、frame.Header
-- （DialogHeaderTemplate：LeftBG / CenterBG / RightBG + Text）、三颗 UIPanelButtonTemplate、一颗
-- UICheckButtonTemplate。帧本身 protected="true" ⇒ **不挂 ShowWatch / PollWatch**（不往受保护帧上装脚本），
-- 子件全是 XML 静态件，Apply 时一次到底。
local function SkinQuickKeybind()
    local frame = Skin:Need("QuickKeybindFrame")
    if not frame then return end
    Skin:Strip(frame)
    Skin:Panel(frame, { bgAlpha = 0.96 })
    if frame.BG then Skin:FadeHold(frame.BG) end
    local header = frame.Header
    if header then
        if header.LeftBG then Skin:FadeHold(header.LeftBG) end
        if header.RightBG then Skin:FadeHold(header.RightBG) end
        if header.CenterBG then Skin:FadeHold(header.CenterBG) end
        if header.Text then Skin:TextTier(header.Text, "title") end
    end
    if frame.InstructionText then Skin:TextTier(frame.InstructionText, "body") end
    if frame.CancelDescriptionText then Skin:TextTier(frame.CancelDescriptionText, "caption") end
    if frame.OutputText then Skin:TextTier(frame.OutputText, "section") end
    if frame.DefaultsButton then M:Dress(frame.DefaultsButton, { as = "button" }) end
    if frame.CancelButton then M:Dress(frame.CancelButton, { as = "button" }) end
    if frame.OkayButton then M:Dress(frame.OkayButton, { as = "button" }) end
    if frame.UseCharacterBindingsButton then Skin:CheckButton(frame.UseCharacterBindingsButton) end
end

M:Panel("quickkeybind", { label = "快速按键模式", group = "系统", apply = SkinQuickKeybind,
    frames = { "QuickKeybindFrame" } })

-- ---------------------------------------------------------------------------
-- nameplatestutorial —— 姓名板教程（NamePlatesTutorial，ButtonFrameTemplate，登录即建）
-- ---------------------------------------------------------------------------
-- 四张卡片插图（atlas tutorial-card-small-* 及其外框 tutorial-card-frame）是教程本体 → strip.keep 豁免；
-- 其余（整张 tutorial-background 底图）照常压掉、挂我们的底衬。卡片说明字（匿名 FontString）按 section 档。
local tutorialRegions = {}
local function KeepTutorialCard(region)
    local ok, atlas = pcall(region.GetAtlas, region)
    return ok and type(atlas) == "string" and atlas:find("^tutorial%-card%-") ~= nil
end

local function SkinNamePlatesTutorial()
    local frame = Skin:Need("NamePlatesTutorial")
    if not frame then return end
    M:Dress(frame, {
        window = true, panel = { bgAlpha = 0.96 },
        deep = false, templates = false, icons = false,
        strip = { keep = KeepTutorialCard },
    })
    local rn = Widget:RegionsInto(frame, tutorialRegions)
    for i = 1, rn do
        local r = tutorialRegions[i]
        if r and type(r.SetFont) == "function" and type(r.SetText) == "function" then
            Skin:TextTier(r, "section")
        end
    end
end

M:Panel("nameplatestutorial", { label = "姓名板教程", group = "系统", apply = SkinNamePlatesTutorial,
    frames = { "NamePlatesTutorial" } })

-- ---------------------------------------------------------------------------
-- centerwidget —— 屏幕中央控件框（UIWidgetCenterDisplayFrame，Blizzard_SharedWidgetFrames）
-- ---------------------------------------------------------------------------
-- Background 纯色贴图 + NineSlice 子框（Strip 覆盖）→ 挂我们的底衬；TitleContainer.Title 走 display 档；
-- CloseButton / ExtraButton 都是 UIPanelButtonTemplate → button 档；WidgetContainer 里的控件是内容，不深扫。
local function SkinCenterWidget()
    local frame = Skin:Need("UIWidgetCenterDisplayFrame")
    if not frame then return end
    Skin:Strip(frame)
    Skin:Panel(frame, { bgAlpha = 0.96 })
    local tc = frame.TitleContainer
    if tc and tc.Title then Skin:TextTier(tc.Title, "display") end
    if frame.CloseButton then M:Dress(frame.CloseButton, { as = "button" }) end
    if frame.ExtraButton then M:Dress(frame.ExtraButton, { as = "button" }) end
end

M:Panel("centerwidget", { label = "中央控件框", group = "系统", apply = SkinCenterWidget,
    frames = { "UIWidgetCenterDisplayFrame" } })

-- ---------------------------------------------------------------------------
-- encounterbar —— 遭遇 / 载具能量条（EncounterBar + 子帧 PlayerPowerBarAlt）
-- ---------------------------------------------------------------------------
-- EncounterBar 只是 VerticalLayoutFrame 排版容器（无美术）；画出来的是子帧 PlayerPowerBarAlt：
--   · background / fill / frame 三张贴图由暴雪每次更新 SetTexture 重设（不是 StatusBar，不能走
--     Widget:StatusBar）—— 只压装饰层 frame（FadeHold 每趟复检），底色 / 填充 / 闪光保持暴雪语义；
--   · 百分比字在 statusFrame.text（statusFrame 本身是 StatusBar）→ StatusBar 换剖面 + caption 档；
--   · 底衬挂在 PlayerPowerBarAlt 上（尺寸随更新变，Panel 锚在四条边上自动跟随）。
local function SkinEncounterBar()
    Skin:Need("EncounterBar")
    local bar = Skin:Need("PlayerPowerBarAlt")
    if not bar then return end
    Skin:Panel(bar, { bgAlpha = 0.9 })
    if bar.frame then Skin:FadeHold(bar.frame) end
    local sf = bar.statusFrame
    if sf then
        Widget:StatusBar(sf)
        if sf.text then Skin:TextTier(sf.text, "caption") end
    end
end

M:Panel("encounterbar", { label = "遭遇能量条", group = "系统", apply = SkinEncounterBar,
    frames = { "EncounterBar", "PlayerPowerBarAlt" } })

-- ---------------------------------------------------------------------------
-- multicast —— 图腾多施法条（MultiCastActionBarFrame，萨满专属）
-- ---------------------------------------------------------------------------
-- 条本体没有窗体装饰，风格全在按钮上的 UI-TotemBar 贴图（overlayTex / background / 高亮条）与 flyout
-- 的 top / middle 贴图 —— 属受保护动作条按钮子树（SecureActionButton 系）：只对**贴图**写 alpha，
-- 不碰属性、不关鼠标、不挂脚本、不换贴图（图标是内容；暴雪自己的 SetTexCoord 状态切换照常跑）。
local MULTICAST_SLOTS = {
    "MultiCastSlotButton1", "MultiCastSlotButton2", "MultiCastSlotButton3", "MultiCastSlotButton4",
}
local MULTICAST_ACTIONS = {
    "MultiCastActionButton1", "MultiCastActionButton2", "MultiCastActionButton3", "MultiCastActionButton4",
    "MultiCastActionButton5", "MultiCastActionButton6", "MultiCastActionButton7", "MultiCastActionButton8",
    "MultiCastActionButton9", "MultiCastActionButton10", "MultiCastActionButton11", "MultiCastActionButton12",
}

local function FadeTotemButton(frame)
    if not frame then return end
    if frame.overlayTex then Skin:Fade(frame.overlayTex) end
    if frame.background then Skin:Fade(frame.background) end
    if frame.HighlightTexture then Skin:Fade(frame.HighlightTexture) end
end

local function SkinMultiCast()
    local bar = Skin:Need("MultiCastActionBarFrame")
    if not bar then return end
    for i = 1, #MULTICAST_SLOTS do FadeTotemButton(Skin:Need(MULTICAST_SLOTS[i])) end
    for i = 1, #MULTICAST_ACTIONS do FadeTotemButton(Skin:Need(MULTICAST_ACTIONS[i])) end
    FadeTotemButton(Skin:Need("MultiCastSummonSpellButton"))
    FadeTotemButton(Skin:Need("MultiCastRecallSpellButton"))
    local flyout = Skin:Need("MultiCastFlyoutFrame")
    if flyout then
        if flyout.top then Skin:Fade(flyout.top) end
        if flyout.middle then Skin:Fade(flyout.middle) end
    end
    local close = Skin:Need("MultiCastFlyoutFrameCloseButton")
    if close and type(close.GetNormalTexture) == "function" then
        local ok, nt = pcall(close.GetNormalTexture, close)
        if ok and nt then Skin:Fade(nt) end
    end
end

M:Panel("multicast", { label = "图腾多施法条", group = "系统", apply = SkinMultiCast,
    frames = { "MultiCastActionBarFrame", "MultiCastFlyoutFrame", "MultiCastFlyoutFrameCloseButton",
        "MultiCastSummonSpellButton", "MultiCastRecallSpellButton", MULTICAST_SLOTS, MULTICAST_ACTIONS } })

-- ---------------------------------------------------------------------------
-- nativehud —— 原生 HUD 字幕与提示（区域名 · 团队警告 · 追踪导航 · 耐久纸娃娃）
-- ---------------------------------------------------------------------------
-- 都不是面板：区域名 / 团队警告 / 导航距离是纯 FontString，能对齐的是字形层级；耐久纸娃娃的每块贴图
-- 就是"哪件装备坏了"（红黄状态）的功能美术 —— 不剥不换，只垫一块略外扩的深色底衬托（Edit Mode
-- 移动 / 缩放时底衬跟着帧走）。
-- RaidWarningFrame：字串来自 fontStringPool（运行期 Acquire / Release 的 FontString 池，默认
-- GameFontNormalHuge）。不钩池：可见期 0.5 秒一趟 PollWatch 只读 EnumerateActive，对"字体路径还不是
-- 我们那条"的字串按**当前字号**换家族 —— 这样 FadingFrame 的 SetTextHeight 缩放照常跑，颜色也保留
-- 暴雪写的聊天类型色（警告红 / 首领表情黄）。
local pixelFont
local function RaidWarningWalkPool(pool)
    for fs in pool:EnumerateActive() do
        if fs and type(fs.GetFont) == "function" then
            local ok, path, size = pcall(fs.GetFont, fs)
            if ok then
                if not pixelFont then
                    local Media = ns.Media
                    pixelFont = (Media and Media.font and Media.font.pixel) or ""
                end
                local same = type(path) == "string" and pixelFont ~= "" and path:lower() == pixelFont:lower()
                if not same then
                    local sz = (type(size) == "number" and size > 0) and size or 24
                    Skin:Font(fs, sz, "pixel")
                end
            end
        end
    end
end

local function RaidWarningPass(frame)
    if not M.active or not frame then return end
    local pool = frame.fontStringPool
    if not pool or type(pool.EnumerateActive) ~= "function" then return end
    pcall(RaidWarningWalkPool, pool)
end

local function SkinNativeHud()
    -- 区域名字幕：帧只是 128×128 的锚点容器（无美术），字串是四个全局 FontString。
    Skin:Need("ZoneTextFrame")
    Skin:Need("SubZoneTextFrame")
    RestyleFont(Skin:Need("ZoneTextString"), "display", "edge")
    RestyleFont(Skin:Need("PVPInfoTextString"), "section", "edge")
    RestyleFont(Skin:Need("SubZoneTextString"), "title", "edge")
    RestyleFont(Skin:Need("PVPArenaTextString"), "section", "edge")

    local raid = Skin:Need("RaidWarningFrame")
    if raid then
        RaidWarningPass(raid)
        Widget:PollWatch(raid, RaidWarningPass, 0.5)
    end

    local super = Skin:Need("SuperTrackedFrame")
    if super and super.DistanceText then RestyleFont(super.DistanceText, "caption", "bright") end

    local dur = Skin:Need("DurabilityFrame")
    if dur then Skin:Panel(dur, { bgAlpha = 0.78, inset = -20 }) end
end

M:Panel("nativehud", { label = "原生 HUD 字幕 / 提示", group = "系统", apply = SkinNativeHud,
    frames = {
        "ZoneTextFrame", "ZoneTextString", "PVPInfoTextString",
        "SubZoneTextFrame", "SubZoneTextString", "PVPArenaTextString",
        "RaidWarningFrame", "SuperTrackedFrame", "DurabilityFrame",
    } })
