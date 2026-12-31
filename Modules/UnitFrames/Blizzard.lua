-- Modules/UnitFrames/Blizzard.lua
-- 暴雪单位框/施法条的压制与归还：单位框只做可逆的 alpha/鼠标静音，绝不卸事件、Hide、写脚本；
-- 施法条走单位事件源头断流 / 目标框官方 showTargetCastbar CVar（见 HideBlizzardCastBars）。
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

-- EUI 式「藏进隐藏父框」兜底（2026-12-22）。alpha0 + 沉箱锚点只是视觉层：进副本 / 战斗中
-- 暴雪会重设 alpha、重锚、甚至把成员框重挂到别的父节点，那一拍幽灵提示就回来了。父框 Hide
-- 是结构层：整棵子树无论子框被写成什么，都不可见、不吃鼠标。
-- sink 懒建（A7：模块关掉时不建帧）；SetParent 对受保护框受限时禁写，欠账进 groupLoose 补做。
local groupSink
local groupOrigParent = setmetatable({}, { __mode = "k" })
local groupLoose      = setmetatable({}, { __mode = "k" })
local groupPolls      = {}                 -- frame -> fn，Configure 重入时先 Unwatch
local groupReparents, groupFixups, groupApplyRuns = 0, 0, 0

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

local function EnsureGroupSink()
    if groupSink then return groupSink end
    if GroupRestricted() then return nil end
    local ok, sink = pcall(function()
        local f = _G.CreateFrame("Frame", nil, _G.UIParent)
        f:SetAllPoints(_G.UIParent)
        f:Hide()
        return f
    end)
    if ok and sink then groupSink = sink end
    return groupSink
end

local function GroupShouldPark(frame)
    if type(groupState) ~= "function" then return false end
    local ok, enabled, hide, partyActive, raidActive = pcall(groupState)
    if not ok or enabled == false then return false end
    for _, name in ipairs(GROUP_ROOTS.party) do if _G[name] == frame then return hide and partyActive end end
    for _, name in ipairs(GROUP_ROOTS.raid) do if _G[name] == frame then return hide and raidActive end end
    return false
end

local function GroupReparent(frame, hide)
    if not frame or type(frame.SetParent) ~= "function" then return false end
    if GroupRestricted() then groupLoose[frame] = true; return false end
    local sink = hide and EnsureGroupSink() or nil
    if hide and not sink then groupLoose[frame] = true; return false end
    local ok, parent = pcall(frame.GetParent, frame)
    if not ok then groupLoose[frame] = true; return false end
    if hide then
        if groupOrigParent[frame] == nil and parent then groupOrigParent[frame] = parent end
        if parent ~= sink then
            if not pcall(frame.SetParent, frame, sink) then groupLoose[frame] = true; return false end
            groupReparents = groupReparents + 1
        end
    else
        local orig = groupOrigParent[frame] or _G.UIParent
        if parent ~= orig then
            if not pcall(frame.SetParent, frame, orig) then groupLoose[frame] = true; return false end
        end
        groupOrigParent[frame] = nil
    end
    groupLoose[frame] = nil
    return true
end

local function GroupFlushLoose()
    if not next(groupLoose) or GroupRestricted() then return end
    for frame in pairs(groupLoose) do GroupReparent(frame, GroupShouldPark(frame)) end
end

local function GroupApplyRoot(frame, hide)
    if not frame then return end
    groupApplyRuns = groupApplyRuns + 1
    if hide then
        groupParked[frame] = true
        -- 受限窗口里 alpha / 锚点 / 父框一律不写，只记账；裸写受保护框正是 taint 的来源。
        if GroupRestricted() then
            groupLoose[frame] = true
        else
            pcall(frame.SetAlpha, frame, 0)
            if not groupStarved[frame] then
                groupStarved[frame] = true
                pcall(frame.UnregisterAllEvents, frame)
            end
            GroupWalk(frame, 0, false, 0)
            GroupParkGeometry(frame)
        end
        GroupReparent(frame, true)
    elseif groupParked[frame] then
        groupParked[frame] = nil
        groupPending[frame] = nil
        GroupReparent(frame, false)
        if not GroupRestricted() then
            GroupWalk(frame, 1, true, 0)
            pcall(frame.SetAlpha, frame, 1)
            pcall(frame.Show, frame)
        end
    end
end

--- EUI `resetParent` 的轮询版：AGENTS 禁钩驱动 / 管理器，结果型 post-hook 也只准写外观；
--- 这里用 0.25s PollWatch 纠偏父链与 alpha —— 慢一个身位，但不在暴雪的机密栈里写方法槽。
local function GroupOnPoll(frame)
    if not groupParked[frame] or not GroupShouldPark(frame) then return end
    if GroupRestricted() then groupLoose[frame] = true; return end
    local dirty = false
    local ok, parent = pcall(frame.GetParent, frame)
    if not ok or parent ~= groupSink then dirty = true end
    if type(frame.GetAlpha) == "function" then
        local oka, a = pcall(frame.GetAlpha, frame)
        local av = oka and Secrets.Number(a) or nil
        if av and av > 0.01 then dirty = true end
    end
    if not dirty then return end
    groupFixups = groupFixups + 1
    GroupApplyRoot(frame, true)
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

--- owner 是否挂在被我们藏起的暴雪组队框子树里（Tooltip 幽灵守卫调用）。
--- 与压制用的 groupParked 同一张表；Groups.lua 里那套 parked/parkSink 是死代码，
--- 从那里查永远返回 false —— 就是 21:13「小地图上方空白出队友提示」漏过守卫的真身。
function M:IsParkedOwner(frame)
    local node, depth = frame, 0
    while node and depth < 8 do
        -- 隐藏父框本身也算藏好：成员框被重挂到 sink 下别的分支时，父链上未必还经过被记-name 的根框。
        if groupParked[node] or node == groupSink then return true end
        if type(node.GetParent) ~= "function" then return false end
        local ok, parent = pcall(node.GetParent, node)
        if not ok or not parent then return false end
        node, depth = parent, depth + 1
    end
    return false
end

--- 只读诊断：暴雪原生组队框**此刻**的真实状态。Groups.lua 里那套 Park()/parked 表
--- 已是死代码（SetBlizzardHidden 只转调本模块），`/mui groupframes mouse|parked`
--- 以前读的是空账，报"藏起 0"等于没查。这里直接读 Roots 与成员框，判据印成结论。
function M:BlizzardGroupAudit()
    local rows = {}
    local ui = _G.UIParent
    -- 不用 GetLeft 判屏幕内外：它除的是"框自身有效缩放"，和 UIParent 的 UI 缩放不是一把尺子，
    -- UI 缩放 ≠ 1 时藏好的框也会显示"在屏幕内"（Groups.lua:1281 已有同一判例）。判锚点本身。
    local function ParkedAnchor(frame)
        if type(frame.GetNumPoints) ~= "function" or type(frame.GetPoint) ~= "function" then return "读不出" end
        local okN, n = pcall(frame.GetNumPoints, frame)
        local count = okN and Secrets.Number(n) or nil
        if not count or count == 0 then return "零锚点" end
        local okP, p, rel, rp, x, y = pcall(frame.GetPoint, frame, 1)
        if not okP or not Secrets.CanRead(p) or not Secrets.CanRead(rp) then return "读不出" end
        local relName = rel and tostring(rel) or "nil"
        if rel and type(rel.GetName) == "function" then
            local okR, nm = pcall(rel.GetName, rel)
            if okR and type(nm) == "string" then relName = nm end
        end
        local nx, ny = Secrets.Number(x), Secrets.Number(y)
        local anchor = tostring(p) .. "→" .. tostring(rp) .. "(" .. relName .. ")"
            .. ((nx and ny) and (" %.0f,%.0f"):format(nx, ny) or "")
        if p == "TOPLEFT" and rp == "BOTTOMRIGHT" and rel == ui then
            return anchor .. " ⇒ 藏好（屏幕外）"
        end
        return anchor .. " ⇒ 不在沉箱锚点"
    end

    local function describe(frame, label)
        if not frame then rows[#rows + 1] = label .. "=无"; return end
        local alpha
        if type(frame.GetAlpha) == "function" then
            local ok, a = pcall(frame.GetAlpha, frame)
            alpha = ok and Secrets.Number(a) or nil
        end
        local mouse
        if type(frame.IsMouseEnabled) == "function" then
            local ok, m = pcall(frame.IsMouseEnabled, frame)
            if ok then mouse = Secrets.Bool(m, false) end
        end
        local parentName = "?"
        if type(frame.GetParent) == "function" then
            local okP, parent = pcall(frame.GetParent, frame)
            if okP and parent then
                if parent == groupSink then parentName = "隐藏sink"
                elseif parent == groupOrigParent[frame] then parentName = "原父"
                else
                    local okN, nm = pcall(parent.GetName, parent)
                    parentName = (okN and type(nm) == "string" and nm ~= "") and nm or tostring(parent)
                end
            end
        end
        rows[#rows + 1] = ("%s: α=%s 鼠标=%s 藏=%s 待补=%s 父框=%s 锚点=%s"):format(
            label, alpha and ("%.2f"):format(alpha) or "?",
            mouse == nil and "?" or (mouse and "开" or "关"),
            tostring(groupParked[frame] == true), tostring(groupPending[frame] == true),
            parentName, ParkedAnchor(frame))
    end

    describe(_G.CompactRaidFrameContainer, "团队容器")
    describe(_G.CompactRaidFrameManager, "团队管理器")
    describe(_G.CompactPartyFrame, "紧凑小队")
    describe(_G.PartyFrame, "小队框")

    local total, mouseOn = 0, 0
    local function walk(frame, depth)
        if not frame or depth > 5 then return end
        local kids = GroupChildren(frame)
        if not kids then return end
        for i = 1, #kids do
            local kid = kids[i]
            if IsGroupMember(kid) then
                total = total + 1
                if type(kid.IsMouseEnabled) == "function" then
                    local ok, m = pcall(kid.IsMouseEnabled, kid)
                    if ok and Secrets.Bool(m, false) then mouseOn = mouseOn + 1 end
                end
            end
            walk(kid, depth + 1)
        end
    end
    for _, name in ipairs(GROUP_ROOTS.party) do walk(_G[name], 0) end
    for _, name in ipairs(GROUP_ROOTS.raid) do walk(_G[name], 0) end
    rows[#rows + 1] = ("成员框：命中 %d / 仍吃鼠标 %d（受 taint 限制不写，只靠容器搬走）"):format(total, mouseOn)

    -- 具名成员框（1.60 上 CompactRaidGroupNMemberM 是真名）：按名字扫一遍父链，
    -- 抓"被重挂到别的父节点、没跟着容器进沉箱"的漏网之鱼。root 子树递归看不到这种。
    local named, loose = 0, 0
    for g = 1, 8 do
        for m = 1, 5 do
            local f = _G["CompactRaidGroup" .. g .. "Member" .. m]
            if f then
                named = named + 1
                if not M:IsParkedOwner(f) then loose = loose + 1 end
            end
        end
    end
    rows[#rows + 1] = ("具名成员框：%d 个 / 不在藏起容器内 %d 个"):format(named, loose)
    local owed = 0
    for _ in pairs(groupLoose) do owed = owed + 1 end
    rows[#rows + 1] = ("抗回写：sink=%s / 父框重挂 %d 次 / 回写纠偏 %d 次 / 压制跑 %d 趟 / 受限欠补 %d 个"):format(
        groupSink and "已建" or "未建", groupReparents, groupFixups, groupApplyRuns, owed)
    rows[#rows + 1] = "判读：根框应 α0.00 / 鼠标关 / 父框=隐藏sink / 锚点 TOPLEFT→BOTTOMRIGHT(UIParent) ⇒ 藏好；具名成员框若有漏网，就是那片空白的提示来源。"
    return rows
end

local function GroupEditModeRefresh()
    GroupReapply()
    if type(_G.C_Timer) ~= "table" or type(_G.C_Timer.After) ~= "function" then return end
    _G.C_Timer.After(0, GroupReapply)
    _G.C_Timer.After(0.1, GroupReapply)
    _G.C_Timer.After(0.5, GroupReapply)
end

--- 0.25s 纠偏：EUI 在 SetParent 上挂受控 post-hook 抢回父框；本仓按 AGENTS 污染模型
--- 改用轮询（不加方法槽钩子），并用事件补即时性。LoD 框可能晚到，ADDON_LOADED 再补挂。
local function GroupWatchAll()
    if not ns.Widget or type(ns.Widget.PollWatch) ~= "function" then return end
    for _, names in pairs(GROUP_ROOTS) do
        for i = 1, #names do
            local frame = _G[names[i]]
            if frame and not groupPolls[frame] then
                local fn = function() GroupOnPoll(frame) end
                if pcall(ns.Widget.PollWatch, ns.Widget, frame, fn, 0.25) then groupPolls[frame] = fn end
            end
        end
    end
end

function M:ConfigureBlizzardGroupFrames(provider)
    groupState = provider and provider.state or nil
    if groupTicker then ns.Scheduler:Unregister(groupTicker); groupTicker = nil end
    for frame, fn in pairs(groupPolls) do
        if ns.Widget and type(ns.Widget.Unwatch) == "function" then
            pcall(ns.Widget.Unwatch, ns.Widget, frame, fn)
        end
    end
    groupPolls = {}
    if not groupState then return end
    GroupWatchAll()
    GroupReapply()
    if ns.EventBus then
        ns.EventBus:Register("EDIT_MODE_LAYOUTS_UPDATED", GroupEditModeRefresh)
        ns.EventBus:Register("COMPACT_UNIT_FRAME_PROFILES_LOADED", GroupEditModeRefresh)
        ns.EventBus:Register("RAID_ROSTER_UPDATE", GroupReapply)
        ns.EventBus:Register("GROUP_JOINED", GroupEditModeRefresh)
        -- 进副本 / 换区这类机密动作会让暴雪重建并回写框体，事件当拍 + 三拍补做。
        ns.EventBus:Register("ZONE_CHANGED_NEW_AREA", GroupEditModeRefresh)
        ns.EventBus:Register("PLAYER_ENTERING_WORLD", GroupEditModeRefresh)
        ns.EventBus:Register("ADDON_LOADED", function(_, name)
            if name == "Blizzard_CompactRaidFrames" then GroupWatchAll(); GroupReapply() end
        end)
        -- 受限窗口里 SetParent 被拒的框，解禁当拍补做（EUI 的 PLAYER_REGEN_ENABLED 队列）。
        ns.EventBus:Register("PLAYER_REGEN_ENABLED", GroupFlushLoose)
        ns.EventBus:Register("MONETUI_RESTRICTION_CHANGED", function(_, _, active)
            GroupReapply()
            if active == false then GroupFlushLoose() end
        end)
    end
    if ns.Scheduler and ns.Scheduler.Every then
        groupTicker = ns.Scheduler:Every(1000, function() GroupReapply(); GroupFlushLoose() end,
            "通用:暴雪队伍框压制")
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

-- 施法开始类单位事件：退掉它们 + PLAYER_ENTERING_WORLD 后，`OnEvent` 收不到起手信号就不会调
-- `HandleCastStart`（也就不会触发 `ApplyAlpha(1.0)` / `<Alpha>` 淡出动画把根透明度写回 1，纯 SetAlpha(0) 会闪的原因），
-- 而 STOP / DELAYED 等其余事件照常送达，已在飞的读条仍由暴雪原生收尾。不改 unit 字段、不动脚本槽。
local CAST_START_SPEC = {
    events = { "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_EMPOWER_START" },
    unit = "auto", -- 断流当下快照 frame.unit，恢复用 RegisterUnitEvent(ev, unit) 精确还原单位订阅
}
local TARGET_CAST_CVAR = "showTargetCastbar"
local targetCastCVarOrig = nil -- 会话原值快照（只记一次），关开关 / 关模块按原值交还

local function CastBarHasOnHide(frame)
    if type(frame.GetScript) ~= "function" then return true end -- 读不到就保守不当 Hide 目标
    local ok, fn = pcall(frame.GetScript, frame, "OnHide")
    return not ok or fn ~= nil
end

--- 藏掉 / 归还暴雪施法条。
--- 铁律：不 `SetScript`（旧实现开启时把原生 `OnShow` 顶成 `frame.Hide`、关闭又设成 `nil` 永久弄丢 `OnShow`，
--- 而且开启写 `FFD.castHidden` 关闭却判 `Marked("castHidden")` 两个账本不一致，关闭根本没还回去）；
--- 不挂 `ShowWatch`/`PollWatch`（内部 `InstallVisHook` 会给框装 OnShow/OnHide 钩子）；恢复时不主动调 `Show()`。
function M:HideBlizzardCastBars(enable)
    local requested = enable and true or false
    local complete = true
    local CVar = ns.CVar

    for _, name in ipairs(CAST_BAR_FRAMES) do
        local frame = _G[name]
        if frame then
            local ffd = GetFFD(frame)
            if name == "TargetFrameSpellBar" and CVar and CVar.Exists(TARGET_CAST_CVAR) then
                -- 目标施法条优先走官方 CVar：写 `"0"` 后由暴雪自己的 `CVAR_UPDATE` 处理（`TargetSpellBarMixin:OnEvent`）
                -- 设 `self.showCastbar = false` 并原生 `Hide()`，恢复时原生回调里按当前施法状态 `Show()`，零我方栈污染。
                if requested then
                    if not targetCastCVarOrig then
                        local cur, known = CVar.Current(TARGET_CAST_CVAR)
                        local text = known and CVar.Text(cur)
                        if text then targetCastCVarOrig = text end
                    end
                    if targetCastCVarOrig and CVar.Write(TARGET_CAST_CVAR, "0") then
                        -- 若上一轮因写入受限走过单位事件兜底，这里把兜底撤干净，统一归 CVar 管
                        if ffd.castHidden then
                            Widget:RestoreFrameEvents(frame)
                            pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
                            ffd.castHidden = nil
                        end
                    elseif Widget and Widget.CutFrameEvents and Widget:CutFrameEvents(frame, CAST_START_SPEC) then
                        pcall(frame.UnregisterEvent, frame, "PLAYER_ENTERING_WORLD")
                        if not CastBarHasOnHide(frame) then pcall(frame.Hide, frame) end
                        ffd.castHidden = true
                    else
                        complete = false
                    end
                else
                    if targetCastCVarOrig then
                        if CVar.Write(TARGET_CAST_CVAR, targetCastCVarOrig) then
                            targetCastCVarOrig = nil
                        else
                            complete = false
                        end
                    end
                    if ffd.castHidden then
                        Widget:RestoreFrameEvents(frame)
                        pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
                        ffd.castHidden = nil
                    end
                end
            elseif Widget and Widget.CutFrameEvents then
                if requested then
                    if Widget:CutFrameEvents(frame, CAST_START_SPEC) then
                        pcall(frame.UnregisterEvent, frame, "PLAYER_ENTERING_WORLD")
                        if not CastBarHasOnHide(frame) then pcall(frame.Hide, frame) end
                        ffd.castHidden = true
                    else
                        complete = false
                    end
                elseif ffd.castHidden then
                    if Widget:RestoreFrameEvents(frame) then
                        pcall(frame.RegisterEvent, frame, "PLAYER_ENTERING_WORLD")
                    end
                    ffd.castHidden = nil
                end
            else
                complete = false
            end
        end
    end

    -- 受限/保护拦截下没做完的留到脱战补做（AfterCombat 重跑的是幂等逻辑，不会叠订阅或回调）。
    local blocked = false
    if type(ns.CanRunProtectedWork) == "function" then
        blocked = not ns:CanRunProtectedWork()
    elseif type(ns.IsRestricted) == "function" then
        blocked = ns:IsRestricted()
    end
    if not complete and blocked and type(ns.AfterCombat) == "function" then
        ns:AfterCombat("unitframes-hide-castbars", function()
            return M:HideBlizzardCastBars(requested)
        end)
    end
    return complete
end

-- 暴雪旧团队面板 Blizzard_RaidUI（LoD）的 RaidGroupButton1..40 继承了 SecureUnitButtonTemplate，
-- 但 1.60 的 RaidGroupButton_OnLoad 只写 Lua 字段 .unit，没写安全属性 type/unit，左键走
-- SecureUnitButton_OnClick 时读不到属性 ⇒ 点击不选目标。这里补 type="target" / unit=btn.unit；
-- 不往暴雪按钮写字段（旁表记已修），受限/战斗中排队到脱战再做（NDui BlizzFix 同款修复的安全版）。
local function CanTouchProtected()
    if type(ns.CanRunProtectedWork) == "function" then return ns:CanRunProtectedWork() end
    if type(ns.IsRestricted) == "function" and ns:IsRestricted() then return false end
    if type(InCombatLockdown) == "function" and InCombatLockdown() then return false end
    if type(UnitAffectingCombat) == "function" and UnitAffectingCombat("player") == true then return false end
    return true
end

local function HasRaidAttr(button, key)
    if type(button.GetAttribute) ~= "function" then return false end
    local ok, value = pcall(button.GetAttribute, button, key)
    if not ok then return false end
    if Secrets.IsSecret(value) then return true end
    return value ~= nil and value ~= ""
end

function M:FixBlizzardRaidButtons()
    if not CanTouchProtected() then
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("blizzard-raid-buttons", function() M:FixBlizzardRaidButtons() end)
        end
        return false
    end

    for i = 1, 40 do
        local button = _G["RaidGroupButton" .. i]
        if button and button.SetAttribute and not Marked(button, "raidClickFixed") then
            local unit = button.unit
            if type(unit) == "string" and not Secrets.IsSecret(unit) then
                if not HasRaidAttr(button, "type") then
                    pcall(button.SetAttribute, button, "type", "target")
                end
                if not HasRaidAttr(button, "unit") then
                    pcall(button.SetAttribute, button, "unit", unit)
                end
                Mark(button, "raidClickFixed", true)
            end
        end
    end
    return true
end
