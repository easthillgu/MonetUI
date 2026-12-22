-- Modules/Tools/Shifter.lua
-- Shift 拖动移动暴雪面板（Ctrl 拖动 = 临时挪一下，面板关掉就回原位）。
--
-- 纪律（这是本模块存在的理由）：**不往暴雪框体上写脚本、不写字段、不换父**。
-- 那些框（角色 / 法术书 / 商人 / 邮件……）随时会被暴雪自己的 Show / 布局逻辑再碰一次，
-- 我们写过 OnDragStart 就等于把它们拉进我们的执行环境（见 AGENTS「污染（taint）模型」）。
-- 所以做法是给每块面板盖一条**我们自己的**抓取条（overlay）：
--   · 只有按住 Shift 时它才 EnableMouse(true)（MODIFIER_STATE_CHANGED 切换，平时完全不吃鼠标）；
--   · 拖动期间由我们的每帧回调把面板 SetPoint 到新位置（脱战 + 非受限 + 非受保护才动），
--     不调 StartMoving/StopMovingOrSizing —— 那两者会写面板自己的 movable 状态；
--   · 松手写进 db.shifter[面板名] = { x, y }（相对 UIParent CENTER 的 UI 单位偏移，换分辨率不失位）。
--
-- 白名单里的名字本客户端没有的，扫描时直接跳过（不报错、不刷屏）。

local ADDON_NAME, ns = ...
local Scheduler = ns.Scheduler
local EventBus  = ns.EventBus
local Media     = ns.Media
local Secrets   = ns.Secrets

local M = { name = "Shifter" }
ns.Shifter = M

-- 面板白名单：{ 全局名, 显示名 }。同一块面板两种命名的都列上，扫描时按框体对象去重。
local PANELS = {
    { "CharacterFrame",        "角色" },
    { "SpellBookFrame",        "法术书" },
    { "PlayerSpellBookFrame",  "法术书" },
    { "ProfessionsFrame",      "专业" },
    { "TradeSkillFrame",       "专业（旧）" },
    { "MerchantFrame",         "商人" },
    { "GossipFrame",           "对话" },
    { "QuestFrame",            "任务对话" },
    { "QuestLogFrame",         "任务日志" },
    { "MailFrame",             "邮箱" },
    { "InboxFrame",            "邮箱" },
    { "SendMailFrame",         "写信" },
    { "FriendsFrame",          "好友" },
    { "GuildFrame",            "公会" },
    { "AuctionHouseFrame",     "拍卖行" },
    { "BankFrame",             "银行" },
    { "TabardFrame",           "战袍" },
    { "StableFrame",           "兽栏" },
    { "PetStableFrame",        "兽栏（旧）" },
    { "EncounterJournal",      "冒险手册" },
    { "CollectionsJournal",    "收藏" },
    { "DressUpFrame",          "试衣间" },
    { "ItemTextFrame",         "可阅读的书信" },
}

local GRAB_HEIGHT  = 22    -- 抓取条高度（UI 单位）
local GRAB_RIGHT   = 30    -- 右侧让出关闭按钮的位置
local POLL_MS      = 250   -- 抓取条跟随面板的轮询间隔

local enabled            -- 模块开关
local shiftDown          -- 当前是否按着 Shift
local pollId             -- 轮询 id
local dragId             -- 拖动期间的每帧 id
local entries = {}       -- { name, label, frame, grab }，按框体对象去重
local built              -- 是否完成过扫描

local moving             -- 正在拖的 entry
local moveOffX, moveOffY -- 按下时光标相对面板中心的偏移
local moveTemporary      -- 这次是 Ctrl 临时移动
local moveSnapshot       -- 临时移动前的锚点快照

--- 光标位置 → UIParent 坐标（GetCursorPosition 给物理像素，须除以 effective scale）。
local function CursorUI()
    local x, y = _G.GetCursorPosition()
    if not x then return nil end
    local ui = _G.UIParent
    local scale = ui and ui:GetEffectiveScale() or 1
    if not scale or scale == 0 then scale = 1 end
    return x / scale, y / scale
end

--- 一块框有没有矩形（隐藏 / 0 尺寸时 GetLeft 给 nil）。IsVisible 走 pcall：forbidden 框会抛。
local function RectOf(frame)
    if not frame then return nil end
    local ok, shown = pcall(frame.IsVisible, frame)
    if ok and not Secrets.Bool(shown, false) then return nil end
    local left, top = frame:GetLeft(), frame:GetTop()
    if not left or not top then return nil end
    local w, h = frame:GetWidth(), frame:GetHeight()
    if not w or not h or w < 1 or h < 1 then return nil end
    return left, top, w, h
end

--- 这个框现在能不能被我们排版：战斗 / 六类受限 / 受保护 一律不动。
local function CanMove(frame)
    if not frame then return false end
    if ns:InCombat() or ns:IsRestricted() then return false end
    if frame.IsProtected and frame:IsProtected() then return false end
    return true
end

--- 存的位置：相对 UIParent CENTER 的 UI 单位偏移。
function M:Setting(name)
    local db = ns:DB()
    local tbl = db and db.shifter
    if type(tbl) ~= "table" then return nil end
    local pos = tbl[name]
    if type(pos) ~= "table" then return nil end
    return pos
end

local function Save(name, x, y)
    local db = ns:DB()
    if type(db) ~= "table" then return end
    if type(db.shifter) ~= "table" then db.shifter = {} end
    db.shifter[name] = { x = x, y = y }
end

--- 把面板摆到存档位置（没有存档就不碰它）。
local function Place(entry)
    local pos = M:Setting(entry.name)
    if not pos or not pos.x then return false end
    local frame = entry.frame
    if not CanMove(frame) then return false end
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", _G.UIParent, "CENTER", pos.x, pos.y)
    return true
end

--- 记下第一个锚点，供 Ctrl 临时移动后还原。
local function Snapshot(frame)
    local point, relTo, relPoint, x, y = frame:GetPoint(1)
    if not point then return nil end
    return { point = point, relTo = relTo, relPoint = relPoint, x = x or 0, y = y or 0 }
end

local function Restore(entry, snap)
    if not snap then return false end
    local frame = entry.frame
    if not CanMove(frame) then return false end
    frame:ClearAllPoints()
    frame:SetPoint(snap.point, snap.relTo, snap.relPoint, snap.x, snap.y)
    return true
end

--- 抓取条跟随面板：只在 Shift 按着时显示并吃鼠标。
local function SyncGrabs()
    local shift = shiftDown
    -- Shift 在拖动中途松开：抓取条会藏起来，OnMouseUp 就送不到了 —— 自己收尾，别把拖动卡住。
    if moving and not shift then M:DragStop(true) end
    for i = 1, #entries do
        local entry = entries[i]
        local grab  = entry.grab
        local frame = entry.frame
        if not grab then
        elseif not shift then
            if grab:IsShown() then grab:Hide() end
            if grab.mouse then grab:EnableMouse(false); grab.mouse = false end
        else
            local left, top, w = RectOf(frame)
            if not left then
                grab:Hide()
                if grab.mouse then grab:EnableMouse(false); grab.mouse = false end
            else
                grab:ClearAllPoints()
                grab:SetPoint("TOPLEFT", _G.UIParent, "BOTTOMLEFT", left, top)
                grab:SetWidth(math.max(40, w - GRAB_RIGHT))
                grab:SetHeight(GRAB_HEIGHT)
                if not grab:IsShown() then grab:Show() end
                if not grab.mouse then grab:EnableMouse(true); grab.mouse = true end
            end
        end
    end
end

--- 拖动期间的每帧回调：只改面板的锚点，不调 StartMoving。
local function DragTick()
    if not moving then return end
    -- 松手发生在抓取条之外时 OnMouseUp 收不到（鼠标已经被别的帧接走）：按真实键状态收尾。
    if not (_G.IsMouseButtonDown and _G.IsMouseButtonDown("LeftButton")) then
        M:DragStop(true)
        return
    end
    local frame = moving.frame
    local rect = RectOf(frame)
    if not rect then M:DragStop(false); return end

    local cx, cy = CursorUI()
    if not cx then return end
    local ui = _G.UIParent
    local ux, uy = ui:GetCenter()
    if not ux then return end

    local x = Media:SnapSize(cx - moveOffX) - ux
    local y = Media:SnapSize(cy - moveOffY) - uy

    if not CanMove(frame) then return end
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", ui, "CENTER", x, y)
end

function M:DragStart(entry)
    if moving then return end
    local frame = entry.frame
    if not CanMove(frame) then return end
    local left, top, w, h = RectOf(frame)
    if not left then return end
    local cx, cy = CursorUI()
    if not cx then return end

    moveTemporary = _G.IsControlKeyDown() and true or false
    moveSnapshot  = moveTemporary and Snapshot(frame) or nil
    moveOffX = cx - (left + w / 2)
    moveOffY = cy - (top - h / 2)

    moving = entry
    if not dragId then dragId = Scheduler:EveryFrame(DragTick, "面板:Shift拖动") end
end

function M:DragStop(commit)
    if dragId then Scheduler:Unregister(dragId); dragId = nil end
    local entry = moving
    moving = nil
    if not entry then return end

    local frame = entry.frame
    local left, top, w, h = RectOf(frame)
    if commit ~= false and left then
        local ui = _G.UIParent
        local ux, uy = ui:GetCenter()
        if ux then
            Save(entry.name, math.floor((left + w / 2) - ux + 0.5), math.floor((top - h / 2) - uy + 0.5))
        end
    end

    if moveTemporary then
        -- 临时移动：面板关掉时还原（我们在 SyncGrabs / 轮询里补一次）。
        entry.pendingRestore = moveSnapshot
    end
    moveTemporary, moveSnapshot = nil, nil
end

--- 面板隐藏时把 Ctrl 临时移动的位置还回去。
local function FlushRestore(entry)
    local snap = entry.pendingRestore
    if not snap then return end
    local left = RectOf(entry.frame)
    if left then return end   -- 还显示着：等它关掉
    if Restore(entry, snap) then entry.pendingRestore = nil end
end

local function Poll()
    for i = 1, #entries do FlushRestore(entries[i]) end
    SyncGrabs()
end

--- 扫描白名单：只收真实存在、能 SetPoint 的框；同一块面板的两种命名只建一条。
local function Scan()
    local seen = {}
    for i = 1, #PANELS do
        local name, label = PANELS[i][1], PANELS[i][2]
        local frame = _G[name]
        if type(frame) == "table" and type(frame.SetPoint) == "function" and not seen[frame] then
            seen[frame] = true
            entries[#entries + 1] = { name = name, label = label, frame = frame }
            Place(entries[#entries])
        end
    end
end

local function BuildGrabs()
    if #entries == 0 then return end
    local ui = _G.UIParent
    for i = 1, #entries do
        local entry = entries[i]
        if not entry.grab then
            local grab = CreateFrame("Frame", "MonetUIShifter" .. i, ui)
            grab:SetFrameStrata("TOOLTIP")
            grab:EnableMouse(false)
            grab.panel = entry.frame
            grab.mouse = false

            -- 一条很淡的高光：按 Shift 时告诉玩家"这条能抓"。
            local shade = grab:CreateTexture(nil, "ARTWORK")
            shade:SetAllPoints(grab)
            local r, g, b = ns.Color:GetBorder()
            shade:SetColorTexture(r, g, b, 0.22)

            grab:SetScript("OnMouseDown", function(self, button)
                if button ~= "LeftButton" then return end
                if not _G.IsShiftKeyDown() then return end
                M:DragStart(entry)
            end)
            grab:SetScript("OnMouseUp", function(self, button)
                if button ~= "LeftButton" then return end
                M:DragStop(true)
            end)
            grab:Hide()
            entry.grab = grab
        end
    end
end

function M:Apply()
    if not enabled then return end
    if not built then
        Scan()
        BuildGrabs()
        built = true
    end
    if not pollId then pollId = Scheduler:Every(POLL_MS, Poll, "面板:抓取条") end
    Poll()
end

function M:Initialize()
    enabled = true
    -- Shift 状态：MODIFIER_STATE_CHANGED 载荷是 (key, down)。
    EventBus:Register("MODIFIER_STATE_CHANGED", function(_, key, down)
        if key ~= "LSHIFT" and key ~= "RSHIFT" then return end
        shiftDown = down and true or false
        if not enabled then return end
        if shiftDown then M:Apply() else SyncGrabs() end
    end)
    -- 面板可能在登录后才建出来（LoD / 按需创建），每次进世界补扫一次。
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        if not enabled then return end
        built = false
        M:Apply()
    end)
    self:Apply()
end

function M:SetEnabled(value)
    enabled = value and true or false
    if enabled then
        self:Apply()
    else
        if pollId then Scheduler:Unregister(pollId); pollId = nil end
        self:DragStop(false)
        shiftDown = false
        for i = 1, #entries do
            local grab = entries[i].grab
            if grab then grab:Hide(); grab:EnableMouse(false); grab.mouse = false end
        end
    end
end

--- /mui shifter [reset|list]
function M:HandleCommand(rest)
    local cmd = (rest or ""):match("^%s*(%S*)"):lower()

    if cmd == "reset" then
        local db = ns:DB()
        if type(db) == "table" then db.shifter = {} end
        for i = 1, #entries do
            entries[i].pendingRestore = nil
        end
        ns:Print("面板位置已清空：下次登录 / 打开面板时回到暴雪默认位置（本会话内已挪过的不动）。")
        return true
    end

    if cmd == "list" then
        ns:Print("Shift 拖动白名单（本客户端实际存在 " .. #entries .. " 块）：")
        for i = 1, #entries do
            local entry = entries[i]
            local pos = self:Setting(entry.name)
            local text = entry.label .. "  " .. entry.name
            if pos and pos.x then
                text = text .. string.format("  → %d, %d", pos.x, pos.y)
            else
                text = text .. "  → 默认"
            end
            ns:Print("  " .. text)
        end
        if #entries == 0 then ns:Print("  （一块都没扫到：面板可能还没建出来，进世界后会自动重扫）") end
        return true
    end

    ns:Print("Shift + 拖动面板标题条 = 移动并记住；Ctrl + 拖动 = 只挪这一次，面板关上还原。")
    ns:Print("/mui shifter list 看白名单与已存位置；/mui shifter reset 清空存档。")
    return true
end

ns:Register("Shifter", M)
