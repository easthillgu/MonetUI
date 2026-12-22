-- Utils/Mover.lua
-- 位置服务：一个框注册一次，位置只从这里读写、只从这里吸附、只从这里锁。
-- 四件事：① 落点归一（拖完的位置换算成「最自然的一对锚点 + 偏移」）；② 网格 + 互相吸附，只在松手时算一次；③ 按组锁，战斗中不拦（锁本身不碰受保护框）；④ 依赖顺序：位置相对另一个已登记的框时，先摆父框再摆子框。
-- 各模块不再自己 SetMovable + StartMoving、各存各的位置格式 —— 否则「拖动后 /reload 偏移」「改 UI 缩放后错位」「没法统一锁」全都无解。

local ADDON_NAME, ns = ...

local Media = ns.Media
local Math = ns.Math
local Secrets = ns.Secrets

local Mover = {}
ns.Mover = Mover

--- 已登记的框：key -> entry = { key, frame, label, group, store(), default = {point,relativeTo,relativePoint,x,y} }
local entries = {}

local ANCHORS = { "TOPLEFT", "TOP", "TOPRIGHT", "LEFT", "CENTER", "RIGHT", "BOTTOMLEFT", "BOTTOM", "BOTTOMRIGHT" }

--- 锚点在矩形里的坐标（矩形 = left, bottom, width, height，单位统一是 UIParent 的单位）。
local function AnchorX(left, width, anchor)
    if anchor == "TOPLEFT" or anchor == "LEFT" or anchor == "BOTTOMLEFT" then return left end
    if anchor == "TOPRIGHT" or anchor == "RIGHT" or anchor == "BOTTOMRIGHT" then return left + width end
    return left + width / 2
end

local function AnchorY(bottom, height, anchor)
    if anchor == "TOPLEFT" or anchor == "TOP" or anchor == "TOPRIGHT" then return bottom + height end
    if anchor == "BOTTOMLEFT" or anchor == "BOTTOM" or anchor == "BOTTOMRIGHT" then return bottom end
    return bottom + height / 2
end

local function EffectiveScale(frame)
    if not frame or type(frame.GetEffectiveScale) ~= "function" then return 1 end
    local ok, raw = pcall(frame.GetEffectiveScale, frame)
    if not ok then return 1 end
    if not Secrets.CanRead(raw) then return nil end
    if raw == nil then return 1 end
    return Secrets.Number(raw)
end

--- 框的矩形，统一换算到 UIParent 的单位：GetRect 给的是「屏幕坐标 × 这个框的有效缩放」，被父框缩放过（动作条 0.93、团队框 0.8）时直接算吸附会差几个点。
local function Rect(frame)
    if frame == UIParent then
        local okW, rawW = pcall(UIParent.GetWidth, UIParent)
        local okH, rawH = pcall(UIParent.GetHeight, UIParent)
        if not okW or not okH then return nil end
        local width, height = Secrets.Number(rawW), Secrets.Number(rawH)
        if width == nil or height == nil then return nil end
        return 0, 0, width, height
    end
    if not frame or type(frame.GetRect) ~= "function" then return nil end
    local ok, left, bottom, width, height = pcall(frame.GetRect, frame)
    if not ok then return nil end
    left, bottom, width, height = Secrets.Number(left), Secrets.Number(bottom),
        Secrets.Number(width), Secrets.Number(height)
    if left == nil or bottom == nil or width == nil or height == nil then return nil end
    -- GetEffectiveScale 在受限环境下可能返回机密值：机密时不做除法与比较，直接把这一帧当作「读不到」，调用方用上一次的位置。
    local frameScale = EffectiveScale(frame)
    local parentScale = EffectiveScale(UIParent)
    if frameScale == nil or parentScale == nil or frameScale <= 0 or parentScale <= 0 then return nil end
    local scale = frameScale / parentScale
    if scale > 0 and scale ~= 1 then
        left, bottom, width, height = left / scale, bottom / scale, width / scale, height / scale
    end
    return left, bottom, width, height
end

--- 从"子框相对于父框的实际摆放"反推最自然的一对锚点：贴边放（左右 / 上下相邻）用贴边对（子框左边 ↔ 父框右边），父框改宽度时间距不跟着变。
-- 叠在一起时用同点对（左上 ↔ 左上），子框自己改大小不会跳。
local function ChoosePair(child, parent)
    local cl, cb, cw, ch = child[1], child[2], child[3], child[4]
    local pl, pb, pw, ph = parent[1], parent[2], parent[3], parent[4]

    local right = cl >= pl + pw
    local left  = pl >= cl + cw
    local above = cb >= pb + ph
    local below = pb >= cb + ch

    local candidates
    if right and above then
        candidates = { { "BOTTOMLEFT", "TOPRIGHT" }, { "LEFT", "RIGHT" }, { "BOTTOM", "TOP" } }
    elseif right and below then
        candidates = { { "TOPLEFT", "BOTTOMRIGHT" }, { "LEFT", "RIGHT" }, { "TOP", "BOTTOM" } }
    elseif left and above then
        candidates = { { "BOTTOMRIGHT", "TOPLEFT" }, { "RIGHT", "LEFT" }, { "BOTTOM", "TOP" } }
    elseif left and below then
        candidates = { { "TOPRIGHT", "BOTTOMLEFT" }, { "RIGHT", "LEFT" }, { "TOP", "BOTTOM" } }
    elseif right then
        candidates = { { "LEFT", "RIGHT" }, { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" } }
    elseif left then
        candidates = { { "RIGHT", "LEFT" }, { "TOPRIGHT", "TOPLEFT" }, { "BOTTOMRIGHT", "BOTTOMLEFT" } }
    elseif above then
        candidates = { { "BOTTOM", "TOP" }, { "BOTTOMLEFT", "TOPLEFT" }, { "BOTTOMRIGHT", "TOPRIGHT" } }
    elseif below then
        candidates = { { "TOP", "BOTTOM" }, { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }
    end

    local bestPoint, bestRelative, bestX, bestY
    local bestScore = math.huge

    if candidates then
        for i = 1, #candidates do
            local point, relativePoint = candidates[i][1], candidates[i][2]
            local x = AnchorX(cl, cw, point) - AnchorX(pl, pw, relativePoint)
            local y = AnchorY(cb, ch, point) - AnchorY(pb, ph, relativePoint)
            local score = math.abs(x) + math.abs(y)
            if score < bestScore then
                bestScore, bestPoint, bestRelative, bestX, bestY = score, point, relativePoint, x, y
            end
        end
        return bestPoint, bestRelative, bestX, bestY
    end

    for i = 1, #ANCHORS do
        local anchor = ANCHORS[i]
        local x = AnchorX(cl, cw, anchor) - AnchorX(pl, pw, anchor)
        local y = AnchorY(cb, ch, anchor) - AnchorY(pb, ph, anchor)
        local score = math.abs(x) + math.abs(y)
        if score < bestScore then
            bestScore, bestPoint, bestRelative, bestX, bestY = score, anchor, anchor, x, y
        end
    end
    return bestPoint, bestRelative, bestX, bestY
end

--- 在候选线里找离我们的边最近的一条，返回要把矩形平移多少（没有就返回 nil）。
local function SnapAxis(edges, candidates, range)
    local bestDelta, bestDistance
    for i = 1, #edges do
        for j = 1, #candidates do
            local delta = candidates[j] - edges[i]
            local distance = math.abs(delta)
            if distance <= range and (not bestDistance or distance < bestDistance) then
                bestDistance, bestDelta = distance, delta
            end
        end
    end
    return bestDelta
end

local function MoverConfig()
    local db = ns:DB()
    return db and db.mover or {}
end

--- 松手时把矩形吸到网格 / 别的框 / 屏幕边上。只算一次，拖动途中不跑。
local function SnapRect(rect, entry)
    local cfg = MoverConfig()
    local mult = Secrets.Number(Media:Mult())
    local left, bottom, width, height = Secrets.Number(rect[1]), Secrets.Number(rect[2]),
        Secrets.Number(rect[3]), Secrets.Number(rect[4])
    if mult == nil or left == nil or bottom == nil or width == nil or height == nil then return end
    rect[1], rect[2], rect[3], rect[4] = left, bottom, width, height

    -- 1) 网格：左上角落到整数格（格子大小按物理像素算，换分辨率格距不变）
    local grid = Secrets.Number(cfg.grid)
    if grid and grid > 0 then
        local step = grid * mult
        rect[1] = math.floor(rect[1] / step + 0.5) * step
        rect[2] = math.floor((rect[2] + rect[4]) / step + 0.5) * step - rect[4]
    end

    if cfg.snap == false then return end
    local rawRange = cfg.snapRange
    local range
    if Secrets.CanRead(rawRange) then
        if rawRange == nil or rawRange == false then range = 6 else range = Secrets.Number(rawRange) end
    end
    if range == nil then return end
    range = range * mult

    local xs, ys = {}, {}
    local okW, rawW = pcall(UIParent.GetWidth, UIParent)
    local okH, rawH = pcall(UIParent.GetHeight, UIParent)
    local uw, uh
    if okW and okH then uw, uh = Secrets.Number(rawW), Secrets.Number(rawH) end
    if uw and uh then
        xs[1], xs[2], xs[3] = 0, uw / 2, uw
        ys[1], ys[2], ys[3] = 0, uh / 2, uh
    end

    for key, other in pairs(entries) do
        -- 容器框自己永远可见（内容由安全头控制），所以登记时可以给一个 isVisible 回调。
        local visible = false
        if other.frame and type(other.frame.IsShown) == "function" then
            local ok, shown = pcall(other.frame.IsShown, other.frame)
            if ok and Secrets.CanRead(shown) then visible = Secrets.Bool(shown, false) end
        end
        if other.isVisible then
            local ok, shown = pcall(other.isVisible)
            visible = ok and Secrets.CanRead(shown) and Secrets.Bool(shown, false) or false
        end
        if key ~= entry.key and visible and other.group == entry.group then
            local ol, ob, ow, oh = Rect(other.frame)
            if ol then
                xs[#xs + 1], xs[#xs + 2], xs[#xs + 3] = ol, ol + ow / 2, ol + ow
                ys[#ys + 1], ys[#ys + 2], ys[#ys + 3] = ob, ob + oh / 2, ob + oh
            end
        end
    end

    local left, bottom, width, height = rect[1], rect[2], rect[3], rect[4]
    local right, top = left + width, bottom + height

    local dx = SnapAxis({ left, left + width / 2, right }, xs, range)
    local dy = SnapAxis({ bottom, bottom + height / 2, top }, ys, range)

    if dx then rect[1] = left + dx end
    if dy then rect[2] = bottom + dy end
end

--- 解析一个 key 的父框。relativeTo 是 "UIParent" 或是另一个登记过的 key。
local function ParentOf(key)
    if not key or key == "UIParent" then return UIParent, "UIParent" end
    local other = entries[key]
    if other and other.frame then return other.frame, key end
    -- 允许锚到**别的模块建出来的具名全局框**（如 `MonetUIMinimapPanel`）：它不在登记表里但确实是真实 Frame，相对定位照样成立；
    -- 只在 key 指向真正的 Frame 时才认，避免把随便一个字符串当父框吞掉。
    if type(key) == "string" then
        local global = _G[key]
        if type(global) == "table" and type(global.SetPoint) == "function" then
            return global, key
        end
    end
    return UIParent, "UIParent"
end

--- 锚框「解析到了」≠「能用」：模块可能被关掉（SetShown(false)）或还没布局（GetRect 给不出有效矩形），
--- 锚在隐藏框上 SetPoint 不报错，但位置会算到屏幕外，表现成「框架凭空消失」。
--- **两类锚框分开判**：Mover 登记过的框（单位框）显隐由 visibility state driver 控制，**隐藏是常态**（没目标时 target 框就是 hidden），
--- 但布局过、GetRect 仍有效 ⇒ 这类只看矩形（一律要求 IsShown 会把 targettarget 误判成「锚不可用」→ 落点变成屏幕左边缘）；
--- 具名全局框（如 MonetUIMinimapPanel）模块关掉时是真不可用 ⇒ 仍要求 IsShown，团队框才会按 fallback 落回屏幕。
local function AnchorUsable(frame, parentKey)
    if frame == UIParent then return true end
    if not frame or type(frame.GetRect) ~= "function" or type(frame.IsShown) ~= "function" then
        return false
    end
    local okRect, left, bottom, width, height = pcall(frame.GetRect, frame)
    if not okRect then return false end
    left, bottom, width, height = Secrets.Number(left), Secrets.Number(bottom),
        Secrets.Number(width), Secrets.Number(height)
    if left == nil or bottom == nil or width == nil or height == nil
        or width <= 0 or height <= 0 then
        return false
    end
    if parentKey and entries[parentKey] then return true end
    local okShown, shown = pcall(frame.IsShown, frame)
    if not okShown or not Secrets.CanRead(shown) then return false end
    return Secrets.Bool(shown, false)
end

--- 摆完是否整体落在屏幕外。rect 给不出有效值时返回 false（隐藏框别乱挪）。
local function Offscreen(frame)
    if not frame or type(frame.GetRect) ~= "function" then return false end
    local ok, left, bottom, width, height = pcall(frame.GetRect, frame)
    if not ok then return false end
    left, bottom, width, height = Secrets.Number(left), Secrets.Number(bottom),
        Secrets.Number(width), Secrets.Number(height)
    if left == nil or bottom == nil or width == nil or height == nil then return false end
    local okW, rawW = pcall(UIParent.GetWidth, UIParent)
    local okH, rawH = pcall(UIParent.GetHeight, UIParent)
    if not okW or not okH then return false end
    local sw, sh = Secrets.Number(rawW), Secrets.Number(rawH)
    if sw == nil or sh == nil or sw <= 0 or sh <= 0 then return false end
    return left + width < 0 or left > sw or bottom + height < 0 or bottom > sh
end

local function Stored(entry)
    if not entry.store then return nil end
    local ok, value = pcall(entry.store)
    if ok then return value end
    return nil
end

--- 战斗中为真。优先问 Core 的 `ns:InCombat()`：本客户端先派发 PLAYER_REGEN_*、之后才翻 `InCombatLockdown()`，
--- 而 `ns:AfterCombat` 的排空就跑在那次派发里 —— 拿原始标志当门，排队中的挪框会把自己再排回队列（第一次脱战不生效）。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(_G.InCombatLockdown) == "function" and _G.InCombatLockdown()
end

local function InEditMode()
    local em = _G.EditModeManagerFrame
    if not em then return false end
    if type(em.IsShown) == "function" then
        local ok, shown = pcall(em.IsShown, em)
        if ok and Secrets.CanRead(shown) then return Secrets.Bool(shown, false) end
    end
    return false
end

local function ApplyOne(entry)
    local frame = entry.frame
    if not frame then return end

    -- 编辑模式正在接管系统布局时，任何外部 ClearAllPoints/SetPoint 都可能
    -- 与 EditModeManagerFrame 的同帧写入互相覆盖。等退出后由事件/下一次 Apply
    -- 重新落位；拖动入口仍可用，但不在编辑模式内提交几何。
    if InEditMode() then return end

    -- 挪受保护框（安全单位框 / 动作条）只能在脱战做：战斗中 SetPoint 会被拒，而且这记失败会算在 MonetUI 名下。
    local isProtected = frame.IsProtected and frame:IsProtected()
    if isProtected and InCombat() then
        if ns.AfterCombat then
            ns:AfterCombat("mover:" .. tostring(entry.key), function() ApplyOne(entry) end)
        end
        return
    end

    local stored = Stored(entry) or {}
    local default = entry.default or {}
    local point = stored.point or default.point or "CENTER"
    local relativePoint = stored.relativePoint or default.relativePoint or point
    local relativeTo = stored.relativeTo or default.relativeTo
    local parent, parentKey = ParentOf(relativeTo)
    local x = stored.x or default.x or 0
    local y = stored.y or default.y or 0

    -- fallback 触发有两种：① 名字压根没解析出来；② 解析到了具名框但那个框不可用（模块被关 / 还没布局）。
    -- **两种都必须把 parent 一起换回 UIParent** —— 只改 point/x/y 会把「绝对坐标」算到隐藏 / 无布局的相对框上，位置反而更离谱。
    local needFallback = (parent == UIParent and parentKey ~= (relativeTo or "UIParent"))
        or not AnchorUsable(parent, parentKey)
    if needFallback then
        local fb = default.fallback
        parent, parentKey = UIParent, "UIParent"
        if type(fb) == "table" then
            point = fb.point or point
            relativePoint = fb.relativePoint or point
            x = fb.x or x
            y = fb.y or y
        else
            relativePoint = point
            -- 没有 fallback 表时，「相对偏移」不能当绝对坐标留在屏幕边缘（LEFT 6,0 就这么跑到左边缘的）。
            -- 按原锚点方向落到一个屏幕内象限：框至少看得见、拖得回来，也不会压在正中间。
            local sw = (UIParent.GetWidth and UIParent:GetWidth()) or 0
            local sh = (UIParent.GetHeight and UIParent:GetHeight()) or 0
            if sw > 0 and sh > 0 then
                if type(x) ~= "number" then x = 0 end
                if type(y) ~= "number" then y = 0 end
                local qx = (string.find(point, "LEFT", 1, true) and -sw * 0.25)
                    or (string.find(point, "RIGHT", 1, true) and sw * 0.25) or 0
                local qy = (string.find(point, "TOP", 1, true) and sh * 0.25)
                    or (string.find(point, "BOTTOM", 1, true) and -sh * 0.25) or 0
                x = qx + math.max(-sw * 0.15, math.min(sw * 0.15, x))
                y = qy + math.max(-sh * 0.15, math.min(sh * 0.15, y))
                point, relativePoint = "CENTER", "CENTER"
            end
        end
    end

    frame:ClearAllPoints()
    frame:SetPoint(point, parent, relativePoint, x, y)

    -- 二次自愈：算完发现整框落在屏幕外（锚点矩形异常 / 旧坐标失效），有 fallback 就落回那组绝对坐标，没有就回屏幕中心 —— 别让框静默消失。
    -- 条件里必须含 needFallback：那条路径上 parent 已被换回 UIParent，只看 parent ~= UIParent 会整个漏掉。
    if needFallback or parent ~= UIParent then
        if Offscreen(frame) then
            local fb = default.fallback
            frame:ClearAllPoints()
            if type(fb) == "table" then
                frame:SetPoint(fb.point or "CENTER", UIParent,
                    fb.relativePoint or "CENTER", fb.x or 0, fb.y or 0)
            else
                frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
            end
        end
    end
end

local function ApplyTree(key, seen)
    local entry = entries[key]
    if not entry or seen[key] then return end
    seen[key] = true

    local stored = Stored(entry) or {}
    local parentKey = stored.relativeTo or (entry.default and entry.default.relativeTo)
    if parentKey and parentKey ~= "UIParent" and entries[parentKey] then
        ApplyTree(parentKey, seen)
    end
    ApplyOne(entry)
end

--- 摆好一个框（会先摆它相对的那个框）。
function Mover:Apply(key)
    if key then
        ApplyTree(key, {})
    else
        local seen = {}
        for k in pairs(entries) do ApplyTree(k, seen) end
    end
end

--- 摆好一个组（单位框架、动作条……位置互相独立的组）。
function Mover:ApplyGroup(group)
    local seen = {}
    for key, entry in pairs(entries) do
        if entry.group == group then ApplyTree(key, seen) end
    end
end

--- 记住一个框现在的位置（吸附之后），并摆好。
function Mover:Store(key)
    local entry = entries[key]
    local frame = entry and entry.frame
    if not frame then return end

    local left, bottom, width, height = Rect(frame)
    if not left then return end

    local rect = { left, bottom, width, height }
    SnapRect(rect, entry)

    local stored = Stored(entry)
    local parent, parentKey = ParentOf(stored and stored.relativeTo)
    local pl, pb, pw, ph = Rect(parent)
    if not pl then
        local ul, ub, uw, uh = Rect(UIParent)
        if not ul then return end
        pl, pb, pw, ph = ul, ub, uw, uh
    end

    local point, relativePoint, x, y = ChoosePair(rect, { pl, pb, pw, ph })
    x, y = Math:Round(x, 2), Math:Round(y, 2)

    if stored then
        stored.point = point
        stored.relativeTo = parentKey
        stored.relativePoint = relativePoint
        stored.x = x
        stored.y = y
    end

    frame:ClearAllPoints()
    frame:SetPoint(point, parent, relativePoint, x, y)
end

--- 回到默认位置（只清位置字段，不动同表里的宽度、颜色等设置）。
function Mover:Reset(key)
    local entry = entries[key]
    local stored = entry and Stored(entry)
    if stored then
        stored.point, stored.relativeTo, stored.relativePoint, stored.x, stored.y = nil
    end
    self:Apply(key)
end

-- ===========================================================================
-- 原位幽灵 + 撤销（P1#3：事务感。数据模型本来就有，这里只补交互层）
--
-- 口径：
--   · 幽灵只在**拖动期间**存在，画的是"拖之前那个位置"，让你看见挪了多少；松手即收。
--   · 拖动仍是即时提交（松手就 Store），但起手前会把旧值快照进 `entry.undo`，
--     `/mui undo` 就能把这一次退回原样 —— 不引入"未提交"这种需要额外状态的模式，
--     也就不可能出现"拖着拖着状态丢了、位置卡在中间"。
--   · 全部是我们自己的框（`MonetUIMoverGhost`，无敌、不吃鼠标、TOOLTIP 层），
--     不碰任何暴雪对象。
-- ===========================================================================

local ghost

local function Ghost()
    if ghost then return ghost end
    local frame = CreateFrame("Frame", "MonetUIMoverGhost", _G.UIParent)
    frame:SetFrameStrata("TOOLTIP")
    frame:EnableMouse(false)
    local r, g, b = ns.Color:GetBorder()
    frame.edges = {}
    for i = 1, 4 do
        local edge = frame:CreateTexture(nil, "ARTWORK")
        edge:SetColorTexture(r, g, b, 0.5)
        frame.edges[i] = edge
    end
    frame:Hide()
    ghost = frame
    return ghost
end

--- 在 `frame` 当前矩形处画一圈 1px 的框（宽度 / 高度都跟随，形状不是固定的）。
local function ShowGhostAt(frame)
    local left, bottom, width, height = Rect(frame)
    if not left then return end
    local ui = _G.UIParent
    local ul, ub = ui:GetLeft(), ui:GetBottom()
    if not ul or not ub then return end

    local g = Ghost()
    g:ClearAllPoints()
    g:SetPoint("BOTTOMLEFT", ui, "BOTTOMLEFT", left - ul, bottom - ub)
    g:SetSize(width, height)

    local e = g.edges
    e[1]:ClearAllPoints(); e[1]:SetPoint("BOTTOMLEFT", g, "BOTTOMLEFT", 0, 0)
    e[1]:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", 0, 0); e[1]:SetHeight(1)
    e[2]:ClearAllPoints(); e[2]:SetPoint("TOPLEFT", g, "TOPLEFT", 0, 0)
    e[2]:SetPoint("TOPRIGHT", g, "TOPRIGHT", 0, 0); e[2]:SetHeight(1)
    e[3]:ClearAllPoints(); e[3]:SetPoint("TOPLEFT", g, "TOPLEFT", 0, 0)
    e[3]:SetPoint("BOTTOMLEFT", g, "BOTTOMLEFT", 0, 0); e[3]:SetWidth(1)
    e[4]:ClearAllPoints(); e[4]:SetPoint("TOPRIGHT", g, "TOPRIGHT", 0, 0)
    e[4]:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", 0, 0); e[4]:SetWidth(1)
    g:Show()
end

local function HideGhost()
    if ghost then ghost:Hide() end
end

--- 起手快照：只抄 Store 会写的那五个字段（点 / 相对框 / 相对点 / x / y）。
local function SnapshotStored(entry)
    local stored = Stored(entry)
    if not stored then return {} end
    return {
        point = stored.point,
        relativeTo = stored.relativeTo,
        relativePoint = stored.relativePoint,
        x = stored.x,
        y = stored.y,
    }
end

--- 撤销一次拖动（或全部）。返回撤回了多少个框。
-- `/mui undo` = 撤所有有快照的；`/mui undo <key>` = 只撤那一块。
function Mover:Undo(key)
    local count = 0
    for name, entry in pairs(entries) do
        if (key == nil or key == name) and entry.undo then
            local stored = Stored(entry)
            if stored then
                stored.point = entry.undo.point
                stored.relativeTo = entry.undo.relativeTo
                stored.relativePoint = entry.undo.relativePoint
                stored.x = entry.undo.x
                stored.y = entry.undo.y
            end
            entry.undo = nil
            self:Apply(name)
            count = count + 1
        end
    end
    return count
end

--- 当前哪些框有可撤销的快照（诊断 / 帮助用）。
function Mover:Undoable()
    local list = {}
    for name, entry in pairs(entries) do
        if entry.undo then list[#list + 1] = name end
    end
    table.sort(list)
    return list
end

--- 这个组锁了没有。单组的锁优先，否则看全局。
function Mover:IsLocked(group)
    local cfg = MoverConfig()
    local locks = cfg.locks
    local value = locks and group and locks[group]
    if value == nil then value = cfg.locked end
    return value and true or false
end

function Mover:SetLocked(group, locked)
    local db = ns:DB()
    local cfg = db and db.mover
    if not cfg then return end
    cfg.locks = cfg.locks or {}
    if group == nil then
        cfg.locked = locked and true or false
    else
        cfg.locks[group] = locked and true or false
    end
    -- 锁回去的那一刻把「正在拖」的记账作废：这一趟不该再落到 Store 里写位置；框本身不动（不碰受保护框）。
    if locked then
        for _, entry in pairs(entries) do
            if group == nil or entry.group == group then entry.moving = false end
        end
    end
end

--- 拖动：受保护的框战斗里不能动，直接不响应（锁本身不碰框，所以解锁随时有效）。
--- 默认锁上后 OnDragStart 被锁门拦掉，但框仍注册着拖拽，客户端偶尔也会派发一次 OnDragStop（按下 → 挪一点 → 松手，StartMoving 从没调过）；
--- 无条件 Store 就会 **锁着还能把位置写回存档**。用 entry.moving 记「这次真的 StartMoving 过」，没开始的松手只清状态，不写位置、不重贴组。
local function InstallDrag(entry)
    local frame = entry.frame
    if not frame or type(frame.SetMovable) ~= "function" then return end

    entry.moving = false
    frame:SetMovable(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")

    frame:SetScript("OnDragStart", function(self)
        entry.moving = false
        if Mover:IsLocked(entry.group) then return end
        if InEditMode() then return end
        if self.IsProtected and self:IsProtected() and InCombat() then
            return
        end
        -- 事务感：起手先把旧位置抄一份，再画"原位幽灵"（松手即收，/mui undo 可退回）。
        entry.undo = SnapshotStored(entry)
        ShowGhostAt(self)
        self:StartMoving()
        entry.moving = true
        -- 和别人的编辑模式浮层互相让路（LibEditMode 的约定，装了才触发）
        if type(EventRegistry) == "table" and type(EventRegistry.TriggerEvent) == "function" then
            pcall(EventRegistry.TriggerEvent, "EditModeExternal.hideDialog")
        end
    end)

    frame:SetScript("OnDragStop", function(self)
        local moved = entry.moving
        entry.moving = false
        HideGhost()
        -- 不管有没有真的拖过都收尾，免得框留在 moving 状态；但下面两步只有真拖过才做。
        self:StopMovingOrSizing()
        if not moved then
            entry.undo = nil          -- 没真拖过：快照作废，别让 /mui undo 撤一个没发生的动作
            return
        end
        Mover:Store(entry.key)
        Mover:ApplyGroup(entry.group)
    end)
end

--- 把一个框交给位置服务。opts.group = 锁的分组（"unitframes" / "actionbars" / "minimap"……）。
-- opts.default = { point, relativeTo, relativePoint, x, y }，没有存过位置时用；opts.store = 返回存位置的那张表（一般就是 SavedVariables 里的子表）。
function Mover:Register(frame, key, opts)
    if not frame or not key then return end
    opts = opts or {}

    local entry = entries[key]
    if not entry then
        entry = { key = key }
        entries[key] = entry
    end

    entry.frame = frame
    entry.label = opts.label or key
    entry.group = opts.group or "general"
    entry.store = opts.store
    entry.default = opts.default
    entry.isVisible = opts.isVisible

    InstallDrag(entry)
    self:Apply(key)
    return entry
end

function Mover:Unregister(key)
    local entry = entries[key]
    if not entry then return end
    entries[key] = nil
end

--- 读一个框登记的 entry（诊断用）。
function Mover:Get(key)
    return entries[key]
end

-- 编辑模式完成布局切换后再应用一次插件自己的位置。只监听布局完成事件，
-- 不把我们的写入插进 EditModeManagerFrame 的内部更新调用链。
if ns.EventBus and type(ns.EventBus.Register) == "function" then
    ns.EventBus:Register("EDIT_MODE_LAYOUTS_UPDATED", function()
        if _G.C_Timer and type(_G.C_Timer.After) == "function" then
            _G.C_Timer.After(0, function() Mover:Apply() end)
        else
            Mover:Apply()
        end
    end)
end
