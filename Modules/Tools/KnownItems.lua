-- Modules/Tools/KnownItems.lua
-- 商人处的"这条我已经有了"标记。
--
-- 本客户端**没有** `C_Item.IsItemKnown`（也没有玩具 / 宠物按物品查的接口），所以按三条真能判的：
--   · 已学配方：C_MerchantFrame.GetItemInfo 给的 spellID → C_TradeSkillUI.GetRecipeInfo(spellID).learned；
--   · 已收集坐骑：C_MountJournal.GetMountFromSpell(spellID) → GetMountInfoByID(...).isCollected；
--   · 官方 tooltip 文本（思路参考 NDui AlreadyKnown）：C_TooltipInfo.GetHyperlink 的行文本命中
--     COLLECTED（已收藏）或 ITEM_SPELL_KNOWN（已学会）；不 hook 暴雪更新函数，也不改暴雪按钮贴图。
-- 判不了的东西（tooltip 文本也不含标记的收藏品）一律不打标。
--
-- 标记是我们自己挂在 MerchantItem 按钮上的 texture（只在商人开着的时候建，关掉即回收到池）。
-- 不写按钮字段、不改按钮脚本 —— 幂等簿记走旁表。

local ADDON_NAME, ns = ...
local EventBus = ns.EventBus
local Secrets  = ns.Secrets

local M = { name = "KnownItems" }
ns.KnownItems = M

local MAX_SLOTS = 20      -- 商人物品槽上限（GetItemInfo 返回 nil 就停）
local MARK_SIZE = 7       -- 角标边长（UI 单位）
local MAX_MARKS = 24      -- 角标池上限

local enabled
local marks = {}          -- 角标池：{ tex, button }
local markOf = setmetatable({}, { __mode = "k" })   -- 按钮 → 角标（弱键，不写按钮字段）
local tooltipKnownCache = {}   -- 本轮商人：link → tooltip 是否显示已知（MERCHANT_SHOW 清空）

local function SlotLink(slot)
    local fn = _G.GetMerchantItemLink
    if type(fn) == "function" then
        local ok, link = pcall(fn, slot)
        if ok and type(link) == "string" and Secrets.CanRead(link) and not Secrets.IsSecret(link) then
            return link
        end
    end

    -- 退回按钮自带的 link（FrameXML 商人刷新时现场写的，只读不写）。
    local button = _G["MerchantItem" .. slot .. "ItemButton"]
    if button then
        local ok, link = pcall(function() return button.link end)
        if ok and type(link) == "string" and Secrets.CanRead(link) and not Secrets.IsSecret(link) then
            return link
        end
    end
    return nil
end

--- 用官方 tooltip 数据判断"已学会 / 已收藏"；返回 true/false，API 不可用或读不到时返回 nil。
local function TooltipSaysKnown(link)
    local api = _G.C_TooltipInfo
    if type(api) ~= "table" or type(api.GetHyperlink) ~= "function" then return nil end

    local ok, data = pcall(api.GetHyperlink, link, nil, nil, true)
    if not ok or type(data) ~= "table" or Secrets.IsSecret(data) or not Secrets.CanRead(data) then
        return nil
    end
    local lines = data.lines
    if type(lines) ~= "table" or Secrets.IsSecret(lines) or not Secrets.CanRead(lines) then
        return nil
    end

    local collected = _G.COLLECTED
    local spellKnown = _G.ITEM_SPELL_KNOWN
    if type(collected) ~= "string" or collected == "" then collected = nil end
    if type(spellKnown) ~= "string" or spellKnown == "" then spellKnown = nil end
    if not collected and not spellKnown then return nil end

    for i = 1, #lines do
        local okText, text = pcall(function()
            local line = lines[i]
            return type(line) == "table" and line.leftText or nil
        end)
        if okText and type(text) == "string" and Secrets.CanRead(text) and not Secrets.IsSecret(text) then
            if (spellKnown and text == spellKnown)
                or (collected and string.find(text, collected, 1, true)) then
                return true
            end
        end
    end
    return false
end

local function TooltipKnown(link)
    if not link then return false end
    local cached = tooltipKnownCache[link]
    if cached ~= nil then return cached end
    local known = TooltipSaysKnown(link)
    if known ~= nil then
        tooltipKnownCache[link] = known
    end
    return known == true
end

local function KnownReason(info, link)
    if type(info) ~= "table" then return nil end

    local spellID = Secrets.Number(info.spellID, nil)
    if spellID and spellID > 0 then
        -- ① 配方
        if _G.C_TradeSkillUI and type(_G.C_TradeSkillUI.GetRecipeInfo) == "function" then
            local ok, recipe = pcall(_G.C_TradeSkillUI.GetRecipeInfo, spellID)
            if ok and type(recipe) == "table" and Secrets.Bool(recipe.learned, false) then
                return "配方已学"
            end
        end

        -- ② 坐骑
        local j = _G.C_MountJournal
        if j and type(j.GetMountFromSpell) == "function" and type(j.GetMountInfoByID) == "function" then
            local ok, mountID = pcall(j.GetMountFromSpell, spellID)
            if ok and type(mountID) == "number" then
                local ok2, _, _, _, _, _, _, _, _, _, _, _, collected = pcall(j.GetMountInfoByID, mountID)
                if ok2 and Secrets.Bool(collected, false) then
                    return "坐骑已收集"
                end
            end
        end
    end

    -- ③ 官方 tooltip 文本（配方 / 坐骑 / 玩具 / 外观等已收藏或已学会的物品）
    if TooltipKnown(link) then
        return "tooltip 已知"
    end

    return nil
end

--- 取一个角标（第一次用时建，父在按钮上；我们自己的 texture，不碰按钮字段）。
local function Acquire(button)
    local tex = markOf[button]
    if tex then return tex end
    for i = 1, #marks do
        local entry = marks[i]
        if not entry.used then
            entry.used = true
            entry.button = button
            entry.tex:ClearAllPoints()
            entry.tex:SetPoint("TOPRIGHT", button, "TOPRIGHT", 2, 2)
            entry.tex:SetParent(button)
            entry.tex:Show()
            markOf[button] = entry.tex
            return entry.tex
        end
    end
    if #marks >= MAX_MARKS then return nil end
    local tex = button:CreateTexture(nil, "OVERLAY")
    tex:SetSize(MARK_SIZE, MARK_SIZE)
    local r, g, b = ns.Color:GetHighlight()
    tex:SetColorTexture(r, g, b, 0.95)
    tex:SetPoint("TOPRIGHT", button, "TOPRIGHT", 2, 2)
    marks[#marks + 1] = { tex = tex, button = button, used = true }
    markOf[button] = tex
    return tex
end

local function Release(button)
    local tex = markOf[button]
    if not tex then return end
    markOf[button] = nil
    tex:Hide()
    for i = 1, #marks do
        if marks[i].tex == tex then marks[i].used = false; marks[i].button = nil; return end
    end
end

local function Refresh()
    if not enabled then return end
    local mf = _G.MerchantFrame
    if not mf then return end

    -- 先把上一轮的全部收起来：商人内容一换，旧的标就全部作废。
    for i = 1, #marks do
        if marks[i].used then
            marks[i].used = false
            marks[i].button = nil
            marks[i].tex:Hide()
        end
    end
    for button in pairs(markOf) do markOf[button] = nil end

    local api = _G.C_MerchantFrame
    if not api or type(api.GetItemInfo) ~= "function" then return end
    for slot = 1, MAX_SLOTS do
        local ok, info = pcall(api.GetItemInfo, slot)
        if not ok or type(info) ~= "table" then break end
        local reason = KnownReason(info, SlotLink(slot))
        if reason then
            local button = _G["MerchantItem" .. slot]
            if button then
                local tex = Acquire(button)
                if tex and tex.SetVertexColor then
                    -- 配方用高亮色，坐骑 / tooltip 其他知道项用边框色，一眼能分。
                    local r, g, b = ns.Color:GetHighlight()
                    if reason ~= "配方已学" then r, g, b = ns.Color:GetBorder() end
                    tex:SetColorTexture(r, g, b, 0.95)
                end
            end
        end
    end
end

local function ClearAll()
    for i = 1, #marks do
        marks[i].used = false
        marks[i].button = nil
        marks[i].tex:Hide()
    end
    for button in pairs(markOf) do markOf[button] = nil end
end

function M:Apply()
    if enabled then
        Refresh()
    else
        ClearAll()
    end
end

function M:Initialize()
    enabled = true
    EventBus:Register("MERCHANT_SHOW", function()
        if not enabled then return end
        tooltipKnownCache = {}
        -- 按钮可能比事件晚一拍建出来，下一帧再刷一次。
        Refresh()
        if _G.C_Timer and _G.C_Timer.After then _G.C_Timer.After(0.1, Refresh) end
    end)
    EventBus:Register("MERCHANT_UPDATE", function()
        if enabled then Refresh() end
    end)
end

function M:SetEnabled(value)
    enabled = value and true or false
    if enabled then Refresh() else ClearAll() end
end

--- /mui knownitems ：把判定路径与原样读数打出来（商人开着时最有意义）。
function M:HandleCommand(rest)
    local cmd = (rest or ""):match("^%s*(%S*)"):lower()
    if cmd == "diag" or cmd == "" then
        if not _G.MerchantFrame or not _G.MerchantFrame:IsShown() then
            ns:Print("商人没开：打开商人后再跑一次 /mui knownitems diag。")
            return true
        end
        local count = 0
        local known = 0
        for slot = 1, MAX_SLOTS do
            local ok, info = pcall(_G.C_MerchantFrame.GetItemInfo, slot)
            if not ok or type(info) ~= "table" then break end
            count = count + 1
            local link = SlotLink(slot)
            local reason = KnownReason(info, link)
            if reason then
                known = known + 1
                ns:Print(string.format("  槽 %d  spellID=%s  链接=%s  → %s",
                    slot, tostring(info.spellID), link and "有" or "无", reason))
            end
        end
        ns:Print(string.format("商人 %d 个槽，其中 %d 个已有（配方 / 坐骑 / tooltip 文本）。", count, known))
        return true
    end
    ns:Print("用法：/mui knownitems [diag]")
    return true
end

ns:Register("KnownItems", M)
