-- Modules/Tools/Durability.lua
-- 装备耐久警告：最低耐久跌破阈值时用通知横幅提醒一次，修好 / 换装回到阈值 +HYSTERESIS 以上才重新武装。
-- 只读装备耐久：事件由 UPDATE_INVENTORY_DURABILITY / PLAYER_EQUIPMENT_CHANGED / PLAYER_ENTERING_WORLD
-- 驱动，平时没有 OnUpdate；没有 Toast 模块时退化成聊天框一行。GetInventoryItemDurability 在 1.60 实测存在。

local ADDON_NAME, ns = ...

local EventBus = ns.EventBus
local Secrets  = ns.Secrets

local M = { name = "Durability" }
ns.Durability = M

-- 头 / 肩 / 胸 / 腰 / 腿 / 靴 / 腕 / 手 / 主手 / 副手 / 远程（= InventorySlotId 1…18 里带耐久的那些）。
-- ⚠ 槽位号是**客户端枚举**，不许按名字猜：15 = 披风（无耐久）、16 = 主手、17 = 副手、18 = 远程。
local SLOTS = { 1, 3, 5, 6, 7, 8, 9, 10, 16, 17, 18 }
local SLOT_LABEL = {
    [1] = "头部", [3] = "肩部", [5] = "胸甲", [6] = "腰带", [7] = "腿部",
    [8] = "靴子", [9] = "手腕", [10] = "手套", [16] = "主手", [17] = "副手", [18] = "远程",
}
local HYSTERESIS = 5     -- 高出阈值这么多才算"修好了"，免得在阈值上下反复报警

local mode               -- "slot" | "unit"：本会话用哪种参数形态，探测一次就定
local armed = true       -- true = 下次跌破阈值还要报警

function M:Settings()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.durability) ~= "table" then db.durability = {} end
    return db.durability
end

function M:GetSetting(key)
    local value = self:Settings()[key]
    if value == nil then value = ns.DEFAULTS.durability[key] end
    return value
end

local function ReadSlotWith(kind, slot)
    local fn = _G.GetInventoryItemDurability
    if type(fn) ~= "function" then return nil end

    local ok, current, maximum
    if kind == "unit" then
        ok, current, maximum = pcall(fn, "player", slot)
    else
        ok, current, maximum = pcall(fn, slot)
    end
    if not ok then return nil end

    current, maximum = Secrets.Number(current), Secrets.Number(maximum)
    if not current or not maximum or maximum <= 0 then return nil end
    return current, maximum
end

local function DurabilityForSlot(slot)
    if type(_G.GetInventoryItemDurability) ~= "function" then return nil end
    if mode then return ReadSlotWith(mode, slot) end

    -- 未定形：拿这件装备试两种参数形态，**读出数字的**才算本会话形态。只看"pcall 没报错"会把空槽的
    -- nil, nil 当成成功，形态就此定错，之后每件都读不出（格子和提示永远空白，且不报错）。
    for _, kind in ipairs({ "slot", "unit" }) do
        local current, maximum = ReadSlotWith(kind, slot)
        if current then
            mode = kind
            return current, maximum
        end
    end
    return nil
end

--- 一件装备的名字：优先物品链接里的 `[名字]`，读不出（无链接 / 机密串）时退回槽位名（机密串连 match 都会抛）。
local function ItemName(slot)
    local fn = _G.GetInventoryItemLink
    local link
    if type(fn) == "function" then
        local ok, value = pcall(fn, "player", slot)
        if not ok or type(value) ~= "string" or value == "" then
            ok, value = pcall(fn, slot)
        end
        if ok and type(value) == "string" and value ~= "" and Secrets.CanRead(value) then
            local okMatch, name = pcall(string.match, value, "%[(.-)%]")
            if okMatch and type(name) == "string" and name ~= "" then link = name end
        end
    end
    return link or SLOT_LABEL[slot]
end

local function Lowest()
    local worst
    for _, slot in ipairs(SLOTS) do
        local current, maximum = DurabilityForSlot(slot)
        if current then
            local pct = current / maximum * 100
            if not worst or pct < worst then worst = pct end
        end
    end
    return worst
end

------------------------------------------------------------------------------
-- 对外读数（耐久格与 /mui 探针都走这里，不许在别处抄第二份槽位表）：Signature / ReadSlot / Scan。
function M:Signature() return mode end

function M:ReadSlot(slot) return DurabilityForSlot(slot) end

M.SLOTS = SLOTS

--- 背包物品的名字：`C_Container.GetContainerItemLink` 的 `[名字]`，读不出（空位 / 机密串）时 nil。
--- 装备名走 `ItemName` 的 `GetInventoryItemLink`（1.60 实测存在），与背包这条是两套 API。
local function BagItemName(bag, slot)
    local api = _G.C_Container
    local fn = api and api.GetContainerItemLink
    if type(fn) ~= "function" then return nil end
    local ok, link = pcall(fn, bag, slot)
    if not ok or type(link) ~= "string" or link == "" then return nil end
    if not Secrets.CanRead(link) then return nil end
    local okMatch, name = pcall(string.match, link, "%[(.-)%]")
    if okMatch and type(name) == "string" and name ~= "" then return name end
    return nil
end

-- 0 = 背包本体，1–4 = 普通包，5 = 材料包（BagIndex 枚举，见 docs/api/TYPES.md）。
local BAG_INDEXES = { 0, 1, 2, 3, 4, 5 }

--- **背包内物品**的耐久：槽位路径读不出时的兜底数据源（返回结构同 M:Scan() 另加 source = "bags"）；只扫耐久列。
function M:ScanBags()
    local api = _G.C_Container
    if not api or type(api.GetContainerItemDurability) ~= "function"
        or type(api.GetContainerNumSlots) ~= "function" then
        return nil
    end

    local out = { count = 0, items = {}, source = "bags" }
    local sum = 0

    for i = 1, #BAG_INDEXES do
        local bag = BAG_INDEXES[i]
        local okSlots, numSlots = pcall(api.GetContainerNumSlots, bag)
        numSlots = okSlots and Secrets.Number(numSlots) or nil
        if numSlots and numSlots >= 1 then
            for slot = 1, numSlots do
                local ok, current, maximum = pcall(api.GetContainerItemDurability, bag, slot)
                if ok then
                    current, maximum = Secrets.Number(current), Secrets.Number(maximum)
                    if current and maximum and maximum > 0 then
                        local pct = current / maximum * 100
                        if pct > 100 then pct = 100 end
                        local name = BagItemName(bag, slot) or ("背包 " .. bag .. " · 槽 " .. slot)
                        out.count = out.count + 1
                        sum = sum + pct
                        out.items[#out.items + 1] = {
                            slot = slot, bag = bag, name = name, pct = pct,
                            current = current, maximum = maximum,
                        }
                        if not out.lowest or pct < out.lowest then
                            out.lowest, out.lowestName = pct, name
                        end
                    end
                end
            end
        end
    end

    if out.count == 0 then return nil end
    out.percent = sum / out.count
    table.sort(out.items, function(a, b) return a.pct < b.pct end)
    return out
end

--- 全量扫描：{ percent = 平均, lowest, lowestSlot, lowestName, count, items = { {slot, name, pct, ...} } }。
--- 一件都读不出时 nil；items 按耐久从低到高排，提示框直接照排 ⇒ 最该修的那件在第一行。
function M:Scan()
    local out = { count = 0, items = {}, source = "slots" }
    local sum = 0

    for i = 1, #SLOTS do
        local slot = SLOTS[i]
        local current, maximum = DurabilityForSlot(slot)
        if current then
            local pct = current / maximum * 100
            if pct > 100 then pct = 100 end
            local name = ItemName(slot)
            out.count = out.count + 1
            sum = sum + pct
            out.items[#out.items + 1] = { slot = slot, name = name, pct = pct, current = current, maximum = maximum }
            if not out.lowest or pct < out.lowest then
                out.lowest, out.lowestSlot, out.lowestName = pct, slot, name
            end
        end
    end

    if out.count == 0 then return nil end
    out.percent = sum / out.count
    table.sort(out.items, function(a, b) return a.pct < b.pct end)
    return out
end

local function Check()
    if not M.active then return end
    if M:GetSetting("warn") == false then return end

    -- 1.60.1 实测 GetInventoryItemDurability(slot) 可用；哪天被收回，"读出数字才定形"会让它自动静默失效。
    local pct = Lowest()
    if not pct then return end

    local threshold = tonumber(M:GetSetting("threshold")) or 30
    if pct <= threshold then
        if not armed then return end
        armed = false

        local text = string.format("最低剩 %d%%，记得修理", math.floor(pct + 0.5))
        local toast = ns:GetModule("Toast")
        if toast and toast.Notify then
            -- 告警族带 ⚠ 图标 + 危险红（2026-11-16 全仓提示/告警接图标的口径）。
            toast:Notify("装备耐久", text, {
                icon = "monet_warning",
                tint = { ns.Color:GetDanger() },
            })
        else
            ns:Print("装备耐久：" .. text)
        end
    elseif pct > threshold + HYSTERESIS then
        armed = true
    end
end

function M:Initialize()
    self.active = true
    EventBus:Register("UPDATE_INVENTORY_DURABILITY", function()
        if M.active then Check() end
    end)
    EventBus:Register("PLAYER_EQUIPMENT_CHANGED", function()
        if M.active then Check() end
    end)
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        -- 不重新武装：否则每换一个区域就再提醒一次。登录那次 armed 仍是初始 true，"带着残血装备上线"照样提示。
        if M.active then Check() end
    end)
end

function M:Apply()
    if self.active then
        armed = true
        Check()
    end
end

function M:SetEnabled(value)
    self.active = value and true or false
    if self.active then
        armed = true
        Check()
    end
end

ns:Register("Durability", M)
