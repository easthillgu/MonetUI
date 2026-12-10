-- Modules/Skins/ThirdParty.lua
-- 第三方插件美化：Auctionator / Dungeon Master / Postal / Questie / WhisperPop。
--
-- 做法（参考 EllesmereUI 给这几个插件写的第三方皮肤契约、NDui 的皮肤包，只取机制不抄代码）：
--   * 只碰**插件自己的框**：窗口底板清掉换我们的板；标题 / 关闭 / 滚动条 / 复选 / 按钮挨个点名。
--   * **不钩它们的方法槽、不写它们的字段**：它们自己会重排重绘；用低频 PollWatch 复检
--     （底板被 SetBackdrop 写回来就再清一次）。所有标记走 ns:Mark 旁表。
--   * 不用 `M:SweepDeep` / `Widget:WalkChildren`：它们把"别家插件"的子树整棵跳过
--     （skipForeign 对具名的第三方框恰好判成 addon），所以这里自带一份 `Walk`。
--   * 图标类按钮（齿轮 / 箭头 / 复位）只铺我们的底 + 悬停，不剥它的原图（剥了等于删语义）。
--
-- 本文件的 `frames` 名单同时是 `/mui skins diagnose` 的探针输入与 `tools/check-frame-list.js` 的输入。

local ADDON_NAME, ns = ...

local Skin   = ns.Skin
local Widget = ns.Widget
local M      = ns.Skins

local GROUP = "第三方插件"

--- 旁表标记（Core 的 ns:Mark / ns:Marked）：绝不往第三方对象上写字段。
local function Mark(obj, key, value) return ns:Mark(obj, key, value) end
local function Marked(obj, key) return ns:Marked(obj, key) end

-- ============================================================
-- 通用件
-- ============================================================

--- 对象类型（带 pcall：受保护 / forbidden 对象上连 GetObjectType 都可能抛）。
local function KindOf(obj)
    if type(obj) ~= "table" or type(obj.GetObjectType) ~= "function" then return nil end
    local ok, kind = pcall(obj.GetObjectType, obj)
    if ok then return kind end
    return nil
end

local function IsFontString(obj)
    return KindOf(obj) == "FontString"
end

--- 调色板与皮肤层同一来源（`Widget:PaletteColor`），不认识的键返回 nil（调用点据此跳过）。
local function Palette(key)
    if type(Widget.PaletteColor) ~= "function" then return nil end
    local r, g, b = Widget.PaletteColor(key)
    return r, g, b
end

local function TintTexture(tex, key, alpha)
    if not tex or type(tex.SetVertexColor) ~= "function" then return end
    local r, g, b = Palette(key)
    if r then pcall(tex.SetVertexColor, tex, r, g, b, alpha or 1) end
end

local function TintText(fs, key)
    if not fs or type(fs.SetTextColor) ~= "function" then return end
    local r, g, b = Palette(key)
    if r then pcall(fs.SetTextColor, fs, r, g, b) end
end

--- 第三方窗口的 SetBackdrop 底板：画在框自己身上，我们的板（level-1）会被它盖住 ⇒ 先清掉。
--- 只清"当前确实有底板"的（GetBackdrop 读不到就不动，避免无谓 SetBackdrop 抖动）。
local function ClearAddonBackdrop(frame)
    if not frame or type(frame.SetBackdrop) ~= "function" then return end
    local ok, bg = pcall(frame.GetBackdrop, frame)
    if ok and bg ~= nil then pcall(frame.SetBackdrop, frame, nil) end
end

--- 清一次并登记 3 秒复检：插件在配置变更 / 重开窗时可能重新 SetBackdrop。
--- PollWatch 只在窗口可见时跑，藏着不花代价。
local function KeepBackdropClear(frame)
    if not frame then return end
    ClearAddonBackdrop(frame)
    if Marked(frame, "tpBackdropClear") then return end
    Mark(frame, "tpBackdropClear", true)
    if Widget.PollWatch then Widget:PollWatch(frame, ClearAddonBackdrop, 3) end
end

--- 只沿"有子件"的框下潜的自遍历。`WalkChildren` 会把别家插件子树整棵跳过，这里不能借它。
--- fn(child, kind) —— kind 是 GetObjectType 的结果；读不出来（forbidden）就不回调。
local function Walk(root, depth, fn)
    if not root or type(root.GetChildren) ~= "function" or type(fn) ~= "function" then return end
    local ok, kids = pcall(function() return { root:GetChildren() } end)
    if not ok or type(kids) ~= "table" then return end
    for i = 1, #kids do
        local child = kids[i]
        local kind = KindOf(child)
        if kind then
            fn(child, kind)
            if depth > 1 then
                local okF, isFrame = pcall(child.IsObjectType, child, "Frame")
                if okF and isFrame then Walk(child, depth - 1, fn) end
            end
        end
    end
end

--- 按钮有没有"看得见的文字"：有文字的才走按钮档（会铺板 + 压原图）；
--- 没文字的多半是图标 / 列表行，交给图标档或原样保留。
local function ButtonLabel(button)
    local fs = Skin.GetText and Skin:GetText(button)
    if not fs then return nil end
    local ok, txt = pcall(fs.GetText, fs)
    if ok and type(txt) == "string" and txt ~= "" then return fs end
    return nil
end

--- 图标按钮档：只铺我们的底 + 悬停 + 统一文字字体，**不剥原图**（箭头 / 齿轮 / 复位都是语义）。
local function IconButton(button, opts)
    if not button then return end
    opts = opts or {}
    Skin:ControlBg(button, { bgAlpha = opts.bgAlpha or 0.9, borderAlpha = opts.borderAlpha })
    Skin:HoverHighlight(button)
    local fs = ButtonLabel(button)
    if fs then Skin:Font(fs, opts.size or 12, opts.fontKey or "pixel") end
end

-- ============================================================
-- WhisperPop：主列表窗 + 密语正文窗（都是 BackdropTemplate，标题/关闭自绘）
-- ============================================================

local WP_WINDOWS = { "WhisperPopFrame", "WhisperPopMessageFrame" }

local WP_ARROWS = {
    "WhisperPopScrollingMessageFrameButtonUp",
    "WhisperPopScrollingMessageFrameButtonDown",
    "WhisperPopScrollingMessageFrameButtonEnd",
}

local WP_ICON_BUTTONS = { "WhisperPopFrameConfig", "WhisperPopNotifyButton" }

--- 它的关闭钮没有原图，就是一个 "×" 字串（常态 + HIGHLIGHT 两份）：保留字形、染主题色。
local function SkinWhisperClose(close)
    if not close then return end
    local ok, regs = pcall(function() return { close:GetRegions() } end)
    if not ok then return end
    for i = 1, #regs do
        local reg = regs[i]
        if IsFontString(reg) then TintText(reg, "edge") end
    end
end

--- 列表选中态是 `list.highlightTexture`（VirtualScrollList 自己造的贴图）：整张改色，
--- 主题切换时跟着重涂（Ellesmere 的 WhisperPop 皮肤也是这一处，见它的 TintSelection）。
local function TintWhisperSelection()
    local addon = _G.WhisperPop
    local list = type(addon) == "table" and addon.frame and addon.frame.list
    local hl = list and list.highlightTexture
    if not hl or type(hl.SetColorTexture) ~= "function" then return end
    local r, g, b = Palette("edge")
    if r then pcall(hl.SetColorTexture, hl, r, g, b, 0.22) end
end

--- 自带图标换我们的：它的两颗图标都是暴雪彩色件 —— 设置钮是工程学锤子（`Trade_Engineering`）、
--- 通知钮是信件（`INV_Letter_05`），和整窗的细线单色完全两套画风。
--- 做法是**只换贴图**，不压原图、不剥三态：通知钮靠 `icon` 的 Show/Hide 闪烁 + `SetDesaturated`
--- 表达"有没有新密语"（NotifyButton.lua 的两处切换），压掉图标等于把这条语义一起删了。
local WP_ICONS = {
    -- 两张自绘件都是 64×64 画布、图形只占中间约 36%（实测 bbox 0.31..0.69）。不裁 texcoord 的话，
    -- 写 17px 实际只画出 6px 的形状 —— 这才是"图标显得小"的根因，也是红色看不出来的原因。
    -- 主窗左上的设置钮：按钮 19px，图标按 17 铺（留 1px 边）。
    { button = "WhisperPopFrameConfig", key = "monet_gear", size = 17,
      coord = { 0.30, 0.70, 0.30, 0.70 }, tint = "bright", stripStates = true },
    -- 通知钮：20px，闪烁 / 灰化两态由它自己切 ⇒ 不染色，单色件天然"亮 = 有新密语、灰 = 没有"。
    { button = "WhisperPopNotifyButton", key = "monet_info", size = 17,
      coord = { 0.30, 0.70, 0.30, 0.70 } },
}

local function SwapWhisperIcon(info)
    local button = Skin:Need(info.button)
    if not button then return end

    local icon = Marked(button, "tpIcon")
    if not icon then
        -- `button.icon` 是它自己 CreateTexture 的 ARTWORK：读字段、调它的方法，不往对象上写字段。
        icon = button.icon
        if not icon or type(icon.SetTexture) ~= "function" then return end
        Mark(button, "tpIcon", icon)
        pcall(icon.SetTexture, icon, ns.Media:Texture(info.key))
        local c = info.coord
        if c then
            pcall(icon.SetTexCoord, icon, c[1], c[2], c[3], c[4])
        else
            pcall(icon.SetTexCoord, icon, 0, 1, 0, 1)   -- 原图内缩过 8%（切到图标内的方块），我们的件要整张
        end
        pcall(icon.SetSize, icon, info.size, info.size)
        pcall(icon.ClearAllPoints, icon)
        pcall(icon.SetPoint, icon, "CENTER")

        -- 设置钮的悬停 / 按下是暴雪的两张方图（`ButtonHilight-Square`、`UI-Quickslot-Depress`），
        -- 方角压在圆钮上很脏；悬停改由 HoverHighlight 表达（它在 IconButton 里已经铺过）。
        if info.stripStates then
            local okR, regs = pcall(function() return { button:GetRegions() } end)
            if okR then
                for i = 1, #regs do
                    local reg = regs[i]
                    if reg ~= icon and KindOf(reg) == "Texture" and not Marked(reg, "art") then
                        pcall(reg.SetAlpha, reg, 0)
                    end
                end
            end
        end
    end

    if info.tint then TintTexture(icon, info.tint) end
    return icon
end

--- 通知钮的两态色：有新密语红、平时主体色。
--- 判据读插件自己在 `OnListUpdate` 里写的 `button.name`（有消息 = 发信人名，没有 = nil；只读，不写它的字段）。
--- 不用 `IsDesaturated` 判 —— 为了让顶点色生效我们得一直把它压成 false，那样就再也读不回状态了。
--- 涂色前必须 `SetDesaturated(false)`：它"没消息"时会写成 true，灰色会把主题色一起吃掉。
local function NotifyTint()
    local button = rawget(_G, "WhisperPopNotifyButton")
    local icon = button and Marked(button, "tpIcon")
    if not icon then return end
    pcall(icon.SetDesaturated, icon, false)
    local key = (button.name ~= nil) and "danger" or "border"
    if Marked(button, "tpIconTint") == key then return end
    Mark(button, "tpIconTint", key)
    TintTexture(icon, key)
end

--- 主题切换时只有染色的那颗要重涂（通知钮的亮/灰由插件自己管，插一脚会打架）。
local function TintWhisperIcons()
    for i = 1, #WP_ICONS do
        local info = WP_ICONS[i]
        if info.tint then
            local button = rawget(_G, info.button)
            local icon = button and Marked(button, "tpIcon")
            if icon then TintTexture(icon, info.tint) end
        end
    end
    -- 主题色换了 ⇒ 通知钮的缓存色作废，下一拍按当前有无消息重涂。
    local notify = rawget(_G, "WhisperPopNotifyButton")
    if notify then Mark(notify, "tpIconTint", false) end
end

local function SkinWhisperPop()
    for i = 1, #WP_WINDOWS do
        local frame = Skin:Need(WP_WINDOWS[i])
        if frame then
            KeepBackdropClear(frame)
            -- 标题 / 关闭都是自绘件：noTitle/noClose 自己处理，别让引擎去找不存在的字段。
            M:SkinWindow(frame, {
                noTitle = true, noClose = true, portrait = false,
                panel = { bgAlpha = 0.96 },
            })
            if frame.text then
                if i == 1 then Skin:TextTier(frame.text, "title", 13)
                else Skin:Font(frame.text, 13, "pixel", nil, "bright") end
            end
            if frame.topLine then Skin:Fade(frame.topLine) end
            SkinWhisperClose(frame.topClose)
        end
    end

    -- 复选（InterfaceOptionsCheckButtonTemplate）与齿轮（自带 icon 字段）各走各的档。
    M:Controls({ "WhisperPopMessageFrameProtectCheck" }, function(check)
        Skin:CheckButton(check, { borderInset = 4 })
    end)
    M:Controls({ "WhisperPopFrameConfig" }, function(button)
        IconButton(button)
    end)
    -- 底铺完之后再换图标：stripStates 要跳过 HoverHighlight 自己那张（带 art 标记），顺序反了会把它压掉。
    for i = 1, #WP_ICONS do SwapWhisperIcon(WP_ICONS[i]) end
    -- 通知钮的两态色：插件在自己的事件里切换状态，我们只能读回来再涂（0.2s，比它 0.5s 的闪烁快一拍）。
    local notify = Skin:Need("WhisperPopNotifyButton")
    if notify then
        NotifyTint()
        if Widget.PollWatch then Widget:PollWatch(notify, NotifyTint, 0.2) end
    end
    -- 主题重涂要单独一个 owner：`Skin:OnTheme` 按 owner 建索引，同一 owner 再登记会顶掉上一个回调。
    local iconOwner = Skin:Need("WhisperPopFrameConfig") or Skin:Need("WhisperPopNotifyButton")
    if iconOwner and not Marked(iconOwner, "tpThemeWhisperIcon") then
        Mark(iconOwner, "tpThemeWhisperIcon", true)
        Skin:OnTheme(TintWhisperIcons, iconOwner)
    end

    for i = 1, #WP_ARROWS do
        local button = Skin:Need(WP_ARROWS[i])
        if button then IconButton(button, { bgAlpha = 0.85 }) end
    end

    local addon = _G.WhisperPop
    local frame = type(addon) == "table" and addon.frame
    local list = frame and frame.list
    if list then
        if list.scrollBar then Skin:ScrollBar(list.scrollBar) end
        TintWhisperSelection()
        if frame and not Marked(frame, "tpThemeWhisper") then
            Mark(frame, "tpThemeWhisper", true)
            Skin:OnTheme(TintWhisperSelection, frame)
        end
    end
end

-- ============================================================
-- Postal：邮箱里那排按钮 / 勾选 / 菜单箭头 + BlackBook + 关于窗 + MailBag 面板
-- ============================================================

--- UIPanelButtonTemplate 那三颗（有原图，走按钮档）。
local POSTAL_PLATE_BUTTONS = {
    "PostalOpenAllButton", "PostalSelectOpenButton", "PostalSelectReturnButton",
}

--- 三颗只有小图标（箭头 / 书页）的菜单钮：不剥原图。
local POSTAL_ICON_BUTTONS = {
    "Postal_ModuleMenuButton", "Postal_OpenAllMenuButton", "Postal_BlackBookButton",
}

--- 收件箱逐封勾选（InterfaceOptionsCheckButtonTemplate）。
local POSTAL_CHECKS = {
    "PostalInboxCB1", "PostalInboxCB2", "PostalInboxCB3", "PostalInboxCB4",
    "PostalInboxCB5", "PostalInboxCB6", "PostalInboxCB7",
}

local POSTAL_ABOUT = { "PostalAboutFrame", "PostalAboutScroll" }

--- MailBag 的面板是 Postale 内部的 local（没有对外字段）。用形状认：
--- 它是 MailFrame 的直接子框，且带 `.search`（EditBox）与 `.scrollBar`（MinimalScrollBar）。
local function FindPostalMailBagPanel(mail)
    local found
    Walk(mail, 1, function(child)
        if found then return end
        local okS, search = pcall(function() return child.search end)
        local okB, bar = pcall(function() return child.scrollBar end)
        if okS and search and okB and bar then found = child end
    end)
    return found
end

local function SkinPostalMailBag()
    local mail = Skin:Need("MailFrame")
    if not mail then return end
    local panel = FindPostalMailBagPanel(mail)
    if not panel then return end
    if panel.search then Skin:EditBox(panel.search) end
    if panel.scrollBar then Skin:ScrollBar(panel.scrollBar) end
    -- 格子是 ItemButton（图标 + 冷却 + 数量字）：只铺平裁切，不吃按钮档。
    Walk(panel, 3, function(child, kind)
        if kind == "ItemButton" then pcall(Skin.FlattenSlotArt, Skin, child) end
    end)
    -- MailBag 页签（FriendsFrameTabTemplate，挂名 MailFrameTab<N>）
    for i = 1, 12 do
        local tab = rawget(_G, "MailFrameTab" .. i)
        if tab then Skin:Tab(tab) end
    end
end

local function SkinPostal()
    M:Buttons(POSTAL_PLATE_BUTTONS)
    M:Controls(POSTAL_ICON_BUTTONS, function(button) IconButton(button) end)
    M:Buttons(POSTAL_CHECKS, { borderInset = 4 })

    local about = Skin:Need("PostalAboutFrame")
    if about then
        M:SkinWindow(about, { window = true, panel = { bgAlpha = 0.96 } })
        local scroll = Skin:Need("PostalAboutScroll")
        if scroll then Skin:ScrollFrame(scroll) end
        Walk(about, 2, function(child, kind)
            if kind == "EditBox" then Skin:EditBox(child) end
        end)
    end

    SkinPostalMailBag()
end

-- ============================================================
-- Questie：追踪器底板（它自己 SetBackdrop 的黑色底 + 边框）
-- ============================================================

local QUESTIE_FRAMES = { "Questie_BaseFrame", "Questie_HeaderFrame" }

local function SkinQuestie()
    local base = Skin:Need("Questie_BaseFrame")
    if base then
        -- Questie 自己 SetBackdrop（WHITE8x8 + UI-Tooltip-Border）：黑底黑框换成我们的板。
        KeepBackdropClear(base)
        Skin:Strip(base)
        Skin:Panel(base, { bgAlpha = 0.96 })
    end
    -- 头部（展开 / 收起钮 + 逐行文字）是 Questie 自己的极简画法，颜色编码任务状态，
    -- 这里不重涂文字；只把 Questie 图标以外的手绘高亮压掉一层（图标由 .texture 字段豁免）。
    local header = Skin:Need("Questie_HeaderFrame")
    if header then Skin:Strip(header, { backdrops = false }) end
end

-- ============================================================
-- Dungeon Master：自定义石头底板 + 金色细边 + 自绘标题/关闭
-- ============================================================

--- DM 自己的美术件（logo / 图标）都在 `DungeonMaster\media\` 下：按贴图路径保下来，
--- 其余（岩石底、金线、四角渐变）一律给我们的板腾位置。
local function KeepDMArt(region)
    if not region or type(region.GetTexture) ~= "function" then return true end
    local ok, path = pcall(region.GetTexture, region)
    if not ok then return true end
    return type(path) == "string" and path:find("DungeonMaster", 1, true) ~= nil
end

--- DM 的金色描边是一圈 1px 的 BackdropTemplate 子框（`f.dmBorders`）：换主题色，粗细不动。
local function RetintDungeonMaster()
    local f = Skin:Need("DungeonMasterFrame")
    if not f then return end
    local r, g, b = Palette("edge")
    if not r then return end
    local borders = f.dmBorders
    if type(borders) == "table" then
        for i = 1, #borders do
            local bd = borders[i]
            if bd and type(bd.SetBackdropBorderColor) == "function" then
                local alpha = (bd.dmAlpha ~= nil) and bd.dmAlpha or 0.6
                pcall(bd.SetBackdropBorderColor, bd, r, g, b, alpha)
            end
        end
    end
end

--- DM 的标题是匿名 22px 金字段：按字号认（>= 18 的那一个），走标题档。
local function RestyleDungeonMasterTitle(f)
    local ok, regs = pcall(function() return { f:GetRegions() } end)
    if not ok then return end
    for i = 1, #regs do
        local reg = regs[i]
        if IsFontString(reg) then
            local okF, _, size = pcall(reg.GetFont, reg)
            if okF and type(size) == "number" and size >= 18 then
                Skin:TextTier(reg, "title", 18)
            end
        end
    end
end

local function SkinDungeonMaster()
    local f = Skin:Need("DungeonMasterFrame")
    if not f then return end
    if f.dmStone then Skin:Fade(f.dmStone) end
    M:SkinWindow(f, {
        noTitle = true, noClose = true, portrait = false,
        strip = { keep = KeepDMArt },
        panel = { bgAlpha = 0.96 },
    })
    RestyleDungeonMasterTitle(f)
    RetintDungeonMaster()

    local search = f.searchBox
    if search then Skin:EditBox(search) end

    if not Marked(f, "tpThemeDM") then
        Mark(f, "tpThemeDM", true)
        Skin:OnTheme(RetintDungeonMaster, f)
    end
end

-- ============================================================
-- Auctionator：拍卖行页签 + 四个页帧 + 购物页搜索栏
-- ============================================================

local AUCTIONATOR_TAB_FRAMES = {
    "AuctionatorShoppingFrame", "AuctionatorSellingFrame",
    "AuctionatorCancellingFrame", "AuctionatorConfigFrame",
}

--- 页签按钮由 LibAHTab 建在 `AuctionatorAHTabsContainer.Tabs` 里（内容是 Blizzard 的
--- `AuctionHouseFrameDisplayModeTabTemplate`，所以走 `Skin:Tab`）。
local function AuctionatorTabs()
    local out = {}
    local container = rawget(_G, "AuctionatorAHTabsContainer")
    local ok, tabs = pcall(function() return type(container) == "table" and container.Tabs end)
    if ok and type(tabs) == "table" then
        for i = 1, #tabs do
            if tabs[i] then out[#out + 1] = tabs[i] end
        end
    end
    return out
end

--- 页帧里的可控件：输入框 / 复选 / 滚动条 / 有文字的按钮。
--- 无文字按钮（列表行 / 小图标）一律不碰，行的高亮与状态色由插件自己管。
local function AuctionControl(child, kind)
    if kind == "EditBox" then
        Skin:EditBox(child)
    elseif kind == "CheckButton" then
        Skin:CheckButton(child, { borderInset = 4 })
    elseif kind == "RadioButton" then
        Skin:RadioButton(child)
    elseif kind == "ScrollFrame" then
        Skin:ScrollFrame(child)
    elseif kind == "Button" then
        local label = ButtonLabel(child)
        if label then Skin:Button(child) end
    end
end

local function SkinAuctionator()
    local tabs = AuctionatorTabs()
    for i = 1, #tabs do pcall(Skin.Tab, Skin, tabs[i]) end

    for i = 1, #AUCTIONATOR_TAB_FRAMES do
        local frame = Skin:Need(AUCTIONATOR_TAB_FRAMES[i])
        if frame then
            Skin:Strip(frame)
            Skin:Panel(frame, { bgAlpha = 0.94, inset = 4 })
            -- 只进两层：搜索栏 / 工具条在这一层，列表行在 ScrollBox 三层以下，不进。
            Walk(frame, 2, AuctionControl)
        end
    end

    -- 购物页搜索栏（parentKey 链，是 Auctionator 的主交互）：点名，别靠遍历。
    local shopping = Skin:Need("AuctionatorShoppingFrame")
    local options = shopping and shopping.SearchOptions
    if options then
        if options.SearchString then Skin:EditBox(options.SearchString) end
        M:Controls({ options.SearchButton, options.MoreButton, options.AddToListButton }, function(button)
            local label = ButtonLabel(button)
            if label then Skin:Button(button) else IconButton(button) end
        end)
        if options.ResetSearchStringButton then IconButton(options.ResetSearchStringButton) end
    end
end

-- ============================================================
-- 面板登记
-- ============================================================

M:Panel("whisperpop", {
    label = "WhisperPop 密语", group = GROUP, apply = SkinWhisperPop, addons = { WhisperPop = true },
    frames = { WP_WINDOWS, "WhisperPopMessageFrameProtectCheck", WP_ICON_BUTTONS, WP_ARROWS },
})

M:Panel("postal", {
    label = "Postal 邮箱助手", group = GROUP, apply = SkinPostal, addons = { Postal = true },
    frames = { POSTAL_PLATE_BUTTONS, POSTAL_ICON_BUTTONS, POSTAL_CHECKS, POSTAL_ABOUT },
})

M:Panel("questie", {
    label = "Questie 追踪器", group = GROUP, apply = SkinQuestie, addons = { Questie = true },
    frames = QUESTIE_FRAMES,
})

M:Panel("dungeonmaster", {
    label = "Dungeon Master", group = GROUP, apply = SkinDungeonMaster, addons = { DungeonMaster = true },
    frames = { "DungeonMasterFrame" },
})

M:Panel("auctionator", {
    label = "Auctionator 拍卖", group = GROUP, apply = SkinAuctionator,
    addons = { Auctionator = true },
    frames = { "AuctionatorAHTabsContainer", AUCTIONATOR_TAB_FRAMES },
})

-- ============================================================
-- 触发：拍卖行 / 邮箱是"开窗才建框"，登录那趟一个对象都没有 ⇒ 开窗事件再跑一次 Apply。
-- ============================================================

--- 拍卖行：Auctionator 的页签容器在 AuctionHouseFrame 的 OnShow 里才建出来。
--- 用 EventBus 是因为 `M:OnEvent` 不转发载荷，这里必须读 paneType。
ns.EventBus:Register("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(_, paneType)
    if not M.active then return end
    if type(Enum) ~= "table" or not Enum.PlayerInteractionType
        or paneType ~= Enum.PlayerInteractionType.Auctioneer then return end
    C_Timer.After(0.5, function()
        local entry = M.byKey and M.byKey.auctionator
        if entry then M:Apply(entry) end
    end)
end)

--- 邮箱：Postal 的按钮 / 勾选在 MAIL_SHOW 时才建（它们挂在 InboxFrame / SendMailFrame 下）。
M:OnEvent("MAIL_SHOW", function()
    local entry = M.byKey and M.byKey.postal
    if entry then M:Apply(entry) end
end)
