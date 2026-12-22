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
    { "PlayerSpellsFrame",     "法术书（新命名）" },
    { "PlayerSpellBookFrame",  "法术书（旧命名）" },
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
    { "MacroFrame",            "宏" },
    { "AddonList",             "插件列表" },
    { "CommunitiesFrame",      "社交" },
    { "PVEFrame",              "地下城与团队" },
}

local GRAB_HEIGHT  = 22    -- 抓取条高度（UI 单位）
local GRAB_RIGHT   = 30    -- 右侧让出关闭按钮的位置
local POLL_MS      = 250   -- 抓取条跟随面板的轮询间隔

local enabled            -- 模块开关
local shiftDown          -- 当前是否按着 Shift
local pollId             -- 轮询 id
local dragId             -- 拖动期间的每帧 id
local entries = {}       -- { name, label, frame, grab }，按框体对象去重
local resolved = {}      -- 全局名 → true（已解析过；没解析到的每拍补查）
local knownLocked = {}   -- 全局名 → true（本会话实测写不进位置：不建抓取条、不再提示）
local grabSeq = 0        -- 抓取条命名序号（换区域重建时不能撞名）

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

--- 此刻允不允许写：只看战斗 / 六类受限。
-- **`IsProtected()` 不作为门槛**：受保护框在脱战时通常照旧接受普通 `SetPoint`（protection 拦的
-- 是战斗中的写入与受保护属性，不是脱战时的锚点）。真锁死布局的框（暴雪在它自己的布局函数里
-- 每拍覆写位置）由 ApplyCenter 的读回复验发现，然后**只针对这一个框**放手。
local function CanWrite(frame)
    if not frame then return false end
    if ns:InCombat() or ns:IsRestricted() then return false end
    return true
end

--- 写位置并**读回复验**：落点对不上就算没写进去。
-- AGENTS 的判例：受保护族里的布局写入可能被静默丢弃，一条日志都不留 —— 所以判据只能是
-- "锚点本身对不对"，不是 IsProtected、也不是某一次受限读数。
-- 用 `GetPoint(1)` 复验而不是比中心点：GetPoint 给的是原始偏移（UI 单位），不受缩放换算影响。
local function ApplyCenter(frame, x, y)
    local ui = _G.UIParent
    frame:ClearAllPoints()
    frame:SetPoint("CENTER", ui, "CENTER", x, y)
    local point, relTo, relPoint, px, py = frame:GetPoint(1)
    if point ~= "CENTER" or relTo ~= ui then return false end
    if relPoint ~= "CENTER" then return false end
    return math.abs((px or 0) - x) <= 1 and math.abs((py or 0) - y) <= 1
end

--- 这块面板拒绝我们的写入：撤掉它的抓取条，说一次原因，之后不再烦人。
local function GiveUp(entry, why)
    if entry.locked then return end
    entry.locked = true
    entry.placed = true
    knownLocked[entry.name] = true
    local grab = entry.grab
    if grab then
        grab:Hide()
        grab:EnableMouse(false)
        grab.mouse = false
    end
    ns:Print(string.format("%s（%s）不接受外部写入，%s。已不再给它抓取条，位置交给暴雪。",
        entry.label, entry.name, why))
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
-- "先摆好再出现"是允许的（隐藏的框也能 SetPoint），所以不要求它此刻可见。
-- 写不动就重试；连续写不动且落点始终对不上 ⇒ 这块框锁死布局，GiveUp 放手。
local function Place(entry)
    if entry.placed or entry.locked then return true end
    local pos = M:Setting(entry.name)
    if not pos or not pos.x then
        entry.placed = true          -- 没有存档：本来就不该动它
        return false
    end
    local frame = entry.frame
    if not CanWrite(frame) then
        entry.placeTries = (entry.placeTries or 0) + 1
        if entry.placeTries > 12 then
            entry.placed = true
            entry.placeSkipped = true
        end
        return false
    end
    if ApplyCenter(frame, pos.x, pos.y) then
        entry.placed = true
        return true
    end
    entry.placeTries = (entry.placeTries or 0) + 1
    if entry.placeTries > 12 then
        GiveUp(entry, "存档位置写不进去")
    end
    return false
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
    if entry.locked or not CanWrite(frame) then return false end
    frame:ClearAllPoints()
    frame:SetPoint(snap.point, snap.relTo, snap.relPoint, snap.x, snap.y)
    return true
end

--- 抓取条跟随面板：只在 Shift 按着时显示并吃鼠标。
-- 坐标要换算成 UIParent 的本地单位：GetLeft/GetTop 给的是屏幕坐标，UIParent 自己的左下角
-- 不一定是 (0,0)（partysizer / letterbox / 分辨率切换都会挪），所以显式减掉它的 GetLeft/GetBottom。
local function SyncGrabs()
    local shift = shiftDown
    -- Shift 在拖动中途松开：抓取条会藏起来，OnMouseUp 就送不到了 —— 自己收尾，别把拖动卡住。
    if moving and not shift then M:DragStop(true) end
    local ui = _G.UIParent
    local uiLeft = ui and ui:GetLeft() or 0
    local uiBottom = ui and ui:GetBottom() or 0
    for i = 1, #entries do
        local entry = entries[i]
        local grab  = entry.grab
        local frame = entry.frame
        if not grab then
        elseif entry.locked then
            -- 实测写不进去的框：不再给抓取条（给了就是"能抓但抓不动"，比没有更糟）。
            if grab:IsShown() then grab:Hide() end
            if grab.mouse then grab:EnableMouse(false); grab.mouse = false end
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
                grab:SetPoint("BOTTOMLEFT", ui, "BOTTOMLEFT", left - uiLeft, top - uiBottom)
                grab:SetWidth(math.max(40, w - GRAB_RIGHT))
                grab:SetHeight(GRAB_HEIGHT)
                if not grab:IsShown() then grab:Show() end
                if not grab.mouse then grab:EnableMouse(true); grab.mouse = true end
            end
        end
    end
end

--- 拖动期间的每帧回调：只改面板的锚点，不调 StartMoving。
-- 每拍都读回复验：连续写不动（面板被暴雪自己的布局函数按着改）就收手并放手这一块。
local function DragTick()
    if not moving then return end
    -- 松手发生在抓取条之外时 OnMouseUp 收不到（鼠标已经被别的帧接走）：按真实键状态收尾。
    if not (_G.IsMouseButtonDown and _G.IsMouseButtonDown("LeftButton")) then
        M:DragStop(true)
        return
    end
    local entry = moving
    local frame = entry.frame
    local rect = RectOf(frame)
    if not rect then M:DragStop(false); return end

    local cx, cy = CursorUI()
    if not cx then return end
    local ui = _G.UIParent
    local ux, uy = ui:GetCenter()
    if not ux then return end

    local x = Media:SnapSize(cx - moveOffX) - ux
    local y = Media:SnapSize(cy - moveOffY) - uy

    if not CanWrite(frame) then return end
    if ApplyCenter(frame, x, y) then
        entry.writeFails = 0
        return
    end
    entry.writeFails = (entry.writeFails or 0) + 1
    if entry.writeFails > 24 then        -- 约 0.4 秒一直被顶回去
        M:DragStop(false)
        GiveUp(entry, "拖动时位置被立刻顶回")
    end
end

local lastRefuseAt = 0

function M:DragStart(entry)
    if moving then return end
    local frame = entry.frame
    if entry.locked then return end
    if not CanWrite(frame) then
        -- 拖不动必须说原因（不然玩家看到的就是"这条没用"）。同一块面板 3 秒内只喊一次。
        local now = (_G.GetTime and _G.GetTime()) or 0
        if now - lastRefuseAt > 3 then
            lastRefuseAt = now
            local why
            if ns:InCombat() then why = "战斗中"
            elseif ns:IsRestricted() then why = "受限窗口（地图 / 聊天 / 战场等）"
            else why = "此刻不允许写" end
            ns:Print(string.format("%s 拖不动：%s。", entry.label, why))
        end
        return
    end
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

local BuildGrab    -- 前向声明：Resolve 发现新面板时就地建抓取条

--- 白名单里还没出现过的名字：每拍补查一次。
-- 这是本模块**唯一**能跟上"面板按需创建"的办法（法术书 / 专业 / 拍卖行 / 兽栏这些框
-- 在登录时常常根本不存在，只在第一次打开时才建出来；AGENTS 的 LoD 条已踩过同一个坑）。
-- 每拍最多 20 几个 _G 查表，开关关掉时连轮询都不存在（A7 口径）。
local function Resolve()
    for i = 1, #PANELS do
        local name, label = PANELS[i][1], PANELS[i][2]
        if not resolved[name] then
            local frame = _G[name]
            if type(frame) == "table" and type(frame.SetPoint) == "function" then
                resolved[name] = true
                -- 同一块面板可能有两个全局名：按框体对象去重，别名只记一笔 resolved。
                local duplicate
                for j = 1, #entries do
                    if entries[j].frame == frame then duplicate = entries[j] break end
                end
                if not duplicate then
                    local entry = { name = name, label = label, frame = frame }
                    entries[#entries + 1] = entry
                    if knownLocked[name] then
                        -- 本会话已实测过这块框写不进去：连抓取条都不建（不给"能抓但抓不动"的错觉）。
                        entry.locked = true
                        entry.placed = true
                    else
                        BuildGrab(entry, #entries)
                        Place(entry)
                    end
                else
                    duplicate.alias = duplicate.alias or name
                end
            end
        end
    end
end

--- 每拍：补解析 → 补摆存档位置 → 收回 Ctrl 临时移动 → 抓取条跟随。
local function Poll()
    Resolve()
    for i = 1, #entries do
        local entry = entries[i]
        Place(entry)
        FlushRestore(entry)
    end
    SyncGrabs()
end

-- 旧实现：只在登录 / 进世界时扫一次，面板晚建出来就永远没有抓取条（报障："只有角色面板能拖"）。
-- 已由 Resolve 的增量解析取代，这里不留空壳。

BuildGrab = function(entry, _)
    if entry.grab then return entry.grab end
    local ui = _G.UIParent
    grabSeq = grabSeq + 1
    local grab = CreateFrame("Frame", "MonetUIShifter" .. grabSeq, ui)
    grab:SetFrameStrata("TOOLTIP")
    grab:EnableMouse(false)
    grab.mouse = false

    -- 一条很淡的高光：按 Shift 时告诉玩家"这条能抓"。
    local shade = grab:CreateTexture(nil, "ARTWORK")
    shade:SetAllPoints(grab)
    local r, g, b = ns.Color:GetBorder()
    shade:SetColorTexture(r, g, b, 0.22)

    grab:SetScript("OnMouseDown", function(_, button)
        if button ~= "LeftButton" then return end
        if not _G.IsShiftKeyDown() then return end
        M:DragStart(entry)
    end)
    grab:SetScript("OnMouseUp", function(_, button)
        if button ~= "LeftButton" then return end
        M:DragStop(true)
    end)
    grab:Hide()
    entry.grab = grab
    return grab
end

function M:Apply()
    if not enabled then return end
    Poll()
    if not pollId then pollId = Scheduler:Every(POLL_MS, Poll, "面板:抓取条") end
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
    -- 换区域 / 重载后暴雪可能把面板换成新对象（或整包晚载）：解析标记、条目、抓取条全部重来。
    -- 不清会拿着旧对象指针去 SetPoint（旧框已经不存在，等于这块面板以后再也拖不动）。
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        if not enabled then return end
        M:DragStop(false)
        for i = 1, #entries do
            local grab = entries[i].grab
            if grab then
                grab:Hide()
                grab:EnableMouse(false)
                grab.mouse = false
            end
        end
        entries, resolved = {}, {}
        self:Apply()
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

    if cmd == "diag" or cmd == "debug" then
        Resolve()
        ns:Print(string.format("shifter 诊断：解析到 %d 块 / 白名单 %d 条 · 战斗=%s 受限=%s",
            #entries, #PANELS, tostring(ns:InCombat() and true or false),
            tostring(ns:IsRestricted() and true or false)))
        for i = 1, #PANELS do
            local name, label = PANELS[i][1], PANELS[i][2]
            local frame = _G[name]
            if type(frame) ~= "table" then
                ns:Print(string.format("  · %s（%s）本客户端没有这个全局名", label, name))
            else
                local protected = (frame.IsProtected and frame:IsProtected()) and true or false
                local okVisible, visible = pcall(frame.IsVisible, frame)
                local visibleText = okVisible and tostring(Secrets.Bool(visible, false)) or "读不出来"
                local rect = RectOf(frame)
                local entryObj, entryName = nil, "未收录"
                for j = 1, #entries do
                    if entries[j].frame == frame then entryObj = entries[j]; entryName = entries[j].name break end
                end
                local state
                if entryObj and entryObj.locked then state = "已放手（实测写不进去）"
                elseif entryObj then state = "在名单"
                else state = "未收录" end
                ns:Print(string.format("  %s %s（%s）protected=%s visible=%s 矩形=%s 条=%s 条目=%s",
                    rect and "✓" or "·", label, name, tostring(protected), visibleText,
                    rect and "有" or "无（隐藏或 0 尺寸）", state, entryName))
            end
        end
        ns:Print("  ✓/· = 此刻是否有可见矩形（隐藏的面板本来就没有，不是故障）；")
        ns:Print("  protected=true 只是说明它是受保护框 —— 脱战时的普通 SetPoint 仍然放行，不作门槛；")
        ns:Print("  真正锁死布局的框由写入读回发现，那时会标成「已放手（实测写不进去）」，并且不再给抓取条。")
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
    ns:Print("/mui shifter list 看白名单与已存位置；/mui shifter diag 逐条报它为什么拖不动；/mui shifter reset 清空存档。")
    return true
end

ns:Register("Shifter", M)
