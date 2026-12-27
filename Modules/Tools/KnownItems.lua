-- Modules/Tools/KnownItems.lua
-- 商人处的"这条我已经有了"标记。
--
-- 本客户端**没有** `C_Item.IsItemKnown`（也没有玩具 / 宠物按物品查的接口），所以只做两条真能判的：
--   · 已学配方：C_MerchantFrame.GetItemInfo 给的 spellID → C_TradeSkillUI.GetRecipeInfo(spellID).learned；
--   · 已收集坐骑：C_MountJournal.GetMountFromSpell(spellID) → GetMountInfoByID(...).isCollected。
-- 判不了的东西（玩具 / 宠物 / 图纸以外的收藏品）一律不打标，面板上也这么写。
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

local function KnownReason(info)
    if type(info) ~= "table" then return nil end
    local spellID = Secrets.Number(info.spellID, nil)
    if not spellID or spellID <= 0 then return nil end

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
        local reason = KnownReason(info)
        if reason then
            local button = _G["MerchantItem" .. slot]
            if button then
                local tex = Acquire(button)
                if tex and tex.SetVertexColor then
                    -- 配方和坐骑用不同颜色，一眼能分。
                    local r, g, b = ns.Color:GetHighlight()
                    if reason == "坐骑已收集" then r, g, b = ns.Color:GetBorder() end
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
            local reason = KnownReason(info)
            if reason then
                known = known + 1
                ns:Print(string.format("  槽 %d  spellID=%s  → %s", slot, tostring(info.spellID), reason))
            end
        end
        ns:Print(string.format("商人 %d 个槽，其中 %d 个已有（配方 / 坐骑）。玩具与宠物本客户端查不到，不打标。", count, known))
        return true
    end
    ns:Print("用法：/mui knownitems [diag]")
    return true
end

ns:Register("KnownItems", M)
