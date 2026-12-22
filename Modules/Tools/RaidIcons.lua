-- Modules/Tools/RaidIcons.lua
-- 团队技能的"充能/大冷却"图标：复生、重生、圣疗这类长冷却技能，以及可能存在的嗜血/英勇。
--
-- 本客户端（《无限》1.60，60 满级）**大概率没有嗜血/英勇/战斗复活**（同机 EUI 把 2825/32182/80353
-- 标 disabled 并列入 removedPresets），所以这里的做法是"候选表 + 运行时探测"：
--   · 候选法术只有 `C_Spell.GetSpellInfo` 认得、且玩家已学（`C_SpellBook.IsSpellKnownOrInSpellBook`）才建图标；
--   · 一个都没探到就整块不显示（零开销，不建框、不起表），`/mui raidicons list` 会如实说明；
--   · `/mui raidicons add <spellID>` 可以手工补本服特有的技能。
--
-- 冷却值一律 pcall + Secrets.Number 读：这两条 API 在本客户端带 SecretWhenCooldownsRestricted，
-- 受限时是机密表（直接索引字段会抛）。

local ADDON_NAME, ns = ...
local Widget    = ns.Widget
local Scheduler = ns.Scheduler
local EventBus  = ns.EventBus
local Secrets   = ns.Secrets
local Mover     = ns.Mover

local M = { name = "RaidIcons" }
ns.RaidIcons = M

-- 默认候选：{spellID}。探不到内容就自动不显示。
local DEFAULTS_SPELLS = {
    20484,  -- 复生（德鲁伊战复，TBC+；本客户端可能没有）
    20608,  -- 重生（萨满自我复生）
    633,    -- 圣疗术（圣骑士）
    2825,   -- 嗜血（部落，TBC+）
    32182,  -- 英勇（联盟，TBC+）
    80353,  -- 时空扭曲（法师，大灾变+）
}

local ICON      = 26   -- 图标边长（UI 单位）
local GAP       = 2    -- 间距
local TICK_MS   = 500  -- 刷新间隔（充能 / 剩余时间）
local MAX_ICONS = 8

local enabled
local host                   -- 我们自己的图标条（可被 Mover 拖动）
local cells = {}             -- { frame, icon, cd, charge, spellID }
local resolved = {}          -- 当前实际显示的 { id, name, iconID }
local tickId
local built

--- 候选 spellID 列表：存档里改过就用存档，否则用默认候选。
local function CandidateIDs()
    local db = ns:DB()
    local cfg = db and db.raidIcons
    local list = cfg and cfg.spells
    if type(list) == "table" and #list > 0 then return list end
    return DEFAULTS_SPELLS
end

local function SaveIDs(list)
    local db = ns:DB()
    if type(db) ~= "table" then return end
    if type(db.raidIcons) ~= "table" then db.raidIcons = {} end
    db.raidIcons.spells = list
end

local function SpellKnown(id)
    local fn = _G.C_SpellBook and _G.C_SpellBook.IsSpellKnownOrInSpellBook
    if type(fn) ~= "function" then return true end   -- 没有这条 API 就不当门（宁可多显示）
    local ok, known = pcall(fn, id)
    if not ok then return true end
    return Secrets.Bool(known, true)
end

--- 解析候选 → resolved（只留"本客户端认得 + 玩家已学"的）。
local function Resolve()
    resolved = {}
    local seen = {}
    local list = CandidateIDs()
    for i = 1, #list do
        local id = tonumber(list[i])
        if id and not seen[id] and #resolved < MAX_ICONS then
            local ok, info = pcall(_G.C_Spell.GetSpellInfo, id)
            if ok and type(info) == "table" and info.name and SpellKnown(id) then
                seen[id] = true
                resolved[#resolved + 1] = { id = id, name = info.name, iconID = info.iconID }
            end
        end
    end
end

--- 冷却剩余秒数（读不到返回 nil）。
local function CooldownLeft(id, now)
    local ok, info = pcall(_G.C_Spell.GetSpellCooldown, id)
    if not ok or type(info) ~= "table" then return nil end
    local start = Secrets.Number(info.startTime, nil)
    local duration = Secrets.Number(info.duration, nil)
    if not duration or duration <= 0 then return nil end
    local left = (start or 0) + duration - now
    if left <= 0 then return 0 end
    return left
end

--- 充能（不是充能法术返回 nil）。
local function Charges(id)
    local ok, info = pcall(_G.C_Spell.GetSpellCharges, id)
    if not ok or type(info) ~= "table" then return nil end
    local current = Secrets.Number(info.currentCharges, nil)
    local max = Secrets.Number(info.maxCharges, nil)
    if not current or not max or max < 1 then return nil end
    return current, max
end

local function FormatLeft(sec)
    if sec <= 0 then return "" end
    if sec >= 3600 then return string.format("%dh", math.floor(sec / 3600 + 0.5)) end
    if sec >= 60 then return string.format("%dm", math.floor(sec / 60 + 0.5)) end
    return string.format("%d", math.ceil(sec))
end

local function UpdateCell(cell, now)
    local left = CooldownLeft(cell.spellID, now)
    local current, max = Charges(cell.spellID)

    if current and max then
        cell.charge:SetText(current .. "/" .. max)
        cell.cd:SetText(left and left > 0 and FormatLeft(left) or "")
        cell.icon:SetAlpha(left and left > 0 and 0.45 or 1)
    else
        cell.charge:SetText("")
        cell.cd:SetText(left and left > 0 and FormatLeft(left) or "")
        cell.icon:SetAlpha(left and left > 0 and 0.45 or 1)
    end
end

local function Tick()
    if #cells == 0 then return end
    local now = _G.GetTime() or 0
    for i = 1, #cells do UpdateCell(cells[i], now) end
end

--- 按 resolved 建/改格子。数量变了就重排宿主宽度。
local function Layout()
    local count = #resolved
    if count == 0 then
        if host then host:Hide() end
        if tickId then Scheduler:Unregister(tickId); tickId = nil end
        return
    end

    if not host then return end
    local width = count * ICON + (count - 1) * GAP
    host:SetWidth(width)
    host:SetHeight(ICON)

    for i = 1, count do
        local cell = cells[i]
        if not cell then
            local frame = CreateFrame("Frame", "MonetUIRaidIcon" .. i, host)
            frame:SetSize(ICON, ICON)
            local bg = frame:CreateTexture(nil, "BACKGROUND")
            bg:SetAllPoints(frame)
            local r, g, b = ns.Color:GetBorder()
            bg:SetColorTexture(r, g, b, 0.25)

            local icon = Widget:Icon(frame, ICON)
            icon:SetPoint("CENTER")
            icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

            local cd = Widget:Font(frame, 10, "cooldown", "highlight", "CENTER", "OVERLAY")
            cd:SetPoint("CENTER", frame, "CENTER", 0, 0)

            local charge = Widget:Font(frame, 10, "cooldown", "highlight", "RIGHT", "OVERLAY")
            charge:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)

            frame:EnableMouse(false)
            cell = { frame = frame, icon = icon, cd = cd, charge = charge }
            cells[i] = cell
        end

        local info = resolved[i]
        cell.spellID = info.id
        cell.icon:SetTexture(info.iconID)
        cell.frame:ClearAllPoints()
        if i == 1 then
            cell.frame:SetPoint("LEFT", host, "LEFT", 0, 0)
        else
            cell.frame:SetPoint("LEFT", cells[i - 1].frame, "RIGHT", GAP, 0)
        end
        cell.frame:Show()
    end

    for i = count + 1, #cells do cells[i].frame:Hide() end

    host:Show()
    if not tickId then tickId = Scheduler:Every(TICK_MS, Tick, "团队技能:充能") end
    Tick()
end

local function Rebuild()
    Resolve()
    Layout()
end

local function Build()
    if host then return true end
    local ui = _G.UIParent
    if not ui then return false end

    host = Widget:CreateFrame("MonetUIRaidIcons", ui, ICON, ICON)
    Widget:Theme(host, { thickness = 1, bgAlpha = 0.85 })
    host:SetPoint("TOP", ui, "TOP", 0, -120)
    host:SetFrameStrata("MEDIUM")
    host:EnableMouse(false)
    host:Hide()

    -- 位置交给统一的位置服务（组 "tools"），玩家在解锁模式下能拖。
    Mover:Register(host, "raidicons", {
        group = "tools",
        label = "团队技能图标",
        default = { point = "TOP", relativeTo = "UIParent", relativePoint = "TOP", x = 0, y = -120 },
    })
    return true
end

function M:Apply()
    if not enabled then return end
    if not built then
        if not Build() then return end
        built = true
    end
    Rebuild()
end

function M:Initialize()
    enabled = true
    if not Build() then return end
    built = true
    -- 学新技能 / 换专精 / 换区域都可能改变"能不能显示"，重新解析一次。
    EventBus:Register("SPELLS_CHANGED", function()
        if enabled then Rebuild() end
    end)
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        if enabled then Rebuild() end
    end)
    self:Apply()
end

function M:SetEnabled(value)
    enabled = value and true or false
    if enabled then
        self:Apply()
    else
        if tickId then Scheduler:Unregister(tickId); tickId = nil end
        if host then host:Hide() end
    end
end

--- /mui raidicons [list|add <id>|remove <id>|reset|diag]
function M:HandleCommand(rest)
    rest = rest or ""
    local cmd, arg = rest:match("^%s*(%S*)%s*(%S*)")
    cmd = (cmd or ""):lower()
    local id = tonumber(arg)

    if cmd == "add" then
        if not id then ns:Print("用法：/mui raidicons add <spellID>") return true end
        local source = CandidateIDs()
        local list = {}
        for i = 1, #source do
            if tonumber(source[i]) == id then ns:Print("已经在列表里了： " .. id); return true end
            list[i] = source[i]
        end
        list[#list + 1] = id
        SaveIDs(list)
        Rebuild()
        ns:Print("已加入 " .. id .. "（认得且已学才会显示）。")
        return true
    end

    if cmd == "remove" then
        if not id then ns:Print("用法：/mui raidicons remove <spellID>") return true end
        local source = CandidateIDs()
        local list = {}
        for i = 1, #source do
            if tonumber(source[i]) ~= id then list[#list + 1] = source[i] end
        end
        SaveIDs(list)
        Rebuild()
        ns:Print("已移除 " .. id .. "。")
        return true
    end

    if cmd == "reset" then
        local db = ns:DB()
        if type(db) == "table" and type(db.raidIcons) == "table" then db.raidIcons.spells = nil end
        Rebuild()
        ns:Print("候选表已还原为默认。")
        return true
    end

    if cmd == "list" or cmd == "diag" then
        local list = CandidateIDs()
        ns:Print("候选 " .. #list .. " 个，当前显示 " .. #resolved .. " 个：")
        for i = 1, #list do
            local v = tonumber(list[i])
            local ok, info = pcall(_G.C_Spell.GetSpellInfo, v)
            local known = SpellKnown(v)
            local note
            if not ok or type(info) ~= "table" or not info.name then
                note = "本客户端没有这个法术"
            elseif not known then
                note = "未学"
            else
                note = "显示中"
            end
            ns:Print(string.format("  %s  %s  → %s", tostring(v), (ok and type(info) == "table" and info.name) or "?", note))
        end
        return true
    end

    ns:Print("用法：/mui raidicons list | add <spellID> | remove <spellID> | reset")
    return true
end

ns:Register("RaidIcons", M)
