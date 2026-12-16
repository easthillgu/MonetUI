-- Modules/QuestTracker/QuestTracker.lua
-- A self-drawn quest tracker: Blizzard's ObjectiveTrackerFrame is suppressed and a
-- Monet window lists watched quests in our fonts and colours. Data comes from the
-- public C_QuestLog API only (the clamp/fold UI cannot overlay Blizzard's internals).
-- 区域分组（db.questTracker.groupByZone，头部 Z 钮 / `/mui questtracker zone`）：
-- 只改"视图"的排法，从不编辑观看列表（Ellesmere Forever tracker 同款哲学）。
-- 区域解析链：C_TaskQuest.GetQuestZoneID → C_QuestLog.GetNextWaypoint → C_Map.GetMapInfo，
-- 都读不出归"其他"。分组顺序 = 日志序首次出现（保留日志排名），区内仍按日志序。

local ADDON_NAME, ns = ...
local Scheduler = ns.Scheduler

-- 暴雪 HUD 的"收起来 / 还回去"统一走 Widget:Mute / Widget:Unmute（旁表标记在那边）。
local Widget   = ns.Widget
local Color    = ns.Color
local Math     = ns.Math
local EventBus = ns.EventBus
local Media    = ns.Media

local M = { name = "QuestTracker" }

-- The window measures the same as the minimap PANEL (264), not the 256 map canvas, so the two outer
-- frames stack at one width and one right edge.
local WIDTH     = 264
local PAD       = 8
local TEXT_W    = WIDTH - PAD * 2
local HEADER_H  = 18
local LINE_GAP  = 2
local ENTRY_GAP = 8
local FOLD_W    = 16
local MAX_LINES = 3
local BIG       = 999      -- "unlimited" for SetMaxLines (0's meaning varies)

-- Content colours: the difficulty ramp is quest data, not a theme slot.
local GREEN   = { r = 0.35, g = 0.80, b = 0.40 }
local RED     = { r = 0.85, g = 0.35, b = 0.30 }
local ORANGE  = { r = 0.90, g = 0.55, b = 0.25 }
local YELLOW  = { r = 0.85, g = 0.75, b = 0.35 }
local GREY    = { r = 0.72, g = 0.70, b = 0.66 }  -- 提亮：原 0.55 在深底上对比度不够

local enabled = true       -- Core only calls SetEnabled on runtime toggles
local tracker, scrollFrame, content, scrollBar
local zoneGlyph            -- 区域分组开关钮的字（PaintZoneState 用）
local LINE_H  = 12         -- measured line pitch of the pixel font
local minH = HEADER_H + PAD   -- 最小化后只剩标题栏
local minimized = false

local titlePool, objPool, foldPool, headerPool = {}, {}, {}, {}
local entries = {}         -- per-quest records for the current render pass
local headers = {}         -- 区域分组标题（当前渲染 pass）
local zoneCache = {}       -- questID -> 区域名（每次 Render 清空）
local renderPending = false

local Render, QueueRender
local SuppressBlizzard          -- 前置声明：Render 每次刷新都要补一刀（定义在下面）

--- 记位置：存**相对 UIParent 左上角**的单个 `TOPLEFT` 锚，而不是 `GetPoint()` 的原样锚点。
--- 本客户端会在拖拽结束时把「RIGHT + TOP」双锚折叠成单锚 `TOP`(x=0) —— 横坐标随之丢掉，
--- 下一次登录追踪框就落在屏幕水平正中（2026-12-06 / 1.60.1 · 71309 实机判例，存档里 `point="TOP" x=0`）。
--- 用屏幕矩形（GetLeft/GetTop）换算才是唯一可靠的记法：客户端怎么折锚点，位置都落在同一个点上。
--- ⚠ `GetLeft/GetTop/GetRight` 与 `SetPoint` 的偏移**同属 UI 单位**（1.60.1 · 71309 实测，
--- 非 1 的 UI 缩放下二者已经一起缩放）—— 再除一次 `GetEffectiveScale()`（本机 0.64）会把
--- x 放大 1.56 倍，框直接贴到屏幕最右缘、且存档固化这个错值（2026-12-06 作者判例）。
local function SavePosition()
    if not tracker then return end
    if tracker.StopMovingOrSizing then tracker:StopMovingOrSizing() end
    local left, top = tracker:GetLeft(), tracker:GetTop()
    local uLeft, uTop = UIParent:GetLeft(), UIParent:GetTop()
    if not left or not top or not uLeft or not uTop then return end
    local db = ns:DB()
    db.questTracker = db.questTracker or {}
    local qt = db.questTracker
    qt.point = "TOPLEFT"
    qt.x = Math:Round(left - uLeft, 0)
    qt.y = Math:Round(top - uTop, 0)
    qt.anchorFixed = true
    qt.unitsFixed = true   -- 新存档已是 UI 单位；旧档在 RestorePosition 里一次性乘回 scale
end

-- Where the tracker sits until the player drags it: top-right, its right edge on the minimap panel's
-- right edge and its top on the buff container's top, so the HUD's right-hand column shares one edge.
-- Two points rather than one, so a re-scaled or moved minimap drags that edge along while the top
-- stays pinned to the screen.
local AURA_TOP   = 33       -- BuffFrame's AURA_GAP: the buff container's TOP inset from UIParent
local PANEL_EDGE = AURA_TOP - 4   -- the panel is 8 UI units wider than the map canvas, i.e. 4 per side

local function ApplyDefaultPosition()
    tracker:ClearAllPoints()
    local minimap = ns:GetModule("Minimap")
    local panel = minimap and minimap.panel
    -- 面板存在 ≠ 能用：小地图模块关掉时它只是 SetShown(false)，锚上去等于
    -- 锚到一个看不见的位置（Tooltip.PlaceMinimap 早有同款判例）。11-10 修。
    local usable = false
    if panel and type(panel.IsShown) == "function" then
        local ok, shownPanel = pcall(panel.IsShown, panel)
        usable = ok and shownPanel and true or false
    end
    if usable then
        tracker:SetPoint("RIGHT", panel, "RIGHT", 0, 0)
    else
        -- Minimap module off: the cluster keeps its parked inset, so this lands on the same edge.
        tracker:SetPoint("RIGHT", UIParent, "RIGHT", -PANEL_EDGE, 0)
    end
    tracker:SetPoint("TOP", UIParent, "TOP", 0, -AURA_TOP)

    -- **写入可能被静默丢弃**（受保护的锚点家族 / 受限窗口）：只落下 TOP 时追踪框就落在屏幕
    -- 水平正中，而且下一次存档把"单锚 TOP"固化下来，从此每次登录都居中（2026-12-06 判例）。
    -- 判据只有点数：缺了就用屏幕矩形算一个 TOPLEFT 兜底，几何等价、不依赖锚点家族。
    -- `GetLeft/GetRight` 已经是 UI 单位，与 SetPoint 偏移同尺度 —— 不许再除 effectiveScale
    -- （旧版除过，0.64 缩放下把 x 放大 1.56 倍，默认位置贴到屏幕最右缘）。
    local n = (type(tracker.GetNumPoints) == "function" and tracker:GetNumPoints()) or 0
    if n < 2 and type(tracker.GetWidth) == "function" then
        local w = tracker:GetWidth() or 0
        local edgePx = PANEL_EDGE
        local rightUnits = nil
        if usable and type(panel.GetRight) == "function" then
            local okP, pr = pcall(panel.GetRight, panel)
            local okU, ur = pcall(UIParent.GetRight, UIParent)
            local okL, ul = pcall(UIParent.GetLeft, UIParent)
            if okP and okU and okL and pr and ur and ul then
                edgePx = ur - pr      -- 面板右缘离屏幕右缘多少 UI 单位
                rightUnits = ur - ul  -- 屏幕宽度（UI 单位）
            end
        end
        if not rightUnits then
            local okU, ur = pcall(UIParent.GetRight, UIParent)
            local okL, ul = pcall(UIParent.GetLeft, UIParent)
            if okU and okL and ur and ul then
                rightUnits = ur - ul
            end
        end
        if rightUnits then
            tracker:ClearAllPoints()
            tracker:SetPoint("TOPLEFT", UIParent, "TOPLEFT", rightUnits - edgePx - w, -AURA_TOP)
        end
    end
end

--- 旧存档修复（一次性）：`TOP`/`BOTTOM` 且 x=0、`LEFT`/`RIGHT` 且 y=0、或 `CENTER`，
--- 说明某个轴的偏移已经被折叠丢了 —— 位置回不去，直接丢回默认锚（小地图右缘），
--- 并把存档清成"没拖过"，让默认锚继续跟着小地图面板走。玩家自己拖过的（有明确偏移）一律不碰。
local function RestorePosition()
    local stored = ns:DB().questTracker
    local pn = stored and stored.point
    if pn and not stored.anchorFixed then
        local lostAxis =
            ((pn == "TOP" or pn == "BOTTOM") and (stored.x or 0) == 0)
            or ((pn == "LEFT" or pn == "RIGHT") and (stored.y or 0) == 0)
            or (pn == "CENTER")
        if lostAxis then
            stored.point, stored.x, stored.y = nil, nil, nil
            stored.anchorFixed = true
            ApplyDefaultPosition()
            return
        end
    end
    if pn then
        tracker:ClearAllPoints()
        local x, y = stored.x or 0, stored.y or 0
        -- 旧存档（0.13.22）把 UI 单位的 GetLeft/GetTop 又除了一次 effectiveScale，
        -- 存下的是放大 1/scale 倍的错值 —— 直接还原会把框甩到屏幕右缘（作者 2026-12-06 判例）。
        -- 这里乘回当前 scale 做一次性迁移（scale 没变过就能精确还原拖放位置）；
        -- 标记落回存档，下次起直接用 UI 单位。新存档 unitsFixed=true，不进来；
        -- 0.13.22 之前的档没有 anchorFixed，存的是 GetPoint 原样单位，同样不进来。
        if stored.anchorFixed and not stored.unitsFixed then
            local s = tracker:GetEffectiveScale()
            if s and s > 0 then
                x, y = x * s, y * s
            end
            stored.unitsFixed = true
        end
        tracker:SetPoint(pn, UIParent, pn, x, y)
    else
        ApplyDefaultPosition()
    end
end

local function TitleColor(questID, complete, failed)
    if failed then return RED end
    if complete then return GREEN end
    local ok, qLevel = pcall(C_QuestLog.GetQuestDifficultyLevel, questID)
    local pLevel = (UnitLevel and UnitLevel("player")) or 0
    if not ok or not qLevel or pLevel <= 0 then
        local r, g, b = Color:GetEdge()
        return { r = r, g = g, b = b }
    end
    local d = qLevel - pLevel
    if d >= 5 then return RED end
    if d >= 3 then return ORANGE end
    if d >= -2 then return YELLOW end
    return GREY
end

--- How many wrapped lines a font string currently occupies.
local function RowsOf(fs)
    local h = fs:GetHeight()
    if not h or h <= 0 then return 1 end
    return math.max(1, math.ceil(h / LINE_H - 0.2))
end

local function AcquireFont(pool)
    local fs = table.remove(pool)
    if not fs then
        fs = Widget:Font(content or tracker, 12, "pixel", "neutral", "LEFT", nil, Media.outlineFlags)
        fs:SetWordWrap(true)
        fs:SetNonSpaceWrap(true)   -- CJK has no spaces: must wrap mid-"word"
    end
    fs:SetParent(content or tracker)
    fs:SetWidth(TEXT_W)
    fs:SetMaxLines(BIG)
    fs:Show()
    return fs
end

local function ReleaseFont(pool, fs)
    fs:Hide()
    pool[#pool + 1] = fs
end

--- 任务的区域名（只读公共 API，读不出返回 nil）。每次 Render 内按 questID 缓存。
local function QuestZone(questID)
    local cached = zoneCache[questID]
    if cached ~= nil then return cached or nil end
    local mapID
    local TQ = _G.C_TaskQuest
    if TQ and TQ.GetQuestZoneID then
        local ok, z = pcall(TQ.GetQuestZoneID, questID)
        if ok and type(z) == "number" and z > 0 then mapID = z end
    end
    if not mapID and C_QuestLog.GetNextWaypoint then
        local ok, m = pcall(C_QuestLog.GetNextWaypoint, questID)
        if ok and type(m) == "number" and m > 0 then mapID = m end
    end
    local name
    if mapID then
        local CM = _G.C_Map
        if CM and CM.GetMapInfo then
            local ok, info = pcall(CM.GetMapInfo, mapID)
            if ok and info and type(info.name) == "string" and info.name ~= "" then
                name = info.name
            end
        end
    end
    zoneCache[questID] = name or false
    return name
end

local function AcquireHeader()
    local fs = table.remove(headerPool)
    if not fs then
        fs = Widget:Font(content or tracker, 12, "pixel", "edge", "LEFT", nil, Media.outlineFlags)
        fs:SetWordWrap(false)
        fs:SetMaxLines(1)
    end
    fs:SetParent(content or tracker)
    fs:SetWidth(TEXT_W)
    fs:Show()
    return fs
end

--- Z 钮的字色 = 分组状态：亮（主题 edge）= 按区域，暗灰 = 日志序。
local function PaintZoneState()
    if not zoneGlyph then return end
    local on = not not (ns:DB().questTracker or {}).groupByZone
    if on then
        local r, g, b = Color:GetEdge()
        zoneGlyph:SetTextColor(r, g, b, 1)
    else
        zoneGlyph:SetTextColor(0.55, 0.55, 0.55, 1)
    end
end

local function ToggleFold(questID)
    local db = ns:DB()
    db.questTracker = db.questTracker or {}
    local exp = db.questTracker.expanded
    if not exp then
        exp = {}
        db.questTracker.expanded = exp
    end
    exp[questID] = not exp[questID] or nil
    Render(false)
end

local function AcquireFold(questID, expanded)
    local btn = table.remove(foldPool)
    if not btn then
        btn = CreateFrame("Button", nil, content or tracker)
        btn:SetSize(13, 13)
        Widget:Theme(btn, { thickness = 1, bgAlpha = 0.7 })
        btn.glyph = Widget:Font(btn, 12, "pixel", "edge", "CENTER", nil, Media.outlineFlags)
        btn.glyph:SetPoint("CENTER", btn, "CENTER", 0, 0)
        Widget:Highlight(btn, 0.9)
    end
    btn:SetParent(content or tracker)
    btn:SetScript("OnClick", function() ToggleFold(questID) end)
    btn.glyph:SetText(expanded and "-" or "+")
    btn:Show()
    return btn
end

QueueRender = function()
    if renderPending then return end
    renderPending = true
    C_Timer.After(0, function()
        renderPending = false
        pcall(Render, true)
    end)
end

Render = function(settle)
    if not tracker then return end

    -- 每次刷新都顺手核对一眼暴雪的追踪框（它可能刚被换成新对象 / 又被显示）。
    if SuppressBlizzard then SuppressBlizzard() end

    for _, e in ipairs(entries) do
        ReleaseFont(titlePool, e.title)
        for _, fs in ipairs(e.objs) do ReleaseFont(objPool, fs) end
        if e.fold then e.fold:Hide() foldPool[#foldPool + 1] = e.fold end
    end
    entries = {}
    for i = 1, #headers do ReleaseFont(headerPool, headers[i]) end
    headers = {}
    wipe(zoneCache)

    -- watched quests, in log order (headers never carry a watch)
    local list = {}
    local okNum, num = pcall(C_QuestLog.GetNumQuestLogEntries)
    if okNum and num then
        for i = 1, num do
            local ok, info = pcall(C_QuestLog.GetInfo, i)
            if ok and info and not info.isHeader and info.questID
                and C_QuestLog.GetQuestWatchType(info.questID) ~= nil then
                list[#list + 1] = info
            end
        end
    end

    local qt = ns:DB().questTracker
    local expDB = (qt and qt.expanded) or {}
    local y = -HEADER_H

    -- 区域分组：只重排视图，不动观看列表。桶序 = 日志序首次出现，"其他"垫底。
    local renderList = list
    if qt and qt.groupByZone then
        local buckets, order = {}, {}
        for i = 1, #list do
            local info = list[i]
            local z = QuestZone(info.questID) or "其他"
            if not buckets[z] then buckets[z] = {}; order[#order + 1] = z end
            buckets[z][#buckets[z] + 1] = info
        end
        -- "其他"挪到最后（解析不出区域的任务不该插在有名区域中间）。
        local otherAt
        for zi = 1, #order do
            if order[zi] == "其他" then otherAt = zi; break end
        end
        if otherAt and otherAt < #order then
            table.remove(order, otherAt)
            order[#order + 1] = "其他"
        end
        renderList = {}
        for zi = 1, #order do
            local z = order[zi]
            renderList[#renderList + 1] = { zoneHeader = z }
            for qi = 1, #buckets[z] do renderList[#renderList + 1] = buckets[z][qi] end
        end
    end

    for i = 1, #renderList do
        local info = renderList[i]
        if info.zoneHeader then
            local fs = AcquireHeader()
            fs:SetText(info.zoneHeader)
            fs:ClearAllPoints()
            fs:SetPoint("TOPLEFT", content, "TOPLEFT", PAD, y - 4)
            headers[#headers + 1] = fs
            y = y - 4 - LINE_H - 2
        else
        local questID = info.questID

        local okC, complete = pcall(C_QuestLog.IsComplete, questID)
        complete = okC and complete or false
        local okF, failed = pcall(C_QuestLog.IsFailed, questID)
        failed = okF and failed or false

        -- The manual types GetQuestObjectives' return only as a table; field names read defensively.
        local texts = {}
        local okOb, objectives = pcall(C_QuestLog.GetQuestObjectives, questID)
        if okOb and objectives then
            for j = 1, #objectives do
                local o = objectives[j] or {}
                local text = o.text or ""
                if text ~= "" then
                    local have = o.numFulfilled or o.have or 0
                    local need = o.numRequired or o.needed or 0
                    local done = o.isFinished or (need > 0 and have >= need) or false
                    if need > 1 and not done then
                        text = text .. " (" .. tostring(have) .. "/" .. tostring(need) .. ")"
                    end
                    texts[#texts + 1] = { text = text, done = done }
                end
            end
        end

        local entry = { questID = questID, objs = {} }
        entries[#entries + 1] = entry

        entry.title = AcquireFont(titlePool)
        entry.title:SetText(info.title or ("#" .. tostring(questID)))
        local tc = TitleColor(questID, complete, failed)
        entry.title:SetTextColor(tc.r, tc.g, tc.b, 1)

        for j = 1, #texts do
            local fs = AcquireFont(objPool)
            fs:SetText(texts[j].text)
            if texts[j].done or complete then
                fs:SetTextColor(GREEN.r, GREEN.g, GREEN.b, 1)
            else
                -- 对比度增强：中灰在中深色背景上看不清，改用亮灰（不受主题 neutral 约束）
                fs:SetTextColor(0.82, 0.80, 0.76, 1)
            end
            entry.objs[#entry.objs + 1] = fs
        end

        local fullRows = RowsOf(entry.title)
        for j = 1, #entry.objs do
            fullRows = fullRows + RowsOf(entry.objs[j])
        end

        local expanded = not not expDB[questID]
        local showFold = fullRows > MAX_LINES
        local clamped = (not expanded) and showFold
        if showFold then
            entry.title:SetWidth(TEXT_W - FOLD_W)  -- the fold takes the corner
        end

        local titleTop = y
        local budget = clamped and MAX_LINES or BIG
        local function place(fs)
            local r = RowsOf(fs)
            if budget <= 0 then
                fs:Hide()                    -- beyond the fold: hide, don't cut
                return 0
            end
            if r > budget then               -- cuts mid-string at the budget
                fs:SetMaxLines(budget)
                r = budget
                budget = 0
            else
                fs:SetMaxLines(BIG)
                budget = budget - r
            end
            fs:ClearAllPoints()
            fs:SetPoint("TOPLEFT", content, "TOPLEFT", PAD, y)
            fs:Show()
            return r
        end

        y = y - place(entry.title) * LINE_H
        for j = 1, #entry.objs do
            y = y - place(entry.objs[j]) * LINE_H - LINE_GAP
        end

        if showFold then
            local btn = AcquireFold(questID, expanded)
            btn:ClearAllPoints()
            btn:SetPoint("TOPRIGHT", content, "TOPRIGHT", -PAD, titleTop)
            entry.fold = btn
        end

        y = y - ENTRY_GAP
        end
    end

    -- content 是 ScrollChild，高度 = 全部追踪内容 + 标题栏占位
    local contentH = math.max(HEADER_H + PAD, -y + PAD)
    content:SetHeight(contentH)

    -- tracker 外壳高度：最小化时只留标题栏，否则 min(内容总高, 屏幕一半 - buff 容器)
    local screenH = (_G.UIParent and _G.UIParent.GetHeight and _G.UIParent:GetHeight()) or 1080
    local maxH = screenH / 2 - AURA_TOP
    local trackH
    if minimized then
        trackH = minH
        scrollFrame:Hide()
    else
        trackH = math.min(contentH, maxH)
        -- 正文在 scrollFrame 里：**永远显示 scrollFrame**，只在需要滚动时才显示滚动条。
        -- （旧版在"内容装得下、不需要滚动"时 Hide 了 scrollFrame —— 等于把整块正文藏掉，
        --   标题和按钮是 tracker 的直接子件所以还在，正文却整片看不见。）
        scrollFrame:Show()
        if contentH > trackH then
            local range = math.max(0, contentH - trackH)
            scrollBar:SetMinMaxValues(0, range)
            scrollBar:SetValueStep(LINE_H)
            scrollBar:Show()
            if scrollBar.ScrollUpButton then scrollBar.ScrollUpButton:Show() end
            if scrollBar.ScrollDownButton then scrollBar.ScrollDownButton:Show() end
        elseif scrollBar then
            scrollBar:Hide()
        end
    end
    tracker:SetHeight(trackH)

    if #entries == 0 then
        tracker:Hide()
    elseif enabled then
        tracker:Show()
    end

    -- Wrapped height is only trustworthy once the layout catches up, so one deferred
    -- re-render follows a measuring pass; the settle pass never queues another.
    if not settle then QueueRender() end
end

--- 把暴雪的追踪框"静音"：走全仓唯一的一份 Widget:Mute（alpha 0 + 整棵子树关鼠标，绝不 Hide）。
---
--- 三条实机教训留在这里，免得再踩：
---   1. 它在 **LoD 包**（Blizzard_ObjectiveTracker）里，登录瞬间 `_G.ObjectiveTrackerFrame`
---      还不存在；只在 Skin() 里试一次就永远藏不住（症状：自绘的和默认的同时挂着）。
---   2. LoD 包加载时会把它**换成一个新对象** —— 我们藏过的那块已经不是屏幕上那块，
---      所以"藏一次 + ShowWatch"不够（新对象没被登记过）：下面各时机 + 1 秒兜底都要补一刀。
---   3. **Hide() 会和暴雪打架**：它一有任务更新就自己 Show 回来，我们 1 秒补一刀，
---      屏幕上就是"一闪一闪、时而可见"。alpha 0 不会触发它的 Show 逻辑（框一直"显示着"）。
--- 点击件埋在深层的任务块按钮池里（实机探针 2026-10-25：根 mouse=false 但深层 ~17 个无名
--- Button 各带鼠标），所以 depth 要放到整棵树；新池化的按钮由下一次调用补关。
--- 战斗里一概不动手（Widget:Mute 的默认）：追踪器的子按钮可能带 secure 属性，对它
--- EnableMouse 在战斗里 = ADDON_ACTION_BLOCKED（实机 ×29 一次一阵）。
--- 被挡住时靠谁补：开着 → 1 秒 ticker；关掉 → ticker 不再跑，所以 M:SetEnabled 走
--- ns:AfterCombat，用返回的 false 把它留在队列里，下一次脱战重试（否则玩家在战斗里
--- 关掉模块，暴雪那块会一直 alpha 0 地"隐形"挂着）。
-- @return 是否已处于目标状态（压好了 / 本来就干净）；被战斗挡住或框还没到 → false，
--         调用方（M:SetEnabled 走 ns:AfterCombat）据此在下一次脱战重试。
local detachedHintShown = false
function SuppressBlizzard()
    local bt = _G.ObjectiveTrackerFrame
    if not bt then return false end
    if not enabled then
        if not Widget:IsMuted(bt) then return true end
        local ok = Widget:Unmute(bt, { depth = math.huge })
        -- 墓碑档（见下）卸掉的事件无法枚举恢复：还回显示后原生追踪框不再收 QUEST_* 事件，
        -- 提示一次 /reload（模块开关很少来回切，比一直跑暴雪追踪器的整条事件链划算）。
        if ok and not detachedHintShown then
            detachedHintShown = true
            ns:Print("任务追踪：已还原暴雪原生追踪框（事件已摘除，/reload 后恢复完整原生刷新）。")
        end
        return ok
    end
    -- 墓碑档：ObjectiveTrackerFrame 每有任务更新就 Show 一次（被重新拉起的典型），
    -- 只压 alpha 要 1 秒一轮补压；detach = true 挂到隐藏父帧 + 摘事件，Show() 也弹不出来，
    -- 同时停掉暴雪追踪器自己的 QUEST_* 事件处理。LoD 换新对象时上面的 ADDON_LOADED /
    -- PLAYER_ENTERING_WORLD / 1 秒 ticker 都会对新对象再调一次（ReassertMute 负责幂等补校父帧）。
    return Widget:ReassertMute(bt, { depth = math.huge, detach = true })
end

--- 1 秒一次的低频兜底：上面那些时机都没赶上（或者框被谁重新显示）时补一刀。
local tickerSubId
local function EnsureTicker()
    if tickerSubId then return end
    tickerSubId = Scheduler:Every(1000, function()
        if enabled then SuppressBlizzard() end
    end, "任务栏:刷新")
end

function M:Skin()
    if tracker then return true end
    if not Widget or not C_QuestLog then return false end

    tracker = Widget:CreateFrame("MonetUIQuestTracker", UIParent, WIDTH, HEADER_H + PAD)
    -- 直角版（square-blp）：不带 round，走 SetBackdrop 的直角边框。
    Widget:Theme(tracker, { thickness = 1, bgAlpha = 0.92 })
    tracker:SetMovable(true)
    tracker:SetClampedToScreen(true)

    -- Minimize / Restore glyph button.  Clicking it flips minimized state and triggers a re-render.
    -- 必须先创建，handle 会锚在它左边（handle 不覆盖它的点击区）。
    local toggleBtn = CreateFrame("Button", nil, tracker)
    toggleBtn:SetSize(13, 13)
    Widget:Theme(toggleBtn, { thickness = 1, bgAlpha = 0.7 })
    toggleBtn:SetPoint("TOPRIGHT", tracker, "TOPRIGHT", -PAD, -3)
    -- 两个小按钮"安静"一点：平时半透明、移上去才亮 —— 头上那两个 chrome 不该抢过任务文字。
    local function QuietButton(btn)
        btn:SetAlpha(0.55)
        Widget:HoverWatch(btn, function(self) self:SetAlpha(1) end,
                               function(self) self:SetAlpha(0.55) end)
    end
    QuietButton(toggleBtn)
    local toggleGlyph = Widget:Font(toggleBtn, 12, "pixel", "edge", "CENTER", nil, Media.outlineFlags)
    toggleGlyph:SetPoint("CENTER", toggleBtn, "CENTER", 0, 0)
    Widget:Highlight(toggleBtn, 0.9)

    -- 折叠 / 展开的三角是**画出来的**（顶点偏移，不需要材质文件）：不占新区域、不改锚点。
    -- 折叠时朝下（点它往下展开），展开时朝上。客户端没有 SetVertexOffset 时才退回文字
    -- （1.60 有，见 docs/api）。
    local toggleArrow = Widget:Icon(toggleBtn, 9, "ARTWORK")
    toggleArrow:SetPoint("CENTER", toggleBtn, "CENTER", 0, 0)
    local canDraw = type(toggleArrow.SetVertexOffset) == "function"
    local function PaintToggle()
        if canDraw then
            Widget:Shape(toggleArrow, minimized and "down" or "up", { color = "edge", span = 0.9 })
            toggleGlyph:SetText("")
        else
            toggleGlyph:SetText(minimized and "+" or "-")
        end
    end
    EventBus:Register("MONETUI_THEME_CHANGED", PaintToggle)   -- 换主题重画（顶点色吃的是主题色）

    toggleBtn:SetScript("OnClick", function()
        local sv = ns:DB(); sv.questTracker = sv.questTracker or {}
        local db = sv.questTracker
        minimized = not minimized
        db.minimized = minimized or nil
        PaintToggle()
        QueueRender()
    end)
    -- 从 DB 恢复 minimized 状态
    local qtDB = ns:DB().questTracker or {}
    minimized = not not qtDB.minimized
    PaintToggle()

    -- 区域分组开关（Z）：字亮 = 按区域分组，字暗 = 日志序。只重排视图，不动观看列表。
    local zoneBtn = CreateFrame("Button", nil, tracker)
    zoneBtn:SetSize(13, 13)
    Widget:Theme(zoneBtn, { thickness = 1, bgAlpha = 0.7 })
    zoneBtn:SetPoint("RIGHT", toggleBtn, "LEFT", -4, 0)
    zoneGlyph = Widget:Font(zoneBtn, 12, "pixel", "edge", "CENTER", nil, Media.outlineFlags)
    zoneGlyph:SetPoint("CENTER", zoneBtn, "CENTER", 0, 0)
    zoneGlyph:SetText("Z")
    Widget:Highlight(zoneBtn, 0.9)
    QuietButton(zoneBtn)
    zoneBtn:SetScript("OnClick", function()
        local sv = ns:DB(); sv.questTracker = sv.questTracker or {}
        sv.questTracker.groupByZone = not sv.questTracker.groupByZone or nil
        PaintZoneState()
        QueueRender()
    end)
    EventBus:Register("MONETUI_THEME_CHANGED", PaintZoneState)
    PaintZoneState()

    -- Lock glyph: clicking toggles movable / locked.  Locked = SetMovable(false), handle 不响应拖动。
    -- 和 zoneBtn 同高度左对齐。
    local lockBtn = CreateFrame("Button", nil, tracker)
    lockBtn:SetSize(13, 13)
    Widget:Theme(lockBtn, { thickness = 1, bgAlpha = 0.7 })
    lockBtn:SetPoint("RIGHT", zoneBtn, "LEFT", -4, 0)
    local lockGlyph = Widget:Font(lockBtn, 12, "pixel", "edge", "CENTER", nil, Media.outlineFlags)
    lockGlyph:SetPoint("CENTER", lockBtn, "CENTER", 0, 0)
    Widget:Highlight(lockBtn, 0.9)
    QuietButton(lockBtn)

    -- The header row doubles as the drag handle.  End anchor is lockBtn.LEFT so handle
    -- never covers the two glyph buttons on the right.
    local handle = CreateFrame("Button", nil, tracker)
    handle:SetPoint("TOPLEFT", tracker, "TOPLEFT", 0, 0)
    handle:SetPoint("TOPRIGHT", lockBtn, "LEFT", -4, 0)
    handle:SetHeight(HEADER_H)
    handle:RegisterForDrag("LeftButton")
    -- 锁定时必须先判 locked：本客户端对不可移动的框调 StartMoving 会**抛错**
    -- （"Frame is not movable"，2026-11-22 实机），不是静默拒绝。注释见 ApplyLock。
    handle:SetScript("OnDragStart", function()
        if not not (ns:DB().questTracker or {}).locked then return end
        tracker:StartMoving()
    end)
    handle:SetScript("OnDragStop", SavePosition)

    local headText = Widget:Font(tracker, 12, "pixel", "edge", "LEFT", nil, Media.outlineFlags)
    ns.Skin:TextTier(headText, "section") -- section 档（12/edge）：追踪框头 = 分区头，走统一入口
    headText:SetPoint("TOPLEFT", tracker, "TOPLEFT", PAD, -3)
    headText:SetText("任务追踪")

    local function ApplyLock()
        if not tracker then return end
        local locked = not not (ns:DB().questTracker or {}).locked
        -- 本客户端没有 UnregisterForDrag —— SetMovable(false) 后 StartMoving 被拒就够了，
        -- 不需要从 handle 上卸 drag 注册。
        tracker:SetMovable(not locked)
        lockGlyph:SetText(locked and "L" or "U")
    end

    lockBtn:SetScript("OnClick", function()
        local sv = ns:DB(); sv.questTracker = sv.questTracker or {}
        local db = sv.questTracker
        db.locked = not db.locked or nil
        ApplyLock()
    end)
    ApplyLock()

    -- ScrollFrame 占满标题栏下方的内容区。
    scrollFrame = CreateFrame("ScrollFrame", nil, tracker, "UIPanelScrollFrameTemplate")
    scrollFrame:SetPoint("TOPLEFT", tracker, "TOPLEFT", 0, -HEADER_H)
    scrollFrame:SetPoint("BOTTOMRIGHT", tracker, "BOTTOMRIGHT", -20, 0)
    scrollBar = scrollFrame.ScrollBar
    -- 右侧滚动条样式（ns.Skin:ScrollBar 只 Strip + 换 chevron）
    ns.Skin:ScrollBar(scrollBar)

    -- content 是 ScrollChild，所有字体和 foldBtn 的父元素都挂它。
    content = CreateFrame("Frame", nil, scrollFrame)
    content:SetSize(WIDTH - PAD * 2, HEADER_H + PAD)
    scrollFrame:SetScrollChild(content)

    -- measure the pixel font's real line pitch (the wrap math needs it)
    local probe = Widget:Font(content, 12, "pixel", "neutral", "LEFT", nil, Media.outlineFlags)
    probe:SetText("字")
    local h = probe:GetHeight()
    if h and h > 0 then LINE_H = h end
    probe:Hide()

    SuppressBlizzard()
    RestorePosition()
    Render(false)
    return true
end

function M:Initialize()
    -- 第一次 Skin 失败（追踪框还没出生 / C_QuestLog 没就绪）时，靠下面的 PLAYER_ENTERING_WORLD 补；
    -- 以前这里另外注册了一条同事件的回调，等于同一事件挂两次（review 2026-10-29）。
    self:Skin()

    EventBus:Register("QUEST_LOG_UPDATE", QueueRender)
    EventBus:Register("QUEST_WATCH_UPDATE", QueueRender)
    EventBus:Register("QUEST_ACCEPTED", QueueRender)
    -- 旧版只挂了上面三个事件：目标打勾（CRITERIA）、任务数据变化、完成/移除、watch 列表变动
    -- 都等不到下一次 QUEST_LOG_UPDATE，所以看起来"更新不及时"。补齐这些：
    EventBus:Register("QUEST_LOG_CRITERIA_UPDATE", QueueRender)   -- 单个目标进度变化（打勾/计数）
    EventBus:Register("QUEST_WATCH_LIST_CHANGED", QueueRender)    -- 追踪列表增删
    EventBus:Register("QUEST_REMOVED", QueueRender)               -- 任务移除（放弃/删除）
    EventBus:Register("QUEST_FINISHED", QueueRender)              -- 任务完成（可交）
    EventBus:Register("QUEST_TURNED_IN", QueueRender)             -- 任务已交
    EventBus:Register("SCENARIO_UPDATE", QueueRender)             -- 场景目标变化
    EventBus:RegisterUnit("UNIT_QUEST_LOG_CHANGED", "player", QueueRender)

    -- 暴雪的追踪框会晚到、还会被换成新对象（见 SuppressBlizzard 的注释），这几个时机都补一次。
    -- 这里也负责"首次 Skin 没建出来"的补建（Skin 幂等：tracker 已存在就直接返回 true）。
    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        M:Skin()
        SuppressBlizzard()
        QueueRender()
    end)
    EventBus:Register("ZONE_CHANGED_NEW_AREA", function() SuppressBlizzard() end)
    -- 小地图开关会改变默认锚（panel）的可用性：没被玩家拖过就重贴一次，
    -- 别停在隐藏面板的位置；存档里有拖拽位置则一律不碰。
    EventBus:Register("MONETUI_MODULE_STATE_CHANGED", function(_, name)
        if name ~= "Minimap" or not tracker or not enabled then return end
        local stored = ns:DB().questTracker
        if stored and stored.point then return end
        ApplyDefaultPosition()
    end)
    EventBus:Register("ADDON_LOADED", function(_, name)
        if name == "Blizzard_ObjectiveTracker" then SuppressBlizzard() end
    end)
    EnsureTicker()
end

function M:SetEnabled(value)
    enabled = value and true or false

    -- 两个方向都由它处理：开着就压住暴雪那套，关掉就把 alpha / 原样还回去。
    -- 战斗里做不了，交给脱战队列（见 SuppressBlizzard 的注释）。
    ns:AfterCombat("questTrackerSuppressBlizzard", SuppressBlizzard)

    if tracker then
        if enabled then QueueRender() else tracker:Hide() end
    end
end

-- ---------------------------------------------------------------- 自查（`/mui questtracker [zone [on|off]]`）

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    local arg = string.lower((rest or ""):match("^%s*%S+%s+(%S*)") or "")
    if sub == "zone" then
        local db = ns:DB(); db.questTracker = db.questTracker or {}
        local v
        if arg == "on" or arg == "1" then v = true
        elseif arg == "off" or arg == "0" then v = false
        else v = not db.questTracker.groupByZone end
        db.questTracker.groupByZone = v or nil
        PaintZoneState()
        QueueRender()
        ns:Print("任务追踪：区域分组 = " .. (v and "开" or "关") .. "。")
        return true
    elseif sub ~= "" and sub ~= "probe" and sub ~= "diag" then
        return false
    end

    local qt = ns:DB().questTracker or {}
    local okNum, num = pcall(C_QuestLog.GetNumQuestLogEntries)
    local watched = 0
    if okNum and num then
        for i = 1, num do
            local ok, info = pcall(C_QuestLog.GetInfo, i)
            if ok and info and not info.isHeader and info.questID
                and C_QuestLog.GetQuestWatchType(info.questID) ~= nil then
                watched = watched + 1
            end
        end
    end
    ns:Print("任务追踪：观看=" .. watched .. " | 区域分组=" .. (qt.groupByZone and "开" or "关")
        .. " | 最小化=" .. (minimized and "是" or "否"))
    ns:Print("区域 API：C_TaskQuest.GetQuestZoneID="
        .. ((_G.C_TaskQuest and _G.C_TaskQuest.GetQuestZoneID) and "存在" or "不存在")
        .. " | C_QuestLog.GetNextWaypoint=" .. (C_QuestLog.GetNextWaypoint and "存在" or "不存在")
        .. " | C_Map.GetMapInfo=" .. ((_G.C_Map and _G.C_Map.GetMapInfo) and "存在" or "不存在"))
    ns:Print("  ⇒ 头部 Z 钮或 /mui questtracker zone 切换分组；区域读不出的任务归\"其他\"。")
    return true
end

ns:Register("QuestTracker", M)
