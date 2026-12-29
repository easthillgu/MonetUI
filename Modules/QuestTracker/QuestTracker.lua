-- Modules/QuestTracker/QuestTracker.lua
-- A self-drawn quest tracker: Blizzard's ObjectiveTrackerFrame is suppressed and a
-- Monet window lists watched quests in our fonts and colours. Data comes from the
-- public C_QuestLog API only (the clamp/fold UI cannot overlay Blizzard's internals).
-- 区域分组（db.questTracker.groupByZone，头部 Z 钮 / `/mui questtracker zone`）：
-- 只改"视图"的排法，从不编辑观看列表（Ellesmere Forever tracker 同款哲学）。
-- 区域解析链：C_TaskQuest.GetQuestZoneID → C_QuestLog.GetNextWaypoint → C_Map.GetMapInfo，
-- 都读不出归"其他"。分组顺序 = 日志序首次出现（保留日志排名），区内仍按日志序。
--
-- 2026-12-22（对照 EllesmereUIQuestTracker 最新版重做渲染层）：
--   * 一次刷新拆成两个 pass：数据 pass 读日志 + 写字，settle pass **只重排不改文本**。
--     旧版 settle 也整段重读日志、重写字，等于每次事件付两遍全价（EUI 只渲染一次、行池复用）。
--   * 文本 → 行数缓存（rowCache）：settle 量过的行数存下来，文本没变的 pass 直接命中，
--     布局一次到位，**不再排 settle**。目标进度变化只新增一条文本，代价是一次布局。
--   * 事件风暴合并窗口（RENDER_MIN_MS）：战利品/目标连刷时不再每帧重排一遍。
--   * 区域折叠（点击区域标题）：收起一支时连目标都不读，只保留计数 —— 大任务量时的主收益。
--   * 已完成任务沉底（db.questTracker.doneLast，默认开；`/mui questtracker done on|off`）。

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
local PAD       = 9
local TEXT_W    = WIDTH - PAD * 2
local INDENT    = 8        -- 目标条目缩进：和任务标题拉开层级，扫读更快
local HEADER_H  = 22
local LINE_GAP  = 3
local TITLE_GAP = 3        -- 标题与第一条目标之间多留 3px
local ENTRY_GAP = 10
local HEADER_RULE_GAP = 6  -- 区域标题下的 1px 线 + 它与下一条任务之间的留白
local FOLD_W    = 18       -- 折叠指示按钮的占位（同时给整行点击区留位置）
local MAX_LINES = 4        -- 超过 4 行才折叠：默认展示更多目标，减少反复点开
local BIG       = 999      -- "unlimited" for SetMaxLines (0's meaning varies)

-- 正文色固定为暖白 / 标题金 / 完成绿 / 失败红；不再按任务难度把标题染成橙灰等低对比色。
local TITLE_COLOR = { r = 0.88, g = 0.81, b = 0.61 }   -- 接近 Andromeda 的标题金 #D8C588，但略提亮
local OBJ_COLOR   = { r = 0.93, g = 0.91, b = 0.86 }   -- 暖白正文：深色半透明底上保证对比度
local GREEN       = { r = 0.25, g = 0.90, b = 0.43 }
local RED         = { r = 0.95, g = 0.38, b = 0.32 }
local PROGRESS_START = { r = 1.000, g = 0.647, b = 0.008 }   -- Andromeda progressColors.start

--- 进度色：0% 橙 → 100% 绿（线性插值，完成时正好收在 GREEN）。
local function ProgressRGB(progress)
    local t = tonumber(progress) or 0
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return PROGRESS_START.r + (GREEN.r - PROGRESS_START.r) * t,
           PROGRESS_START.g + (GREEN.g - PROGRESS_START.g) * t,
           PROGRESS_START.b + (GREEN.b - PROGRESS_START.b) * t
end

--- `|cAARRGGBB` 色码：进度数字与同一 FontString 里的正文用两种颜色，只能靠富文本转义。
--- 统一走 Math:TextColorCode（1.60 的 GenerateTextColorCode 返回裸十六进制，需补 `|c`）。
local function HexColor(r, g, b)
    return Math:TextColorCode(r, g, b)
end

local enabled = true       -- Core only calls SetEnabled on runtime toggles
local tracker, scrollFrame, content, scrollBar
local zoneGlyph            -- 区域分组开关钮的字（PaintZoneState 用）
local LINE_H  = 12         -- measured line pitch of the pixel font
local minH = HEADER_H + PAD   -- 最小化后只剩标题栏
local minimized = false

local titlePool, objPool, foldPool, headerPool, hitPool = {}, {}, {}, {}, {}
local entries = {}         -- per-quest records for the current render pass
local headers = {}         -- 区域分组标题按钮（当前渲染 pass）
local display = {}         -- 本 pass 的显示顺序：{kind="h",btn=..} / {kind="q",entry=..}
local zoneCache = {}       -- questID -> 区域名（每次 Render 清空）
local rowCache, rowCacheSize = {}, 0   -- 文本 -> 换行行数（只收 settle pass 的实测值）
local renderPending, settlePending = false, false
local renderCount, settleCount = 0, 0
local lastRenderMs, lastSettleMs = 0, 0
local lastRenderAt = 0
local NEED_SETTLE = false  -- 本 pass 有没量过的文本 → 排一次延迟布局

local RENDER_MIN_MS = 80   -- 事件风暴合并窗口：距上一次数据 pass 不足这个值就推迟到窗口末尾
local ROWS_CACHE_MAX = 1200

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
    return TITLE_COLOR
end

local function ClearRowCache()
    rowCache, rowCacheSize = {}, 0
end

--- How many wrapped lines a font string currently occupies.
--- `measure = true` 只由 settle pass 传：SetText 当拍 `GetHeight()` 还是旧值，只有布局跑完之后
--- 读到的行数可信。实测值按文本存进 rowCache，之后文本没变的 pass 直接命中、一次布局到位。
--- 命中不了就记 NEED_SETTLE，让数据 pass 末尾再排一次纯布局。
local function RowsOf(fs, text, measure)
    -- 宽度也进缓存键：标题出现折叠按钮时会缩窄，同一文本在不同宽度下的行数不同。
    local width = TEXT_W
    if type(fs.GetWidth) == "function" then
        local okW, w = pcall(fs.GetWidth, fs)
        if okW and type(w) == "number" and w > 0 then width = w end
    end
    local cacheKey = text and (string.format("%.0f", width * 100) .. "\1" .. text) or nil
    if cacheKey then
        local cached = rowCache[cacheKey]
        if cached then return cached end
    end
    -- 量之前先放开裁剪：被 SetMaxLines(budget) 夹过的串高度只有 budget 行。
    if measure and type(fs.SetMaxLines) == "function" then fs:SetMaxLines(BIG) end
    local h = fs:GetHeight()
    local rows
    if not h or h <= 0 then
        rows = 1
    else
        rows = math.max(1, math.ceil(h / LINE_H - 0.2))
    end
    if measure and cacheKey then
        -- 高度读不出来（父框还藏着 / 还没布局）时不要缓存：缓存一个 1 行会把错值固化下来。
        if h and h > 0 then
            if rowCacheSize >= ROWS_CACHE_MAX then ClearRowCache() end
            rowCache[cacheKey] = rows
            rowCacheSize = rowCacheSize + 1
        end
    else
        NEED_SETTLE = true
    end
    return rows
end

local function AcquireFont(pool, width)
    local fs = table.remove(pool)
    if not fs then
        fs = Widget:Font(content or tracker, 12, "pixel", "neutral", "LEFT", nil, Media.outlineFlags)
        fs:SetWordWrap(true)
        fs:SetNonSpaceWrap(true)   -- CJK has no spaces: must wrap mid-"word"
    end
    fs:SetParent(content or tracker)
    fs:SetWidth(width or TEXT_W)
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

--- 区域标题也是按钮：点一下收起/展开这一支（db.questTracker.zoneFolded[区域名]）。
--- 收起的一支不读目标、不建字体，只留计数 —— 任务多的时候这是最省的一刀。
local function ToggleZone(name)
    if not name then return end
    local db = ns:DB()
    db.questTracker = db.questTracker or {}
    local zf = db.questTracker.zoneFolded
    if not zf then
        zf = {}
        db.questTracker.zoneFolded = zf
    end
    zf[name] = not zf[name] or nil
    Render(false)
end

--- 区域标题的行文字：`-` 展开 / `+` 收起 + 区域名；任务数拆到右对齐的计数串（Andromeda 分区头那种
--- 干净标题 + 底下一条发丝线，不把 "(3)" 挤在名字后面）。
local function HeaderLabel(name, folded)
    return (folded and "+ " or "- ") .. tostring(name)
end

local function AcquireHeader(name, count, folded)
    local btn = table.remove(headerPool)
    if not btn then
        btn = CreateFrame("Button", nil, content or tracker)
        btn:SetHeight(LINE_H + 4)
        btn.text = Widget:Font(btn, 12, "pixel", "edge", "LEFT", nil, Media.outlineFlags)
        btn.text:SetWordWrap(false)
        btn.text:SetMaxLines(1)
        btn.text:SetWidth(TEXT_W - 36)
        btn.text:SetPoint("LEFT", btn, "LEFT", 0, 0)
        btn.text:SetAlpha(0.9)
        btn.count = Widget:Font(btn, 12, "pixel", "edge", "RIGHT", nil, Media.outlineFlags)
        btn.count:SetWordWrap(false)
        btn.count:SetMaxLines(1)
        btn.count:SetPoint("RIGHT", btn, "RIGHT", 0, 0)
        -- Andromeda 的分区头下面有一条线；我们按本仓"点缀只有发丝线"的纪律画 1px（不用暴雪 atlas）。
        btn.rule = btn:CreateTexture(nil, "ARTWORK")
        btn.rule:SetColorTexture(1, 1, 1, 1)
        btn.rule:SetHeight(Media:SnapUnit(1))
        btn.rule:SetPoint("TOPLEFT", btn, "BOTTOMLEFT", 0, -2)
        btn.rule:SetPoint("TOPRIGHT", btn, "BOTTOMRIGHT", 0, -2)
        Widget:Highlight(btn, 0.9)
        Widget:HoverWatch(btn, function(self) self.text:SetAlpha(1) end,
                               function(self) self.text:SetAlpha(0.9) end)
    end
    btn:SetParent(content or tracker)
    btn:SetScript("OnClick", function() ToggleZone(name) end)
    btn.text:SetText(HeaderLabel(name, folded))
    btn.count:SetText("(" .. tostring(count) .. ")")
    local r, g, b = Color:GetEdge()
    btn.text:SetTextColor(r, g, b, 1)
    btn.count:SetTextColor(r, g, b, 0.55)
    btn.rule:SetVertexColor(r, g, b, 0.35)
    btn:Show()
    return btn
end

--- Z 钮的字色 = 分组状态：亮（主题 edge）= 按区域，暗灰 = 日志序。
local function PaintZoneState()
    if not zoneGlyph then return end
    local on = not not (ns:DB().questTracker or {}).groupByZone
    if on then
        local r, g, b = Color:GetEdge()
        zoneGlyph:SetTextColor(r, g, b, 1)
    else
        zoneGlyph:SetTextColor(0.72, 0.70, 0.66, 1)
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
        btn:SetSize(15, 15)
        pcall(btn.SetFrameLevel, btn, ((content or tracker):GetFrameLevel() or 1) + 3)
        Widget:Theme(btn, { thickness = 1, bgAlpha = 0.55 })
        btn.glyph = Widget:IconGlyph(btn, "expand", 9, "edge")
        btn.glyph:SetPoint("CENTER", btn, "CENTER", 0, 0)
        btn.glyph:SetAlpha(0.9)
    end
    btn:SetParent(content or tracker)
    btn:SetScript("OnClick", function() ToggleFold(questID) end)
    local glyph = expanded and "collapse" or "expand"
    local text = Media:GlyphText(glyph)
    if text then btn.glyph:SetText(text) end
    btn:Show()
    return btn
end

--- 整条任务标题的点击区：有折叠按钮时点标题任意位置都能展开/收起，
--- 不用再去戳右上角那颗 13px 的小按钮（不好用的主要来源之一）。
local function AcquireHit(questID)
    local btn = table.remove(hitPool)
    if not btn then
        btn = CreateFrame("Button", nil, content or tracker)
        pcall(btn.SetFrameLevel, btn, (((content or tracker):GetFrameLevel() or 1) + 2))
        btn.bg = btn:CreateTexture(nil, "BACKGROUND")
        btn.bg:SetColorTexture(1, 1, 1, 0.045)
        btn.bg:SetAllPoints(btn)
        btn.bg:Hide()
        btn:SetScript("OnEnter", function(self) self.bg:Show() end)
        btn:SetScript("OnLeave", function(self) self.bg:Hide() end)
    end
    btn:SetParent(content or tracker)
    btn:SetScript("OnClick", function() ToggleFold(questID) end)
    btn:Show()
    return btn
end

QueueRender = function()
    if renderPending then return end
    renderPending = true
    -- 事件风暴合并：距上一次数据 pass 不足 RENDER_MIN_MS 时，推到窗口末尾再跑。
    local wait = 0
    if lastRenderAt > 0 then
        local since = (GetTime() - lastRenderAt) * 1000
        if since >= 0 and since < RENDER_MIN_MS then wait = RENDER_MIN_MS / 1000 end
    end
    C_Timer.After(wait, function()
        if not renderPending then return end
        pcall(Render, false)
    end)
end

--- settle 只排一次，且是纯布局（不读日志、不改文本），代价只是数据 pass 的一小部分。
local function QueueSettle()
    if settlePending then return end
    settlePending = true
    C_Timer.After(0, function()
        settlePending = false
        pcall(Render, true)
    end)
end

--- 把 display 里的标题与任务行按顺序落点，返回收尾的 y（负值向下累计）。
--- measure = false（数据 pass）用 rowCache 里上次实测的行数；没命中就算近似，由 settle 补。
--- measure = true（settle）只读可信高度、把新文本的行数记进缓存，**不重读日志、不重写字**。
local function LayoutDisplay(measure)
    local y = -HEADER_H
    for i = 1, #display do
        local it = display[i]
        if it.kind == "h" then
            local btn = it.btn
            btn:ClearAllPoints()
            btn:SetPoint("TOPLEFT", content, "TOPLEFT", PAD, y - 4)
            btn:SetWidth(TEXT_W)
            y = y - 5 - LINE_H - HEADER_RULE_GAP
        else
            local e = it.entry
            -- 标题恒定留出右上角折叠位：折叠件出现/消失不会改变换行宽度，
            -- 行数缓存与两趟布局才对得上。
            local titleWidth = TEXT_W - FOLD_W
            e.title:SetWidth(titleWidth)
            local fullRows = RowsOf(e.title, e.titleText, measure)
            for j = 1, #e.objs do
                fullRows = fullRows + RowsOf(e.objs[j].fs, e.objs[j].text, measure)
            end

            local expanded = not not e.expanded
            local showFold = fullRows > MAX_LINES
            local clamped = (not expanded) and showFold

            -- settle pass / 重复布局会再走这里：先回收上一 pass 的点击区与折叠件，避免叠加。
            if e.hit then
                e.hit:Hide()
                hitPool[#hitPool + 1] = e.hit
                e.hit = nil
            end
            if e.fold then
                e.fold:Hide()
                foldPool[#foldPool + 1] = e.fold
                e.fold = nil
            end

            local titleTop = y
            local budget = clamped and MAX_LINES or BIG
            local function place(fs, text, x, width)
                fs:SetWidth(width)
                local r = RowsOf(fs, text, measure)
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
                fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)
                fs:Show()
                return r
            end

            local titleRows = place(e.title, e.titleText, PAD, titleWidth)
            y = y - titleRows * LINE_H - TITLE_GAP
            for j = 1, #e.objs do
                local o = e.objs[j]
                local r = place(o.fs, o.text, PAD + INDENT, TEXT_W - INDENT)
                y = y - r * LINE_H - LINE_GAP
            end

            if showFold then
                local btn = AcquireFold(e.questID, expanded)
                btn:ClearAllPoints()
                btn:SetPoint("TOPRIGHT", content, "TOPRIGHT", -PAD, titleTop)
                e.fold = btn
                local hit = AcquireHit(e.questID)
                hit:ClearAllPoints()
                hit:SetPoint("TOPLEFT", content, "TOPLEFT", PAD, titleTop)
                hit:SetPoint("TOPRIGHT", content, "TOPRIGHT", -PAD, titleTop)
                hit:SetHeight(math.max(LINE_H, titleRows * LINE_H) + TITLE_GAP)
                e.hit = hit
            end

            y = y - ENTRY_GAP
        end
    end
    return y
end

--- 外壳几何：content 高度、tracker 高度、滚动条。参数是 LayoutDisplay 的收尾 y。
local function ApplyGeometry(y)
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
        -- 滚动条不是每个客户端都会给（UIPanelScrollFrameTemplate 的实现不同）；
        -- 没有 ScrollBar 时只是不能拖，正文照常显示，绝不因此抛错。
        if contentH > trackH and scrollBar then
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

    -- 判据用 display 而不是 entries：区域全部收起时没有任务行，但标题还在屏幕上。
    if #display == 0 then
        tracker:Hide()
    elseif enabled then
        tracker:Show()
    end
end

--- 取当前观看列表：优先走 C_QuestLog 的 watch 索引（原生追踪器用的同一份数据，
--- 包含任务日志里没有独立条目的追踪项），再补上日志里标记为观看的条目。
--- 返回记录保留日志顺序；读不到 watch API 时自动退回旧日志遍历。
local function CollectWatched()
    local byID, logOrder, logIndex = {}, {}, {}
    local okNum, num = pcall(C_QuestLog.GetNumQuestLogEntries)
    if okNum and type(num) == "number" then
        for i = 1, num do
            local ok, info = pcall(C_QuestLog.GetInfo, i)
            if ok and info and not info.isHeader and info.questID then
                if not byID[info.questID] then
                    byID[info.questID] = info
                    logIndex[info.questID] = i
                    logOrder[#logOrder + 1] = info
                end
            end
        end
    end

    local function IsWatched(questID)
        local ok, watchType = pcall(C_QuestLog.GetQuestWatchType, questID)
        return ok and watchType ~= nil
    end

    local function TitleOf(questID)
        local info = byID[questID]
        if info and info.title and info.title ~= "" then return info.title end
        local okT, title = pcall(C_QuestLog.GetTitleForQuestID, questID)
        if okT and type(title) == "string" and title ~= "" then return title end
        local idx = logIndex[questID]
        if idx then
            local okG, logTitle = pcall(C_QuestLog.GetTitleForLogIndex, idx)
            if okG and type(logTitle) == "string" and logTitle ~= "" then return logTitle end
        end
        return "#" .. tostring(questID)
    end

    local list, used = {}, {}
    local okCount, watchCount = pcall(C_QuestLog.GetNumQuestWatches)
    if okCount and type(watchCount) == "number" and watchCount > 0
        and type(C_QuestLog.GetQuestIDForQuestWatchIndex) == "function" then
        for i = 1, watchCount do
            local okID, questID = pcall(C_QuestLog.GetQuestIDForQuestWatchIndex, i)
            if okID and type(questID) == "number" and questID > 0 and not used[questID] then
                used[questID] = true
                local info = byID[questID]
                if not info then
                    info = { questID = questID, title = TitleOf(questID), isHeader = false }
                    byID[questID] = info
                end
                list[#list + 1] = info
            end
        end
    end

    -- 补漏：有些追踪项不在 watch 索引里（或旧客户端没有上面两个 API），
    -- 按日志顺序补上，保证不会漏任务。
    for i = 1, #logOrder do
        local info = logOrder[i]
        if not used[info.questID] and IsWatched(info.questID) then
            used[info.questID] = true
            list[#list + 1] = info
        end
    end
    return list
end

--- 一条任务的目标读数（只读公共 API，字段名防御式取）。
local function ReadObjectives(questID)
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
                    -- Andromeda 的 ColorfulProgression：数字按进度从橙渐变到绿（文字本体仍是正文灰）。
                    local pr, pg, pb = ProgressRGB(have / need)
                    text = text .. " (" .. HexColor(pr, pg, pb)
                        .. tostring(have) .. "/" .. tostring(need) .. "|r)"
                end
                texts[#texts + 1] = { text = text, done = done }
            end
        end
    end
    return texts
end

--- 一条任务的记录 → 字体串。字体串只在数据 pass 建，settle pass 原样复用。
local function MakeEntry(rec)
    local entry = { questID = rec.questID, titleText = rec.title, expanded = rec.expanded, objs = {} }
    entries[#entries + 1] = entry

    entry.title = AcquireFont(titlePool, TEXT_W - FOLD_W)
    entry.title:SetText(rec.title)
    local tc = TitleColor(rec.questID, rec.complete, rec.failed)
    entry.title:SetTextColor(tc.r, tc.g, tc.b, 1)

    for j = 1, #rec.objs do
        local o = rec.objs[j]
        local fs = AcquireFont(objPool, TEXT_W - INDENT)
        fs:SetText(o.text)
        if o.done or rec.complete then
            fs:SetTextColor(GREEN.r, GREEN.g, GREEN.b, 1)
        else
            fs:SetTextColor(OBJ_COLOR.r, OBJ_COLOR.g, OBJ_COLOR.b, 1)
        end
        entry.objs[#entry.objs + 1] = { fs = fs, text = o.text }
    end
    return entry
end

Render = function(settle)
    if not tracker then return end

    -- 每次刷新都顺手核对一眼暴雪的追踪框（它可能刚被换成新对象 / 又被显示）。
    if SuppressBlizzard then SuppressBlizzard() end

    if settle then
        -- 纯布局 pass：文本、字体串、折叠件都在数据 pass 建好了，这里只按可信高度重排。
        local t0 = GetTime()
        settleCount = settleCount + 1
        NEED_SETTLE = false
        ApplyGeometry(LayoutDisplay(true))
        lastSettleMs = (GetTime() - t0) * 1000
        return
    end

    local t0 = GetTime()
    renderPending = false
    renderCount = renderCount + 1
    NEED_SETTLE = false
    lastRenderAt = t0

    for _, e in ipairs(entries) do
        ReleaseFont(titlePool, e.title)
        for _, o in ipairs(e.objs) do ReleaseFont(objPool, o.fs) end
        if e.fold then e.fold:Hide() foldPool[#foldPool + 1] = e.fold end
        if e.hit then e.hit:Hide() hitPool[#hitPool + 1] = e.hit end
    end
    entries = {}
    for i = 1, #headers do
        local b = headers[i]
        b:Hide()
        headerPool[#headerPool + 1] = b
    end
    headers = {}
    display = {}
    wipe(zoneCache)

    -- watched quests, in log / watch order (headers never carry a watch)
    local list = CollectWatched()

    local qt = ns:DB().questTracker
    local expDB = (qt and qt.expanded) or {}
    local zoneFolded = (qt and qt.zoneFolded) or {}
    local doneLast = not (qt and qt.doneLast == false)
    local groupByZone = not not (qt and qt.groupByZone)

    local function Rec(info, complete, failed, objs)
        return { questID = info.questID, title = info.title or ("#" .. tostring(info.questID)),
                 complete = complete, failed = failed, objs = objs,
                 expanded = expDB[info.questID] }
    end

    local function ReadQuest(info)
        local questID = info.questID
        local okC, complete = pcall(C_QuestLog.IsComplete, questID)
        local okF, failed = pcall(C_QuestLog.IsFailed, questID)
        return Rec(info, okC and complete or false, okF and failed or false, ReadObjectives(questID))
    end

    -- 模型 + 视图顺序一趟走完：区域收起的那一支**只计数**，不读目标也不建字体
    -- （大任务量时这是最省的一刀，EUI 的折叠区域也是这么省的）。
    -- doneLast 打开时桶内稳定分成"未完成 / 已完成"两段，日志序各自保留。
    if groupByZone then
        local buckets, order = {}, {}
        for i = 1, #list do
            local info = list[i]
            local z = QuestZone(info.questID) or "其他"
            local b = buckets[z]
            if not b then
                b = { zone = z, count = 0, inc = {}, done = {} }
                buckets[z] = b
                order[#order + 1] = b
            end
            b.count = b.count + 1
            if not zoneFolded[z] then
                local rec = ReadQuest(info)
                if doneLast and rec.complete then
                    b.done[#b.done + 1] = rec
                else
                    b.inc[#b.inc + 1] = rec
                end
            end
        end
        -- "其他"挪到最后（解析不出区域的任务不该插在有名区域中间）。
        for bi = 1, #order do
            if order[bi].zone == "其他" and bi < #order then
                local other = table.remove(order, bi)
                order[#order + 1] = other
                break
            end
        end
        for bi = 1, #order do
            local b = order[bi]
            local folded = zoneFolded[b.zone] and true or false
            local btn = AcquireHeader(b.zone, b.count, folded)
            headers[#headers + 1] = btn
            display[#display + 1] = { kind = "h", btn = btn }
            if not folded then
                for qi = 1, #b.inc do
                    display[#display + 1] = { kind = "q", entry = MakeEntry(b.inc[qi]) }
                end
                for qi = 1, #b.done do
                    display[#display + 1] = { kind = "q", entry = MakeEntry(b.done[qi]) }
                end
            end
        end
    else
        local inc, done = {}, {}
        for i = 1, #list do
            local rec = ReadQuest(list[i])
            if doneLast and rec.complete then
                done[#done + 1] = rec
            else
                inc[#inc + 1] = rec
            end
        end
        for i = 1, #inc do display[#display + 1] = { kind = "q", entry = MakeEntry(inc[i]) } end
        for i = 1, #done do display[#display + 1] = { kind = "q", entry = MakeEntry(done[i]) } end
    end

    ApplyGeometry(LayoutDisplay(false))

    -- 只有"有没量过的文本"才补一次纯布局：文本全命中 rowCache 时，这一次刷新就是最终结果。
    -- （旧版无条件 QueueRender 一次，等于每次事件都整段重读日志 + 重写文本。）
    if NEED_SETTLE then QueueSettle() end
    lastRenderMs = (GetTime() - t0) * 1000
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

    -- 头部小按钮：平时 75% 不抢任务文字，悬停变亮并弹提示；点击区统一 16×16。
    local function QuietButton(btn, tipFn)
        btn:SetAlpha(0.75)
        btn:SetScript("OnEnter", function(self)
            self:SetAlpha(1)
            local tip = _G.GameTooltip
            if not tip then return end
            local text = type(tipFn) == "function" and tipFn() or tipFn
            if not text then return end
            pcall(tip.SetOwner, tip, self, "ANCHOR_BOTTOM", 0, -4)
            pcall(tip.SetText, tip, text)
            pcall(tip.Show, tip)
        end)
        btn:SetScript("OnLeave", function(self)
            self:SetAlpha(0.75)
            local tip = _G.GameTooltip
            if tip then pcall(tip.Hide, tip) end
        end)
    end

    -- Minimize / Restore glyph button.  Clicking it flips minimized state and triggers a re-render.
    -- 必须先创建，handle 会锚在它左边（handle 不覆盖它的点击区）。
    local toggleBtn = CreateFrame("Button", nil, tracker)
    toggleBtn:SetSize(16, 16)
    Widget:Theme(toggleBtn, { thickness = 1, bgAlpha = 0.55 })
    toggleBtn:SetPoint("TOPRIGHT", tracker, "TOPRIGHT", -PAD, -3)
    local toggleGlyph = Widget:IconGlyph(toggleBtn, "chevron_down", 10, "edge")
    toggleGlyph:SetPoint("CENTER", toggleBtn, "CENTER", 0, 0)
    local function PaintToggle()
        local text = Media:GlyphText(minimized and "chevron_right" or "chevron_down")
        if text then toggleGlyph:SetText(text) end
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

    -- 区域分组开关（区）：字亮 = 按区域分组，字暗 = 日志序。只重排视图，不动观看列表。
    local zoneBtn = CreateFrame("Button", nil, tracker)
    zoneBtn:SetSize(16, 16)
    Widget:Theme(zoneBtn, { thickness = 1, bgAlpha = 0.55 })
    zoneBtn:SetPoint("RIGHT", toggleBtn, "LEFT", -4, 0)
    zoneGlyph = Widget:Font(zoneBtn, 12, "pixel", "edge", "CENTER", nil, Media.outlineFlags)
    zoneGlyph:SetPoint("CENTER", zoneBtn, "CENTER", 0, 0)
    zoneGlyph:SetText("区")
    zoneBtn:SetScript("OnClick", function()
        local sv = ns:DB(); sv.questTracker = sv.questTracker or {}
        sv.questTracker.groupByZone = not sv.questTracker.groupByZone or nil
        PaintZoneState()
        QueueRender()
    end)
    EventBus:Register("MONETUI_THEME_CHANGED", PaintZoneState)
    PaintZoneState()

    -- 换主题会换字体族：行数缓存是按旧字体的实测宽度量的，必须清空并整段重排。
    EventBus:Register("MONETUI_THEME_CHANGED", function()
        ClearRowCache()
        if tracker then Render(false) end
    end)

    -- Lock glyph: clicking toggles movable / locked.  Locked = SetMovable(false), handle 不响应拖动。
    -- 和 zoneBtn 同高度左对齐；用锁头图标替代难懂的 L/U 字母，并加悬停提示。
    local lockBtn = CreateFrame("Button", nil, tracker)
    lockBtn:SetSize(16, 16)
    Widget:Theme(lockBtn, { thickness = 1, bgAlpha = 0.55 })
    lockBtn:SetPoint("RIGHT", zoneBtn, "LEFT", -4, 0)
    local lockIcon = Widget:Icon(lockBtn, 9, "ARTWORK")
    lockIcon:SetPoint("CENTER", lockBtn, "CENTER", 0, 0)
    lockIcon:SetTexture(Media:Texture("monet_lock"))

    -- The header row doubles as the drag handle.  End anchor is lockBtn.LEFT so handle
    -- never covers the three glyph buttons on the right.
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
    headText:SetPoint("TOPLEFT", tracker, "TOPLEFT", PAD, -4)
    headText:SetText("任务追踪")

    local function ApplyLock()
        if not tracker then return end
        local locked = not not (ns:DB().questTracker or {}).locked
        -- 本客户端没有 UnregisterForDrag —— SetMovable(false) 后 StartMoving 被拒就够了，
        -- 不需要从 handle 上卸 drag 注册。
        tracker:SetMovable(not locked)
        local r, g, b = Color:GetEdge()
        lockIcon:SetVertexColor(r, g, b, locked and 0.95 or 0.40)
    end

    lockBtn:SetScript("OnClick", function()
        local sv = ns:DB(); sv.questTracker = sv.questTracker or {}
        local db = sv.questTracker
        db.locked = not db.locked or nil
        ApplyLock()
    end)
    ApplyLock()
    EventBus:Register("MONETUI_THEME_CHANGED", ApplyLock)

    QuietButton(toggleBtn, function() return minimized and "展开任务追踪" or "收起任务追踪" end)
    QuietButton(zoneBtn, function()
        local on = not not (ns:DB().questTracker or {}).groupByZone
        return "按区域分组：" .. (on and "开" or "关") .. "（点击切换）"
    end)
    QuietButton(lockBtn, function()
        local locked = not not (ns:DB().questTracker or {}).locked
        return locked and "已锁定：点击解锁后可拖动标题栏" or "已解锁：点击锁定位置"
    end)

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
    elseif sub == "done" then
        local db = ns:DB(); db.questTracker = db.questTracker or {}
        local v
        if arg == "on" or arg == "1" then v = true
        elseif arg == "off" or arg == "0" then v = false
        else v = db.questTracker.doneLast == false end
        db.questTracker.doneLast = v and nil or false   -- 默认开，关掉才落一个 false
        QueueRender()
        ns:Print("任务追踪：已完成任务沉底 = " .. (v and "开" or "关") .. "。")
        return true
    elseif sub ~= "" and sub ~= "probe" and sub ~= "diag" then
        return false
    end

    local qt = ns:DB().questTracker or {}
    local watched = #CollectWatched()
    ns:Print("任务追踪：观看=" .. watched .. " | 区域分组=" .. (qt.groupByZone and "开" or "关")
        .. " | 已完成沉底=" .. (qt.doneLast == false and "关" or "开")
        .. " | 最小化=" .. (minimized and "是" or "否"))
    local foldedCount = 0
    for _ in pairs(qt.zoneFolded or {}) do foldedCount = foldedCount + 1 end
    ns:Print(string.format("渲染：数据 pass %d 次（最近 %.1f ms）· settle %d 次（最近 %.1f ms）· 行数缓存 %d 条 · 收起区域 %d",
        renderCount, lastRenderMs, settleCount, lastSettleMs, rowCacheSize, foldedCount))
    ns:Print("区域 API：C_TaskQuest.GetQuestZoneID="
        .. ((_G.C_TaskQuest and _G.C_TaskQuest.GetQuestZoneID) and "存在" or "不存在")
        .. " | C_QuestLog.GetNextWaypoint=" .. (C_QuestLog.GetNextWaypoint and "存在" or "不存在")
        .. " | C_Map.GetMapInfo=" .. ((_G.C_Map and _G.C_Map.GetMapInfo) and "存在" or "不存在"))
    ns:Print("  ⇒ 头部 Z 钮或 /mui questtracker zone 切换分组；点区域标题收起/展开该区；")
    ns:Print("     /mui questtracker done on|off 切换已完成任务沉底。区域读不出的任务归\"其他\"。")
    return true
end

ns:Register("QuestTracker", M)
