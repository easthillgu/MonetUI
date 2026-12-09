-- Modules/Tools/Merchant.lua
-- 商人补货：列商人货品，左键买 1、右键买 5。
-- 全部修理 / 修单件 / 卖垃圾三颗功能钮已由暴雪原生按钮提供（皮肤层 Modules/Skins/Trade.lua
-- 已美化并保留原生功能），本模块不再自绘这三颗，只做原生没有的"补货清单"。
--
-- 做法是"在商人窗旁边挂我们自己的框"，不往暴雪按钮写字段、不替换暴雪全局、不 SetPoint 暴雪框：
--   · 补货走 `C_MerchantFrame.GetItemInfo(i)`（`MerchantItemInfo` 带 name / price / numAvailable）
--     与 `BuyMerchantItem(i, n)`。
-- `BuyMerchantItem` **不在 `docs/api` 快照里**（快照只收文档化的 C_* 与少数全局），但暴雪 FrameXML 的
-- MerchantFrame.lua 自己在调它，所以按"先探存在再调"写：缺失就把那行灰掉并写明原因。
--
-- 安全口径：只在商人窗打开期间存在与刷新，关窗即隐藏，不常驻轮询。

local ADDON_NAME, ns = ...

local Widget   = ns.Widget
local Secrets  = ns.Secrets
local EventBus = ns.EventBus

local M = { name = "Merchant" }
ns.Merchant = M

local W         = 216
local PAD       = 8
local HEADER    = 20
local ROW_H     = 20
local ITEM_ROW  = 16
local MAX_ITEMS = 8

local panel
local listToggle
local itemRows = {}
local listShown = false

--- 全局函数"探存在再调"的唯一入口（本文件用到的都不在 API 快照里）。
local function Fn(name)
    local f = _G[name]
    return (type(f) == "function") and f or nil
end

--- 铜 → `1g 23s 45c`。只在确认是普通数字后调用。
local function Coin(copper)
    copper = Secrets.Number(copper)
    if not copper then return "?" end
    copper = math.floor(copper)
    local g = math.floor(copper / 10000)
    local s = math.floor(copper / 100) % 100
    local c = copper % 100
    if g > 0 then return string.format("%dg %ds %dc", g, s, c) end
    if s > 0 then return string.format("%ds %dc", s, c) end
    return string.format("%dc", c)
end

--- 库存/数量后缀：`-1` 是无限库存，`0` 是售罄，`1` 不印。
--- 返回 (后缀, 还能不能买)。
local function StockNote(stock)
    local n = Secrets.Number(stock)
    if not n then return "", true end
    if n < 0 then return "无限", true end
    if n == 0 then return "售罄", false end
    if n > 1 then return "×" .. n, true end
    return "", true
end

--- 商人货品前 MAX_ITEMS 条。读法按"谁能用用谁"排：
---   ① `C_MerchantFrame.GetItemInfo(i)`（文档化，返回 `MerchantItemInfo` 表：name / texture / price /
---      stackCount / numAvailable / isPurchasable / isUsable；`numAvailable = -1` 表示无限库存）。
---      1.60 实测这条**可用**（商人窗一开就 8 条带名字价格）。
---   ② 暴雪 FrameXML 老全局 `GetMerchantNumItems()` + `GetMerchantItemInfo(i)`（多返回值形态）。
---      1.60 实测 **`GetMerchantItemInfo` 是 nil**，这条路在本客户端是死的，只留作别的版本兜底。
local function MerchantItems()
    local out = {}
    local api = C_MerchantFrame
    if type(api) == "table" and type(api.GetItemInfo) == "function" then
        for i = 1, 64 do
            local ok, info = pcall(api.GetItemInfo, i)
            if not ok or type(info) ~= "table" then break end
            if type(info.name) == "string" and info.name ~= "" then
                out[#out + 1] = { index = i, info = info, source = "C_MerchantFrame" }
                if #out >= MAX_ITEMS then break end
            end
        end
        if #out > 0 then return out end
    end

    local numFn  = Fn("GetMerchantNumItems")
    local itemFn = Fn("GetMerchantItemInfo")
    if not (numFn and itemFn) then return (#out > 0) and out or nil end
    local okN, count = pcall(numFn)
    count = okN and Secrets.Number(count) or nil
    if not count or count <= 0 then return (#out > 0) and out or nil end
    for i = 1, math.min(count, 64) do
        local ok, name, _, price, stackCount, available = pcall(itemFn, i)
        if ok and type(name) == "string" and name ~= "" then
            out[#out + 1] = {
                index = i,
                source = "old-global",
                info = {
                    name = name,
                    price = Secrets.Number(price),
                    stackCount = Secrets.Number(stackCount),
                    numAvailable = Secrets.Number(available),
                },
            }
            if #out >= MAX_ITEMS then break end
        end
    end
    return out
end

-- ---------------------------------------------------------------- 界面

local function MakeRow(parent, height)
    local button = CreateFrame("Button", nil, parent, "BackdropTemplate")
    button:SetSize(W - PAD * 2, height)
    button:EnableMouse(true)
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.32 })

    local text = Widget:Font(button, 11, "pixel", "neutral", "LEFT")
    text:SetPoint("LEFT", button, "LEFT", 6, 0)
    text:SetPoint("RIGHT", button, "RIGHT", -6, 0)
    text:SetJustifyH("LEFT")
    text:SetWordWrap(false)
    button.text = text
    return button
end

local function Tip(owner, lines)
    local tip = _G.GameTooltip
    if not tip then return end
    pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
    for i = 1, #lines do
        local line = lines[i]
        pcall(tip.AddLine, tip, line[1], line[2] or 1, line[3] or 1, line[4] or 1)
    end
    pcall(tip.Show, tip)
end

local function HideTip()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

local function Layout()
    if not panel then return end
    local y = -HEADER

    listToggle:ClearAllPoints()
    listToggle:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)

    local shown = 0
    if listShown then
        y = y - ROW_H - 2
        for i = 1, MAX_ITEMS do
            local row = itemRows[i]
            if row and row:IsShown() then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, y)
                y = y - ITEM_ROW
                shown = shown + 1
            end
        end
    end

    local height = HEADER + ROW_H + PAD
    if listShown then height = height + shown * ITEM_ROW + 4 end
    panel:SetHeight(height)
end

local function EnsurePanel()
    if panel then return panel end
    local host = _G.MerchantFrame
    if not host then return nil end

    panel = CreateFrame("Frame", "MonetUIMerchantPanel", host, "BackdropTemplate")
    panel:SetWidth(W)
    -- 挂在商人窗右外侧：不覆盖暴雪内容，也不参与它的布局。
    panel:SetPoint("TOPLEFT", host, "TOPRIGHT", 6, 0)
    Widget:Theme(panel, { thickness = 1, bgAlpha = 0.94, borderAlpha = 1 })
    panel:EnableMouse(true)
    panel:Hide()

    local title = Widget:Font(panel, 11, "pixel", "bright", "LEFT")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, -5)
    title:SetText("商人")
    local close = Widget:CloseButton(panel, 16)
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", 2, 2)
    close:SetScript("OnClick", function() listShown = false; panel:Hide() end)

    listToggle = MakeRow(panel, ROW_H)
    listToggle:SetScript("OnClick", function()
        listShown = not listShown
        Layout()
        M:Refresh()
    end)
    listToggle:SetScript("OnEnter", function(self)
        Tip(self, {
            { "补货：列出这个商人的货品" },
            { "左键买 1 个，右键买 5 个。", 0.8, 0.8, 0.8 },
            { "只列前 " .. MAX_ITEMS .. " 条，避免挡住画面。", 0.8, 0.8, 0.8 },
        })
    end)
    listToggle:SetScript("OnLeave", HideTip)

    for i = 1, MAX_ITEMS do
        local row = MakeRow(panel, ITEM_ROW)
        row:Hide()
        row:SetScript("OnClick", function(self, button)
            local item = self.item
            if not item then return end
            local buy = Fn("BuyMerchantItem")
            if not buy then return end
            local info = item.info
            if Secrets.Bool(info.isPurchasable, true) == false then
                ns:Print("这件不卖给你（声望 / 任务 / 货币条件没满足）。")
                return
            end
            local stock = Secrets.Number(info.numAvailable)
            if stock and stock == 0 then return end
            local qty = (button == "RightButton") and 5 or 1
            if stock and stock > 0 and qty > stock then qty = stock end
            pcall(buy, item.index, qty)
            M:Refresh()
        end)
        row:SetScript("OnEnter", function(self)
            local item = self.item
            if not item then return end
            local info = item.info
            local note, buyable = StockNote(info.numAvailable)
            local lines = {
                { tostring(info.name) },
                { "单价 " .. Coin(info.price), 0.9, 0.9, 0.9 },
                { "库存 " .. (note ~= "" and note or "1"), 0.8, 0.8, 0.8 },
            }
            if buyable then
                lines[#lines + 1] = { "左键买 1，右键买 5（库存不足按库存给）。", 0.8, 0.8, 0.8 }
            else
                lines[#lines + 1] = { "当前买不到（售罄 / 条件不满足）。", 1, 0.5, 0.4 }
            end
            Tip(self, lines)
        end)
        row:SetScript("OnLeave", HideTip)
        itemRows[i] = row
    end

    Layout()
    return panel
end

local function SetRowText(row, text, enabled)
    row.text:SetText(text or "")
    if enabled == false then
        Widget:ColorText(row.text, "muted")
    else
        Widget:ColorText(row.text, "neutral")
    end
end

--- 重画：货品清单。窗口没开就直接返回（零开销）。
function M:Refresh()
    if not panel or not panel:IsShown() then return end

    -- 补货清单
    local items = MerchantItems()
    local total = (items and #items) or 0
    if not items then
        SetRowText(listToggle, "补货：客户端没有 C_MerchantFrame.GetItemInfo", false)
    elseif total == 0 then
        SetRowText(listToggle, "补货" .. (listShown and "（这个商人没货）" or ""), false)
    else
        SetRowText(listToggle, (listShown and "收起货品 ▾" or ("补货 ▸ " .. total .. " 种")), true)
    end

    for i = 1, MAX_ITEMS do
        local row = itemRows[i]
        local entry = listShown and items and items[i] or nil
        if row then
            row.item = entry
            if entry then
                local info = entry.info
                local note, buyable = StockNote(info.numAvailable)
                if Secrets.Bool(info.isPurchasable, true) == false then buyable = false end
                local label = tostring(info.name)
                if note ~= "" then label = label .. "  " .. note end
                row.text:SetText(label)
                Widget:ColorText(row.text, buyable and "neutral" or "muted")
                row:Show()
            else
                row:Hide()
            end
        end
    end
    Layout()
end

function M:Show()
    local p = EnsurePanel()
    if not p then return end
    p:Show()
    self:Refresh()
end

function M:Hide()
    if panel then panel:Hide() end
end

function M:Initialize()
    if not EventBus then return end
    EventBus:Register("MERCHANT_SHOW", function() M:Show() end)
    EventBus:Register("MERCHANT_CLOSED", function() M:Hide() end)
    -- `MERCHANT_UPDATE` 兼作"面板还没建就直接补建"：万一 SHOW 那一拍我们还没初始化
    -- （登录落在商人窗已开的状态 / 模块是运行期才被打开），这里能接住。
    EventBus:Register("MERCHANT_UPDATE", function()
        if not panel then
            local host = _G.MerchantFrame
            if not host or not host:IsShown() then return end
            M:Show()
            return
        end
        M:Refresh()
    end)
    EventBus:Register("BAG_UPDATE", function() M:Refresh() end)
    EventBus:Register("PLAYER_MONEY", function() M:Refresh() end)
    EventBus:Register("PLAYER_ENTERING_WORLD", function() M:Refresh() end)
end

function M:SetEnabled(value)
    if not value then M:Hide() end
end

-- ---------------------------------------------------------------- 自查（`/mui merchant`）

local function SafeText(value)
    if value == nil then return "nil" end
    local ok, text = pcall(tostring, value)
    if not ok then return "secret" end
    return text
end

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    if sub ~= "" and sub ~= "probe" and sub ~= "diag" then return false end

    local host = _G.MerchantFrame
    local shown = false
    if host and type(host.IsShown) == "function" then
        local okS, v = pcall(host.IsShown, host)
        shown = okS and v and true or false
    end
    ns:Print("商人窗：" .. (host and "已加载" or "不存在")
        .. " | 当前显示=" .. (shown and "是" or "**否**")
        .. " | 我们的面板=" .. (panel and (panel:IsShown() and "打开" or "已建未开") or "未建"))
    if not shown then
        ns:Print("  ⇒ 窗没开：下面几行读到空是**正常的**。先把商人点开，再跑一次这条。")
    end
    ns:Print("API：BuyMerchantItem=" .. SafeText(Fn("BuyMerchantItem")))
    local api = C_MerchantFrame
    ns:Print("C_MerchantFrame：" .. (type(api) == "table" and "存在" or "不存在")
        .. " | GetItemInfo=" .. SafeText(api and api.GetItemInfo))

    local numFn = Fn("GetMerchantNumItems")
    local numOk, numCount
    if numFn then numOk, numCount = pcall(numFn) end
    ns:Print("老全局：GetMerchantNumItems=" .. SafeText(numFn)
        .. "（" .. (numOk and SafeText(numCount) or "抛错") .. " 条）"
        .. " | GetMerchantItemInfo=" .. SafeText(Fn("GetMerchantItemInfo")))
    local items = MerchantItems()
    ns:Print("货品：" .. (items and (#items .. " 条（上限 " .. MAX_ITEMS .. "，来源 " .. tostring(items[1] and items[1].source) .. "）") or "读不到"))
    if items then
        for i = 1, math.min(#items, 3) do
            local info = items[i].info
            ns:Print("  #" .. items[i].index .. " " .. SafeText(info.name)
                .. " · 单价=" .. SafeText(info.price)
                .. " · 库存=" .. SafeText(info.numAvailable)
                .. " · 每组=" .. SafeText(info.stackCount)
                .. " · 可买=" .. SafeText(info.isPurchasable))
        end
    end
    if (not items or #items == 0) and type(api) == "table" and type(api.GetItemInfo) == "function" then
        local ok1, i1 = pcall(api.GetItemInfo, 1)
        ns:Print("  C_MerchantFrame.GetItemInfo(1) 原始=(ok=" .. tostring(ok1)
            .. ", type=" .. type(i1) .. ", " .. SafeText(i1) .. ")")
    end
    return true
end

ns:Register("Merchant", M)
