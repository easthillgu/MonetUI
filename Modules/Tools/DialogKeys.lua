-- Modules/Tools/DialogKeys.lua
-- 任务键盘：空格按主按钮（接受 / 继续 / 完成 / 对话首选），1–9、0（主键盘 + 小键盘）按编号选项，
-- 选项上显示编号（可交付任务金色）。机制参考 EllesmereUIQoL_DialogKeys.lua（只取机制）。
-- 安全形态（本仓微菜单 11-06 实机定案 + AGENTS）：
--   每键一颗我们自己的 SecureActionButtonTemplate 代理，type="click" + **clickbutton** 指向暴雪按钮，
--   RegisterForClicks("AnyDown","AnyUp") 双注册（useKeyDown=1 只注册 Up 会静默失效）；
--   SetOverrideBindingClick 优先级覆盖，只在脱战写，PLAYER_REGEN_DISABLED 当拍全撤。
--   不钩任何暴雪函数；只读暴雪帧。编号标签是我们自己的 FontString（弱键侧表，不写暴雪字段）。
-- 防误触：答完 0.5s 锁定期（连按空格不会跳）；按住的键在窗口关闭后仍归我们直到抬起（最长 3s），
--   免得抬起那一拍落到游戏自己的绑定（空格=跳）上。
-- v1 范围：任务四面板 + 对话窗；不做确认弹窗代点、不做自定义键位（空格固定）。

local ADDON_NAME, ns = ...

local M = { name = "DialogKeys" }
ns.DialogKeys = M

local EventBus = ns.EventBus
local Widget = ns.Widget

local SetOverrideBinding      = _G.SetOverrideBinding
local SetOverrideBindingClick = _G.SetOverrideBindingClick
local ClearOverrideBindings   = _G.ClearOverrideBindings

local DIALOG_KEY = "SPACE"
local NUM_KEYS    = { "1", "2", "3", "4", "5", "6", "7", "8", "9", "0" }
local NUMPAD_KEYS = { "NUMPAD1", "NUMPAD2", "NUMPAD3", "NUMPAD4", "NUMPAD5",
                      "NUMPAD6", "NUMPAD7", "NUMPAD8", "NUMPAD9", "NUMPAD0" }
local MAX_SLOT   = #NUM_KEYS
local LOCKOUT    = 0.5
local HOLD_LIMIT = 3
local READY_GOLD = "|cffffd100"

local owner
local built = false
local enabled = false
local proxies  = {}     -- [slot] 安全代理
local bound    = {}     -- [key] = slot
local boundTo  = {}     -- [slot] = 暴雪按钮（nil = 按了不动）
local heldAt   = {}     -- [slot] = 按下时刻（抬起未到）
local want     = {}     -- Sync 草稿：[slot] = 按钮 / false(绑但不动) / nil(不绑)
local wantKey  = {}     -- [key] = slot
local keyed    = {}     -- [slot] = true
local ready    = {}     -- [暴雪按钮] = true（可交付）
local labels   = setmetatable({}, { __mode = "k" })
local shown    = {}
local pickable = {}     -- gossip 行类型 -> active/available/option
local lockUntil = 0
local syncQueued = false
local expiry
local gossipCallback = false
local Sync              -- 前向

local function QueueSync()
    if syncQueued then return end
    syncQueued = true
    local after = _G.C_Timer and _G.C_Timer.After
    if after then
        after(0, function() Sync() end)
    else
        syncQueued = false
    end
end

-- ---------------------------------------------------------------- 代理与绑定

local function OnPreClick(self, _, down)
    local slot = self.slot
    if down then
        heldAt[slot] = GetTime()
    elseif not heldAt[slot] and boundTo[slot] then
        -- 抬起先于我们绑键（窗口开着前就按住）：这一拍不点，Sync 会重新瞄准。
        self:SetAttribute("clickbutton", nil)
        boundTo[slot] = nil
    end
    if slot == 0 and boundTo[0] then lockUntil = GetTime() + LOCKOUT end
end

local function OnPostClick(self, _, down)
    if not down then
        heldAt[self.slot] = nil
        QueueSync()
    end
end

local function Proxy(slot)
    local p = proxies[slot]
    if not p then
        p = CreateFrame("Button", "MonetUIDialogKey" .. slot, UIParent, "SecureActionButtonTemplate")
        p:SetSize(1, 1)
        p:SetAlpha(0)
        p:EnableMouse(false)
        p:RegisterForClicks("AnyDown", "AnyUp")
        p:SetAttribute("type", "click")
        p.slot = slot
        p:SetScript("PreClick", OnPreClick)
        p:SetScript("PostClick", OnPostClick)
        proxies[slot] = p
    end
    return p
end

local function CollectKeys()
    wipe(wantKey)
    for slot = 0, MAX_SLOT do keyed[slot] = nil end
    if want[0] ~= nil then
        wantKey[DIALOG_KEY] = 0
        keyed[0] = true
    end
    for slot = 1, MAX_SLOT do
        if want[slot] ~= nil then
            local top, pad = NUM_KEYS[slot], NUMPAD_KEYS[slot]
            if top ~= DIALOG_KEY then wantKey[top] = slot; keyed[slot] = true end
            if pad ~= DIALOG_KEY then wantKey[pad] = slot; keyed[slot] = true end
        end
    end
end

-- ---------------------------------------------------------------- 各窗口的目标（只读）

local function ActiveWindow()
    local QF = _G.QuestFrame
    if QF and QF:IsVisible() then
        if _G.QuestFrameRewardPanel and _G.QuestFrameRewardPanel:IsVisible() then return "reward" end
        if _G.QuestFrameProgressPanel and _G.QuestFrameProgressPanel:IsVisible() then return "progress" end
        if _G.QuestFrameDetailPanel and _G.QuestFrameDetailPanel:IsVisible() then return "detail" end
        if _G.QuestFrameGreetingPanel and _G.QuestFrameGreetingPanel:IsVisible() then return "greeting" end
    end
    local GF = _G.GossipFrame
    if GF and GF:IsVisible() then return "gossip" end
end

local topRank, topN, topBtn
local function ConsiderGossipRow(frame, ed)
    local n = ed and ed.index
    local kind = n and pickable[ed.buttonType]
    if not kind then return end
    if n <= MAX_SLOT then want[n] = frame end
    local info, rank = ed.info, nil
    if kind == "active" then
        if info and info.isComplete then rank = 1; ready[frame] = true end
    elseif kind == "available" then
        rank = 2
    else
        local status = info and info.status
        local avail = _G.Enum and Enum.GossipOptionStatus and Enum.GossipOptionStatus.Available
        if status == nil or (avail and status == avail) then rank = 3 end
    end
    if rank and (not topRank or rank < topRank or (rank == topRank and n < topN)) then
        topRank, topN, topBtn = rank, n, frame
    end
end

local function GossipBox()
    local panel = _G.GossipFrame and _G.GossipFrame.GreetingPanel
    return panel and panel.ScrollBox
end

local function GossipTargets()
    local sb = GossipBox()
    if not (sb and sb.ForEachFrame) then return end
    -- 滚动 / 重建后重瞄：官方注册点（不是钩子），只注册一次。
    if not gossipCallback and sb.RegisterCallback and _G.ScrollBoxListMixin
       and ScrollBoxListMixin.Event and ScrollBoxListMixin.Event.OnUpdate then
        sb:RegisterCallback(ScrollBoxListMixin.Event.OnUpdate, function() if enabled then QueueSync() end end, owner)
        gossipCallback = true
    end
    topRank, topN, topBtn = nil, nil, nil
    sb:ForEachFrame(ConsiderGossipRow)
    want[0] = topBtn or false
    topBtn = nil
end

local function GreetingTargets()
    local panel = _G.QuestFrameGreetingPanel
    local pool = panel and panel.titleButtonPool
    if not (pool and pool.EnumerateActive) then return end
    local numActive = (_G.GetNumActiveQuests and _G.GetNumActiveQuests()) or 0
    local turnIn, turnInN, offer, offerN
    for btn in pool:EnumerateActive() do
        local id = btn:GetID()
        local isActive = btn.isActive == 1
        local n = isActive and id or numActive + id
        if n >= 1 and n <= MAX_SLOT then want[n] = btn end
        if isActive then
            local okC, _, isComplete = pcall(_G.GetActiveTitle or function() end, id)
            if okC and isComplete then
                ready[btn] = true
                if not turnInN or n < turnInN then turnIn, turnInN = btn, n end
            end
        elseif not offerN or n < offerN then
            offer, offerN = btn, n
        end
    end
    want[0] = turnIn or offer or false
end

local function QuestTargets(win)
    if win == "detail" then
        want[0] = _G.QuestFrameAcceptButton
    elseif win == "progress" then
        want[0] = _G.QuestFrameCompleteButton
    else
        want[0] = _G.QuestFrameCompleteQuestButton
        local n = (_G.GetNumQuestChoices and _G.GetNumQuestChoices()) or 0
        local rb = n > 1 and _G.QuestInfoRewardsFrame and _G.QuestInfoRewardsFrame.RewardButtons
        if rb then
            for i = 1, #rb do
                local b = rb[i]
                if b.type == "choice" and b:IsVisible() then
                    local id = b:GetID()
                    if id >= 1 and id <= n and id <= MAX_SLOT then want[id] = b end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------- 编号标签（我们自己的 FontString）

local function Label(btn, size)
    local fs = labels[btn]
    if not fs then
        fs = Widget:Font(btn, size, nil, nil, "CENTER", "OVERLAY")
        fs:SetDrawLayer("OVERLAY", 7)
        labels[btn] = fs
    end
    return fs
end

local function HideLabels()
    for btn in pairs(shown) do
        if labels[btn] then labels[btn]:Hide() end
        shown[btn] = nil
    end
end

local function UpdateLabels()
    for btn in pairs(shown) do shown[btn] = false end
    for _, slot in pairs(bound) do
        local btn = slot > 0 and boundTo[slot]
        if btn and not shown[btn] then
            local choice = btn.type == "choice"
            local fs = Label(btn, choice and 12 or 9)
            local icon = btn.Icon or btn
            fs:ClearAllPoints()
            if choice then
                fs:SetPoint("TOPLEFT", icon, "TOPLEFT", 2, -2)
            else
                fs:SetPoint("TOPLEFT", icon, "TOPLEFT", -2, 1)
            end
            -- 金色走文本色码：皮肤给行文字统一上色时色码段不受影响。
            fs:SetText(ready[btn] and (READY_GOLD .. NUM_KEYS[slot] .. "|r") or NUM_KEYS[slot])
            fs:Show()
            shown[btn] = true
        end
    end
    for btn, on in pairs(shown) do
        if not on then
            if labels[btn] then labels[btn]:Hide() end
            shown[btn] = nil
        end
    end
end

-- ---------------------------------------------------------------- Sync：唯一写绑定的地方

local function ScheduleExpiry()
    if expiry then expiry:Cancel(); expiry = nil end
    local now, at = GetTime(), nil
    if lockUntil > now then at = lockUntil end
    for slot = 0, MAX_SLOT do
        local t = heldAt[slot]
        if t then
            t = t + HOLD_LIMIT
            if not at or t < at then at = t end
        end
    end
    if at and _G.C_Timer and _G.C_Timer.NewTimer then
        expiry = _G.C_Timer.NewTimer(at - now + 0.02, function()
            expiry = nil
            Sync()
        end)
    end
end

Sync = function()
    syncQueued = false
    if not owner then return end
    if ns:InCombat() then
        if enabled then ns:AfterCombat("dialogkeys", Sync) end
        return
    end
    for slot = 0, MAX_SLOT do want[slot] = nil end
    wipe(ready)
    if enabled then
        local win = ActiveWindow()
        if win == "gossip" then
            GossipTargets()
        elseif win == "greeting" then
            GreetingTargets()
        elseif win then
            QuestTargets(win)
        end
        local now = GetTime()
        if want[0] == nil and lockUntil > now then want[0] = false end
        for slot = 0, MAX_SLOT do
            local t = heldAt[slot]
            if t and want[slot] == nil then
                if now - t > HOLD_LIMIT then
                    heldAt[slot] = nil
                else
                    want[slot] = false
                end
            end
        end
    end
    CollectKeys()
    -- 先撤后铺：键可能在槽之间搬家，后撤会清掉新主。
    for key, slot in pairs(bound) do
        if wantKey[key] ~= slot then
            pcall(SetOverrideBinding, owner, true, key, nil)
            bound[key] = nil
        end
    end
    for slot = 0, MAX_SLOT do
        if keyed[slot] then
            local to = want[slot] or nil
            if boundTo[slot] ~= to then
                Proxy(slot):SetAttribute("clickbutton", to)
                boundTo[slot] = to
            end
        end
    end
    for key, slot in pairs(wantKey) do
        if bound[key] ~= slot then
            pcall(SetOverrideBindingClick, owner, true, key, Proxy(slot):GetName(), "LeftButton")
            bound[key] = slot
        end
    end
    UpdateLabels()
    ScheduleExpiry()
end

local function ReleaseForCombat()
    local had = next(bound) ~= nil
    wipe(bound)
    for slot = 0, MAX_SLOT do heldAt[slot] = nil end
    if had and ClearOverrideBindings then pcall(ClearOverrideBindings, owner) end
    lockUntil = 0
    if expiry then expiry:Cancel(); expiry = nil end
    HideLabels()
    if had then ns:AfterCombat("dialogkeys", Sync) end
end

local function ReleaseAll()
    wipe(bound)
    for slot = 0, MAX_SLOT do heldAt[slot] = nil; boundTo[slot] = nil end
    if owner and ClearOverrideBindings then pcall(ClearOverrideBindings, owner) end
    lockUntil = 0
    if expiry then expiry:Cancel(); expiry = nil end
    HideLabels()
end

-- ---------------------------------------------------------------- 生命周期

local function Build()
    built = true
    owner = CreateFrame("Frame")
    if _G.GOSSIP_BUTTON_TYPE_ACTIVE_QUEST then pickable[_G.GOSSIP_BUTTON_TYPE_ACTIVE_QUEST] = "active" end
    if _G.GOSSIP_BUTTON_TYPE_AVAILABLE_QUEST then pickable[_G.GOSSIP_BUTTON_TYPE_AVAILABLE_QUEST] = "available" end
    if _G.GOSSIP_BUTTON_TYPE_OPTION then pickable[_G.GOSSIP_BUTTON_TYPE_OPTION] = "option" end
end

function M:Initialize()
    if not EventBus then return end
    -- 启动只跑 Initialize（SetEnabled 仅运行期切换才调）：开关状态在这里自取。
    enabled = ns:IsModuleEnabled("DialogKeys") and true or false
    if enabled and not built then Build() end
    local function OnEvent(event)
        if event == "PLAYER_REGEN_DISABLED" then
            ReleaseForCombat()
            return
        end
        if not enabled then return end
        Sync()
        QueueSync()
    end
    local events = {
        "GOSSIP_SHOW", "GOSSIP_CLOSED",
        "QUEST_GREETING", "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "QUEST_FINISHED",
        "QUEST_LOG_UPDATE", "PLAYER_REGEN_DISABLED", "PLAYER_ENTERING_WORLD",
    }
    for i = 1, #events do EventBus:Register(events[i], OnEvent) end
    if enabled then Sync() end
end

function M:SetEnabled(value)
    enabled = value and true or false
    if enabled then
        if not built then Build() end
        Sync()
    else
        ReleaseAll()
    end
end

-- ---------------------------------------------------------------- 自查（`/mui dialogkeys [sync]`）

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    if sub == "sync" then
        Sync()
        ns:Print("任务键盘：已强制重瞄一次。")
        return true
    elseif sub ~= "" and sub ~= "probe" and sub ~= "diag" then
        return false
    end
    local n = 0
    for _ in pairs(bound) do n = n + 1 end
    ns:Print("任务键盘：开关=" .. (enabled and "开" or "关")
        .. " | 已绑键=" .. n .. " | 当前窗口=" .. tostring(ActiveWindow() or "无")
        .. " | 战斗中=" .. (ns:InCombat() and "是" or "否"))
    ns:Print("API：SetOverrideBindingClick=" .. (type(SetOverrideBindingClick) == "function" and "存在" or "不存在")
        .. " | GossipBox=" .. (GossipBox() and "存在" or "不存在")
        .. " | 问候池=" .. ((_G.QuestFrameGreetingPanel and _G.QuestFrameGreetingPanel.titleButtonPool) and "存在" or "不存在"))
    ns:Print("  ⇒ 空格=主按钮；1–9/0=编号选项。/mui dialogkeys sync 强制重瞄。")
    return true
end

ns:Register("DialogKeys", M)