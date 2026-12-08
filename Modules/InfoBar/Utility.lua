-- Modules/InfoBar/Utility.lua
-- 信息栏三块「小工具」数据：炉石冷却 / 专业等级 / 副本锁定剩余。
--
-- 三块都只是**读**客户端已有的数，不写任何暴雪对象、不挂 hook，所以没有污染面；
-- 每个值都过 `Secrets.Number` / `pcall`，读不到就把这块留空（信息条按 hasText 自动隐藏该格）。
--
-- 1.60.1 · 71309 的 API 现状（`node tools/api-lookup.js` + `docs/api/FUNCTIONS.md` 核过）：
--   · 炉石   ：`C_Item.GetItemCount(6948)` + `C_Container.GetItemCooldown(6948)` —— 都在；
--   · 专业   ：`C_TradeSkillUI.GetBaseProfessionInfo()` / `GetChildProfessionInfo()` 返回
--              `ProfessionInfo { professionName, skillLevel, maxSkillLevel, ... }` —— 都在；
--   · 副本锁 ：**本客户端没有副本列表**（`GetNumSavedInstances` / `GetSavedInstanceInfo` 双双不存在，
--              文档里的 Instance 组是 legacy 版），只有一个 `GetInstanceLockTimeRemaining()`，
--              语义是"当前所在实例的锁定剩余"，拿不到列表也就画不出"哪几个本还锁着"。
--              所以这块默认关（`Core.lua` 的 DEFAULTS 里 `lockout = false`），只在实测确认
--              它确实有值之后再考虑默认开启；块本身留着，玩家手动开就有数。

local ADDON_NAME, ns = ...

local M       = ns.InfoBar
if not M then return end

local Secrets = ns.Secrets

local HEARTHSTONE = 6948

local function Tip()
    return _G.GameTooltip
end

--- 秒数 → `2h3m` / `12m` / `45s`（只用于已经确认是普通数字的值）。
local function ClockText(seconds)
    seconds = math.floor(seconds or 0)
    if seconds <= 0 then return nil end
    if seconds >= 3600 then
        return string.format("%dh%dM", math.floor(seconds / 3600), math.floor(seconds % 3600 / 60))
    elseif seconds >= 60 then
        return string.format("%dm", math.floor(seconds / 60))
    end
    return string.format("%ds", seconds)
end

-- ---------------------------------------------------------------- 炉石冷却

--- 剩余冷却秒数。`GetItemCooldown` 返回 `(startTime, duration, enable)`，两个都是绝对时间/总长，
--- 都可能是机密（受限期），所以先过 `Secrets.Number`，任何一项拿不到就返回 nil（= 未知，不冒充"就绪"）。
local function HearthRemaining()
    local api = C_Container
    if type(api) ~= "table" or type(api.GetItemCooldown) ~= "function" then return nil end
    local ok, startTime, duration = pcall(api.GetItemCooldown, HEARTHSTONE)
    if not ok then return nil end
    local start = Secrets.Number(startTime)
    local span  = Secrets.Number(duration)
    if not start or not span or span <= 0 then return 0 end       -- 没有冷却
    local now = Secrets.Number(_G.GetTime and _G.GetTime())
    if not now then return nil end
    local left = start + span - now
    if left <= 0 then return 0 end
    if left > 7 * 86400 then return nil end                        -- 明显是脏读数（AGENTS 的 30 天保险同理）
    return left
end

local function HearthHasItem()
    local item = C_Item
    if type(item) ~= "table" or type(item.GetItemCount) ~= "function" then return true end
    local ok, count = pcall(item.GetItemCount, HEARTHSTONE)
    if not ok then return true end
    local n = Secrets.Number(count)
    return n == nil or n > 0
end

local function HearthUpdate(block)
    if not HearthHasItem() then
        M:SetText(block, "")
        return
    end
    local left = HearthRemaining()
    if left == nil then
        M:SetText(block, "")
        return
    end
    if left <= 0 then
        M:SetText(block, "炉石 就绪")
        return
    end
    local text = ClockText(left)
    M:SetText(block, text and ("炉石 " .. text) or "炉石 冷却")
end

local function HearthTooltip(block)
    local tip = Tip()
    if not tip then return end
    pcall(tip.AddLine, tip, "炉石", 0.6, 0.8, 1)
    if not HearthHasItem() then
        pcall(tip.AddLine, tip, "背包里没有炉石（6948）", 0.8, 0.8, 0.8)
        return
    end
    local left = HearthRemaining()
    if left == nil then
        pcall(tip.AddLine, tip, "冷却读不出来（本客户端在受限期可能不给这项数据）", 0.8, 0.8, 0.8)
    elseif left <= 0 then
        pcall(tip.AddLine, tip, "可以用了", 0.5, 1, 0.5)
    else
        pcall(tip.AddLine, tip, "剩余 " .. (ClockText(left) or "?"), 1, 0.8, 0.4)
    end
end

M:RegisterBlock({
    key         = "hearth",
    label       = "炉石",
    position    = "LEFT",
    trackSample = "炉石 冷却 59m",
    events      = { "PLAYER_ENTERING_WORLD", "BAG_UPDATE_COOLDOWN", "SPELL_UPDATE_COOLDOWN", "PLAYER_REGEN_ENABLED" },
    update      = HearthUpdate,
    -- 逐秒刷新交给信息条那条共享秒刷订阅（1s），块自己不挂 OnUpdate。
    onUpdate    = function(block, dt)
        block.acc = (block.acc or 0) + (tonumber(dt) or 1)
        if block.acc >= 1 then
            block.acc = 0
            HearthUpdate(block)
        end
    end,
    tooltip     = HearthTooltip,
})

-- ---------------------------------------------------------------- 专业等级

--- 一条 `ProfessionInfo` 是否"真的学了"。
--- 实机判据（1.60.1 · 71309）：没学时 `GetBaseProfessionInfo()` / `GetChildProfessionInfo()` 仍会返回
--- 一个**空壳** —— `professionName = ""`、`skillLevel = 0`、`maxSkillLevel = 0`。直接打印就是 `" 0/0"`。
--- 所以名字空串或等级为 0 一律当"没有这一门"。
local function NormalizeInfo(info)
    if type(info) ~= "table" then return nil end
    local name = info.professionName
    if type(name) ~= "string" or name == "" then return nil end
    local level = Secrets.Number(info.skillLevel)
    if not level or level <= 0 then return nil end
    return info
end

--- 两个专业（主专业优先）。
--- 主路：`GetAllProfessionTradeSkillLines()` 给出**已学**的技能线 → `GetProfessionInfoBySkillLineID` 逐个取；
--- 退路：`GetBaseProfessionInfo` / `GetChildProfessionInfo`（会返回空壳，靠 NormalizeInfo 筛掉）。
local function ProfessionInfos()
    local api = C_TradeSkillUI
    if type(api) ~= "table" then return nil end

    local out, seen = {}, {}

    local getAll = api.GetAllProfessionTradeSkillLines
    local byLine = api.GetProfessionInfoBySkillLineID
    if type(getAll) == "function" and type(byLine) == "function" then
        local ok, lines = pcall(getAll)
        if ok and type(lines) == "table" then
            for i = 1, #lines do
                local id = Secrets.Number(lines[i])
                if id then
                    local got, info = pcall(byLine, id)
                    local clean = got and NormalizeInfo(info) or nil
                    if clean and not seen[clean.professionName] then
                        seen[clean.professionName] = true
                        out[#out + 1] = clean
                    end
                end
            end
        end
    end

    if #out == 0 then
        for _, getter in ipairs({ "GetBaseProfessionInfo", "GetChildProfessionInfo" }) do
            local fn = api[getter]
            if type(fn) == "function" then
                local ok, info = pcall(fn)
                local clean = ok and NormalizeInfo(info) or nil
                if clean and not seen[clean.professionName] then
                    seen[clean.professionName] = true
                    out[#out + 1] = clean
                end
            end
        end
    end

    if #out == 0 then return nil end

    -- 主专业排前面（没有 `isPrimaryProfession` 字段的老数据就按原顺序）。
    table.sort(out, function(a, b)
        return (a.isPrimaryProfession and 1 or 0) > (b.isPrimaryProfession and 1 or 0)
    end)
    return out
end

local function ProfessionUpdate(block)
    local infos = ProfessionInfos()
    block.profInfos = infos
    if not infos then
        M:SetText(block, "")
        return
    end

    local parts = {}
    for i = 1, #infos do
        local info = infos[i]
        local level = Secrets.Number(info.skillLevel)
        if level then
            parts[#parts + 1] = string.format("%s %d", info.professionName, math.floor(level))
        else
            parts[#parts + 1] = info.professionName
        end
    end
    M:SetText(block, table.concat(parts, " · "))
end

local function ProfessionTooltip(block)
    local tip = Tip()
    if not tip then return end
    local infos = (type(block) == "table" and block.profInfos) or ProfessionInfos()
    pcall(tip.AddLine, tip, "专业", 0.6, 0.8, 1)
    if not infos then
        pcall(tip.AddLine, tip, "读不出专业（本客户端没有 C_TradeSkillUI.GetBaseProfessionInfo？）", 0.8, 0.8, 0.8)
        return
    end
    for i = 1, #infos do
        local info = infos[i]
        local level = Secrets.Number(info.skillLevel)
        local max   = Secrets.Number(info.maxSkillLevel)
        pcall(tip.AddDoubleLine, tip, info.professionName,
            level and string.format("%d / %s", math.floor(level), max and math.floor(max) or "?" ) or "?",
            1, 1, 1, 1, 1, 1)
    end
end

M:RegisterBlock({
    key         = "prof",
    label       = "专业",
    position    = "LEFT",
    trackSample = "锻造 300 · 采矿 300",
    events      = { "PLAYER_ENTERING_WORLD", "SKILL_LINES_CHANGED", "CHAT_MSG_SKILL", "TRADE_SKILL_UPDATE" },
    update      = ProfessionUpdate,
    tooltip     = ProfessionTooltip,
})

-- ---------------------------------------------------------------- 副本锁定剩余（默认关）

--- 当前实例的锁定剩余。列表 API 在这个客户端不存在，所以只有"一个数"，没有"哪几个本"。
local function LockoutRemaining()
    local fn = _G.GetInstanceLockTimeRemaining
    if type(fn) ~= "function" then return nil end
    local ok, timeLeft = pcall(fn)
    if not ok then return nil end
    local left = Secrets.Number(timeLeft)
    if not left or left <= 0 then return nil end
    return left
end

local function LockoutUpdate(block)
    local left = LockoutRemaining()
    if not left then
        M:SetText(block, "")
        return
    end
    local text = ClockText(left)
    M:SetText(block, text and ("锁定 " .. text) or "")
end

local function LockoutTooltip()
    local tip = Tip()
    if not tip then return end
    pcall(tip.AddLine, tip, "副本锁定", 0.6, 0.8, 1)
    local left = LockoutRemaining()
    if not left then
        pcall(tip.AddLine, tip, "本客户端没有副本列表 API，且当前实例没有锁定读数", 0.8, 0.8, 0.8)
        return
    end
    pcall(tip.AddLine, tip, "当前实例剩余 " .. (ClockText(left) or "?"), 1, 0.8, 0.4)
end

M:RegisterBlock({
    key         = "lockout",
    label       = "副本锁定",
    position    = "LEFT",
    trackSample = "锁定 59m",
    events      = { "PLAYER_ENTERING_WORLD", "UPDATE_INSTANCE_INFO", "ZONE_CHANGED_NEW_AREA" },
    update      = LockoutUpdate,
    tooltip     = LockoutTooltip,
})

-- ---------------------------------------------------------------- 自查（`/mui infobar util`）

local function SafeText(value)
    if value == nil then return "nil" end
    local ok, text = pcall(tostring, value)
    if not ok then return "secret" end
    return text
end

--- 三块各自的"读到了什么"，用来在实机上判"这块该不该有值"。
function M.UtilReport()
    ns:Print("炉石：有物品=" .. tostring(HearthHasItem())
        .. " | 剩余=" .. SafeText(HearthRemaining()))
    local infos = ProfessionInfos()
    if infos then
        for i = 1, #infos do
            ns:Print("专业 #" .. i .. "：" .. SafeText(infos[i].professionName)
                .. " " .. SafeText(infos[i].skillLevel) .. "/" .. SafeText(infos[i].maxSkillLevel))
        end
    else
        ns:Print("专业：两条路都没读到（先看下面两行的原始返回）")
    end
    -- 原始返回：面板上"到底哪条路为空"比结论更有用（空壳 vs 不存在要分开判）。
    local api = C_TradeSkillUI
    if type(api) == "table" then
        local getAll = api.GetAllProfessionTradeSkillLines
        if type(getAll) == "function" then
            local ok, lines = pcall(getAll)
            local count = "?"
            if ok and type(lines) == "table" then
                local okN, n = pcall(function() return #lines end)
                count = okN and tostring(n) or "?"
            end
            ns:Print("  GetAllProfessionTradeSkillLines：ok=" .. tostring(ok) .. " 条数=" .. count
                .. " 第一项=" .. (ok and type(lines) == "table" and SafeText(lines[1]) or "-"))
        else
            ns:Print("  GetAllProfessionTradeSkillLines：不存在")
        end
        for _, getter in ipairs({ "GetBaseProfessionInfo", "GetChildProfessionInfo" }) do
            local fn = api[getter]
            if type(fn) == "function" then
                local ok, info = pcall(fn)
                ns:Print("  " .. getter .. "：ok=" .. tostring(ok)
                    .. " name=" .. SafeText(ok and type(info) == "table" and info.professionName or nil)
                    .. " level=" .. SafeText(ok and type(info) == "table" and info.skillLevel or nil)
                    .. " max=" .. SafeText(ok and type(info) == "table" and info.maxSkillLevel or nil))
            else
                ns:Print("  " .. getter .. "：不存在")
            end
        end
    end
    ns:Print("副本锁定：GetInstanceLockTimeRemaining=" .. SafeText(_G.GetInstanceLockTimeRemaining)
        .. " | 剩余=" .. SafeText(LockoutRemaining()))
end
