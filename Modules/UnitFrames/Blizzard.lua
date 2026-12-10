-- Modules/UnitFrames/Blizzard.lua
-- 暴雪单位框/施法条的压制与归还：单位框只做可逆的 alpha/鼠标静音，绝不卸事件、Hide、写脚本；施法条走 ShowWatch。
-- 状态一律存旁表；接口 M:SuppressBlizzard(enable) / M:HideBlizzardCastBars(enable)（Config 直调前者）。

local ADDON_NAME, ns = ...

local Widget = ns.Widget
local Secrets = ns.Secrets
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local FFD, GetFFD = ns:NewFrameData()

local M = ns:GetModule("UnitFrames")
if not M then return end

-- 小队/团队原生框体的统一收口。Groups.lua 只提供“自绘框是否启用”的状态，
-- 所有暴雪对象的遍历、压制和编辑模式后的复核都在这里完成，避免其它模块各自
-- 猜测 CompactPartyFrame / PartyFrame 的生命周期。
local GROUP_ROOTS = {
    party = { "CompactPartyFrame", "PartyFrame" },
    raid  = { "CompactRaidFrameContainer", "CompactRaidFrameManager" },
}
local groupState
local groupParked = setmetatable({}, { __mode = "k" })
local groupStarved = setmetatable({}, { __mode = "k" })
local groupPending = setmetatable({}, { __mode = "k" })
local groupTicker

local function GroupRestricted()
    if type(ns.CanRunProtectedWork) == "function" then return not ns:CanRunProtectedWork() end
    if type(ns.IsRestricted) == "function" then return ns:IsRestricted() end
    return InCombatLockdown and InCombatLockdown() or false
end

local function IsGroupMember(frame)
    return type(frame) == "table" and (frame.optionTable ~= nil or type(frame.unit) == "string")
end

local function GroupChildren(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return nil end
    local ok, children = ns.Widget:ChildrenOf(frame)
    return ok and children or nil
end

-- 紧凑队伍框的选中描边挂在成员按钮自己身上，并设置了 IgnoreParentAlpha；
-- 因此不能只压容器 alpha。只处理这一个明确的功能贴图，绝不写成员按钮本身或其它血量/文字 region。
local function GroupMuteSelectionRegion(frame, alpha)
    if not frame or not frame.GetRegions then return end
    local ok, regions = pcall(function() return { frame:GetRegions() } end)
    if not ok or type(regions) ~= "table" then return end
    for i = 1, #regions do
        local region = regions[i]
        local atlas
        if region and type(region.GetAtlas) == "function" then
            local got, value = pcall(region.GetAtlas, region)
            if got and type(value) == "string" and not (Secrets and Secrets.IsSecret and Secrets.IsSecret(value)) then
                atlas = value
            end
        end
        if atlas == "RaidFrame-TargetFrame" or atlas == "raidframe-targetframe" then
            pcall(region.SetAlpha, region, alpha)
        end
    end
end

local function GroupWalk(frame, alpha, mouse, depth)
    if not frame then return end
    if IsGroupMember(frame) then
        if not GroupRestricted() then GroupMuteSelectionRegion(frame, alpha) end
        return
    end
    if not GroupRestricted() then
        if frame.SetAlpha then pcall(frame.SetAlpha, frame, alpha) end
        if frame.EnableMouse then pcall(frame.EnableMouse, frame, mouse) end
        if frame.EnableMouseMotion then pcall(frame.EnableMouseMotion, frame, mouse) end
        if frame.GetRegions then
            local ok, regions = pcall(function() return { frame:GetRegions() } end)
            if ok then for i = 1, #regions do if regions[i].SetAlpha then pcall(regions[i].SetAlpha, regions[i], alpha) end end end
        end
    end
    if depth >= 4 then return end
    local children = GroupChildren(frame)
    if children then for i = 1, #children do GroupWalk(children[i], alpha, mouse, depth + 1) end end
end

local function GroupParkGeometry(frame)
    if GroupRestricted() then groupPending[frame] = true; return end
    if frame.ClearAllPoints then pcall(frame.ClearAllPoints, frame) end
    if frame.SetPoint then pcall(frame.SetPoint, frame, "TOPLEFT", "UIParent", "BOTTOMRIGHT", 1, -1) end
    if frame.EnableMouse then pcall(frame.EnableMouse, frame, false) end
    if frame.EnableMouseMotion then pcall(frame.EnableMouseMotion, frame, false) end
    groupPending[frame] = nil
end

local function GroupApplyRoot(frame, hide)
    if not frame then return end
    if hide then
        groupParked[frame] = true
        pcall(frame.SetAlpha, frame, 0)
        if not groupStarved[frame] then
            groupStarved[frame] = true
            pcall(frame.UnregisterAllEvents, frame)
        end
        GroupWalk(frame, 0, false, 0)
        GroupParkGeometry(frame)
    elseif groupParked[frame] then
        groupParked[frame] = nil
        groupPending[frame] = nil
        if not GroupRestricted() then
            GroupWalk(frame, 1, true, 0)
            pcall(frame.SetAlpha, frame, 1)
            pcall(frame.Show, frame)
        end
    end
end

local function GroupReapply()
    if type(groupState) ~= "function" then return end
    local ok, enabled, hide, partyActive, raidActive = pcall(groupState)
    if not ok then return end
    if enabled == false then hide = false end
    for _, name in ipairs(GROUP_ROOTS.party) do GroupApplyRoot(_G[name], hide and partyActive) end
    for _, name in ipairs(GROUP_ROOTS.raid) do GroupApplyRoot(_G[name], hide and raidActive) end
end

function M:ReapplyBlizzardGroupFrames()
    GroupReapply()
end

local function GroupEditModeRefresh()
    GroupReapply()
    if type(_G.C_Timer) ~= "table" or type(_G.C_Timer.After) ~= "function" then return end
    _G.C_Timer.After(0, GroupReapply)
    _G.C_Timer.After(0.1, GroupReapply)
    _G.C_Timer.After(0.5, GroupReapply)
end

function M:ConfigureBlizzardGroupFrames(provider)
    groupState = provider and provider.state or nil
    if groupTicker then ns.Scheduler:Unregister(groupTicker); groupTicker = nil end
    if not groupState then return end
    GroupReapply()
    if ns.EventBus then
        ns.EventBus:Register("EDIT_MODE_LAYOUTS_UPDATED", GroupEditModeRefresh)
        ns.EventBus:Register("COMPACT_UNIT_FRAME_PROFILES_LOADED", GroupReapply)
        ns.EventBus:Register("RAID_ROSTER_UPDATE", GroupReapply)
        ns.EventBus:Register("ZONE_CHANGED_NEW_AREA", GroupReapply)
        ns.EventBus:Register("PLAYER_ENTERING_WORLD", GroupReapply)
        ns.EventBus:Register("ADDON_LOADED", function(_, name) if name == "Blizzard_CompactRaidFrames" then GroupReapply() end end)
        ns.EventBus:Register("MONETUI_RESTRICTION_CHANGED", GroupReapply)
    end
    if ns.Scheduler and ns.Scheduler.Every then
        groupTicker = ns.Scheduler:Every(1000, GroupReapply, "通用:暴雪队伍框压制")
    end
end

-- Frame globals are PlayerFrame / TargetFrame / ... not unit.."Frame"; look them up explicitly.
local BLIZZARD_FRAMES = {
    player       = "PlayerFrame",
    target       = "TargetFrame",
    targettarget = "TargetFrameToT",
    focus        = "FocusFrame",
    pet          = "PetFrame",
}

--- 压住暴雪单位框但不禁用其事件管线：Widget:Mute 持有原始 alpha/鼠标快照，重复压制/解禁幂等。
function M:SuppressBlizzard(enable)
    local requested = enable and true or false
    local complete = true

    for _, globalName in pairs(BLIZZARD_FRAMES) do
        local blizzard = _G[globalName]
        if blizzard and Widget then
            if requested then
                -- 每次调用都补压：暴雪会重设 alpha/新建池化子件，Mute 不覆盖首次记下的原状态；
                -- 整棵子树关鼠标，避免原生框透明但仍抢点击。
                local muted = Widget:Mute(blizzard, { depth = math.huge })
                if muted and Widget:IsMuted(blizzard) then
                    GetFFD(blizzard).suppressed = true
                else
                    complete = false
                end
            elseif GetFFD(blizzard).suppressed then
                Widget:Unmute(blizzard, { depth = math.huge })
                if Widget:IsMuted(blizzard) then
                    complete = false
                else
                    GetFFD(blizzard).suppressed = nil
                end
            end
        end
    end

    -- 配置可能在战斗或其它会拦写入的限制中切换：写不进就保留原状态、解禁后补做，
    -- 不硬写受保护框，也不因重复调用叠加脚本或事件。
    local blocked = false
    if type(ns.CanRunProtectedWork) == "function" then
        blocked = not ns:CanRunProtectedWork()
    elseif type(ns.IsRestricted) == "function" then
        blocked = ns:IsRestricted()
    end
    if not complete and blocked and type(ns.AfterCombat) == "function" then
        ns:AfterCombat("unitframes-suppress-blizzard", function()
            return M:SuppressBlizzard(requested)
        end)
    end
    return complete
end

-- 暴雪施法条必须藏掉（火花由我们画），否则两条叠加。名字随客户端代际不同：零售是
-- PlayerCastingBarFrame / OverlayPlayerCastingBarFrame / PetCastingBarFrame，旧客户端是
-- CastingBarFrame / PlayerCastFrame；TargetFrameSpellBar 是目标框子帧，随目标框一起藏。
local CAST_BAR_FRAMES = {
    "PlayerCastingBarFrame",
    "OverlayPlayerCastingBarFrame",
    "PetCastingBarFrame",
    "CastingBarFrame",
    "PlayerCastFrame",
    "CastingBarFrame1",
    "CastingBarFrame2",
    "CastingBarFrame3",
    "CastingBarFrame4",
    "TargetFrameSpellBar",
}

--- 藏掉暴雪的施法条（幂等：暴雪自己会 Show 回来，所以钩一次 Show 按回去）。
function M:HideBlizzardCastBars(enable)
    for _, name in ipairs(CAST_BAR_FRAMES) do
        local frame = _G[name]
        if frame then
            if enable then
                if not GetFFD(frame).castHidden then
                    GetFFD(frame).castHidden = true
                    if frame.SetScript then
                        pcall(frame.SetScript, frame, "OnShow", frame.Hide)
                    end
                    -- 不用 hooksecurefunc(Show)（写方法槽 = 污染）：改用 ShowWatch 轮询"变显示了"再藏。
                    if ns.Widget then
                        Mark(frame, "castHook", true)
                        ns.Widget:ShowWatch(frame, function(self)
                            if Marked(self, "castHidden") then pcall(self.Hide, self) end
                        end)
                    end
                end
                pcall(frame.Hide, frame)
            elseif Marked(frame, "castHidden") then
                Mark(frame, "castHidden", nil)
                if frame.SetScript then
                    pcall(frame.SetScript, frame, "OnShow", nil)
                end
                pcall(frame.Show, frame)
            end
        end
    end
end
