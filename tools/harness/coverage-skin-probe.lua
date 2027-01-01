-- coverage-skin-probe.lua
-- 用 Modules/Skins/Coverage.lua 的真实源码 + 按 camelot XML 捏的假框，核对四档新皮肤（pvp / playerchoice /
-- iteminteraction / tutorial）：
--   · 面板都注册上了、frames 名单非空；
--   · pvp 只压壳：chrome 不超过 depth 1，scrollCategories 单独 depth 0，**绝不碰 scrollBox 与池化行**；
--   · playerchoice 的选项池按池接口枚举 → 压装饰 + 挂底衬 + 换按钮（第二趟不重复挂）；
--   · iteminteraction / tutorial 点名的字段与控件都走到了。
--   lua tools/harness/coverage-skin-probe.lua

local root = arg[1] or "."
local chunk, err = loadfile(root .. "/Modules/Skins/Coverage.lua")
assert(chunk, "Coverage.lua 读不出来: " .. tostring(err))

local failures = 0
local function check(label, ok)
    if not ok then failures = failures + 1 end
    print((ok and "  [OK]   " or "  [FAIL] ") .. label)
end

-- 记录器：Skin / M / Widget 的每个方法都把 (名字, 目标, 参数) 记进 calls
local calls = {}
local function rec(name)
    return function(_, obj, a, b)
        calls[#calls + 1] = { name = name, obj = obj, a = a, b = b }
    end
end
local function countCalls(name, obj)
    local n = 0
    for i = 1, #calls do
        if calls[i].name == name and (obj == nil or calls[i].obj == obj) then n = n + 1 end
    end
    return n
end
local function called(name, obj)
    for i = 1, #calls do
        if calls[i].name == name and (obj == nil or calls[i].obj == obj) then return calls[i] end
    end
    return nil
end

local marks = {}
local ns = {}
ns.Mark = function(self, o, k, v) marks[o] = marks[o] or {}; marks[o][k] = v end
ns.Marked = function(self, o, k) return marks[o] and marks[o][k] or nil end

local panels = {}
local M = { Dress = rec("Dress"), active = true }
function M:Panel(key, opts) panels[key] = opts end
ns.Skins = M

local frames = {}
local Skin = {
    Need = function(_, name) return frames[name] end,
    Strip = rec("Strip"), Panel = rec("Panel"), TextTier = rec("TextTier"),
    CloseButton = rec("CloseButton"), ScrollBar = rec("ScrollBar"), FadeHold = rec("FadeHold"),
    FadeChrome = rec("FadeChrome"), HidePortraits = rec("HidePortraits"), Tab = rec("Tab"),
    ScrollFrame = rec("ScrollFrame"), PageArrow = rec("PageArrow"),
    Fade = rec("Fade"), CheckButton = rec("CheckButton"), Dropdown = rec("Dropdown"),
    IsContentIcon = function() return false end,
    TEXT = {
        body = { size = 12, color = "neutral" }, caption = { size = 10, color = "neutral" },
        section = { size = 12, color = "edge" }, title = { size = 15, color = "edge" },
        display = { size = 24, color = "edge" },
    },
    Font = function(_, fs, size, key, _flags, colorKey)
        calls[#calls + 1] = { name = "Font", obj = fs, a = size, b = colorKey, key = key }
        if fs and type(fs.SetFont) == "function" then pcall(fs.SetFont, fs, "Assets\\Fonts\\Pingfangpixel.ttf", size, "") end
    end,
}
ns.Skin = Skin

local Widget = { Readable = function() return true end }
Widget.ShowWatch = function(_, frame, fn) calls[#calls + 1] = { name = "ShowWatch", obj = frame, a = fn } end
Widget.PollWatch = function(_, frame, fn, interval)
    calls[#calls + 1] = { name = "PollWatch", obj = frame, a = fn, b = interval }
end
Widget.StatusBar = rec("StatusBar")
Widget.ChildrenInto = function(_, frame, out)
    local k = frame and frame.kids or {}
    for i = 1, #k do out[i] = k[i] end
    out.n = #k
    return #k
end
Widget.RegionsInto = function(_, frame, out)
    local k = frame and frame.regions or {}
    for i = 1, #k do out[i] = k[i] end
    out.n = #k
    return #k
end
ns.Widget = Widget
ns.Media = { font = { pixel = "Assets\\Fonts\\Pingfangpixel.ttf" } }

chunk("MonetUI", ns)

-- 面板注册
check("四个面板都注册了", panels.pvp and panels.playerchoice and panels.iteminteraction and panels.tutorial)
check("pvp frames 名单含两张面板与页签常量", panels.pvp and #panels.pvp.frames >= 2 and panels.pvp.frames[3] ~= nil)
check("tutorial frames 名单非空", panels.tutorial and #panels.tutorial.frames >= 5)

------------------------------------------------------------------ pvp
-- 按 camelot XML 捏的字段（字段名大小写两扇窗不同）
local scrollBox = { name = "scrollBox" }
local scrollBarR = { name = "scrollBar" }
local scrollCats = { name = "scrollCategories" }            -- 子框（StoneBg），可压
local leaveBtn = { name = "leaveButton" }
local results = {
    name = "PVPMatchResults",
    CloseButton = { name = "CloseButton" },
    HeaderContainer = { Text = { name = "HeaderText" } },
    content = { scrollCategories = scrollCats, scrollBox = scrollBox, scrollBar = scrollBarR },
    buttonContainer = { leaveButton = leaveBtn },
}
local scrollBoxS = { name = "ScrollBox" }
local scrollBarS = { name = "ScrollBar" }
local scoreBody = { ScrollBox = scrollBoxS, ScrollBar = scrollBarS, ScrollCategories = { name = "ScrollCategories" } }
local scoreboard = {
    name = "PVPMatchScoreboard",
    ClosePanelButton = { name = "ClosePanelButton" },
    HeaderContainer = { Text = { name = "HeaderText2" } },
    Content = scoreBody,
}
frames.PVPMatchResults = results
frames.PVPMatchScoreboard = scoreboard
for i = 1, 3 do
    frames["PVPScoreFrameTab" .. i] = { name = "PVPScoreFrameTab" .. i }
    frames["PVPScoreboardTab" .. i] = { name = "PVPScoreboardTab" .. i }
end
local tabsSeen = 0
local origTab = Skin.Tab
Skin.Tab = function(self, tab) tabsSeen = tabsSeen + 1; return origTab(self, tab) end

calls = {}
assert(pcall(panels.pvp.apply))
check("Results: Strip / Panel / HidePortraits 都走了",
    countCalls("Strip", results) == 1 and countCalls("Panel", results) == 1 and countCalls("HidePortraits", results) == 1)
check("Results: 标题走 title 档、关闭钮换皮",
    called("TextTier", results.HeaderContainer.Text) ~= nil and countCalls("CloseButton", results.CloseButton) == 1)
check("Results: 滚动条 + 离开按钮", countCalls("ScrollBar", scrollBarR) == 1 and countCalls("Dress", leaveBtn) == 1)
check("Scoreboard: 关闭钮 ClosePanelButton、滚动条 ScrollBar",
    countCalls("CloseButton", scoreboard.ClosePanelButton) == 1 and countCalls("ScrollBar", scrollBarS) == 1)
check("六颗页签都换成我们的页签", tabsSeen == 6)
check("两张面板各挂一次 ShowWatch（可见期复检）",
    countCalls("ShowWatch", results) == 1 and countCalls("ShowWatch", scoreboard) == 1)

local depthOK, touchedScrollBox = true, false
for i = 1, #calls do
    local c = calls[i]
    if c.obj == scrollBox or c.obj == scrollBoxS then touchedScrollBox = true end
    if c.name == "FadeChrome" then
        local d = c.a and c.a.depth or 0
        if d > 1 then depthOK = false end
    end
    if c.obj == scrollBarR and c.name == "FadeChrome" then depthOK = depthOK end
end
check("chrome 深度一律 ≤ 1（不走进池化行）", depthOK)
check("滚动区的 ScrollBox 一个写调用都没碰", not touchedScrollBox)
local catsCall = called("FadeChrome", scrollCats)
check("scrollCategories(StoneBg) 单独 depth 0 补一趟", catsCall ~= nil and catsCall.a and catsCall.a.depth == 0)

------------------------------------------------------------------ playerchoice
local optBg, optRibbon, optBtn = { name = "optBg" }, { name = "optRibbon" }, { name = "optBtn" }
local opt = {
    name = "option1",
    Background = optBg,
    Header = { Ribbon = optRibbon },
    OptionButtonsContainer = {
        buttonFramePool = {
            EnumerateActive = function()
                local done = false
                return function()
                    if done then return nil end
                    done = true
                    return { Button = optBtn }
                end
            end,
        },
    },
}
local pools = {
    EnumerateActiveByTemplate = function(_, tpl)
        local done = false
        return function()
            if done or tpl ~= "PlayerChoiceNormalOptionTemplate" then return nil end
            done = true
            return opt
        end
    end,
}
local choice = {
    name = "PlayerChoiceFrame",
    BorderOverlay = { name = "BorderOverlay" },
    Background = { name = "Background" },
    BorderLayerModelScene = { name = "ModelScene" },
    Header = { Texture = { name = "HeaderTex" } },
    Title = { Left = { name = "L" }, Right = { name = "R" }, Middle = { name = "M" }, Text = { name = "T" } },
    optionFrameTemplate = "PlayerChoiceNormalOptionTemplate",
    optionPools = pools,
}
frames.PlayerChoiceFrame = choice

calls = {}
marks = {}
assert(pcall(panels.playerchoice.apply))
check("PlayerChoice: window 档 Dress（deep/templates/icons 都关）",
    (function() local c = called("Dress", choice); return c and c.a and c.a.window == true and c.a.deep == false
        and c.a.templates == false and c.a.icons == false end)())
check("PlayerChoice: 装饰层走 FadeHold、标题走 title 档",
    countCalls("FadeHold", choice.BorderOverlay) == 1 and countCalls("FadeHold", choice.Background) == 1
    and countCalls("FadeHold", choice.BorderLayerModelScene) == 1 and countCalls("FadeHold", choice.Title.Left) == 1
    and called("TextTier", choice.Title.Text) ~= nil)
local poll = called("PollWatch", choice)
check("PlayerChoice: 选项池 PollWatch 1 秒一趟", poll ~= nil and poll.b == 1 and type(poll.a) == "function")

local before = #calls
poll.a(choice)
check("选项池枚举：压 Background / Ribbon 并挂底衬",
    countCalls("FadeHold", optBg) == 1 and countCalls("FadeHold", optRibbon) == 1 and countCalls("Panel", opt) == 1)
check("选项按钮换成我们的按钮", countCalls("Dress", optBtn) == 1 and called("Dress", optBtn).a.as == "button")
poll.a(choice)
check("第二趟不重复挂底衬 / 不重复换按钮（幂等）", countCalls("Panel", opt) == 1 and countCalls("Dress", optBtn) == 1)

------------------------------------------------------------------ iteminteraction
local btnFrame = { name = "ButtonFrame", ActionButton = { name = "ActionButton" } }
local itemFrame = { name = "ItemInteractionFrame", ButtonFrame = btnFrame }
frames.ItemInteractionFrame = itemFrame
calls = {}
assert(pcall(panels.iteminteraction.apply))
check("ItemInteraction: window+deep 档 Dress",
    (function() local c = called("Dress", itemFrame); return c and c.a and c.a.window == true and c.a.deep == true end)())
check("ItemInteraction: ButtonFrame 剥过、ActionButton 换成按钮",
    countCalls("Strip", btnFrame) == 1 and countCalls("Dress", btnFrame.ActionButton) == 1)

------------------------------------------------------------------ tutorial
local tut = { name = "TutorialFrame" }
local tTitle, tText = { name = "TutorialFrameTitle" }, { name = "TutorialFrameText" }
local tOkay, tScroll = { name = "TutorialFrameOkayButton" }, { name = "TutorialFrameTextScrollFrame" }
local tPrev, tNext = { name = "TutorialFramePrevButton" }, { name = "TutorialFrameNextButton" }
frames.TutorialFrame = tut
frames.TutorialFrameTitle, frames.TutorialFrameText = tTitle, tText
frames.TutorialFrameOkayButton, frames.TutorialFrameTextScrollFrame = tOkay, tScroll
frames.TutorialFramePrevButton, frames.TutorialFrameNextButton = tPrev, tNext
calls = {}
assert(pcall(panels.tutorial.apply))
check("Tutorial: window 档 + deep 关（翻页钮不被通用按钮档吃）",
    (function() local c = called("Dress", tut); return c and c.a and c.a.window == true and c.a.deep == false end)())
check("Tutorial: 标题 / 正文分档", called("TextTier", tTitle) ~= nil and called("TextTier", tText) ~= nil)
check("Tutorial: 关闭按钮由引擎回退（不显式调 CloseButton）", countCalls("CloseButton") == 0)
check("Tutorial: 确认钮换按钮、滚动框换皮、两侧翻页走 PageArrow",
    countCalls("Dress", tOkay) == 1 and countCalls("ScrollFrame", tScroll) == 1
    and countCalls("PageArrow", tPrev) == 1 and countCalls("PageArrow", tNext) == 1
    and called("PageArrow", tPrev).a == "left" and called("PageArrow", tNext).a == "right")

------------------------------------------------------------------ 第二轮：新增面板注册
check("第二轮 9 个面板都注册了", (function()
    for _, k in ipairs({ "coinpickup", "timertracker", "clickbinding", "quickkeybind",
        "nameplatestutorial", "centerwidget", "encounterbar", "multicast", "nativehud" }) do
        if not panels[k] then return false end
    end
    return true
end)())

-- 假 FontString：记录当前字体路径 / 字号，供 RaidWarning / RestyleFont 的"按当前字号换家族"逻辑用
local function mkFontString(path, size)
    local fs = { curPath = path, curSize = size }
    fs.SetFont = function(self, p, s) self.curPath, self.curSize = p, s end
    fs.GetFont = function(self) return self.curPath, self.curSize end
    fs.SetText = function() end
    fs.GetText = function() return "" end
    return fs
end

------------------------------------------------------------------ coinpickup
local coin = { name = "CoinPickupFrame" }
local coinText = { name = "CoinPickupText" }
local coinOk, coinCancel = { name = "CoinPickupOkayButton" }, { name = "CoinPickupCancelButton" }
local coinL, coinR = { name = "CoinPickupLeftButton" }, { name = "CoinPickupRightButton" }
frames.CoinPickupFrame, frames.CoinPickupText = coin, coinText
frames.CoinPickupOkayButton, frames.CoinPickupCancelButton = coinOk, coinCancel
frames.CoinPickupLeftButton, frames.CoinPickupRightButton = coinL, coinR
calls = {}
assert(pcall(panels.coinpickup.apply))
check("CoinPickup: Strip + Panel + 正文档", countCalls("Strip", coin) == 1 and countCalls("Panel", coin) == 1
    and countCalls("TextTier", coinText) == 1)
check("CoinPickup: 确认/取消换按钮、左右箭头走 PageArrow",
    countCalls("Dress", coinOk) == 1 and countCalls("Dress", coinCancel) == 1
    and called("PageArrow", coinL).a == "left" and called("PageArrow", coinR).a == "right")

------------------------------------------------------------------ timertracker
local timerTex = { name = "borderTex", SetTexture = function() end }
local timerFs = { name = "timeText" }
local timerBar = {
    SetStatusBarTexture = function() end, SetStatusBarColor = function() end,
    regions = { timerTex, timerFs }, timeText = timerFs,
}
local timerChild = { name = "TimerTrackerTimer1", bar = timerBar }
local timerFrame = { name = "TimerTracker", kids = { timerChild } }
frames.TimerTracker = timerFrame
calls, marks = {}, {}
assert(pcall(panels.timertracker.apply))
local timerPoll = called("PollWatch", timerFrame)
check("TimerTracker: PollWatch 1 秒一趟", timerPoll ~= nil and timerPoll.b == 1 and type(timerPoll.a) == "function")
timerPoll.a(timerFrame)
check("TimerTracker: 子帧 bar 换剖面 + 边框贴图压掉 + timeText 走 caption",
    countCalls("StatusBar", timerBar) == 1 and countCalls("Fade", timerTex) == 1
    and countCalls("Fade", timerFs) == 0 and countCalls("TextTier", timerFs) == 1)
timerPoll.a(timerFrame)
check("TimerTracker: 第二趟不重复补皮（幂等）", countCalls("StatusBar", timerBar) == 1)

------------------------------------------------------------------ clickbinding
local cbFrame = {
    name = "ClickBindingFrame",
    SaveButton = { name = "SaveButton" }, AddBindingButton = { name = "AddBindingButton" },
    ResetButton = { name = "ResetButton" },
    EnableMouseoverCastCheckbox = { name = "EnableMouseoverCastCheckbox" },
    MouseoverCastKeyDropdown = { name = "MouseoverCastKeyDropdown" },
    ScrollBar = { name = "ScrollBar" },
    ScrollBoxBackground = { name = "ScrollBoxBackground", regions = {} },
    ScrollBox = { name = "ScrollBox" },
}
frames.ClickBindingFrame = cbFrame
calls = {}
assert(pcall(panels.clickbinding.apply))
check("ClickBinding: window 档、deep 关（不走进 ScrollBox 池化行）",
    (function() local c = called("Dress", cbFrame); return c and c.a and c.a.window == true and c.a.deep == false end)())
check("ClickBinding: 三颗按钮 / 勾选 / 下拉 / 滚动条都点名",
    countCalls("Dress", cbFrame.SaveButton) == 1 and countCalls("Dress", cbFrame.AddBindingButton) == 1
    and countCalls("Dress", cbFrame.ResetButton) == 1 and countCalls("CheckButton", cbFrame.EnableMouseoverCastCheckbox) == 1
    and countCalls("Dropdown", cbFrame.MouseoverCastKeyDropdown) == 1)
check("ClickBinding: 列表底衬剥过并挂凹槽底，ScrollBox 一个写调用没碰",
    countCalls("Strip", cbFrame.ScrollBoxBackground) == 1 and countCalls("Panel", cbFrame.ScrollBoxBackground) == 1
    and countCalls("Dress", cbFrame.ScrollBox) == 0)

------------------------------------------------------------------ quickkeybind
local qHeader = { LeftBG = { name = "LeftBG" }, RightBG = { name = "RightBG" },
    CenterBG = { name = "CenterBG" }, Text = { name = "HeaderText" } }
local qFrame = {
    name = "QuickKeybindFrame", BG = { name = "BG" }, Header = qHeader,
    DefaultsButton = { name = "DefaultsButton" }, CancelButton = { name = "CancelButton" },
    OkayButton = { name = "OkayButton" }, UseCharacterBindingsButton = { name = "UseCharacterBindingsButton" },
    InstructionText = { name = "InstructionText" }, CancelDescriptionText = { name = "CancelDescriptionText" },
    OutputText = { name = "OutputText" },
}
frames.QuickKeybindFrame = qFrame
calls = {}
assert(pcall(panels.quickkeybind.apply))
check("QuickKeybind: 底衬 + BG/Header 三片压掉 + 标题 title 档",
    countCalls("Panel", qFrame) == 1 and countCalls("FadeHold", qFrame.BG) == 1
    and countCalls("FadeHold", qHeader.LeftBG) == 1 and countCalls("FadeHold", qHeader.CenterBG) == 1
    and countCalls("FadeHold", qHeader.RightBG) == 1 and countCalls("TextTier", qHeader.Text) == 1)
check("QuickKeybind: 三颗按钮 + 勾选换皮",
    countCalls("Dress", qFrame.DefaultsButton) == 1 and countCalls("Dress", qFrame.CancelButton) == 1
    and countCalls("Dress", qFrame.OkayButton) == 1 and countCalls("CheckButton", qFrame.UseCharacterBindingsButton) == 1)
check("QuickKeybind: protected 帧不装 ShowWatch / PollWatch",
    countCalls("ShowWatch", qFrame) == 0 and countCalls("PollWatch", qFrame) == 0)

------------------------------------------------------------------ nameplatestutorial
local nptCard = { name = "cardTex", GetAtlas = function() return "tutorial-card-small-aggro" end }
local nptBg = { name = "bgTex", GetAtlas = function() return "tutorial-background" end }
local nptLabel = mkFontString("Fonts\\ARKai_T.ttf", 14)
local nptFrame = { name = "NamePlatesTutorial", regions = { nptBg, nptCard, nptLabel } }
frames.NamePlatesTutorial = nptFrame
calls = {}
assert(pcall(panels.nameplatestutorial.apply))
local nptDress = called("Dress", nptFrame)
check("NamePlatesTutorial: window 档 + strip.keep 豁免卡片插图",
    nptDress and nptDress.a.window == true and nptDress.a.strip and type(nptDress.a.strip.keep) == "function"
    and nptDress.a.strip.keep(nptCard) == true and nptDress.a.strip.keep(nptBg) == false)
check("NamePlatesTutorial: 卡片说明文字按 section 档", countCalls("TextTier", nptLabel) == 1)

------------------------------------------------------------------ centerwidget
local cwTitle = { name = "Title" }
local cwFrame = { name = "UIWidgetCenterDisplayFrame", TitleContainer = { Title = cwTitle },
    CloseButton = { name = "CloseButton" }, ExtraButton = { name = "ExtraButton" } }
frames.UIWidgetCenterDisplayFrame = cwFrame
calls = {}
assert(pcall(panels.centerwidget.apply))
check("CenterWidget: Strip + Panel + 标题 display 档 + 两颗按钮",
    countCalls("Strip", cwFrame) == 1 and countCalls("Panel", cwFrame) == 1
    and called("TextTier", cwTitle).a == "display"
    and countCalls("Dress", cwFrame.CloseButton) == 1 and countCalls("Dress", cwFrame.ExtraButton) == 1)

------------------------------------------------------------------ encounterbar
local ebText = { name = "statusText" }
local ebStatus = {
    name = "statusFrame", text = ebText,
    SetStatusBarTexture = function() end, SetStatusBarColor = function() end,
}
local ebFrameTex = { name = "artFrame" }
local ppb = { name = "PlayerPowerBarAlt", frame = ebFrameTex, statusFrame = ebStatus }
frames.EncounterBar = { name = "EncounterBar" }
frames.PlayerPowerBarAlt = ppb
calls = {}
assert(pcall(panels.encounterbar.apply))
check("EncounterBar: 底衬 + 装饰 frame 压掉 + statusFrame 换剖面 + 文字 caption",
    countCalls("Panel", ppb) == 1 and countCalls("FadeHold", ebFrameTex) == 1
    and countCalls("StatusBar", ebStatus) == 1 and countCalls("TextTier", ebText) == 1)

------------------------------------------------------------------ multicast
local mcOverlay, mcBg, mcSlotOverlay, mcHi = { name = "overlay" }, { name = "bg" }, { name = "slotOverlay" }, { name = "hi" }
local mcTop, mcMid, mcClose = { name = "top" }, { name = "middle" }, { name = "closeNorm" }
local mcSummon = { name = "Summon", HighlightTexture = mcHi }
local mcRecall = { name = "Recall" }
local mcFlyout = { name = "MultiCastFlyoutFrame", top = mcTop, middle = mcMid }
local mcCloseBtn = { name = "MultiCastFlyoutFrameCloseButton", GetNormalTexture = function() return mcClose end }
frames.MultiCastActionBarFrame = { name = "MultiCastActionBarFrame" }
frames.MultiCastActionButton1 = { name = "MultiCastActionButton1", overlayTex = mcOverlay, background = mcBg }
for i = 2, 12 do frames["MultiCastActionButton" .. i] = { name = "MultiCastActionButton" .. i } end
for i = 1, 4 do frames["MultiCastSlotButton" .. i] = { name = "MultiCastSlotButton" .. i, overlayTex = mcSlotOverlay } end
frames.MultiCastSummonSpellButton, frames.MultiCastRecallSpellButton = mcSummon, mcRecall
frames.MultiCastFlyoutFrame, frames.MultiCastFlyoutFrameCloseButton = mcFlyout, mcCloseBtn
calls = {}
assert(pcall(panels.multicast.apply))
check("MultiCast: 只压图腾装饰贴图（overlay/bg/高亮/flyout/关闭钮）",
    countCalls("Fade", mcOverlay) == 1 and countCalls("Fade", mcBg) == 1 and countCalls("Fade", mcSlotOverlay) >= 1
    and countCalls("Fade", mcHi) == 1 and countCalls("Fade", mcTop) == 1 and countCalls("Fade", mcMid) == 1
    and countCalls("Fade", mcClose) == 1)
check("MultiCast: 不碰按钮本体（不换皮 / 不挂轮询）",
    countCalls("Dress", mcSummon) == 0 and countCalls("Dress", frames.MultiCastActionButton1) == 0
    and countCalls("PollWatch", frames.MultiCastActionBarFrame) == 0)

------------------------------------------------------------------ nativehud
local zfs = mkFontString("Fonts\\ARKai_T.ttf", 42)
local pfs = mkFontString("Fonts\\ARKai_T.ttf", 16)
local szs = mkFontString("Fonts\\ARKai_T.ttf", 20)
local afs = mkFontString("Fonts\\ARKai_T.ttf", 14)
local dfs = mkFontString("Fonts\\ARKai_T.ttf", 12)
frames.ZoneTextFrame, frames.SubZoneTextFrame = { name = "ZoneTextFrame" }, { name = "SubZoneTextFrame" }
frames.ZoneTextString, frames.PVPInfoTextString = zfs, pfs
frames.SubZoneTextString, frames.PVPArenaTextString = szs, afs
frames.SuperTrackedFrame = { name = "SuperTrackedFrame", DistanceText = dfs }
frames.DurabilityFrame = { name = "DurabilityFrame" }
local raidFs = mkFontString("Fonts\\ARKai_T.ttf", 22)
local raidPool = {
    EnumerateActive = function()
        local done = false
        return function()
            if done then return nil end
            done = true
            return raidFs
        end
    end,
}
local raidFrame = { name = "RaidWarningFrame", fontStringPool = raidPool }
frames.RaidWarningFrame = raidFrame
calls = {}
assert(pcall(panels.nativehud.apply))
check("NativeHUD: 区域名字串按原字号 42 换家族（edge 色）",
    countCalls("Font", zfs) == 1 and called("Font", zfs).a == 42 and called("Font", zfs).b == "edge")
check("NativeHUD: 子区域 / PvP 字 / 导航距离字都换了家族",
    countCalls("Font", szs) == 1 and countCalls("Font", pfs) == 1 and countCalls("Font", afs) == 1
    and countCalls("Font", dfs) == 1 and called("Font", dfs).b == "bright")
check("NativeHUD: 耐久纸娃娃垫了外扩底衬（inset -20）",
    (function() local c = called("Panel", frames.DurabilityFrame); return c and c.a and c.a.inset == -20 end)())
local raidPoll = called("PollWatch", raidFrame)
check("NativeHUD: RaidWarning 可见期 0.5 秒一趟轮询", raidPoll ~= nil and raidPoll.b == 0.5)
raidPoll.a(raidFrame)
check("RaidWarning: 池内字串按当前字号 22 换家族、不改颜色",
    countCalls("Font", raidFs) == 1 and called("Font", raidFs).a == 22 and called("Font", raidFs).b == nil)
raidPoll.a(raidFrame)
check("RaidWarning: 已是我们字体的字串第二趟不再写", countCalls("Font", raidFs) == 1)
raidFs.curPath = "Fonts\\ARKai_T.ttf"   -- 模拟暴雪重设 FontObject
raidPoll.a(raidFrame)
check("RaidWarning: 被暴雪重设字体后下一趟补回", countCalls("Font", raidFs) == 2)

------------------------------------------------------------------ playerchoice 倒计时
local pcTimer = { name = "PlayerChoiceTimeRemaining", BGShadow = { name = "BGShadow" }, TimerText = { name = "TimerText" } }
frames.PlayerChoiceTimeRemaining = pcTimer
calls = {}
assert(pcall(panels.playerchoice.apply))
check("PlayerChoice: 倒计时小框 BGShadow 压掉、TimerText 走 title 档、单独 ShowWatch",
    countCalls("FadeHold", pcTimer.BGShadow) == 1 and countCalls("TextTier", pcTimer.TimerText) == 1
    and countCalls("ShowWatch", pcTimer) == 1)

print(failures == 0 and "全部通过" or (failures .. " 项未通过"))
os.exit(failures == 0 and 0 or 1)
