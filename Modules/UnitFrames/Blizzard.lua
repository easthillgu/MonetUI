-- Modules/UnitFrames/Blizzard.lua
-- 暴雪单位框/施法条的压制与归还：单位框只做可逆的 alpha/鼠标静音，绝不卸事件、Hide、写脚本；施法条走 ShowWatch。
-- 状态一律存旁表；接口 M:SuppressBlizzard(enable) / M:HideBlizzardCastBars(enable)（Config 直调前者）。

local ADDON_NAME, ns = ...

local Widget = ns.Widget
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local FFD, GetFFD = ns:NewFrameData()

local M = ns:GetModule("UnitFrames")
if not M then return end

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
