-- Modules/Skins/Quest.lua
-- Questing windows: the quest log (standalone QuestLogFrame on clients that still have one) and the NPC quest / gossip dialog windows.
-- Quest *content* (objective text, reward icons) is deliberately left alone -- only the frame's own chrome is faded, so item buttons keep working.

local ADDON_NAME, ns = ...

local M = ns.Skins
local Media = ns.Media
local Widget = ns.Widget
local Skin = ns.Skin

-- 阅读型窗口一档 0.96（DESIGN-LANGUAGE §2 独立一档）：任务日志 / 任务详情 / 剧情 / 书信。对话框那档 0.97
-- 是"挡操作、压世界"用的，阅读窗比常规窗口更实又不像弹窗闷。声明必须在最前面：Show 回调也要用（local 先声明后引用）。
local READ_ALPHA = 0.96

-- 任务对话框分两档底色：**窗口那层（frame.bg）**用皮肤背板 `Skin:Panel`，**正文凹槽（insetFrame.bg）**用
-- surface `lost`（#444141）。织纹锚到正文凹槽矩形（QuestFrameInset）；四块面板 384x512 超尺寸，所以凹槽底与
-- 织纹都**不跟面板尺寸走**。凹槽那档走共享 API `Skin:InsetWell`。
local WEAVE_SIZE = 64
-- ADD 混合会把下面那层提亮：0.30 时窗口那道主题边框读不出来，0.20 留得住（实机定的档）。
local WEAVE_ALPHA = 0.20
local WEAVE_COLOR = { 0.55, 0.53, 0.50 }
-- 正文凹槽底与窗口同一 solidity，差别只在色阶（panel vs lost）。
local INSET_ALPHA = READ_ALPHA

local Mark = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

-- 按织纹覆盖的矩形重算 texcoord（两轴同一密度 → 45° 不变形）。box = 织纹锚的那个框（窗口，不是面板：
-- 面板超尺寸，且刚 SetPoint 完 region 尺寸可能还没结算）。box 读不出来时退回织纹自己的尺寸。
local function UpdateWeave(weave, box)
    if not weave then return end
    local tex = Media.texture["monet_stripe_weave"]
    if not tex then return end
    weave:SetTexture(tex, "REPEAT", "REPEAT")
    local mult = Media:Mult()
    local w, h = 0, 0
    if box then
        local okW, bw = pcall(box.GetWidth, box)
        local okH, bh = pcall(box.GetHeight, box)
        if okW and okH then w, h = bw or 0, bh or 0 end
    end
    if w <= 0 or h <= 0 then
        local okW, ww = pcall(weave.GetWidth, weave)
        local okH, wh = pcall(weave.GetHeight, weave)
        if okW and okH then w, h = ww or 0, wh or 0 end
    end
    if w > 0 and h > 0 and mult > 0 then
        local cols = w / (mult * WEAVE_SIZE)
        local v0 = 1 / WEAVE_SIZE
        local v1 = v0 + h / (mult * WEAVE_SIZE)
        weave:SetTexCoord(0, cols, v0, v1)
    end
end

-- 递归提亮暗色 FontString（暴雪正文 0,0,0 / 深棕）。每步都 pcall：任务面板里有受保护子控件，`GetObjectType` /
-- `GetChildren` 会抛 "forbidden object"，一条抛错就中断半棵树。
local function BrightenTree(f)
    if not f or type(f.GetObjectType) ~= "function" then return end
    local okKind, kind = pcall(f.GetObjectType, f)
    if okKind and kind == "FontString" then
        local ok, r, g, b = pcall(f.GetTextColor, f)
        if ok and r and r < 0.55 and g < 0.55 and b < 0.55 then
            pcall(f.SetTextColor, f, 0.88, 0.86, 0.82, 1)
        end
    end
    if type(f.GetChildren) == "function" then
        local ok, kids = ns.Widget:ChildrenOf(f)
        if ok and kids then
            for i = 1, #kids do BrightenTree(kids[i]) end
        end
    end
end

-- 织纹要覆盖的框 = 正文凹槽（Skin:FindInset 认的那块）；没有 inset 退回窗口（面板超尺寸，锚它会画到窗口外）。
local function ContentHost(panel)
    local ok, win = pcall(panel.GetParent, panel)
    if not ok or not win then return panel end
    local inset = Skin:FindInset(win)
    if inset then return inset end
    if Widget:Readable(win) then return win end
    return panel
end

local function AnchorWeave(weave, panel)
    local host = ContentHost(panel)
    weave:ClearAllPoints()
    weave:SetPoint("TOPLEFT", host, "TOPLEFT")
    weave:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT")
    return host
end

local function WeavePanel(panel)
    if not panel then return end

    -- 去掉暴雪原始贴图和边框（四块 parchment 底 + Material 角件都是面板自己的 region，Strip 够得到）
    ns.Skin:Strip(panel)

    -- 斜纹层：monet_stripe_weave + ADD 柔光，锚到正文凹槽矩形（见 AnchorWeave），不盖窗口边。
    local weave = Marked(panel, "questWeave")
    if not weave then
        weave = panel:CreateTexture(nil, "BACKGROUND", nil, -1)
        weave:SetBlendMode("ADD")
        Mark(panel, "questWeave", weave)
    end
    UpdateWeave(weave, AnchorWeave(weave, panel))
    weave:SetVertexColor(WEAVE_COLOR[1], WEAVE_COLOR[2], WEAVE_COLOR[3], WEAVE_ALPHA)

    BrightenTree(panel)
end

-- 任务窗口的四块正文底板：换肤一次，暴雪 Show 之后再提亮一次（任务数据是 Show 后才塞进来的）。
local QUEST_PANELS = {
    "QuestFrameGreetingPanel", "QuestFrameProgressPanel",
    "QuestFrameRewardPanel", "QuestFrameDetailPanel",
}

-- 正文是挂在窗口外的全局 FontString。实机：十个里只有三个有实名（`QuestProgressText` /
-- `QuestProgressRequiredItemsText` / `QuestProgressRequiredMoneyText`），其余七个在 1.60 不存在
-- ⇒ 只提亮这三条，其他正文颜色交给面板侧（织纹 + 剥原美术）。没实名证据的名字只会在 diagnose 报假缺失。
local QUEST_FONTS = {
    "QuestProgressText", "QuestProgressRequiredItemsText", "QuestProgressRequiredMoneyText",
}

-- 模块级函数 = 稳定引用：SkinQuestFrame 会被 QUEST_LOG_UPDATE 反复触发，闭包会每次多挂一条回调。
local function BrightenQuestPanels()
    -- 窗口那一层背板（frame.bg）：不是面板的（面板超尺寸，见 WEAVE_SIZE 上方那段）。
    local window = Skin.With("questframe", function() return Skin:Need("QuestFrame") end)
    Skin:Panel(window, { bgAlpha = READ_ALPHA })
    -- 正文凹槽那一层（insetFrame.bg，lost 档 + 凹槽边框）：QuestFrame 的 inset 是懒建的，所以在 Show 路径补。
    Skin:InsetWell(window, { bgAlpha = INSET_ALPHA })
    -- 四块面板按任务内容懒建/换，Apply 时可能还没落地 ⇒ 整段重跑（Strip / 织纹都靠标记去重，幂等）。
    M:Controls(QUEST_PANELS, WeavePanel)
    -- 正文是挂在窗口外的全局 FontString，也要一起提亮。
    M:Controls(QUEST_FONTS, function(fs)
        local ok, r, g, b = pcall(fs.GetTextColor, fs)
        if ok and r and r < 0.55 and g < 0.55 and b < 0.55 then
            pcall(fs.SetTextColor, fs, 0.88, 0.86, 0.82, 1)
        end
    end)
end

local function HookQuestBrighten(frame)
    M:HookShow(frame, BrightenQuestPanels)
end

-- 1.60 没有 `GossipGreetingButton1..8` / `GossipGreetingScrollFrame`：对话选项是 `GossipFrame` 内 `ScrollBox`
-- 的运行期行，由窗口件 + `QuestFrameGreetingPanel` 接住。

-- 1.60 实名：任务详情窗是 `QuestLogPopupDetailFrame` 一族（`…AbandonButton` / `…CloseButton` / `…Inset` /
-- `…ScrollFrame` / `…ShareButton` / `…TrackButton`）。`QuestLogFrame` / `QuestLogDetailFrame` 与两个页签**都没有实名**。
local QUESTLOG_BUTTONS = {
    "QuestLogPopupDetailFrameAbandonButton", "QuestLogPopupDetailFrameShareButton",
    "QuestLogPopupDetailFrameTrackButton",
}

local QUESTLOG_SCROLLS = { "QuestLogPopupDetailFrameScrollFrame" }

--- 任务详情窗的正文凹槽斜纹：与 QuestFrame 四块正文面板同一条语言。Inset 懒建 ⇒ 走 HookShow 补。
local function WeaveQuestLogDetail(frame)
    Skin:InsetWell(frame, { bgAlpha = INSET_ALPHA, weave = 0.10 })
end

local function SkinQuestLog()
    M:Dress("QuestLogPopupDetailFrame", {
        window = true, inset = true, panel = { bgAlpha = READ_ALPHA }, deep = true,
        -- 这扇窗的肖像没处理过（`marked=nil`、`tc=0..1`、左溢 5 / 顶溢 7）⇒ 本档补 portrait。
        portrait = true,
    })
    M:Dress(QUESTLOG_BUTTONS, { as = "button" })
    M:Dress(QUESTLOG_SCROLLS, { as = "scroll" })
    local detail = Skin.With("questlog", function() return Skin:Need("QuestLogPopupDetailFrame") end)
    if detail then M:HookShow(detail, WeaveQuestLogDetail) end
end

-- `QuestFramePushQuestButton` 在 1.60 没有实名 ⇒ 摘掉，其余五颗存在。
local QUESTFRAME_BUTTONS = {
    "QuestFrameAcceptButton", "QuestFrameDeclineButton", "QuestFrameCompleteButton",
    "QuestFrameCompleteQuestButton", "QuestFrameGoodbyeButton",
}

-- `GossipGreetingScrollFrame` / `QuestInfoObjectiveScrollFrame` 无实名：滚动区是 `ScrollBox` + `MinimalScrollBar`
-- 的无名子件，由 GossipFrame / QuestFrame 的深扫接。
local QUESTFRAME_SCROLLS = { "QuestProgressScrollFrame" }

local function SkinQuestFrame()
    M:Dress("QuestFrame", { window = true, panel = { bgAlpha = READ_ALPHA }, portrait = true })
    M:Dress(QUESTFRAME_BUTTONS, { as = "button" })
    M:Dress(QUESTFRAME_SCROLLS, { as = "scroll" })

    -- 正文四块面板：剥原美术 + 锚在窗口矩形上的织纹 + 提亮文字。
    BrightenQuestPanels()

    -- Show 后再跑一次（暴雪 quest 数据是 Show 后才塞的，面板也可能是那时候才建出来）。
    HookQuestBrighten(Skin:Need("QuestFrame"))

    -- gossip 显示的是 `GossipFramePortrait`（与 `ClassTrainerFramePortrait` 是两个肖像），以前只点了训练师 ⇒ 这里补上。
    M:Dress("GossipFrame", { window = true, inset = true, panel = { bgAlpha = READ_ALPHA }, deep = true, portrait = true })
    -- **取消按钮（GOODBYE）必须点名**：它在 `GossipFrame.GreetingPanel` 里（父链两深），而 `deep = true` 只开
    -- "要不要扫"，深度读 `opts.deepRows`（未设 = **一层**）；GossipFrame 直接子件里没有 Button ⇒ 不点名就扫不到。
    -- 放开深度会把对话选项的运行期行一并重铺。
    M:Buttons({ "GossipFrame.GreetingPanel.GoodbyeButton" }, { thickness = 1 })
    M:Dress(QUESTFRAME_SCROLLS, { as = "scroll" })
end

-- The quest objective tracker that sits under the minimap: no tabs and no chrome of its own, just a header, a scroll and tracker blocks.
local TRACKER_HEADERS = { "ObjectiveTrackerHeader", "QuestLogObjectiveHeader" }

-- 追踪框每次显示都会重建/复用里面的行，所以显示时补扫滚动条、再压一次原底板。模块级函数避免重复登记。
local function RepressObjectiveTracker()
    Skin.With("objectivetracker", function()
        local tracker = Skin:Need("ObjectiveTrackerFrame")
        if not tracker then return end
        M:SkinScrollsIn(tracker)
        ns.Skin:Strip(tracker, { regions = false, backdrops = true })
    end)
end

local function SkinObjectiveTracker()
    local tracker = Skin:Need("ObjectiveTrackerFrame")
    if not tracker then return end

    -- QuestTracker 模块默认开着，并把暴雪的追踪框整个隐藏、自己画一份（QuestTracker.lua:305）。给玩家永远看不见的
    -- 框架换皮不只是白做 —— 它会把这个框架染成我们的，之后暴雪布局代码里读光环就被拒，实机报过：
    -- `GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted by 'MonetUI'`（Blizzard_MawBuffs）。
    if ns:IsModuleEnabled("QuestTracker") then return end

    -- Only the header: the blocks below it are content and must stay legible.
    M:Controls(TRACKER_HEADERS, function(header)
        local text = header.Text or (type(header.GetName) == "function"
            and header:GetName() and _G[header:GetName() .. "Text"])
        -- section 档（12/edge）：追踪框头是分区头语义，散写的 12/edge 收进统一入口。
        if text then ns.Skin:TextTier(text, "section") end
    end)

    M:HookShow(tracker, RepressObjectiveTracker)
end

M:Panel("objectivetracker", {
    label = "目标追踪",
    group = "任务",
    apply = SkinObjectiveTracker,
    -- `ObjectiveTrackerHeader` / `QuestLogObjectiveHeader` 在本客户端都不存在（标题是匿名 FontString）⇒ 不进名单。
    frames = { "ObjectiveTrackerFrame" },
})

M:Panel("questlog", {
    label = "任务日志",
    group = "任务",
    apply = SkinQuestLog,
    frames = {
        "QuestLogPopupDetailFrame", QUESTLOG_BUTTONS, QUESTLOG_SCROLLS,
    },
})

M:Panel("questframe", {
    label = "任务 / 对话窗口",
    group = "任务",
    apply = SkinQuestFrame,
    frames = {
        "QuestFrame", "GossipFrame",
        -- 对话窗那颗取消钮在 `GreetingPanel` 里（两深，`deep` 扫不到），单独点名补的
        "GossipFrame.GreetingPanel.GoodbyeButton",
        QUEST_PANELS, QUEST_FONTS, QUESTFRAME_BUTTONS, QUESTFRAME_SCROLLS,
    },
})

-- The windows are load-on-demand and rebuilt as quests change; re-apply.
-- 2026-12-22：两个门 —— ① 只在**真的开着**的时候重跑（`QUEST_LOG_UPDATE` 在任务推进时连发，
-- 关着窗重跑等于每拍白扫一遍整窗 + 四块正文面板）；② 0.5 秒合并窗口（同一批 update 只跑最后一趟）。
-- 隐藏窗口**不会因此变裸**：`M:Apply` 自己会在整档都藏着时挂 ShowWatch，第一次显示就补跑
-- （Skins.lua:189），LoD 重建另有 ADDON_LOADED 逐包重跑。
local QUEST_REFRESH_MIN = 0.5
local questRefreshAt, questRefreshPending = 0, false

local function QuestWindowOpen(frame)
    if not frame then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    return ok and ns.Secrets.Bool(shown, false)
end

local function RefreshQuestWindows()
    questRefreshAt = GetTime() or 0
    if QuestWindowOpen(Skin:Need("QuestLogPopupDetailFrame")) then
        M:Apply(M.byKey.questlog)
    end
    if QuestWindowOpen(Skin:Need("QuestFrame")) or QuestWindowOpen(Skin:Need("GossipFrame")) then
        M:Apply(M.byKey.questframe)
    end
end

M:OnEvent("QUEST_LOG_UPDATE", function()
    local now = GetTime() or 0
    local since = now - questRefreshAt
    if since >= QUEST_REFRESH_MIN then
        RefreshQuestWindows()
    elseif not questRefreshPending then
        questRefreshPending = true
        C_Timer.After(QUEST_REFRESH_MIN - since, function()
            questRefreshPending = false
            RefreshQuestWindows()
        end)
    end
end)

-- 书籍 / 信件正文阅读窗：UIPanels_Game 的 [Family] ItemTextFrame 无 game-type 门控，本客户端存在。
local function SkinItemText()
    M:Dress("ItemTextFrame", {
        window = true,
        inset = true,
        panel = { bgAlpha = READ_ALPHA },
        buttons = { "ItemTextNextPageButton", "ItemTextPrevPageButton" },
        scrolls = { "ItemTextScrollFrame" },
    })
    Skin:PageArrow(Skin:Need("ItemTextPrevPageButton"), "left")
    Skin:PageArrow(Skin:Need("ItemTextNextPageButton"), "right")
end

M:Panel("itemtext", { label = "书籍 / 阅读", group = "任务", apply = SkinItemText,
    frames = {
        "ItemTextFrame", "ItemTextFrame.CloseButton",
        "ItemTextNextPageButton", "ItemTextPrevPageButton", "ItemTextScrollFrame",
    } })
