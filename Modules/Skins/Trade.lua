-- Modules/Skins/Trade.lua
-- Mail, merchant, trainer, auction house, professions, the bank and the trade window.  Item rows keep
-- their icons: only chrome buttons, tabs and scroll bars are restyled.

local ADDON_NAME, ns = ...

local M      = ns.Skins
local Skin   = ns.Skin
local Widget = ns.Widget
local Color  = ns.Color

-- 交易窗实名：TradeFrameTradeButton / TradeFrameCancelButton；Accept*/CancelTradeButton 不存在。
local TRADE_BUTTONS = { "TradeFrameTradeButton", "TradeFrameCancelButton" }

-- 金额输入：接受方那个叫 `TradeRecipientMoneyFrame`（不是 `...InputMoneyFrame`）；Okay / Cancel 那组
-- 小按钮整组不存在（金额是内联输入框），所以只收拾两个 money frame。
local TRADE_MONEY_FRAMES = { "TradePlayerInputMoneyFrame", "TradeRecipientMoneyFrame" }

--- 物品格铺平 + 方形描边已上移为 Dress 引擎的**默认档**（`IconWidgetsIn`：压圆角 IconMask / 原生槽框 +
--- 8% 裁切 + 1px 方边），这里不再本地实现。

local function SkinTrade()
    M:Dress("TradeFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true, buttons = TRADE_BUTTONS,
        -- 标题线第二批（TODO §2.4）：默认锚标题底边；实机若线穿字 / 压按钮行再补 ruleTop。
        rule = true,
        -- 交易窗是多内容窗口：对方/我方物品区、附魔区、金额输入区各是独立 Inset 框（金钱两件是控件底语义）。
        wells = {
            TradeRecipientItemsInset = true,
            TradePlayerItemsInset = true,
            TradeRecipientEnchantInset = true,
            TradePlayerEnchantInset = true,
            TradePlayerInputMoneyInset = true,
            TradeRecipientMoneyInset = { borderAlpha = 0 },
            TradeRecipientMoneyBg = { panel = false },
        },
        -- 物品格铺平裁切走引擎默认档（双方物品 6+6 + 附魔格，认 .icon 指纹不点名）。
    })
    -- 金额输入框走 Dress：别把 `panel` 塞进 `Skin:Panel` 的参数（它读 opts.bgAlpha），底衬会一直是 0.85。
    M:Dress(TRADE_MONEY_FRAMES, { panel = { bgAlpha = 0.96 }, deep = true })
end

local MAIL_FRAMES = { "MailFrame", "InboxFrame", "SendMailFrame", "OpenMailFrame" }

-- **11-05 实机（邮箱开过）**：`InboxFrameOpenButton` / `…ReplyButton` / `…DeleteButton` /
-- `InboxPrevPageButton` / `InboxNextPageButton` 与三种 `…MailListScrollFrame` 拼法**都没有实名**
-- —— 1.60 的收件箱按钮和列表挂在 `MailFrame`/`InboxFrame` 的 `parentKey` 子件上，
-- 滚动区是 `ScrollBox` + `MinimalScrollBar`。⇒ 点名摘掉，收件箱由 `MAIL_FRAMES` 的 `deep` 接住
-- 。发送邮件那一侧的两个按钮 + `OpenAllMail` 有实名，保留。
local MAIL_BUTTONS = {
    "SendMailMailButton", "SendMailCancelButton",
    -- 70450 起邮件收取走 C_SecureTransfer（TakeMailMoney + MAIL_OPEN_ALL_CANCELED），
    -- 收件箱多了"一键收取"按钮 OpenAllMail（全局名，Ellesmere 同客户端实机名单佐证）。
    "OpenAllMail",
}

-- 四张信纸（写信 / 读信页背景）：挂在两个 ScrollFrame 的 Layers 上
-- （MailFrame.xml:525/531/989/995）。Strip 不递归子帧、deep 只认 Button、滚动框补扫
-- 只换滚动条 —— 三条路径都够不着；暴雪还在运行期 SetTexture 重设
-- （MailFrame.lua:784-785 读信 / 1396-1397 写信）。照专业窗先例：点名 + 轮询纠回。
local STATIONERY_BG = {
    "SendStationeryBackgroundLeft", "SendStationeryBackgroundRight",
    "OpenStationeryBackgroundLeft", "OpenStationeryBackgroundRight",
}

--- NDui（MailFrame.lua:16-19）做法：四张信纸直接 Hide()。Hide 是 region 的可见性状态，
--- 暴雪 MailFrame.lua:784/1396 运行期只 SetTexture 重设贴图内容，不会 Show 回来 ——
--- 从机制上消灭 alpha 回潮，无需给贴图挂 post-hook。
--- 保留轮询只兜 LoD / 换对象；两轮实机验收通过后摘（作者 2026-12-08 口径）。
local function HideStationery(tex)
    if not tex then return end
    local ok, shown = pcall(tex.IsShown, tex)
    if ok and shown then pcall(tex.Hide, tex) end
end

--- 模块级稳定引用：PollWatch 按引用去重，在 Apply 里现造闭包会每开一次窗多挂一条。
local function FadeStationery()
    -- 邮箱 LoD 可能换对象：每拍重新取 region，不缓存首拍拿到的旧对象。
    Skin.With("mail", function()
        for _, nm in ipairs(STATIONERY_BG) do
            local tex = Skin:Need(nm)
            HideStationery(tex)
        end
    end)
end

local function SkinMail()
    M:Dress(MAIL_FRAMES, {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true, buttons = MAIL_BUTTONS,
        -- 标题线第二批（TODO §2.4）：只有带标题字串的窗会画线（InboxFrame 这类无标题子框自动 no-op）。
        rule = true,
    })
    -- 邮箱是 LoD：头几拍 Apply 时 MailFrame 还是 nil（Need 记"还没出生"的 miss），
    -- Blizzard_MailFrame 加载后下一轮 ApplyAll 接住，纠回轮询那时才挂上
    -- （PollWatch 自带可见性门槛，窗口关着不跑，零成本）。
    -- 3s 只兜懒建 / 换对象；Hide 不受 SetTexture 重设影响，无需贴图 post-hook。
    local mf = Skin:Need("MailFrame")
    if mf then Widget:PollWatch(mf, FadeStationery, 3) end
end

-- **11-05 实机（商人开过）**：`MerchantRepairButton` / `MerchantSellButton` /
-- `MerchantBuyBackButton` 与 `MerchantFrameScrollFrame` 都没有实名（修理/卖出/回购挂在
-- `MerchantFrame` 的 `parentKey` 下，商品列表是 `ScrollBox`）⇒ 摘点名，窗口侧 `deep` 接住。
-- **1.60 实名（11-05 由子帧探针扫出来的，不是照参考件写的）**：
--   `MerchantRepairItemButton`（修单件）/ `MerchantRepairAllButton`（修全部）/
--   `MerchantGuildBankRepairButton`（公会银行修理，随商人类型隐藏）/ `MerchantSellAllJunkButton`（卖灰货）
--   + 翻页 `MerchantPrevPageButton` / `MerchantNextPageButton`（只有超过 12 件才显示）。
local MERCHANT_BUTTONS = {
    "MerchantNextPageButton", "MerchantPrevPageButton",
    "MerchantRepairItemButton", "MerchantRepairAllButton",
    "MerchantGuildBankRepairButton", "MerchantSellAllJunkButton",
}

--- 商品格 / 回购格套上我们的格子边框，并压掉回购格那张 20×20 的暴雪小叠加图。
--- **必须是模块级函数**：`M:HookShow` 按引用去重，在 Apply 里现造闭包会每开一次窗多挂一条。
--- 也要挂在 Show 上：这些格子是首次显示才创建的（11-05 实测登录 Apply 时它们还不存在）。
--- 不开 `withInfo`：商人格不是装备格，等级数字会挤进 37px 的格子。
-- 工具钮图标自带深色圆角底板：裁掉外圈 8% 让图标填满格子；底板色无法单独换。
local TOOL_ICON_CROP = 0.08

--- 暴雪会在开窗/换商人时重设贴图 ⇒ 裁切必须每次开窗重做一次，不能只裁一遍（肖像那条同一纪律）。
local function CropToolIcon(btn)
    local okR, regions = pcall(function() return { btn:GetRegions() } end)
    if not okR then return end
    for _, reg in ipairs(regions) do
        local okA, atlas = pcall(reg.GetAtlas, reg)
        if okA and type(atlas) == "string" and string.lower(atlas):find("spellicon") then
            -- 内容图标豁免让它活了下来（不该被 Fade），这里只改它的取样范围
            pcall(reg.SetTexCoord, reg, TOOL_ICON_CROP, 1 - TOOL_ICON_CROP, TOOL_ICON_CROP, 1 - TOOL_ICON_CROP)
        end
    end
end

-- 空槽判据用格子自己的图标（SetTexture(nil)）；不猜 GetMerchantItemInfo 的分页语义。
local merchantSlots = {}    -- [i] = 商品格按钮（表尾那段 DressMerchantSlots 收进来的）
local merchantTileBg = {}   -- [i] = 我们给 MerchantItem<i> 铺的底衬（Skin:Panel 的返回背板）
local merchantRoot          -- MerchantFrame：LoD 登录那拍可能还是 nil，靠 MERCHANT_SHOW/每次 Apply 补上

--- 12 格商品 + 回购格的**底衬**（Strip 原生圆角美术 → 挂我们的方形 lost 底）。
--- 抽成函数是因为它依赖 `merchantRoot`：Apply 那拍 root 可能还是 nil，MERCHANT_SHOW 时才有。
--- host=root 是渲染判例：中间容器名下 level 0 的背板不渲染，必须挂窗口本体。
local function DressMerchantTiles()
    local root = merchantRoot
    if not root then return end
    for i = 1, 12 do
        local tile = Skin:Need("MerchantItem" .. i)
        if tile then
            Skin:Strip(tile)
            merchantTileBg[i] = Skin:Panel(tile, {
                bgSurface = "lost", bgAlpha = 0.96, thickness = 1, borderAlpha = 0, host = root,
            })
        end
    end
    local buyback = Skin:Need("MerchantBuyBackItem")
    if buyback then
        Skin:Strip(buyback)
        Skin:Panel(buyback, {
            bgSurface = "lost", bgAlpha = 0.96, thickness = 1, borderAlpha = 0, host = root,
        })
    end
end

local function SlotHasIcon(slot)
    local icon = slot and (slot.icon or slot.Icon)
    if type(icon) ~= "table" or type(icon.GetTexture) ~= "function" then return nil end
    local ok, tex = pcall(icon.GetTexture, icon)
    if not ok then return nil end
    if tex == nil then return false end
    return true
end

--- 按"格子里有没有货"开关我们那层底衬与品质边框（**只动我们自己的子框**，不碰暴雪控件字段）。
local function SyncMerchantSlots()
    for i = 1, 12 do
        local present = SlotHasIcon(merchantSlots[i])
        if present ~= nil then
            local bg = merchantTileBg[i]
            if bg then pcall(bg.SetShown, bg, present) end
            local slot = merchantSlots[i]
            if slot and type(slot.GetChildren) == "function" then
                local okKids, kids = ns.Widget:ChildrenOf(slot)
                if okKids then
                    for _, child in ipairs(kids) do
                        if ns:Marked(child, "qualityBorder") then pcall(child.SetShown, child, present) end
                    end
                end
            end
        end
    end
end

local function DressMerchantSlots()
    for i = 1, 12 do
        local slot = Skin:Need(("MerchantItem%dItemButton"):format(i))
        if slot then
            Skin:ItemQualityBorder(slot)
            merchantSlots[i] = slot
        end
    end
    -- 三颗工具钮仍要边框：暴雪图标自带底板会盖住内侧 controlBg ⇒ 边框画在图标之外，不改按钮尺寸。
    for _, name in ipairs({ "MerchantRepairItemButton", "MerchantRepairAllButton",
                            "MerchantSellAllJunkButton", "MerchantGuildBankRepairButton" }) do
        local tool = Skin:Need(name)
        if tool then
            Skin:ItemQualityBorder(tool)
            CropToolIcon(tool)
        end
    end
    local bbSlot = Skin:Need("MerchantBuyBackItemItemButton")
    if not bbSlot then return end
    Skin:ItemQualityBorder(bbSlot)
    local icon = bbSlot.icon or bbSlot.Icon
    local okKids, kids = ns.Widget:ChildrenOf(bbSlot)
    if not okKids then return end
    for _, child in ipairs(kids) do
        local okR, regions = pcall(function() return { child:GetRegions() } end)
        if okR then
            for _, reg in ipairs(regions) do
                local layer
                pcall(function() layer = reg:GetDrawLayer() end)
                local w, h
                pcall(function() w, h = reg:GetWidth(), reg:GetHeight() end)
                -- 只认"小尺寸 + ARTWORK + 不是物品图标本体"这一类叠加图，其余一律不动
                if reg ~= icon and layer == "ARTWORK" and type(w) == "number" and type(h) == "number"
                    and w > 0 and w <= 24 and h > 0 and h <= 24 then
                    Skin:Fade(reg)
                end
            end
        end
    end
end

local function SkinMerchant()
    M:Dress("MerchantFrame", {
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        buttons = MERCHANT_BUTTONS,
        -- 工具钮底板边框走 bright/α1：controlBg 缓存只在首次创建吃参数。
        control = { thickness = 1, bgAlpha = 0.9, borderAlpha = 1, borderKey = "bright" },
        deep = true,
        -- 11-05 实机（商人窗开着扫）：`rtportrait1 ×1` 还在"看得见"里 ⇒ 这扇窗的肖像没点名。
        portrait = true,
        -- 12 格商品 + 回购格的铺平裁切走引擎默认档（翻页后 CropIcon 轮询账本重压 texcoord）。
    })
    -- 翻页按钮换成细线左右箭头（monet_arrow_up + Widget:Arrow 转向）。
    Skin:PageArrow(Skin:Need("MerchantPrevPageButton"), "left")
    Skin:PageArrow(Skin:Need("MerchantNextPageButton"), "right")

    -- 底部两条货币小框（MoneyInset / ExtraCurrencyInset）：同一套凹槽语言收掉原生浅底。
    -- 背板走 host 挂窗口本体（渲染判例：中间容器名下 level 0 子框不渲染）；
    -- Strip 只压小框名下的那 1 条原生底框 texture，钱数内容在 child（MoneyFrame）里不受影响。
    -- 原生金框的 8 件 9-slice（UI-Frame-Inner* atlas）挂在 child 名下，不剥会整圈盖在
    -- 我们的背板之上（实机判例：Strip 只剥本层，child 要点名）。
    local root = Skin:Need("MerchantFrame")
    for _, key in ipairs({ "MerchantMoneyInset", "MerchantExtraCurrencyInset" }) do
        local box = Skin:Need(key)
        if box and root then
            Skin:Strip(box)
            if type(box.GetNumChildren) == "function" then
                local cs = { box:GetChildren() }
                for i = 1, #cs do
                    Skin:Strip(cs[i])
                end
            end
            Skin:Panel(box, { bgSurface = "lost", bgAlpha = 0.96, thickness = 1, borderAlpha = 0, host = root })
        end
    end
    -- 金框的另一层真身（实机判例）：MoneyInset / ExtraCurrencyInset 之外，
    -- 暴雪还有一对独立的具名背景框 MerchantMoneyBg / MerchantExtraCurrencyBg（159x19，
    -- MoneyBgMiddle 等原生金棕美术）叠在同一位置 —— 不叫 Inset、无 NineSlice、不在任何
    -- 既有清单里。钱数文字（MerchantMoneyFrame）是独立框叠在其上，Strip 不伤内容。
    for _, key in ipairs({ "MerchantMoneyBg", "MerchantExtraCurrencyBg" }) do
        local bg = Skin:Need(key)
        if bg then
            Skin:Strip(bg)
        end
    end

    -- 回购格（11-05 实名扫描出来的）：容器是 `MerchantBuyBackItem`，里面装着
    -- `MerchantBuyBackItemItemButton`（物品格）与 `MerchantBuyBackItemMoneyFrame`。
    -- **只剥容器自己的原生底、不碰子件** —— 上一批 MoneyInset 那圈剥子件是安全的（子件是钱框），
    -- 这里的子件是物品按钮，Strip 下去会把物品图标一起压掉（AGENTS「必需件先注册、装饰件各自 pcall」）。
    -- 它的 Strip + 底衬现在和 12 格商品一起走 `DressMerchantTiles()`（见下），这里不再重复一遍。

    -- 回购格边框走 MERCHANT_SHOW + HookShow：格子首次显示才建，Apply 拿不到。
    merchantRoot = root or merchantRoot
    DressMerchantTiles()
    DressMerchantSlots()

    -- 每格的文字衬底（实机判例）：MerchantItem<N> 格自带两块**圆角**美术
    -- （fileID 130766 / 136423、α1.00 原样），四角不是方形，与凹槽语言不统一 ⇒ 底衬统一在
    -- `DressMerchantTiles()` 里 Strip + 挂方形 lost 底（host=root，borderAlpha=0 是控件底语义）。
    -- 商品格 + 边框是**首次显示才创建**的（11-05 实测：Apply 时 `MerchantItem1ItemButton` 还不存在）
    -- ⇒ 每次开窗补一次；`DressMerchantSlots` 是模块级函数 = 稳定引用，`M:HookShow` 自带幂等。
    M:HookShow(root, DressMerchantSlots)
end

local function SkinTrainer()
    M:Dress({ "ClassTrainerFrame", "TrainerFrame" }, {
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
        -- 11-05 作者实测：训练师左上角那颗圆头像没处理。肖像实名是全局
        -- `ClassTrainerFramePortrait`（`ClassTrainerFrame` 没有 `.Portrait` 成员，SquarePortrait
        -- 靠 `<名>Portrait` 回退命中）⇒ 和其余窗口同一口径直接隐藏。
        portrait = true,
        buttons = { "ClassTrainerTrainButton", "ClassTrainerCancelButton" },
    })
end

-- 拍卖行（1.60 真身）：老 `AuctionFrame` / `AuctionFrameTab1..3` / `AuctionFrameBrowse|Auctions|Bid` /
-- `Browse*Button` / `Browse*EditBox` 在 1.60（framexml-source 1.60.1.70707）**全部零命中**，已整组删。
-- 真身是 `AuctionHouseFrame`（Shared/Blizzard_AuctionHouseFrame.xml:4，PortraitFrameTemplate 800×538）：
-- 三个显示模式页签 BuyTab / SellTab / AuctionsTab 挂在根框上，浏览 / 出售 / 我的拍卖三套内容区是
-- parentKey **匿名子帧**（统一继承 `AuctionHouseBackgroundTemplate`：Background 贴图 + NineSlice 金框），
-- 列表 = InsetFrameTemplate + ScrollBox + WowClassicScrollBar。⇒ 全部按点路径登记，不猜全局名。
local AUCTION_TABS = {
    "AuctionHouseFrame.BuyTab", "AuctionHouseFrame.SellTab", "AuctionHouseFrame.AuctionsTab",
    -- "我的拍卖"页自己的子页签：AuctionsFrame 是根框里唯一带全局名的子帧
    -- （name="$parentAuctionsFrame" ⇒ AuctionHouseFrameAuctionsFrame），子按钮同前缀。
    "AuctionHouseFrame.AuctionsFrame.AuctionsTab", "AuctionHouseFrame.AuctionsFrame.BidsTab",
}

-- 内容区（parentKey 匿名帧）：只剥不铺板（底色交给 wells 的凹槽语言）。列表帧自己还有一层
-- `backgroundAtlas`（auctionhouse-background-*），Strip 的 `Background` / NineSlice 两路都收得到。
local AUCTION_PANELS = {
    "AuctionHouseFrame.MoneyFrameInset",
    "AuctionHouseFrame.MoneyFrameBorder",
    -- 搜索栏自己没有底图，列进来只为让模板层接走 SearchBox / 过滤下拉 / 搜索钮
    "AuctionHouseFrame.SearchBar",
    "AuctionHouseFrame.CategoriesList",
    "AuctionHouseFrame.BrowseResultsFrame",
    -- 列表帧是"面板里再包一层 Background/NineSlice"的结构（AuctionHouseItemListTemplate 继承
    -- AuctionHouseBackgroundTemplate），root 的 Strip 不递归 ⇒ 逐条点名。
    "AuctionHouseFrame.BrowseResultsFrame.ItemList",
    "AuctionHouseFrame.CommoditiesBuyFrame",
    "AuctionHouseFrame.CommoditiesBuyFrame.BuyDisplay",
    "AuctionHouseFrame.CommoditiesBuyFrame.BuyDisplay.ItemDisplay",
    "AuctionHouseFrame.CommoditiesBuyFrame.ItemList",
    "AuctionHouseFrame.ItemBuyFrame",
    "AuctionHouseFrame.ItemBuyFrame.ItemDisplay",
    "AuctionHouseFrame.ItemBuyFrame.ItemList",
    "AuctionHouseFrame.ItemSellFrame",
    "AuctionHouseFrame.ItemSellFrame.ItemDisplay",
    "AuctionHouseFrame.ItemSellList",
    "AuctionHouseFrame.CommoditiesSellFrame",
    "AuctionHouseFrame.CommoditiesSellFrame.ItemDisplay",
    "AuctionHouseFrame.CommoditiesSellList",
    "AuctionHouseFrame.AuctionsFrame",
    "AuctionHouseFrame.AuctionsFrame.ItemDisplay",
    "AuctionHouseFrame.AuctionsFrame.AllAuctionsList",
    "AuctionHouseFrame.AuctionsFrame.BidsList",
    "AuctionHouseFrame.AuctionsFrame.ItemList",
    "AuctionHouseFrame.AuctionsFrame.CommoditiesList",
    "AuctionHouseFrame.WoWTokenResults",
    "AuctionHouseFrame.WoWTokenResults.TokenDisplay",
    "AuctionHouseFrame.WoWTokenSellFrame",
    "AuctionHouseFrame.WoWTokenSellFrame.ItemDisplay",
    -- 买入确认对话框的暴雪深色边框（DialogBorderDarkTemplate）
    "AuctionHouseFrame.BuyDialog.Border",
}

-- 嵌套列表的凹槽：Skin:Well 只按"宿主 frame[suffix]"解析，所以得先拿到父帧再喂后缀。
local AUCTION_NESTED_WELLS = {
    { parent = "AuctionHouseFrame.BrowseResultsFrame", suffix = "ItemList" },
    { parent = "AuctionHouseFrame.CommoditiesBuyFrame", suffix = "BuyDisplay" },
    { parent = "AuctionHouseFrame.CommoditiesBuyFrame", suffix = "ItemList" },
    { parent = "AuctionHouseFrame.CommoditiesBuyFrame.BuyDisplay", suffix = "ItemDisplay" },
    { parent = "AuctionHouseFrame.ItemBuyFrame", suffix = "ItemDisplay" },
    { parent = "AuctionHouseFrame.ItemBuyFrame", suffix = "ItemList" },
    { parent = "AuctionHouseFrame.ItemSellFrame", suffix = "ItemDisplay" },
    { parent = "AuctionHouseFrame.CommoditiesSellFrame", suffix = "ItemDisplay" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "AllAuctionsList" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "BidsList" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "CommoditiesList" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "ItemList" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "ItemDisplay" },
    { parent = "AuctionHouseFrame.AuctionsFrame", suffix = "SummaryList" },
    { parent = "AuctionHouseFrame.WoWTokenResults", suffix = "TokenDisplay" },
    { parent = "AuctionHouseFrame.WoWTokenSellFrame", suffix = "ItemDisplay" },
}

-- 深扫要**跳过**的四颗：`DialogOverlay` 是整窗透明按钮（买窗弹窗期才显示，铺了板等于给全窗盖一层，
-- 还会被点成"取消"）；`ItemSellFrame.Overlay` 是出售页那个"把物品拖进来"的透明交互层（带自己的
-- 空态美术），`DisabledOverlay` 是禁用期的同一层；`DummyMoneyDisplayFrame` 是恒隐的量宽帧。
-- `ExemptWalk` 只摘子树、不碰原框。
local AUCTION_EXEMPT = {
    "AuctionHouseFrame.DialogOverlay",
    "AuctionHouseFrame.ItemSellFrame.Overlay",
    "AuctionHouseFrame.ItemSellFrame.DisabledOverlay",
    "AuctionHouseFrame.DummyMoneyDisplayFrame",
}

-- wells 只吃"根框 parentKey 后缀"（Skin:Well 自己解析 frame[suffix] 并等懒建）。
-- **只列真正带背景/NineSlice 的帧**：BrowseResultsFrame / CommoditiesBuyFrame / ItemBuyFrame /
-- AuctionsFrame 是无底图的纯容器（它们的 ItemList / BuyDisplay 各自有底图，走 AUCTION_NESTED_WELLS），
-- 给容器也铺一块板只会在列表外多套一圈框。
local AUCTION_WELLS = {
    MoneyFrameInset = true,
    CategoriesList = true,
    ItemSellFrame = true,
    ItemSellList = true,
    CommoditiesSellFrame = true,
    CommoditiesSellList = true,
    -- 时光徽章两帧都继承 AuctionHouseBackgroundTemplate（各自一层背景）
    WoWTokenResults = true,
    WoWTokenSellFrame = true,
}

-- 下拉按钮走专门那条路（通用 Button 档只压图，不放我们的箭头）：
-- 搜索栏的过滤钮（WowStyle1FilterDropdownTemplate）与出售页的时长下拉（WowStyle1DropdownTemplate）。
local AUCTION_DROPDOWNS = {
    "AuctionHouseFrame.SearchBar.FilterButton",
    "AuctionHouseFrame.ItemSellFrame.Duration.Dropdown",
}

-- **专业窗的暴雪装饰件（11-05 作者选 B：剥水印 + 选中条换我们的颜色）**。
-- layers 实测这些 atlas 挂在 ScrollBox 回收行的匿名子帧上，deep 够不到：
local FADE_PROF_ATLAS = {
    -- 纯面板底图 / 水印 → 压没，露出我们的深色背板
    -- ⚠ 11-05 实机订正：这些 atlas 有**单数 `Profession-`** 和**复数 `Professions-`** 两种前缀，
    --   只写复数会漏掉详情面板的职业插画水印（`Profession-background-card-Cooking`）与 Template2 底图。
    "profession%-background%-card%-",
    "profession%-background%-template",
    -- 11-14 实机补：总览页的职业卡片底图**真名里没有 background 段** ——
    -- 是 `Profession-overview-Card` / `Profession-overview-card-generic-*`，
    -- 旧名单 `profession-background-card-*` 一张都没命中，于是卡片还是暴雪的棕底插画。
    "profession%-overview%-card",
    -- 11-14 实机补（配方页）：右详情面板的边框 `common-insideframe`，
    -- 以及两块内容区里的 9-slice 内框（`UI-Frame-Inner*`）与金属边（`UI-Frame-Metal*`）。
    -- 这些原名单里一条都没有 ⇒ 两块内容区还挂着暴雪的框，凹槽补不齐。
    "common%-insideframe",
    "ui%-frame%-",
    "gamepad%-uiframemetal",
    -- 11-14 实机补（真名与名单对不上的又两处）：
    -- 总览页大卡片底图 `Profession-Background-Overview`（我们认的是 `-overview-card`）；
    -- 空槽底 `Professions-Slot-bg`（我们认的是 `-slot-frame`）；
    -- 装备分隔线 `Professions-Equipment-Divider`；配方行的减号钮 `common-button-list-minus`。
    "profession%-background%-overview",
    "professions%-slot%-bg",
    "professions%-equipment%-divider",
    "common%-button%-list%-minus",
    "professions%-background%-summarylist",
    "professions%-qualitywindow%-background",
    "professions%-qualitypane%-bg",
    "professions%-minimizedview%-qualitypane%-bg",
    "professions%-recrafting%-panel",
    "professions%-qualitybar%-frame",
    -- 分类头的金色条（所有分类都显示，是装饰不是选中态 → 剥掉，留文字）
    "common%-button%-list%-collapseexpand",
    -- 左侧职业分类页签的底/悬停/遮罩（选中态在 SWAP 里换色，不剥）
    "common%-sidetab$",
    "common%-sidetab%-hover",
    "common%-sidetab%-mask",
    -- 右侧详情面板：材料槽框 / 结果槽框 / 重制槽框 / 分隔线（纯装饰，槽里的图标是数字 ID 不受影响）
    "professions%-slot%-frame",
    "professions%-choicereagent%-frame",
    "professions%-recrafting%-frame%-item",
    "professions%-qualitypane%-divider",
    -- 配方行背景（common-button-list 本体）→ 剥掉，行变透明坐在我们的深色上。
    "common%-button%-list$",
    -- 行底的 `HighlightOverlay`（`Professions_Recipe_Hover`，**每行常亮**、α0.5）——
    -- 它不是选中信号（选中信号是 `SelectedOverlay` 的显示/隐藏）⇒ 褪掉，行就平了。
    -- 真名用下划线分隔 ⇒ 两种分隔都认（`[-_]?`）。
    "professions[-_]?recipe[-_]?hover",
}
-- ⚠ 配方行的选中/悬停条（`Professions_Recipe_Active` / `_Hover`，真名用**下划线**分隔）
-- **故意不进褪色名单**：那两张贴图是暴雪用 alpha 当开关的（选中行 α1、其余 α0），
-- 褪掉就没有选中信号了（作者实测"看不出选中行"）；而直接换成我们的实心盒子又会因为
-- `SwapArt` 默认把 alpha 复位到 1，把 13 行全点亮（"行条都混成一片了"）。
-- ⇒ 单独一趟：**换图 + 保留 alpha**（见 `DressRecipeRows` 与 `Skin:SwapArt` 的 `keepAlpha`）。
local SWAP_PROF_ATLAS = {
    -- 侧边钮统一 = 收藏窗的美化（Skin:Tab 下划线），
    -- 选中金框由 Skin:SideTabArt 的褪色档压掉，这里不再换矩形盒（swap 留空）。
}
local TINT_PROF_ATLAS = {
}

--- 专业窗的三块**内容区凹槽**（11-14 作者口径："专业面板的凹槽没做全"）。
---
--- 三处内容区都**点不到名字**（专业窗是 LoD 包，卡片 / 列表 / 详情都是运行期建的匿名子帧），
--- 只能按**图集**认脸：
---   ① 总览页的职业卡片 —— `Profession-overview-Card` / `Profession-overview-card-generic-*`；
---   ② 配方页左边的配方列表 —— `Professions-background-summarylist`（304×517）；
---   ③ 配方页右边的详情面板 —— `Profession-background-card-*`（同层还挂着 `common-insideframe`）。
--- 认出来之后：暴雪的底图交给 `FADE_PROF_ATLAS` 褪掉，我们给每块铺一档**凹槽**
--- （lost 底 + 1px 边，`Skin:Panel` 的板画在宿主**之下**，不吃点击；幂等，不会越挂越多）。
local PROF_WELL_ATLAS = {
    "^profession%-overview%-card",
    "professions%-background%-summarylist",
    "profession%-background%-card",
}
local function ApplyProfWell(frame)
    pcall(Skin.Panel, Skin, frame, {
        bgSurface = "lost", bgAlpha = 0.96, borderAlpha = 1, thickness = 1,
        -- 留白：板往里退 2，相邻卡片之间就出现缝（见 DESIGN「留白」）。
        inset = 4,
    })
end

--- 只遍历、不应用（缓存化用）：返回内容区帧列表，见 StyleProfessionsArt。
local function ScanProfWells(f)
    local hits = {}
    -- 公共遍历（`Skin:WalkFrames`）：认出"这是一整块内容区"就 `stop`，不再往里钻。
    Skin:WalkFrames(f, { depth = 4 }, function(frame, atlases)
        if not Skin:AtlasMatch(atlases, PROF_WELL_ATLAS) then return end
        hits[#hits + 1] = frame
        return "stop"
    end)
    return hits
end

local function DressProfessionsWells()
    local f = Skin:Need("ProfessionsFrame")
    if not f then return end
    local hits = ScanProfWells(f)
    for i = 1, #hits do ApplyProfWell(hits[i]) end
end

-- 配方行选中态认 SelectedOverlay 字段（显示/隐藏开关，不是 alpha）；HighlightOverlay 常亮不是选中信号。换图保留 alpha。
local PROF_WEAVE_SIZE = 64      -- 与 Widget.lua 的 WEAVE_SIZE 同值（贴图 64×64）
local function ApplyRecipeWeave(tex)
    if not tex then return end
    local Media = ns.Media
    local swapped = Skin:SwapArt(tex, "monet_stripe_weave", { keepAlpha = true })
    if not swapped then return end
    -- SwapArt 换完给的是 0..1 贴图坐标；斜纹要**平铺**，所以按 `Widget:BarWeave` 的
    -- 口径重算：REPEAT + 重复数 = 宽 /(mult × 64)，纵向从 1/64 起、连续不取整
    -- （取整会让横纵采样密度不同，斜纹就歪了）。
    pcall(swapped.SetTexture, swapped, Media:Texture("monet_stripe_weave"), "REPEAT", "REPEAT")
    local mult = Media:Mult()
    local width = tex:GetWidth() or 1
    local height = tex:GetHeight() or 2
    local cols = math.max(0, width / (mult * PROF_WEAVE_SIZE))
    local v0 = 1 / PROF_WEAVE_SIZE
    local v1 = v0 + height / (mult * PROF_WEAVE_SIZE)
    pcall(swapped.SetTexCoord, swapped, 0, cols, v0, v1)
    -- 顶点色**只给 r/g/b**：带 a 会写进与 `GetAlpha()` 共享的那份存储，
    -- 把暴雪的 alpha 覆盖掉（选中 = 显示/隐藏的机制就废了）。
    local wr, wg, wb = Color:GetSurface("weave")
    if wr then pcall(swapped.SetVertexColor, swapped, wr, wg, wb) end
    pcall(swapped.SetDrawLayer, swapped, "BACKGROUND", -6)
end

--- 只遍历、不应用（缓存化用）：返回配方行选中态贴图列表，见 StyleProfessionsArt。
local function ScanRecipeRows(f)
    local hits = {}
    -- 公共遍历（`Skin:WalkFrames`）：认 parentKey 字段（暴雪的 XML 里就叫 SelectedOverlay），
    -- 不按图集猜；认出就收下，不必再往下钻。
    Skin:WalkFrames(f, { depth = 6 }, function(k)
        local sel = select(2, pcall(function() return k.SelectedOverlay end))
        if type(sel) ~= "table" then return end
        hits[#hits + 1] = sel
        return "stop"
    end)
    return hits
end

local function DressRecipeRows()
    local f = Skin:Need("ProfessionsFrame")
    if not f then return end
    local hits = ScanRecipeRows(f)
    for i = 1, #hits do ApplyRecipeWeave(hits[i]) end
end

-- 模块级稳定引用：PollWatch 按引用去重，在 Apply 里现造闭包会每开一次窗多挂一条。
-- 走通用 Skin:StyleAtlasBackdrop（swap 实心行条 + tint 选中框），角色窗共用同一条。
-- **两趟分开、换在前褪在后**：swap 档会把 alpha 复位到 1，
-- 褪色档走「每趟写 α0」通道（`FadeAtlasBackdrop(..., alpha=0)`）——
-- 暴雪换页 / 换职业会把装饰贴图的 alpha 抬回来，只压一次的话凹槽一会儿就"压过又回来"。
---
--- 2026-12-04 缓存化：这五件事原本每 2 秒各跑一趟全树递归（StyleAtlasBackdrop / FadeAtlasBackdrop /
--- SideTabArt / DressProfessionsWells / DressRecipeRows），实机单次 22.5ms（19 次 0.43s）。
--- 专业窗的子树含 ScrollBox 回收的配方行，几十上百节点，五趟扫的是同一棵树 —— 全是「重新发现」。
--- 改成 Ellesmere 的「发现一次 + 重刷已知件」（NewFrameData 旁表 / Restrip 双注册表）：
---   ① 首扫/置脏时收集命中件（collect 模式照常执行，所以首扫本身就是完整效果）；
---   ② 之后每拍只对这几张已知贴图重写 alpha / texcoord，树不进第二遍。
--- 失效条件：换专业 / 配方列表刷新 / 重开窗（事件置脏），窗口对象被换成新帧，30 秒兜底重扫。
local PROF_ART = nil            -- { frame, list, wells, weaves, r, g, b }
local PROF_ART_DIRTY = true
local PROF_ART_RESCAN = 30      -- 秒：兜底重扫（页签被引擎重建而事件没覆盖时不至于永久停在旧集合）
local profArtNextScan = 0

local function CollectProfArt(f)
    local c = { frame = f, list = {} }
    Skin:StyleAtlasBackdrop(f, {}, SWAP_PROF_ATLAS, TINT_PROF_ATLAS, nil, c.list)
    Skin:FadeAtlasBackdrop(f, FADE_PROF_ATLAS, nil, 0, c.list)
    Skin:SideTabArt(f, 4, c.list)
    c.wells  = ScanProfWells(f)
    c.weaves = ScanRecipeRows(f)
    c.r, c.g, c.b = Color:GetBorder()
    return c
end

local function ReplayProfArt(c)
    local list, r, g, b = c.list, c.r, c.g, c.b
    for i = 1, #list do
        local e = list[i]
        local reg = e.reg
        if e.kind == "swap" then
            if Skin:SwapArt(reg, "monet_barfill") and r then
                pcall(reg.SetVertexColor, reg, r, g, b, 0.6)
                pcall(reg.SetDrawLayer, reg, "BACKGROUND", -6)
            end
        elseif e.kind == "tint" then
            if r then pcall(reg.SetVertexColor, reg, r, g, b, 1) end
        elseif e.kind == "fadeN" then
            pcall(reg.SetAlpha, reg, e.alpha)
        elseif e.kind == "fade0" then
            Skin:Fade(reg)
        elseif e.kind == "tab" then
            Skin:Tab(e.btn)
        end
    end
    for i = 1, #c.wells do ApplyProfWell(c.wells[i]) end
    for i = 1, #c.weaves do ApplyRecipeWeave(c.weaves[i]) end
end

local function StyleProfessionsArt()
    local f = Skin:Need("ProfessionsFrame")
    if not f then return end
    local now = GetTime() or 0
    -- 窗口对象变了（LoD 重载 / 面板重建）也当脏：旧缓存里的 region 可能已经是死对象。
    if PROF_ART_DIRTY or not PROF_ART or PROF_ART.frame ~= f or now >= profArtNextScan then
        PROF_ART = CollectProfArt(f)
        PROF_ART_DIRTY = false
        profArtNextScan = now + PROF_ART_RESCAN
    end
    ReplayProfArt(PROF_ART)
end

--- 换专业 / 配方列表刷新 / 重开窗都会重建装饰件：置脏，下一拍（≤2 秒）重扫一次。
local function InvalidateProfArt() PROF_ART_DIRTY = true end
M:OnEvent("TRADE_SKILL_SHOW", InvalidateProfArt)
M:OnEvent("TRADE_SKILL_DATA_SOURCE_CHANGED", InvalidateProfArt)
M:OnEvent("TRADE_SKILL_LIST_UPDATE", InvalidateProfArt)

local function SkinProfessions()
    -- 每次 Apply（开窗 / 开关 / 换主题）都全量重扫一次：颜色与命中集合都可能变，别复用上一次的缓存。
    PROF_ART_DIRTY = true
    -- 专业窗页签是运行期子件，只点窗口本体；deep 深度 4 接住行。去掉 inset 避免与暴雪多面板打架。
    M:Dress("ProfessionsFrame", {
        window = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
        deepRows = 4,
        portrait = true,
    })
    -- 面板底图 / 水印剥掉 + 金色选中条换我们的颜色（配方行是 ScrollBox 回收的，挂可见期轮询补扫）。
    StyleProfessionsArt()
    local pf = Skin:Need("ProfessionsFrame")
    if pf then Widget:PollWatch(pf, StyleProfessionsArt, 2) end
end

local function SkinBank()
    -- 11-14 实机核对：`WarbandBankFrame` 在本客户端**不存在**（1.60 没有战团银行）⇒ 摘掉；
    -- 银行还是 `BankFrame` 那一扇。
    M:Dress("BankFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 },
        -- 标题线第二批（TODO §2.4）：默认锚标题底边，实机截图确认后再定 ruleTop。
        rule = true,
        -- 现代框架的包裹格挂在 BankPanel（PanelTemplate）名下 —— 同一套凹槽语言收它
        -- （Strip 含 NineSlice）。实机核对后再定去留。
        wells = { BankPanel = { weave = 0.14 } },
    })
end

M:Panel("trade", { label = "交易", group = "交易", apply = SkinTrade,
    frames = {
        "TradeFrame", "TradeFrameCloseButton",
        TRADE_BUTTONS, TRADE_MONEY_FRAMES, TRADE_MONEY_BUTTONS,
    } })

M:Panel("mail", { label = "邮箱", group = "交易", apply = SkinMail,
    frames = { MAIL_FRAMES, MAIL_BUTTONS, STATIONERY_BG } })

M:Panel("merchant", { label = "商贩", group = "交易", apply = SkinMerchant,
    frames = { "MerchantFrame", MERCHANT_BUTTONS, "MerchantBuyBackItem" } })

-- 格子边框走 MERCHANT_SHOW：LoD 登录 Apply 时 MerchantFrame 还不存在。
M:OnEvent("MERCHANT_SHOW", DressMerchantSlots)
-- 翻页 / 买卖之后槽位内容变了，底衬与品质边框跟着重新判一次（MERCHANT_UPDATE 见 docs/api/EVENTS.md）
M:OnEvent("MERCHANT_UPDATE", SyncMerchantSlots)

M:Panel("trainer", { label = "训练师", group = "交易", apply = SkinTrainer,
    frames = {
        "ClassTrainerFrame", "TrainerFrame",
        "ClassTrainerTrainButton", "ClassTrainerCancelButton",
    } })

-- 拍卖行换皮（2026-12-05）：先摘掉几颗"不能铺"的透明交互层，再走窗口 → 页签 → 内容区凹槽 → 深扫。
local function SkinAuctionHouse()
    -- 豁免必须排在 deep 第一趟之前（M:Dress 会当场跑一遍 SweepDeep）。
    for i = 1, #AUCTION_EXEMPT do
        local obj = Skin:Need(AUCTION_EXEMPT[i])
        if obj then Widget:ExemptWalk(obj) end
    end

    M:Dress("AuctionHouseFrame", {
        window = true,
        panel = { bgAlpha = 0.96 },
        -- 四层才够到 ScrollBox 回收行里的按钮：根 → 内容区 → ScrollBox → 行。
        deep = true,
        deepRows = 4,
        wells = AUCTION_WELLS,
    })
    M:Dress(AUCTION_TABS, { as = "tab" })
    M:Dress(AUCTION_DROPDOWNS, { as = "dropdown" })
    -- 内容区只剥不铺板：NineSlice 金框 + auctionhouse-background-* 一起收掉，底色由 wells 给。
    -- `templates = false`：金币 / 输入框 / 复选框由根框那条 deep 的 ExtrasIn（递归 3 层）统一接走，
    -- 否则每个面板各挂一条 2 秒补扫。
    M:Dress(AUCTION_PANELS, { noPanel = true, templates = false })

    -- "我的拍卖" / 浏览列表这些是面板里再包一层的列表帧，不在根框的 wells 后缀表里。
    for i = 1, #AUCTION_NESTED_WELLS do
        local e = AUCTION_NESTED_WELLS[i]
        local parent = Skin:Need(e.parent)
        if parent then Skin:Well(parent, e.suffix) end
    end
end

M:Panel("auctionhouse", { label = "拍卖行", group = "交易", apply = SkinAuctionHouse,
    addons = { Blizzard_AuctionHouseUI = true },
    frames = {
        "AuctionHouseFrame", "AuctionHouseFrameCloseButton",
        AUCTION_TABS, AUCTION_PANELS, AUCTION_EXEMPT, AUCTION_DROPDOWNS,
    } })

M:Panel("professions", { label = "专业 / 制造", group = "交易", apply = SkinProfessions,
    frames = { "ProfessionsFrame" } })

M:Panel("bank", { label = "银行", group = "交易", apply = SkinBank,
    frames = { "BankFrame" } })

-- 宝石镶嵌：无 game-type 门控（wow-ui-source forever 分支），本客户端存在。
-- 宝石格子是带图标的槽位，SkinButtonsIn 会自动跳过。
local function SkinSocketing()
    M:Dress("ItemSocketingFrame", {
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
        buttons = { "ItemSocketingSocketButton" },
    })
end

M:Panel("socket", { label = "宝石镶嵌", group = "交易", apply = SkinSocketing,
    addons = { Blizzard_ItemSocketingUI = true },
    frames = {
        "ItemSocketingFrame", "ItemSocketingFrameCloseButton",
        "ItemSocketingSocketButton",
    } })

-- 制造订单：Blizzard_ProfessionsCustomerOrders 无 game-type 门控。
local function SkinCraftOrders()
    M:Dress("ProfessionsCustomerOrdersFrame",
        { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })
end

M:Panel("craftorders", { label = "制造订单", group = "交易", apply = SkinCraftOrders,
    addons = { Blizzard_ProfessionsCustomerOrders = true },
    frames = {
        "ProfessionsCustomerOrdersFrame", "ProfessionsCustomerOrdersFrameCloseButton",
    } })
