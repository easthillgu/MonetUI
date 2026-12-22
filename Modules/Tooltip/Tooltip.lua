-- Modules/Tooltip/Tooltip.lua
-- 鼠标提示：位置 + 内容增强（精简自 Andromeda 的 modules/tooltip）。
--
-- 位置三种（设置键 anchor）：cursor 跟随光标、贴边翻到另一侧再夹回屏幕；
-- minimap 右下角对齐小地图面板右上角（顶出屏幕就钉在屏幕顶沿）；off 用暴雪自己的锚点。
-- 偏移按物理像素算（Media:Mult），不随 UI 缩放浮动。
--
-- **锚点所有权**：暴雪每次 SetOwner / Show 都会重写 GameTooltip 锚点，而我们记的
-- cursorKey / mmKey 只是"上次的输入"。输入没变时不能跳过写入 —— 摆位前回读 GetPoint，
-- 不是我们那一份就强制重贴（AnchorIntact / SetAnchor）。面板临时隐藏也不退回跟随光标
-- （光标常停在小地图图标上，跟回去就是"提示框盖住小地图"）。
--
-- 内容三样：单位「目标: 谁」一行、Alt 显示 ID、（可选）正文归一染色。
-- 前两行画在**我们自己的小框**里（挂提示框下沿），不用 tooltip:AddLine —— 本客户端提示框
-- 是数据行驱动的，追加行会被下一次重填抹掉。
--
-- 触发用暴雪自己的 `TooltipDataProcessor.AddTooltipPostCall`（FrameXML 层，不在 C_* 快照里；
-- 快照缺席 ≠ 客户端没有），内容不再晚一帧。它不是钩子：不碰任何方法槽。
-- 表或 AllTypes 拿不到时退回 250ms 兜底扫描（`/mui tooltip diagnose` 看状态）。
-- 幂等：内容签名变了才重补；Alt 起落走 MODIFIER_STATE_CHANGED（按需注册）。

local ADDON_NAME, ns = ...

local Secrets = ns.Secrets
local Color   = ns.Color
local Media   = ns.Media
local Mark    = function(o, k, v) return ns:Mark(o, k, v) end
local Marked  = function(o, k) return ns:Marked(o, k) end
local Math    = ns.Math

local M = { name = "Tooltip" }
ns.Tooltip = M

--- 光标与提示框之间让开的距离（物理像素）。
local OFFSET = 14
--- 提示框与小地图面板之间让开的距离（物理像素）。
local MM_GAP = 8
--- 翻边阈值（UI 单位）：**只和光标位置有关**，不看提示框宽高 —— 宽高会随内容变化，
--- 按"放不放得下"翻边会让鼠标停在临界位置时左右横跳。
local EDGE_W = 420
local EDGE_H = 320
--- 内容兜底扫描间隔（ms）：即时那一路是暴雪的 post-call，轮询只兜「表拿不到」与
--- 「没有重填事件的状态漂移」两种。
local CONTENT_INTERVAL_MS = 250

local mode, enrich, idsByAlt, neutralText   -- 设置缓存（每帧要读，别去翻 DB）：mode = cursor / minimap / off
local colorUnits                            -- 单位 / 标签行语义配色（Andromeda 口径），模块开就开
local hideInCombat                 -- 战斗中禁用全部提示（默认 true）；每帧 PlaceTick 读缓存
local cursorKey, mmKey
--- 我们上一次写给提示框的锚点（point / rel / relPoint / x / y）。去重键记的是"输入"，
--- 这份记的是"写出去的结果"：别人把锚点改回去时，只有它能发现（见文件头）。
local lastAnchor
local lastPanel, lastGood         -- 上次用的面板对象 / 最后一次有效的面板几何（临时读不出时钉住用）
local anchorReclaims, panelFallbacks = 0, 0   -- 诊断账本：锚点被外部改写次数 / 真退回跟随次数
local fallbackCounted = false         -- 退回跟随按"次"记，不是按帧记
local placeJob, contentJob         -- Utils/Scheduler 订阅号（本仓不再自建 OnUpdate 帧）
local wasShown, modDown            -- 提示框显隐上升沿 / Alt 当前状态
local modFrame                     -- MODIFIER_STATE_CHANGED 事件帧（按 idsByAlt 按需建/摘）
local processorState = "uninstalled"   -- uninstalled / missing / no-alltypes / registered / rejected:<err>

--- 每次暴雪填完数据给我们的载荷：`{ type =, id =, guid = }`（`data.type` 是 `Enum.TooltipDataType` 的值）。
--- 按提示框对象记（弱键：暴雪的提示框是池化的，我们不写字段、也不留引用）。
local lastPayload = setmetatable({}, { __mode = "k" })

--- type → kind 的账本（`/mui tooltip diagnose` 读的就是它）：
--- 枚举名写错、或本客户端的 type 值对不上，症状都是"ID 行安静地不出现"，
--- 所以每个见过的 type 都记一笔命中数，让"没命中"看得见。
local typeLedger = {}
local typeLedgerN = 0

--- 摆位**没做成**的原因账本：`原因 → 次数` + 最后一次的现场描述。
--- 为什么要有：实机报障「副本里队友的提示停在小地图那一带」时，`/mui tooltip which`
--- 需要人正好在场，而 `diagnose` 只说"锚点是我们写的" —— 真正要回答的是
--- 「这一拍为什么没写」，它只在这条路径里知道。记在 diag 落盘里，玩一趟回来就能读。
local skipLedger, lastSkip = {}, nil

--- 最近开过 / 被毙掉的提示 owner（环形 8 条）：报障"提示出现在 XX 位置"时，
--- 要回答的是"这个提示是谁开的"。自动记账，不必人正好在悬停的那一刻 —— 复现一次就够。
--- **必须声明在这里**（`PersistDiag` 之前）：Lua 5.1 里后置的 local 会让前面的函数体
--- 把名字解析成全局 nil（AGENTS 记过的坑）。
local ownerLog = {}

local function Skipped(reason)
    skipLedger[reason] = (skipLedger[reason] or 0) + 1
    lastSkip = reason
end

--- 自检账本的落盘节拍（ms）。值不大不小：太密是白写盘，太疏会漏掉"刚发生就 /reload"。
local DIAG_INTERVAL_MS = 15000
local diagJob, diagSig

--- 把"为什么没摆位 / 摆到哪"写进 `MonetUIDB.tooltipAuto`（SavedVariables 随 /reload 落盘）。
--- 只在内容变化时写：正常游戏不会每 15 秒改一次账本。
local function PersistDiag()
    local ok, db = pcall(function() return ns:DB() end)
    if not ok or type(db) ~= "table" then return end
    local skips, sig = {}, {}
    for reason, count in pairs(skipLedger) do
        skips[#skips + 1] = reason .. " ×" .. count
        sig[#sig + 1] = reason .. count
    end
    table.sort(skips)
    table.sort(sig)
    local owners = {}
    for i = 1, #ownerLog do owners[i] = ownerLog[i] end
    local signature = table.concat(sig, "|") .. "|" .. tostring(mode) .. "|"
        .. tostring(lastSkip) .. "|" .. tostring(anchorReclaims) .. "|" .. tostring(panelFallbacks)
        .. "|" .. tostring(placeJob ~= nil) .. "|" .. tostring(lastAnchor and lastAnchor.point)
        .. "|" .. table.concat(owners, "‖")
    if signature == diagSig then return end
    diagSig = signature
    db.tooltipAuto = {
        when          = (_G.date and _G.date("%Y-%m-%d %H:%M:%S")) or nil,
        mode          = mode,
        lastSkip      = lastSkip,
        skips         = skips,
        anchorReclaims = anchorReclaims,
        panelFallbacks = panelFallbacks,
        placeJob      = placeJob ~= nil,
        lastAnchor    = lastAnchor and (tostring(lastAnchor.point) .. "→" .. tostring(lastAnchor.relPoint)
            .. (" %.0f,%.0f"):format(lastAnchor.x, lastAnchor.y)) or nil,
        owners        = owners,
    }
end

-- ============================================================================
-- 设置（键：anchor / enrich / idsByAlt / neutralText，面板与 /mui 都走这里）
-- ============================================================================

function M:Settings()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.tooltip) ~= "table" then db.tooltip = {} end
    return db.tooltip
end

function M:GetSetting(key)
    local value = self:Settings()[key]
    if value == nil then value = (ns.DEFAULTS.tooltip or {})[key] end
    return value
end

--- 位置模式。老存档只有 follow（布尔）：true = 跟随鼠标，false = 暴雪默认。
local function ResolveMode(self)
    local db = self:Settings()
    local value = db.anchor
    if value == nil then
        if db.follow ~= nil then
            value = db.follow and "cursor" or "off"
        else
            value = (ns.DEFAULTS.tooltip or {}).anchor or "cursor"
        end
    end
    if value ~= "cursor" and value ~= "minimap" and value ~= "off" then value = "cursor" end
    return value
end

M.ResolveMode = ResolveMode

-- ============================================================================
-- 位置
-- ============================================================================

--- 摆位统一走这里：写锚点，同时记下"这一份是我们写的"。
--- 回读校验就靠这份记账判断别人有没有把锚点改回去。
local function SetAnchor(tip, point, rel, relPoint, x, y)
    tip:ClearAllPoints()
    tip:SetPoint(point, rel, relPoint, x, y)
    lastAnchor = { point = point, rel = rel, relPoint = relPoint, x = x, y = y }
end

--- 提示框现在挂在哪，还是我们上次写的那一份吗？
--- 读不出（受限 / 机密 / GetPoint 抛错）一律当"不是"，宁可多写一次布局，也不要把
--- 别人写的锚点当成自己的留在屏幕上。`GetNumPoints` 也查：追加的第二个锚点会拉伸
--- 提示框，而我们写入的永远是单点。
local function AnchorIntact(tip)
    if not lastAnchor or type(tip.GetPoint) ~= "function" then return false end
    local ok, p, r, rp, x, y = pcall(tip.GetPoint, tip, 1)
    if not ok then return false end
    if Secrets.IsSecret(p) or Secrets.IsSecret(r) or Secrets.IsSecret(rp)
       or Secrets.IsSecret(x) or Secrets.IsSecret(y) then return false end
    if p ~= lastAnchor.point or rp ~= lastAnchor.relPoint or r ~= lastAnchor.rel then return false end
    local nx, ny = Secrets.Number(x), Secrets.Number(y)
    if not nx or not ny then return false end
    if math.abs(nx - lastAnchor.x) > 0.01 or math.abs(ny - lastAnchor.y) > 0.01 then return false end
    if type(tip.GetNumPoints) == "function" then
        local okN, n = pcall(tip.GetNumPoints, tip)
        local count = okN and Secrets.Number(n) or nil
        -- 读不出（受限）就当这一项查不了，别每帧都判失配、反复重贴。
        if count and count ~= 1 then return false end
    end
    return true
end

--- 小地图面板的几何。**不看 IsShown**：隐藏的框几何照样有效；判的是几何本身
--- （读得出、不是机密、落在屏幕内）。拿 IsShown 当门槛会让提示框退回光标、盖住小地图。
local function MinimapPanelGeometry(panel)
    if not panel or type(panel.GetRight) ~= "function" or type(panel.GetTop) ~= "function" then
        return nil
    end
    local okR, right = pcall(panel.GetRight, panel)
    local okT, top = pcall(panel.GetTop, panel)
    if not okR or not okT then return nil end
    local r, t = Secrets.Number(right), Secrets.Number(top)
    if not r or not t or r <= 0 or t <= 0 then return nil end
    local ui = _G.UIParent
    local uiW, uiH
    if ui then
        local okW, w = pcall(ui.GetWidth, ui)
        local okH, h = pcall(ui.GetHeight, ui)
        uiW = okW and Secrets.Number(w) or nil
        uiH = okH and Secrets.Number(h) or nil
    end
    if uiW and uiW > 0 and r > uiW + 1 then return nil end
    if uiH and uiH > 0 and t > uiH + 1 then return nil end
    return r, t, uiH
end

--- 把提示框摆到光标旁：默认右下；光标进入右侧/下侧边缘带就翻到另一边；最后再夹回屏幕内。
--- **所有判断只看光标位置**（不看提示框宽高），所以内容变化不会让它在两侧之间横跳。
---
--- 每个数都过 `Secrets.Number`、每次读都 pcall：副本 / 战斗里 `GetCursorPosition`、
--- `GetEffectiveScale`、`GetWidth` 的这一路都可能给机密值（1.60 的机密是"按值"的，
--- 同一个 API 在场外给普通数字、在副本里给机密数字）。**机密值做一次算术就抛**，
--- 抛在这一帧里等于"摆位整段没跑"，而提示框已经由暴雪摆在了按钮右边 ——
--- 实机症状就是"副本里队友的提示停在右侧/小地图那一带"。读不出就退化成"不翻边、不夹取"，
--- 位置仍然跟着光标走，不整段放弃。
local function PlaceCursor(tip)
    local ui = _G.UIParent
    if not ui then Skipped("没有 UIParent"); return end
    local rawX, rawY = _G.GetCursorPosition()
    local x, y = Secrets.Number(rawX), Secrets.Number(rawY)
    if not x or not y then
        -- 光标读不出（机密 / 返回非数）：退一步贴 owner 的右边，总比留在暴雪给的
        -- 默认锚点（本 UI 里正好在小地图那一带）强。owner 是我们自己的框 / 暴雪按钮，
        -- 几何比光标更容易读到；两边都读不出就真没得摆。
        local okO, owner = pcall(tip.GetOwner, tip)
        if okO and owner and type(owner.GetRight) == "function" and type(owner.GetTop) == "function" then
            local okR, rr = pcall(owner.GetRight, owner)
            local okT, tt = pcall(owner.GetTop, owner)
            local r, t = okR and Secrets.Number(rr) or nil, okT and Secrets.Number(tt) or nil
            if r and t then
                SetAnchor(tip, "BOTTOMLEFT", ui, "BOTTOMLEFT", r + OFFSET * (Media:Mult() or 1), t - 1)
                return
            end
        end
        Skipped("光标读不出，owner 也给不了几何")
        return
    end
    local okScale, rawScale = pcall(ui.GetEffectiveScale, ui)
    local scale = okScale and Secrets.Number(rawScale) or nil
    if not scale or scale <= 0 then Skipped("缩放读不出"); return end

    local okW, rawW = pcall(tip.GetWidth, tip)
    local okH, rawH = pcall(tip.GetHeight, tip)
    local w = (okW and Secrets.Number(rawW)) or 0
    local h = (okH and Secrets.Number(rawH)) or 0
    -- 战斗中提示框宽高可能是机密值（内容源自战斗数据）：机密时按 0 处理，
    -- 只跟随光标、跳过宽度偏移与屏幕夹取，避免对机密值做算术/比较。
    if Secrets.IsSecret(w) then w = 0 end
    if Secrets.IsSecret(h) then h = 0 end
    local cx, cy = x / scale, y / scale
    local okUW, rawUW = pcall(ui.GetWidth, ui)
    local okUH, rawUH = pcall(ui.GetHeight, ui)
    local uiW = (okUW and Secrets.Number(rawUW)) or 0
    local uiH = (okUH and Secrets.Number(rawUH)) or 0
    local off = OFFSET * (Media:Mult() or 1)

    -- 翻边：只看光标离边缘多远（与宽高无关 → 不会因为内容变宽/变高而反复翻）
    local left  = uiW > 0 and (uiW - cx) < EDGE_W
    local below = uiH > 0 and cy < EDGE_H

    local x0 = left  and (cx - w - off) or (cx + off)
    local y0 = below and (cy - h - off) or (cy + off)

    -- 兜底夹取：真放不下就贴着屏幕边（结果仍是确定的，不会来回）
    if uiW > 0 and x0 + w > uiW then x0 = uiW - w end
    if uiH > 0 and y0 + h > uiH then y0 = uiH - h end
    if x0 < 0 then x0 = 0 end
    if y0 < 0 then y0 = 0 end

    -- 去重：光标没动、尺寸没变就不写布局（静止悬停零开销）。判据存**数值**而不是每帧拼串
    -- （x/y/w/h 取 0.1、scale 取 0.01）；cursorKey 复用同一张表，四处置 nil 的重置点照旧。
    local kx, ky = math.floor(x * 10), math.floor(y * 10)
    local kw, kh = math.floor(w * 10), math.floor(h * 10)
    local ks = math.floor(scale * 100)
    local ck = cursorKey
    if type(ck) == "table" and ck[1] == kx and ck[2] == ky and ck[3] == kw
        and ck[4] == kh and ck[5] == ks then
        return
    end
    if type(ck) ~= "table" then ck = {} cursorKey = ck end
    ck[1], ck[2], ck[3], ck[4], ck[5] = kx, ky, kw, kh, ks

    SetAnchor(tip, "BOTTOMLEFT", ui, "BOTTOMLEFT", x0, y0)
end

--- 右下角对齐小地图面板右上角：贴地图上沿、右边缘齐平。模块真关掉才退回跟随光标；
--- 面板临时隐藏 / 几何读不出时把提示框钉在最后一次有效位置，**绝不跟回光标**。
local function PlaceMinimap(tip)
    local minimap = ns:GetModule("Minimap")
    local panel = minimap and minimap.panel
    local moduleOff = not Secrets.Bool(ns:IsModuleEnabled("Minimap"), true)

    if moduleOff or not panel then
        if not fallbackCounted then
            panelFallbacks = panelFallbacks + 1
            fallbackCounted = true
        end
        lastPanel = nil
        PlaceCursor(tip)
        return
    end

    local right, top, uiH = MinimapPanelGeometry(panel)
    if right then fallbackCounted = false end   -- 回到正常摆位：下次再退回算新的一次
    if not right then
        -- 几何读不出：钉住，不改写锚点、不跟光标；没有缓存就这一拍什么都不做。
        if lastGood and _G.UIParent then
            local h1 = math.floor(lastGood.right * 100)
            local h2 = math.floor(lastGood.top * 100)
            local h3 = math.floor(lastGood.gap * 100)
            local hk = mmKey
            if type(hk) == "table" and hk.mode == "hold"
                and hk[1] == h1 and hk[2] == h2 and hk[3] == h3 then
                return
            end
            if type(hk) ~= "table" then hk = {} mmKey = hk end
            hk.mode, hk[1], hk[2], hk[3] = "hold", h1, h2, h3
            SetAnchor(tip, "BOTTOMRIGHT", _G.UIParent, "BOTTOMLEFT",
                lastGood.right, lastGood.top + lastGood.gap)
        end
        return
    end

    local ui = _G.UIParent
    local gap = MM_GAP * (Media:Mult() or 1)
    local w, h = tip:GetWidth() or 0, tip:GetHeight() or 0
    if Secrets.IsSecret(w) then w = 0 end
    if Secrets.IsSecret(h) then h = 0 end

    -- 复用同一张表：lastGood 全仓只此一处赋值、从不置 nil。
    if not lastGood then lastGood = {} end
    lastGood.right, lastGood.top, lastGood.gap = right, top, gap

    -- 面板对象换过（皮肤重建 / 模块重开）也要强制重贴：只比 right/top 看不出来，
    -- 而提示框还锚在旧面板上，位置会整个跑掉。
    if panel ~= lastPanel then
        lastPanel = panel
        mmKey = nil
    end

    -- 上面放不下的判据也进 key：屏幕高度抖动时不能留着上一次那一支的锚点。
    local above = not (uiH and uiH > 0 and h > 0 and (top + gap + h > uiH))
    -- 判据存量化后的数值（right/top/w/h/uiH 已经 Secrets.Number 落成明文，可以 ==）。
    local q1 = math.floor(right * 100)
    local q2 = math.floor(top * 100)
    local q3 = math.floor(w * 100)
    local q4 = math.floor(h * 100)
    local q5 = math.floor((uiH or 0) * 100)
    local mk = mmKey
    if type(mk) == "table" and mk.mode == "panel"
        and mk[1] == q1 and mk[2] == q2 and mk[3] == q3 and mk[4] == q4
        and mk[5] == q5 and mk[6] == above then
        return
    end
    if type(mk) ~= "table" then mk = {} mmKey = mk end
    mk.mode, mk[1], mk[2], mk[3], mk[4], mk[5], mk[6] = "panel", q1, q2, q3, q4, q5, above

    if above or not ui then
        SetAnchor(tip, "BOTTOMRIGHT", panel, "TOPRIGHT", 0, gap)
    else
        -- 长到顶出屏幕顶边：顶边钉在屏幕顶沿、右边缘与面板齐平（面板底边距屏幕底只有 31，
        -- 从底边往下排必然跑出屏幕）。
        SetAnchor(tip, "TOPRIGHT", ui, "TOPLEFT", right, (uiH or 0) - gap)
    end
end

--- 按当前模式摆位。off 什么都不做。
--- **不设 SetClampedToScreen**：引擎夹取会和每帧写的锚点是两套写手，贴边时互相拉扯。
---
--- 单位提示（`tip:GetUnit()` 有值）在 `minimap` 模式下**仍然跟随光标**：
--- 小地图右上角那块是"读一眼就走"的短提示（物品 / 法术）的好位置，但单位提示内容高、
--- 常要对着队伍框看，钉在右上角会离开你正在看的人（实机报障："副本里队友的提示跑到小地图那儿了"）。
--- 判据用值本身（GetUnit 读得出 unit 令牌），不靠调用方标记。
--- 这里自己读 GetUnit（不引用文件后面才声明的 `TooltipUnit`：Lua 5.1 下前向引用会变成全局 nil）。
local function IsUnitTooltip(tip)
    if not tip or type(tip.GetUnit) ~= "function" then return false end
    local ok, unit = pcall(tip.GetUnit, tip)
    return ok and unit ~= nil and not Secrets.IsSecret(unit) and unit ~= ""
end

--- 贴 owner（单位框 / 队伍按钮）摆：单位提示按"看人"读，跟着光标会出现
--- "鼠标压在队伍框上、提示就浮在小地图那一带"的观感（本 UI 的团队框就贴在
--- 小地图面板左侧，2026-12-22 报障的真身）。**不把提示锚到 owner 上**（会建立锚定家族、
--- 有污染风险）：读它的矩形，换算成 UIParent 坐标再摆，锚点仍旧只连 UIParent。
--- 右侧放不下（owner 在屏幕右半边）就翻到左边。读不出几何 / 机密一律返回 false，交回光标那一路。
local function PlaceNearOwner(tip)
    if not tip or type(tip.GetOwner) ~= "function" then return false end
    local okO, owner = pcall(tip.GetOwner, tip)
    if not okO or not owner then return false end
    local okR, rawR = pcall(owner.GetRight, owner)
    local okT, rawT = pcall(owner.GetTop, owner)
    local okL, rawL = pcall(owner.GetLeft, owner)
    local r = okR and Secrets.Number(rawR) or nil
    local t = okT and Secrets.Number(rawT) or nil
    local l = okL and Secrets.Number(rawL) or nil
    if not r or not t or not l then return false end
    local ui = _G.UIParent
    if not ui then return false end
    local okW, rawW = pcall(tip.GetWidth, tip)
    local okH, rawH = pcall(tip.GetHeight, tip)
    local w = (okW and Secrets.Number(rawW)) or 0
    local h = (okH and Secrets.Number(rawH)) or 0
    if Secrets.IsSecret(w) then w = 0 end
    if Secrets.IsSecret(h) then h = 0 end
    local okUW, rawUW = pcall(ui.GetWidth, ui)
    local okUH, rawUH = pcall(ui.GetHeight, ui)
    local uiW = (okUW and Secrets.Number(rawUW)) or 0
    local uiH = (okUH and Secrets.Number(rawUH)) or 0
    local off = OFFSET * (Media:Mult() or 1)

    -- owner 在右半边（团队框/小地图那一带）就往左放，否则往右放。
    local toLeft = uiW > 0 and (r > uiW * 0.5)
    local x0 = toLeft and (l - off - w) or (r + off)
    local y0 = t - h
    if uiW > 0 then
        if x0 + w > uiW then x0 = uiW - w end
        if x0 < 0 then x0 = 0 end
    end
    if uiH > 0 then
        if y0 + h > uiH then y0 = uiH - h end
        if y0 < 0 then y0 = 0 end
    end

    local kx, ky = math.floor(x0 * 10), math.floor(y0 * 10)
    local kw, kh = math.floor(w * 10), math.floor(h * 10)
    local ck = cursorKey
    if type(ck) == "table" and ck[1] == kx and ck[2] == ky and ck[3] == kw
        and ck[4] == kh and ck[5] == -1 then      -- 第 5 位 = -1 标记"这一份贴的是 owner，不是光标"
        return true
    end
    if type(ck) ~= "table" then ck = {} cursorKey = ck end
    ck[1], ck[2], ck[3], ck[4], ck[5] = kx, ky, kw, kh, -1
    SetAnchor(tip, "BOTTOMLEFT", ui, "BOTTOMLEFT", x0, y0)
    return true
end

local function ApplyPlacement(tip)
    if mode == "off" then
        -- 让暴雪自己摆：记账全清，免得下次切回来时拿旧锚点当"还是我们的"去覆盖它。
        cursorKey, mmKey, lastAnchor = nil, nil, nil
        Skipped("模式=off（不摆位）")
        return
    end
    if mode ~= "cursor" and mode ~= "minimap" then
        Skipped("模式读不出（" .. tostring(mode) .. "）")
        return
    end
    -- 别人把锚点改回去了 → 去重键作废，这一拍强制重贴。
    if not AnchorIntact(tip) then
        if lastAnchor then anchorReclaims = anchorReclaims + 1 end
        cursorKey, mmKey = nil, nil
    end
    -- 单位提示一律先试"贴 owner"：读不到几何（受保护 / 机密）再退回光标。
    if IsUnitTooltip(tip) and PlaceNearOwner(tip) then return end
    if mode == "cursor" then
        PlaceCursor(tip)
    elseif mode == "minimap" then
        if IsUnitTooltip(tip) then
            PlaceCursor(tip)
        else
            PlaceMinimap(tip)
        end
    end
end

--- 模式 / 设置变化：所有去重账作废，下一拍按新设置重摆。
local function InvalidatePlacement()
    cursorKey, mmKey, lastAnchor = nil, nil, nil
end

-- ============================================================================
-- 内容
-- ============================================================================

local TARGET_LABEL = _G.TARGET or "Target"
local ITEM_ID_LABEL = (_G.ITEMS or "Item") .. " ID"
local SPELL_ID_LABEL = (_G.SPELLS or "Spell") .. " ID"
local NPC_ID_LABEL = "NPC ID"

--- 机密值一律当"读不到"：能进 table.concat / format 的只有普通值。
local function Plain(value)
    if value == nil then return nil end
    if Secrets.IsSecret(value) then return nil end
    return value
end

--- 提示框当前是哪个单位。**机密单位令牌一律当"读不到"**：受限时 GetUnit 把 unit 也
--- 标成机密，`type(x) == "string"` 照样成立，而机密串进 concat / .. 就会抛。
local function TooltipUnit(tip)
    if type(tip.GetUnit) ~= "function" then return nil end
    local ok, _, unit = pcall(tip.GetUnit, tip)
    if not ok or type(unit) ~= "string" then return nil end
    if Secrets.IsSecret(unit) then return nil end
    return unit
end

--- 指纹用的安全拼接：机密值换成 "?"，永远不让 concat 碰到它。
local function SafeSig(parts)
    local out = {}
    for i = 1, #parts do
        local v = parts[i]
        if type(v) ~= "string" then v = tostring(v) end
        if Secrets.IsSecret(v) then v = "?" end
        out[#out + 1] = v
    end
    return table.concat(out, "\1")
end

--- 附加信息画在**我们自己的小框**里，不用 tooltip:AddLine：本客户端 GameTooltip 是数据行
--- 驱动的，追加的行下一拍就被重填抹掉（表现为"Alt 只闪一次 ID"）。
local BOX_PAD    = 5      -- 内边距（物理像素）
local BOX_GAP    = 2      -- 与提示框之间的缝（物理像素）
local BOX_FONT   = 12     -- 字号（UI 单位）
local BOX_SLACK  = 3      -- 行间补白（UI 单位）

local box, boxLines = nil, {}
local boxW, boxH    -- 小框尺寸由我们自己 SetSize 记账：锚在 GameTooltip 上时 GetWidth 会变机密。

local function EnsureBox()
    if box then return box end
    box = ns.Widget:CreateFrame("MonetUITooltipExtra", _G.UIParent, 160, 24)
    box:SetFrameStrata("TOOLTIP")            -- 和 GameTooltip 同层
    box:EnableMouse(false)
    -- 和提示框同一套外观：1px 主题色边框 + 近黑底（边框色由 Widget:Theme 跟主题刷新）
    ns.Widget:Theme(box, { thickness = 1, bgAlpha = 0.95, borderAlpha = 1 })
    box:Hide()
    return box
end

local function BoxLine(index)
    local fs = boxLines[index]
    if fs then return fs end
    fs = ns.Widget:Font(box, BOX_FONT, "pixel", "neutral", "LEFT")
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    boxLines[index] = fs
    return fs
end

--- 把附加行画到小框里：lines = { { text =, r =, g =, b = }, ... }。
--- sig 没变就只做对齐，不重写文字（避免每 0.05 秒 SetText 一遍）。
local function UpdateBox(tip, lines, sig)
    if #lines == 0 then
        if box then box:Hide() end
        Mark(tip, "boxSig", nil)
        return
    end
    EnsureBox()

    local mult = Media:Mult() or 1
    local pad  = BOX_PAD * mult
    local gap  = BOX_GAP * mult

    if Marked(tip, "boxSig") ~= sig then
        Mark(tip, "boxSig", sig)
        local y = -pad
        local widest = 0
        local measured = false   -- 只要有一行拿到明文尺寸就算测过
        for i = 1, math.max(#lines, #boxLines) do
            local fs = BoxLine(i)
            local line = lines[i]
            if line then
                fs:SetText(line.text)
                fs:SetTextColor(line.r, line.g, line.b)
                fs:ClearAllPoints()
                fs:SetPoint("TOPLEFT", box, "TOPLEFT", pad, y)
                fs:Show()
                local w = fs:GetStringWidth() or 0
                local h = fs:GetStringHeight() or BOX_FONT
                -- 战斗受限时小框锚在机密几何上，GetStringWidth/Height 会跟着变机密：
                -- 机密就放弃这一行测量（宽不参与 widest、行高退回字号）。
                if Secrets.IsSecret(w) then w = 0 else measured = true end
                if Secrets.IsSecret(h) then h = BOX_FONT end
                if w > widest then widest = w end
                y = y - (h + BOX_SLACK)
            else
                fs:Hide()
            end
        end
        if measured then
            boxW, boxH = math.max(widest + pad * 2, 80), -y + pad
            box:SetSize(boxW, boxH)
        end
    end

    -- 宽度跟着提示框走：内容变宽时小框不会短一截。
    -- 比较用**记账值** boxW（我们自己写的尺寸），不读 box:GetWidth —— 它会变机密（见上）。
    local tipW = tip:GetWidth() or 0
    if Secrets.IsSecret(tipW) then tipW = 0 end   -- 机密时不同步宽度（0 → 跳过）
    if tipW > 0 and boxW and math.abs(boxW - tipW) > 0.5 then
        boxW = math.max(tipW, 80)
        box:SetWidth(boxW)
    end

    -- 挂提示框下沿；屏幕底部放不下就挂上沿（只看几何，不会来回）
    local uiH = _G.UIParent and _G.UIParent:GetHeight() or 0
    local tipBottom = tip:GetBottom() or 0
    local below
    if Secrets.IsSecret(tipBottom) then
        below = true   -- 机密时固定挂提示框下方，避免对机密值比较
    else
        below = (uiH <= 0) or (tipBottom > (boxH or 0) + gap)
    end
    local side = below and "below" or "above"
    if Marked(tip, "boxSide") ~= side then
        Mark(tip, "boxSide", side)
        box:ClearAllPoints()
        if below then
            box:SetPoint("TOPLEFT", tip, "BOTTOMLEFT", 0, -gap)
        else
            box:SetPoint("BOTTOMLEFT", tip, "TOPLEFT", 0, gap)
        end
    end

    box:Show()
end

--- Creature / Vehicle / Pet 的 GUID 里 NPC ID 在第 6 段：
---   Creature-0-3922-1-12685-167032-00005FF815 → 167032
--- 注意第 2 段恒为 0，抓它会让所有 NPC 显示 0；段数对不上返回 nil。
local function NPCIdFromGUID(guid)
    if type(guid) ~= "string" then return nil end
    local kind, id = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)")
    if type(id) ~= "string" then return nil end
    if kind == "Creature" or kind == "Vehicle" or kind == "Pet" then return id end
    return nil
end

--- Alt 的 ID 行能不能直接从**暴雪给的载荷**拿。`data.id` 对 item / spell / aura 就是那个 ID，
--- 比我们自己再问一次 `GetItem` / `GetSpell` 好两处：
---   * 受限时那两个 getter 返回机密串 / 机密数字，每问一次就是一次"要被拦的比较"；
---   * 载荷是暴雪填完数据之后交出来的普通值，不用我们再猜一次提示框里装的是什么。
--- 单位的 NPC ID 载荷里没有（`data.id` 对 unit 不是 creature 编号），仍走 GUID 那一条。
local function IdFromPayload(payload)
    if type(payload) ~= "table" then return nil, nil end
    local id = Secrets.Number(payload.id)
    if not id then return nil, nil end
    if payload.kind == "item" then return ITEM_ID_LABEL, tostring(id) end
    if payload.kind == "spell" or payload.kind == "aura" then return SPELL_ID_LABEL, tostring(id) end
    return nil, nil
end

--- Alt 有没有按下（`IsAltKeyDown` 不受保护，两个键都算）。
local function AltDown()
    if _G.IsAltKeyDown then return Secrets.Bool(_G.IsAltKeyDown(), false) end
    return false
end

--- 收集要显示的附加行：目标行（开关 enrich）+ Alt 的 ID 行（开关 idsByAlt）。
--- payload = 暴雪回调给的那次填充（没有就退化成问提示框自己）。
local function CollectLines(tip, payload)
    local lines = {}
    local unit = TooltipUnit(tip)

    -- 「目标: 谁」—— 这个单位正在打谁
    if enrich and unit then
        local target = unit .. "target"
        if Secrets.Bool(UnitExists(target), false) then
            local ok, name = pcall(UnitName, target)
            name = ok and Plain(name) or nil
            if name and name ~= "" then
                -- 静态文字一律 neutral：职业色只在单位是玩家时用；NPC 兜底 neutral，免得战士看谁都是红的。
                local r, g, b = Color:GetNeutral()
                if Secrets.Bool(UnitIsPlayer(target), false) then
                    local okc, classFile = pcall(UnitClassBase, target)
                    classFile = okc and Plain(classFile) or nil
                    if classFile then
                        local cr, cg, cb = Color:ClassColor(classFile)
                        if cr then r, g, b = cr, cg, cb end
                    end
                end
                lines[#lines + 1] = { text = TARGET_LABEL .. ": " .. name, r = r, g = g, b = b }
            end
        end
    end

    -- Alt：单位 = NPC ID（GUID 里的 creature/vehicle 编号），物品 = itemID，法术 = spellID
    if idsByAlt and AltDown() then
        local label, id
        if unit then
            local ok, guid = pcall(UnitGUID, unit)
            guid = ok and Plain(guid) or nil
            if type(guid) == "string" then
                id = NPCIdFromGUID(guid)
                label = NPC_ID_LABEL
            end
        else
            label, id = IdFromPayload(payload)
            if not id then
                -- 没有载荷可用（退化成轮询那一趟、或 type 没命中）：才去问提示框自己
                if type(tip.GetItem) == "function" then
                    local ok, _, link = pcall(tip.GetItem, tip)
                    link = ok and Plain(link) or nil
                    if type(link) == "string" then
                        local itemID = link:match("item:(%d+)")
                        if itemID then label, id = ITEM_ID_LABEL, itemID end
                    end
                end
                if not id and type(tip.GetSpell) == "function" then
                    local ok, _, spellID = pcall(tip.GetSpell, tip)
                    -- `spellID ~= nil` 不能写在 Secrets.Number 前面：受限时它是机密数字，
                    -- 这一句比较本身就是被拦调用（pcall 的 ok 是普通值，被 pcall 的返回值不是）。
                    local n = ok and Secrets.Number(spellID) or nil
                    if n then label, id = SPELL_ID_LABEL, tostring(n) end
                end
            end
        end
        if id then
            local r, g, b = Color:GetNeutral()
            lines[#lines + 1] = { text = label .. ": " .. id, r = r, g = g, b = b }
        end
    end

    return lines
end

--- 法术 / 光环提示的标题提亮成主题 highlight，正文归一成 neutral —— 层级是"标题亮、正文灰"。
--- 暴雪按法术品质把标题染成金色，而单位提示标题是白色，统一成主题色。
--- **只动法术类**：物品提示的品质色有信息量，保留。判据：GetSpell() 拿得到 spellID 且无物品链接。
--- 受限状态下 spellID 是**机密数字** → 判不出来就不动（宁可留金色，不要瞎猜）。
local function RecolorSpellTitle(tip)
    if type(tip.GetSpell) ~= "function" then return end
    local ok, _, spellID = pcall(tip.GetSpell, tip)
    if not ok or not Secrets.Number(spellID) then return end

    if type(tip.GetItem) == "function" then
        local okI, _, link = pcall(tip.GetItem, tip)
        local l = okI and Plain(link) or nil
        if type(l) == "string" and l:find("item:") then return end
    end

    local line = (type(tip.GetLine) == "function" and tip:GetLine(1)) or _G.GameTooltipTextLeft1
    if not line or type(line.SetTextColor) ~= "function"
       or type(line.GetTextColor) ~= "function" then return end

    -- 标题走 highlight（亮档），正文走 neutral（灰档）。只取 RGB：GetHighlight 自带
    -- a = 0.5（那是洗色的强度，不是文字的），alpha 显式给 1。
    local r, g, b = Color:GetHighlight()
    if not r then return end
    local okC, cr, cg, cb = pcall(line.GetTextColor, line)
    if okC and Secrets.Number(cr) and Secrets.Number(cg) and Secrets.Number(cb) then
        if math.abs(cr - r) < 0.01 and math.abs(cg - g) < 0.01 and math.abs(cb - b) < 0.01 then
            return                                  -- 已经是我们的颜色：不重复写
        end
    end
    pcall(line.SetTextColor, line, r, g, b, 1)
end

-- ---- 正文染色：通用说明文字归一到主题 neutral --------------------------------
--
-- 判据只看**这一行此刻的颜色**，不看行号 —— 一行排第几完全由内容决定（物品八九行、
-- 法术三行、单位两行，还会随 Shift 对比、套装件数变化），按行号猜必错；
-- 而"用什么颜色画"本身就是暴雪的分类信号：
--   * 无彩色（r≈g≈b）：属性行、"需要等级"、普通说明 —— 纯白或灰白；
--   * 纯黄（r≈g 且 b 明显掉下去）：描述文字与"使用："那一族。
-- 其余一律不动：物品品质、职业色、套装/附魔的绿与蓝、未达标的红都是**身份信息**。
-- 传说装的橙（1,0.8,0）r 与 g 差 0.2，落在"r≈g"之外，不会被当成纯黄吃掉。
--
-- **第 1 行（标题）整行不参与**：标题天然就是身份 —— 物品品质色、玩家职业色、
-- 精英与首领的红。尤其精英 / 世界首领的标题正是纯黄（Quality2 = 1,1,0），
-- 这条就是"标题不碰"的实证理由。唯一被改色的标题是法术类（金色没有身份信息），
-- 那条走上面的 `RecolorSpellTitle` —— 但它是**提亮**成 highlight，不是拉平成 neutral。
local ACHROMA_SPAN = 0.06    -- 三通道最大差小于这个 → 当无彩色
local YELLOW_MIN   = 0.75    -- 纯黄的两条腿：r、g 都够亮
local YELLOW_SPAN  = 0.08    -- 且 r 与 g 基本相等
local YELLOW_MAX_B = 0.45    -- 而 b 明显掉下去

-- 窄黄带只认 (1,1,0) 纯黄，会漏掉暴雪写普通说明文字的两档常量：
-- NORMAL_FONT_COLOR (1,0.82,0) 与 LIGHTYELLOW_FONT_COLOR (1,1,0.6)，结果是"使用："这类正文
-- 比我们染灰的标题还亮。补的是**已知常量的容差比对**，不是放宽窄带 —— 放宽会把神器金 /
-- 橙装这些带信息量的颜色一起拉平。1.60 上这两个数值需重测。
local STATIC_TEXT_COLORS = {
    { 1.00, 0.82, 0.00 },   -- NORMAL_FONT_COLOR
    { 1.00, 1.00, 0.60 },   -- LIGHTYELLOW_FONT_COLOR
    { 1.00, 1.00, 0.00 },   -- YELLOW_FONT_COLOR
}
local STATIC_TOL = 0.03

local function IsStaticTextColor(r, g, b)
    if math.max(r, g, b) - math.min(r, g, b) < ACHROMA_SPAN then return true end
    if math.abs(r - g) < YELLOW_SPAN
       and r >= YELLOW_MIN and g >= YELLOW_MIN and b <= YELLOW_MAX_B then
        return true
    end
    for i = 1, #STATIC_TEXT_COLORS do
        local c = STATIC_TEXT_COLORS[i]
        if math.abs(r - c[1]) <= STATIC_TOL and math.abs(g - c[2]) <= STATIC_TOL
           and math.abs(b - c[3]) <= STATIC_TOL then
            return true
        end
    end
    return false
end

--- 逐行走提示框的文字（左列 + 右列），从第 2 行起（标题不参与，见上）。
--- 取行只用 `NumLines` + `GameTooltipTextLeft<i>` 这套 FrameXML 全局名：
--- `GameTooltip:GetLine` 不在本客户端手册里（api-audit 报 undocumented），而这个写法是
--- 参考件在**同一客户端**上用的（EnhanceQoLTooltip_Camelot.lua:1137）。
--- 行数读不出（受限）或名字拿不到就整趟什么都不做，并把 `linePathOK` 记成 false 让自检报出来 ——
--- 宁可不染色，不要猜。
local linePathOK = false
local function EachTooltipLine(tip, fn, firstIndex)
    if type(tip.NumLines) ~= "function" or type(tip.GetName) ~= "function" then return end
    local okN, num = pcall(tip.NumLines, tip)
    local n = okN and Secrets.Number(num) or nil
    local okName, name = pcall(tip.GetName, tip)
    local prefix = okName and Plain(name) or nil
    if not n or type(prefix) ~= "string" then return end
    linePathOK = true
    for i = firstIndex, n do
        fn(_G[prefix .. "TextLeft" .. i], i, "Left")
        fn(_G[prefix .. "TextRight" .. i], i, "Right")
    end
end

--- 上一趟的账（自检读它）：见到几行、改了几行。
local recolorSeen, recolorChanged = 0, 0

--- 真正动手的地方。**alpha 必须原样传回去**：暴雪用 alpha 表示"这一行被调暗了多少"
--- （不可用/置灰的属性行就是靠它），而 `SetTextColor` 少传第四个参数会把 alpha 顶成 1。
--- 四个分量有一个读不出来（机密）就跳过这一行：GetTextColor / GetText 都标着
--- SecretReturnsForAspect，这不是假想防护。
local function RecolorStaticText(tip)
    if not neutralText then return 0, 0 end
    local r, g, b = Color:GetNeutral()
    if not r then return 0, 0 end

    local changed, seen = 0, 0
    local function Handle(fs)
        if not fs or type(fs.GetTextColor) ~= "function"
           or type(fs.SetTextColor) ~= "function" then return end
        local ok, cr, cg, cb, ca = pcall(fs.GetTextColor, fs)
        if not ok then return end
        cr, cg, cb = Secrets.Number(cr), Secrets.Number(cg), Secrets.Number(cb)
        if not (cr and cg and cb) then return end
        local a = Secrets.Number(ca)
        -- `ca ~= nil` 是机密数字也做得动的比较（AGENTS 的执法强度表），可以放心当"有没有第四个值"用
        if ca ~= nil and not a then return end
        a = a or 1
        seen = seen + 1
        if not IsStaticTextColor(cr, cg, cb) then return end
        if math.abs(cr - r) < 0.01 and math.abs(cg - g) < 0.01 and math.abs(cb - b) < 0.01 then
            return                                   -- 已经是我们的颜色：不重复写
        end
        pcall(fs.SetTextColor, fs, r, g, b, a)
        changed = changed + 1
    end

    EachTooltipLine(tip, Handle, 2)
    return changed, seen
end

-- ---- 单位提示的语义配色（Andromeda 口径，2026-12-07）------------------------
--
-- Andromeda 不给正文做"统一滤镜"，它只在**构造那一行**的时候内嵌颜色码，条目如下
-- （andromeda/src/modules/tooltip/tooltip.lua + core/functions.lua:104）：
--   · 单位名：玩家 = 职业色（C_ClassColor/RAID_CLASS_COLORS）；被抢怪的怪 = 灰 0.6；
--            NPC = 声望反应色（FACTION_BAR_COLORS[UnitReaction]）
--   · 公会行：本会 (0.25,1,0.25) 绿 / 外会 (0.6,0.8,1) 淡蓝（比对 GetGuildInfo 的名字+服务器）
--   · 阵营行：整行 "联盟"/"部落" → |cff4080ff / |cffff5040
--   · 标签行："目标：" 这类标签统一沙金 |cffe9c55d (0.9,0.78,0.37)，值仍用单位色
--   · 状态 [暂离]/[忙碌]/[离线] 黄、死亡灰、等级难度色：暴雪本来就给，不碰
--   · 正文：Andromeda 完全不动（字体只换字面与描边）——我们这边保留主题 neutral 归一
--
-- 我们拿不到"构造时刻"，只能事后走行，所以判据放在行上：能整行一色的走 SetTextColor，
-- 只有"标签 + 值"要两种颜色的目标行才重写文本内嵌色码。**重写前逐段过 Plain**：
-- 机密串进 concat 会抛 `invalid value (secret)`（1.60 实机踩过，见 AGENTS 机密串一节）。
local INFO_HUE = "|cffe6c75e"                 -- 沙金，≈ Andromeda 的 |cffe9c55d
local GUILD_SELF_R,  GUILD_SELF_G,  GUILD_SELF_B  = 0.25, 1.00, 0.25
local GUILD_OTHER_R, GUILD_OTHER_G, GUILD_OTHER_B = 0.60, 0.80, 1.00
local ALLIANCE_WORD = _G.FACTION_ALLIANCE or "Alliance"
local HORDE_WORD    = _G.FACTION_HORDE or "Horde"

--- 行文本（已去色码的判断交给调用点）。机密 / 读不出 → nil。
local function LineText(fs)
    if not fs or type(fs.GetText) ~= "function" then return nil end
    local ok, text = pcall(fs.GetText, fs)
    if not ok or type(text) ~= "string" then return nil end
    if Secrets.IsSecret(text) then return nil end
    return text
end

--- 整行一色。已经是我们那份就不写（这是每拍都会跑的路径）。返回 true = 真的改了。
local function PaintLine(fs, r, g, b)
    if not r or type(fs.SetTextColor) ~= "function"
       or type(fs.GetTextColor) ~= "function" then return false end
    local ok, cr, cg, cb, ca = pcall(fs.GetTextColor, fs)
    if not ok then return false end
    cr, cg, cb = Secrets.Number(cr), Secrets.Number(cg), Secrets.Number(cb)
    if not (cr and cg and cb) then return false end
    local a = Secrets.Number(ca) or 1
    if math.abs(cr - r) < 0.01 and math.abs(cg - g) < 0.01
       and math.abs(cb - b) < 0.01 then
        return false
    end
    pcall(fs.SetTextColor, fs, r, g, b, a)
    return true
end

--- Andromeda 的 F:UnitColor：玩家职业色 / 被抢怪灰 / NPC 声望反应色。
local function UnitColorOf(unit)
    if type(unit) ~= "string" or Secrets.IsSecret(unit) then return nil end
    local okP, isPlayer = pcall(_G.UnitIsPlayer, unit)
    if okP and Secrets.Bool(isPlayer, false) then
        local okC, _, classFile = pcall(_G.UnitClass, unit)
        local cf = okC and Plain(classFile) or nil
        if type(cf) == "string" then
            local r, g, b = Color:ClassColor(cf)
            if r then return r, g, b end
        end
        return nil
    end
    local okT, tap = pcall(_G.UnitIsTapDenied, unit)
    if okT and Secrets.Bool(tap, false) then return 0.60, 0.60, 0.60 end
    local okR, reaction = pcall(_G.UnitReaction, unit, "player")
    local idx = okR and Secrets.Number(reaction) or nil
    local palette = _G.FACTION_BAR_COLORS
    local c = idx and palette and palette[idx]
    if type(c) == "table" then return c.r, c.g, c.b end
end

--- 本会判定（名字 + 服务器，同 Andromeda）：只算一次，结果按提示框缓存到本趟结束。
local function SameGuild(unit)
    local okA, myName, _, _, myRealm = pcall(_G.GetGuildInfo, "player")
    local okB, theirName, _, _, theirRealm = pcall(_G.GetGuildInfo, unit)
    local a, b = okA and Plain(myName), okB and Plain(theirName)
    if type(a) ~= "string" or a == "" or type(b) ~= "string" or b == "" then return nil end
    if a ~= b then return false end
    local ra, rb = okA and Plain(myRealm), okB and Plain(theirRealm)
    if type(ra) == "string" and type(rb) == "string" and ra ~= rb then return false end
    return true
end

local unitPaintChanged = 0

local function PaintUnitSections(tip)
    if not colorUnits then return 0 end
    local unit = TooltipUnit(tip)
    if not unit then return 0 end

    local sameGuild          -- nil = 还没判过 / 判不出来
    local changed = 0

    EachTooltipLine(tip, function(fs, index, side)
        if not fs or side ~= "Left" then return end
        local text = LineText(fs)
        if not text or text == "" then return end

        -- 标题：单位名 → 身份色（玩家职业色 / NPC 反应色 / 被抢怪灰）
        if index == 1 then
            local r, g, b = UnitColorOf(unit)
            if PaintLine(fs, r, g, b) then changed = changed + 1 end
            return
        end

        -- 公会行："<公会名> 军衔"，Andromeda 认第 2 行（我们放宽到前 3 行，有的客户端先插一行）
        if index <= 3 and text:sub(1, 1) == "<" then
            if sameGuild == nil then sameGuild = SameGuild(unit) end
            if sameGuild then
                if PaintLine(fs, GUILD_SELF_R, GUILD_SELF_G, GUILD_SELF_B) then changed = changed + 1 end
            else
                if PaintLine(fs, GUILD_OTHER_R, GUILD_OTHER_G, GUILD_OTHER_B) then changed = changed + 1 end
            end
            return
        end

        -- 阵营行：整行恰好是"联盟"/"部落"
        if text == ALLIANCE_WORD then
            if PaintLine(fs, 0.25, 0.50, 1.00) then changed = changed + 1 end
            return
        elseif text == HORDE_WORD then
            if PaintLine(fs, 1.00, 0.31, 0.25) then changed = changed + 1 end
            return
        end

        -- "目标：xxx"：标签沙金 + 值用目标单位色。只有这行要两种颜色 → 重写文本。
        local labelCN = TARGET_LABEL .. "："
        local labelEN = TARGET_LABEL .. ":"
        local prefix, value
        if text:sub(1, #labelCN) == labelCN then
            prefix, value = labelCN, text:sub(#labelCN + 1)
        elseif text:sub(1, #labelEN) == labelEN then
            prefix, value = labelEN, text:sub(#labelEN + 1)
        end
        if prefix then
            value = value:gsub("^%s+", "")
            if value ~= "" and not value:find("|c", 1, true) then
                local tr, tg, tb = UnitColorOf(unit .. "target")
                local rebuilt
                if tr then
                    rebuilt = INFO_HUE .. prefix .. "|r |cff" .. Math:RGBToHex(tr, tg, tb) .. value .. "|r"
                else
                    rebuilt = INFO_HUE .. prefix .. "|r " .. value
                end
                if Marked(fs, "unitPaint") ~= rebuilt then
                    Mark(fs, "unitPaint", rebuilt)
                    pcall(fs.SetText, fs, rebuilt)
                    changed = changed + 1
                end
            end
        end
    end, 1)

    unitPaintChanged = unitPaintChanged + changed
    return changed
end

--- 补一次内容：算签名，没变就只对齐小框；变了（换目标 / 按 Alt / 换物品）才重写文字。
--- payload 来自暴雪的 post-call（见文件头）；兜底扫描那一路传的是上次缓存的那份。
local function Enrich(tip, payload)
    -- 两件"美化"（法术标题、正文归一）属于美化本身，和「显示 ID」「补全描述」两个开关无关，
    -- 所以都放在早退之前。
    pcall(RecolorSpellTitle, tip)
    local okR, changed, seen = pcall(RecolorStaticText, tip)
    if okR and changed then
        recolorChanged, recolorSeen = changed, seen or recolorSeen
    end
    -- 单位 / 标签行的语义配色放在正文归一**之后**：归一可能把白字的公会行先拉成 neutral，
    -- 这一趟再把身份色盖上去，同一拍里净结果就是身份色。
    pcall(PaintUnitSections, tip)

    if not enrich and not idsByAlt then
        UpdateBox(tip, {}, nil)
        return
    end

    local ok, lines = pcall(CollectLines, tip, payload)
    if not ok or type(lines) ~= "table" then lines = {} end

    local parts = { TooltipUnit(tip) or "" }
    for i = 1, #lines do parts[#parts + 1] = lines[i].text end
    UpdateBox(tip, lines, SafeSig(parts))
end

-- ============================================================================
-- 触发层：暴雪的数据回调（即时）+ 每帧摆位 + 250ms 兜底
-- ============================================================================

local function Reset(tip)
    Mark(tip, "boxSig", nil)
    Mark(tip, "boxSide", nil)
    if box then box:Hide() end
    cursorKey, mmKey, lastAnchor = nil, nil, nil
    lastPayload[tip] = nil
end

--- owner 是暴雪队伍 / 团队框的名字族（模块一关、换父失败时也拦得住，不依赖 Groups 的旁表）。
local PARKED_NAME = {
    "CompactPartyFrame", "CompactRaidFrame", "PartyFrame", "PartyMemberFrame",
}

--- owner 的"幽灵"判定缓存：每帧都会问一次，owner 没换就不重算（父链最多 8 跳 × pcall）。
local parkedVerdict, parkedOwner

--- 这个 owner 是不是"我们停靠掉的暴雪队伍框"（= 看不见却在吃鼠标的那一类）。
--- 两条判据取并集：① Groups 的沉箱旁表（最准，`M:IsParkedOwner`）；② 名字族（模块关掉也能兜住）。
local function OwnerParked(tip)
    if not tip or type(tip.GetOwner) ~= "function" then return false end
    local okO, owner = pcall(tip.GetOwner, tip)
    if not okO then return false end
    if owner == parkedOwner then return parkedVerdict end

    parkedOwner = owner
    parkedVerdict = false
    if not owner then return false end

    local groups = ns.GetModule and ns:GetModule("GroupFrames")
    if groups and type(groups.IsParkedOwner) == "function" then
        local okP, verdict = pcall(groups.IsParkedOwner, groups, owner)
        if okP and verdict then
            parkedVerdict = true
            return true
        end
    end

    local okN, name = pcall(owner.GetName, owner)
    if okN and type(name) == "string" and Secrets.CanRead(name) then
        for i = 1, #PARKED_NAME do
            if string.find(name, PARKED_NAME[i], 1, true) then
                parkedVerdict = true
                return true
            end
        end
    end
    return false
end

--- 最近开过 / 被毙掉的提示 owner（环形 8 条）：报障"提示出现在 XX 位置"时，
--- 要回答的是"这个提示是谁开的"。自动记账，不必人正好在悬停的那一刻 —— 复现一次就够。
local function NoteOwnerTip(tip, why)
    local name = "(无)"
    if tip and type(tip.GetOwner) == "function" then
        local okO, owner = pcall(tip.GetOwner, tip)
        if okO and owner then
            local okN, n = pcall(owner.GetName, owner)
            if okN and type(n) == "string" and Secrets.CanRead(n) and n ~= "" then
                name = n
            else
                name = "(无名) " .. tostring(owner)   -- tostring 对框体是稳定的普通串
            end
        end
    end
    local entry = why .. "｜" .. name
    if ownerLog[1] == entry then return end       -- 同一条连击只记一次
    table.insert(ownerLog, 1, entry)
    if #ownerLog > 8 then table.remove(ownerLog) end
end

--- 提示框此刻可见吗。**不直接 `tip:IsVisible()`**：读不出来（forbidden / 答案是机密）时
--- 返回 `nil` 表示"不知道"，调用点自己决定保守到什么程度（见 `InUse`）。
local function TooltipVisible()
    local tip = _G.GameTooltip
    if not tip or type(tip.IsVisible) ~= "function" then return nil, nil end
    local ok, visible = pcall(tip.IsVisible, tip)
    if not ok then return tip, nil end            -- 抛（forbidden）：不知道，交给 InUse 兜底
    if not Secrets.CanRead(visible) then return tip, nil end   -- 机密布尔：也不知道
    return tip, Secrets.Bool(visible, false)
end

--- 提示框"正被谁用着"吗（`GetOwner` 的返回值）。这是 `IsVisible` 读不出时的兜底判据：
--- 暴雪的用法一定是 `SetOwner → 填数据 → Show`，owner 在 Show 之前就设上了，所以
--- "有 owner"比"可见"更宽、也更不会漏 —— 宁可给一个看不见的框多写一次锚点，也不要因为
--- 读不出可见性就整拍放弃摆位（那就是实机"副本里队友提示停在小地图那边"的形状）。
local function InUse(tip)
    if not tip or type(tip.GetOwner) ~= "function" then return false end
    local ok, owner = pcall(tip.GetOwner, tip)
    return ok and owner ~= nil
end

--- owner 的 alpha（读不出返回 nil）。用途：识别**"看不见却在吃鼠标"的幽灵框**。
--- 本 UI 把暴雪的队伍/团队框压成 alpha 0 并搬到屏幕外；一旦 EditMode 把锚点顶回去（进副本 / 换区），
--- 那块地方就变成"空白但能悬停"，鼠标扫过去会跳出队友提示 —— 玩家看到的就是
--- "提示出现在小地图那一带"。alpha 0 的 owner 上开出来的提示一律不当真（见 PlaceTick）。
local function OwnerAlpha(tip)
    if not tip or type(tip.GetOwner) ~= "function" then return nil end
    local ok, owner = pcall(tip.GetOwner, tip)
    if not ok or not owner or type(owner.GetAlpha) ~= "function" then return nil end
    local okA, raw = pcall(owner.GetAlpha, owner)
    if not okA then return nil end
    return Secrets.Number(raw)
end

--- **唯一的"现在就画"入口**：暴雪回调、Alt 起落、开关变化、兜底扫描都走它。
--- 顺序要紧：暴雪是 `SetOwner → 摆锚点 + Show → 填数据`，所以 post-call 到达时提示框**已经可见**，
--- 而每帧那路还没来得及置上升沿 —— 若这里只看 `wasShown`，即时那一路在"第一次悬停"上
--- 永远不生效，又退回到晚一帧。所以这里自己认可见性，自己补摆位。
local function RedrawNow()
    local tip, visible = TooltipVisible()
    if not tip or not visible then return end
    wasShown = true
    ApplyPlacement(tip)
    pcall(Enrich, tip, lastPayload[tip])
end

--- 每帧那一拍。现在是 `Utils/Scheduler` 的 EveryFrame 订阅，不再是本模块自己的 OnUpdate 帧
--- （AGENTS/`7108581` 同一条：全仓只留一个驱动帧）。这里只管两件事 ——
--- 摆位（内部按 key 去重，光标不动就不写布局）与显隐沿（决定我们那块小框在不在）。
--- 提示框没显示时一次 `IsVisible` 就走。
local function PlaceTick()
    local tip, visible = TooltipVisible()
    if not tip then return end

    -- 幽灵框守卫（第一道，按"owner 是谁"判）：owner 落在我方停靠沉箱里 / 是暴雪队伍框名族
    -- ⇒ 这块地方看不见却在吃鼠标，提示一秒都不该出。**排在可见性判断之前**：
    -- 实例里 `IsVisible` 与 `GetAlpha` 都可能是机密（读不出），以前那道 alpha 守卫因此判不出来，
    -- 提示就留在屏幕上（2026-12-22 报障「小地图下方露出队友提示」）。
    if OwnerParked(tip) then
        NoteOwnerTip(tip, "毙掉：停靠框幽灵")
        pcall(tip.Hide, tip)
        if wasShown then wasShown = false; Reset(tip) end
        Skipped("owner 是被停靠的暴雪队伍框（幽灵）")
        return
    end

    -- 战斗中禁用全部提示（美术提升配套开关，默认开）：不写 GameTooltip 的方法槽 / 脚本槽，
    -- 只在已有的每帧轮询里 Hide；战斗一结束，下一次悬停走正常流程自然出提示。
    -- 用 ns:InCombat() 单源（登录当拍 InCombatLockdown 会给假 false）。
    -- 只在**确定可见**时才 Hide：读不出可见性时不猜（Hide 一个没显示的框没有意义，
    -- 反而会把我们在下面做的兜底摆位一起跳过）。
    if hideInCombat and visible == true and ns:InCombat() then
        pcall(tip.Hide, tip)
        if wasShown then wasShown = false; Reset(tip) end
        return
    end

    -- 可见性读不出（IsVisible 抛 / 答案是机密）：退回"看 owner"。
    -- 为什么不能就此不管：副本 / 受限窗口里 GameTooltip 的 IsVisible 正会抛或给机密布尔，
    -- 以前这里直接 return，等于整拍不摆位，提示框就停在暴雪自己贴的位置上
    -- （队友提示贴在那颗按钮右边 = 右侧/小地图那一带，实机报障就是它）。
    if visible == nil then
        if InUse(tip) then
            NoteOwnerTip(tip, "显示（可见性读不出）")
            ApplyPlacement(tip)    -- 只摆位：内容那一路不靠可见性（OnTooltipData 是暴雪的即时回调）
        else
            Skipped("可见性读不出且提示框没有 owner")
        end
        return
    end

    if not visible then
        if wasShown then
            wasShown = false
            Reset(tip)
        end
        return
    end

    -- 幽灵框守卫：owner 全透明 ⇒ 这块地方看不见却在吃鼠标（暴雪队伍/团队框被 EditMode 顶回去后的样子）。
    -- 这种提示一秒钟都不该出现：玩家只是在扫鼠标，不该跳出队友信息。
    -- 只认"读得出且 = 0"这一档，读不出（nil）不动手，免得把正常提示误杀。
    if OwnerAlpha(tip) == 0 then
        pcall(tip.Hide, tip)
        if wasShown then wasShown = false; Reset(tip) end
        Skipped("owner 全透明（幽灵框）")
        return
    end

    if not wasShown then
        wasShown = true
        NoteOwnerTip(tip, "显示")
        RedrawNow()          -- 上升沿：摆位 + 补内容（载荷用暴雪回调给的那份）
        return
    end

    -- 每帧都过一遍：光标模式靠 cursorKey 去重、小地图模式靠 mmKey 去重，
    -- 两边都只在"位置或尺寸真的变了"时才写布局。
    ApplyPlacement(tip)
end

--- type → 我们关心的种类。**数字一律从 `Enum.TooltipDataType` 现取，不硬编码**：
--- 本客户端（1.60 / camelot）与零售的枚举值不保证一致，写死数字就是"看起来能跑、
--- 换个构建安静失灵"。命中的键名与没命中的都记账，`/mui tooltip diagnose` 读。
local kindByType, enumHit, enumMiss
local function BuildKindMap()
    local E = _G.Enum and _G.Enum.TooltipDataType
    if type(E) ~= "table" then
        enumHit, enumMiss = {}, { "Enum.TooltipDataType（整张表都没有）" }
        return nil
    end
    local want = {
        Item = "item", Toy = "item",
        Spell = "spell", Totem = "spell", UnitAura = "aura",
        Unit = "unit", Corpse = "unit", BattlePet = "unit", CompanionPet = "unit",
        Currency = "currency", Quest = "quest",
    }
    local map, hit, miss = {}, {}, {}
    for name, kind in pairs(want) do
        local value = E[name]
        if type(value) == "number" and not Secrets.IsSecret(value) then
            map[value] = kind
            hit[#hit + 1] = name .. "=" .. tostring(value) .. "→" .. kind
        else
            miss[#miss + 1] = name
        end
    end
    table.sort(hit)
    table.sort(miss)
    enumHit, enumMiss = hit, miss
    return map
end

--- 见过的 type 记一笔（诊断）。`data.type` 可能是**机密数字**，所以进字符串 / 当表键之前
--- 必须先过 `Secrets.Number`（AGENTS 的表键与 concat 两刀都在这一条上）。
local function RecordType(numericType, kind)
    local key = tostring(numericType) .. " " .. tostring(kind or "未识别")
    local n = typeLedger[key] or 0
    if n == 0 then
        if typeLedgerN >= 40 then return end   -- 封顶：账本是给人看的，不是给人淹死的
        typeLedgerN = typeLedgerN + 1
    end
    typeLedger[key] = n + 1
end

--- **暴雪填完数据之后叫我们一次** —— 这就是内容层的新触发点。
--- 这一层不碰暴雪对象的方法槽、不挂脚本、不写字段：只是被叫，所以我们没把任何东西标脏。
local function OnTooltipData(tooltip, data)
    if type(tooltip) ~= "table" or type(data) ~= "table" then return end
    -- 只做主提示框：对比框（ShoppingTooltip）与内嵌框各自也会被叫，我们那块框只跟着 GameTooltip 走
    if tooltip ~= _G.GameTooltip then return end

    local rawType = Secrets.Number(data.type)
    if not rawType then return end            -- 读不出来就不当它是某个类型（宁可少一行）

    local kind = kindByType and kindByType[rawType] or nil
    RecordType(rawType, kind)

    local payload = { kind = kind or "other", id = Secrets.Number(data.id) }
    lastPayload[tooltip] = payload

    -- 当场画：暴雪的顺序是 `SetOwner → 摆锚点 + Show → 填数据`，所以这一叫到达时提示框**已经可见**，
    -- 而每帧那路还没来得及置上升沿 —— 若在这里看 `wasShown`，即时那一路在"第一次悬停"上
    -- 永远不生效，又退回晚一帧（文件头承诺的就是这一拍不晚）。
    -- 预填 / 池化回收时它不可见，`RedrawNow` 自己问过可见性就返回；载荷已经记下，
    -- 等每帧那路的上升沿补画 —— 我们的框不会先于提示框出现，屏幕上挂一块没人要的板子。
    RedrawNow()
end

--- 注册一次就够（`TooltipDataProcessor` 没有反注册接口）。落空的状态记在 `processorState`，
--- 由诊断命令报出来 —— 这一层的全部价值就是"不再靠猜客户端有没有这个东西"。
local function RegisterProcessor()
    if processorState == "registered" then return true end
    local TDP = _G.TooltipDataProcessor
    if type(TDP) ~= "table" or type(TDP.AddTooltipPostCall) ~= "function" then
        processorState = "missing"
        return false
    end
    local all = TDP.AllTypes
    if all == nil or Secrets.IsSecret(all) then
        processorState = "no-alltypes"
        return false
    end
    local ok, err = pcall(TDP.AddTooltipPostCall, all, OnTooltipData)
    if ok then
        processorState = "registered"
        return true
    end
    processorState = "rejected: " .. (Secrets.IsSecret(err) and "?" or tostring(err))
    return false
end

--- Alt 起落是"内容没变、显示变"，唯一需要的事件就这一个。
--- 按 `idsByAlt` 开关**按需注册 / 摘除**（参考件同一手法：开关关掉连事件帧都不留）。
local function SetModifierWatch(on)
    if on and not modFrame then
        modFrame = CreateFrame("Frame")
        modDown = AltDown()
        modFrame:SetScript("OnEvent", function()
            local down = AltDown()
            if down == modDown then return end    -- 其它修饰键的起落不算我们的事
            modDown = down
            RedrawNow()
        end)
        modFrame:RegisterEvent("MODIFIER_STATE_CHANGED")
    elseif not on and modFrame then
        modFrame:UnregisterAllEvents()
        modFrame:SetScript("OnEvent", nil)
        modFrame = nil
        modDown = nil
    end
end

--- 订阅起停（和姓名板的 `SyncGuard` 同一条规矩：无事可做就整条停，
--- 不给调度器留一条空转订阅；模块关掉了 frame 也一并摘掉）。
local function SyncJobs()
    local needFrame   = (mode ~= "off") or enrich or idsByAlt or neutralText
    -- 正文染色 / 单位语义配色也算"要内容"：暴雪每次重填都会把颜色画回去，
    -- 靠 post-call + 这一拍兜底重刷（单位名 / 公会 / 阵营 / 目标行的身份色属于美化本身）。
    local needContent = enrich or idsByAlt or neutralText or colorUnits

    if needFrame then
        if not placeJob then placeJob = ns.Scheduler:EveryFrame(PlaceTick, "提示框:跟随") end
    elseif placeJob then
        ns.Scheduler:Unregister(placeJob)
        placeJob = nil
        wasShown = false
        if _G.GameTooltip then Reset(_G.GameTooltip) end
    end

    if needContent then
        if not contentJob then contentJob = ns.Scheduler:Every(CONTENT_INTERVAL_MS, RedrawNow, "提示框:内容重绘") end
    elseif contentJob then
        ns.Scheduler:Unregister(contentJob)
        contentJob = nil
    end

    -- 自检账本落盘（15 秒一次、只在有变化时写）：报障不需要人在场，
    -- 玩一趟 + /reload 之后直接读 WTF 里的 `tooltipAuto` 就能知道"为什么没摆位"。
    -- 模块关掉时整条摘掉（零成本哲学：off = 不注册）。
    if needFrame or needContent then
        if not diagJob then diagJob = ns.Scheduler:Every(DIAG_INTERVAL_MS, PersistDiag, "提示框:自检落盘") end
    elseif diagJob then
        ns.Scheduler:Unregister(diagJob)
        diagJob = nil
    end

    SetModifierWatch(needContent)
end

--- 收掉提示框底部的绿色生命条（GameTooltipStatusBar）：它贴着最下沿，和我们补的
--- 「目标 / ID」小框抢位置。走 Widget:Mute / Unmute（alpha 0 + 关鼠标，不 Hide）。
local function SuppressHealthBar(on)
    local bar = _G.GameTooltipStatusBar
    if not bar then return end
    if on then
        ns.Widget:Mute(bar, { depth = 0, combat = "write" })
    else
        ns.Widget:Unmute(bar, { depth = 0, combat = "write" })
    end
end

--- 即时通道：钩暴雪的"默认锚点"漏斗 `GameTooltip_SetDefaultAnchor`（EllesmereUI 的做法，
--- `EUI_BlizzardSkin_TooltipAnchor.lua:175`）。单位框 / 世界对象 / 动作按钮这些"默认锚定"的提示
--- 全都从这个全局函数过，所以在它后面补一次摆位，等于**在暴雪写完锚点的同一拍**接管 ——
--- 不用等我们的每帧那拍，也就不会出现"暴雪摆在小地图那一带、我们要下一帧才纠正"的一帧空窗。
--- 三条纪律（AGENTS 的受控 post-hook）：①只写锚点，不碰数据 / 不比较机密值；
--- ②模块关掉（mode=off）立刻 no-op；③owner 是 forbidden 就完全放行给暴雪 ——
--- 拿 forbidden 框去 SetOwner 会直接抛 "forbidden object from code tainted by an AddOn"。
local anchorHooked = false

local function OnDefaultAnchor(tooltip, parent)
    if mode ~= "cursor" and mode ~= "minimap" then return end
    local tip = tooltip or _G.GameTooltip
    if not tip or tip ~= _G.GameTooltip then return end   -- 替身 tooltip（LIKE_GLOBAL_GAMETOOLTIP）不接管
    if parent then
        local okF, fn = pcall(function() return parent.IsForbidden end)
        if okF and type(fn) == "function" then
            local okR, forbidden = pcall(fn, parent)
            if okR and forbidden then
                Skipped("owner forbidden（放行给暴雪）")
                return
            end
        end
    end
    ApplyPlacement(tip)
end

local function InstallAnchorHook()
    if anchorHooked then return end
    if type(_G.GameTooltip_SetDefaultAnchor) ~= "function" then return end
    if type(_G.hooksecurefunc) ~= "function" then return end
    anchorHooked = true
    _G.hooksecurefunc("GameTooltip_SetDefaultAnchor", OnDefaultAnchor)
end

local function Install()
    SuppressHealthBar(true)
    InstallAnchorHook()
    if not kindByType then kindByType = BuildKindMap() end
    RegisterProcessor()
    SyncJobs()
end

-- ============================================================================
-- 自检：`/mui tooltip diagnose`
-- ============================================================================
--- 这一趟回答三件事：① FrameXML 表在不在、注册成没成（快照只收 C_*，零命中不代表不存在）；
--- ② Enum.TooltipDataType 的键名对不对得上（写错就是 ID 行安静地不出现）；③ 运行期见过哪些 type。
function M:Diagnose(verbose)
    -- 每一行既打到聊天框也记进 rows：type 账本最多 40 行，加上表头一定超出聊天框能留住的
    -- 十几行（AGENTS「结果只认账本」同一条），所以末尾整本存进 SavedVariables。
    local rows = {}
    local function Say(line)
        rows[#rows + 1] = line
        ns:Print(line)
    end

    local TDP = _G.TooltipDataProcessor
    local allTypes = (type(TDP) == "table") and TDP.AllTypes or nil
    local allText
    if allTypes == nil then
        allText = "无"
    else
        -- 它是数字还是别的什么，本仓没有实测过：数字就报数字，不是数字只报类型，
        -- 别拿 tostring(table) 的地址当"值"糊弄看账的人。
        local n = Secrets.Number(allTypes)
        allText = n and tostring(n) or ("非数字(" .. type(allTypes) .. ")")
    end

    Say("---- 鼠标提示自检 ----")
    Say(("TooltipDataProcessor：表=%s，AddTooltipPostCall=%s，AllTypes=%s｜注册状态=%s"):format(
        type(TDP),
        (type(TDP) == "table" and type(TDP.AddTooltipPostCall) == "function") and "有" or "无",
        allText, processorState))
    Say(("Enum.TooltipDataType：命中 %d 个，缺席 %d 个"):format(
        enumHit and #enumHit or 0, enumMiss and #enumMiss or 0))
    if enumHit and #enumHit > 0 then Say("  认得：" .. table.concat(enumHit, ", ")) end
    if enumMiss and #enumMiss > 0 then Say("  没这个键名：" .. table.concat(enumMiss, ", ")) end

    local tip = _G.GameTooltip
    Say(("设置：位置=%s｜补全描述=%s｜Alt 显示 ID=%s｜正文归一=%s"):format(
        tostring(mode) .. (mode == "minimap" and "（单位提示仍跟随光标）" or ""),
        enrich and "开" or "关", idsByAlt and "开" or "关",
        neutralText and "开" or "关"))
    -- 正文染色的账：`取行路径` 是 NumLines + GameTooltipTextLeft<i> 那套能不能走通
    -- （走不通就是"染色安静地不生效"，和枚举键名写错同一类毛病）；
    -- 后两个数只反映**上一趟**，所以自检要边悬停边跑。
    Say(("正文归一：取行路径=%s｜上一趟 见 %d 行 / 改 %d 行（neutral=%s）"):format(
        linePathOK and "可用" or "没走通", recolorSeen, recolorChanged,
        (function()
            local r, g, b = Color:GetNeutral()
            return r and ("%.2f,%.2f,%.2f"):format(r, g, b) or "读不出"
        end)()))
    Say(("订阅：每帧摆位=%s｜兜底扫描=%s（%dms）｜Alt 事件帧=%s"):format(
        placeJob and "在" or "无", contentJob and "在" or "无", CONTENT_INTERVAL_MS,
        modFrame and "在" or "无"))
    -- 跳过摆位的账：报障「提示停在小地图那一带」真正要回答的是"这一拍为什么没写"。
    -- 印成结论（原因 + 次数），别让人对着裸数字猜。
    do
        local list = {}
        for reason, count in pairs(skipLedger) do list[#list + 1] = { reason, count } end
        table.sort(list, function(a, b) return a[2] > b[2] end)
        if #list == 0 then
            Say("跳过摆位：一次都没有（每拍都真的写了锚点）")
        else
            local parts = {}
            for i = 1, math.min(#list, 4) do
                parts[#parts + 1] = ("%s ×%d"):format(list[i][1], list[i][2])
            end
            Say("跳过摆位：" .. table.concat(parts, "｜") .. "（最近一次：" .. tostring(lastSkip) .. "）")
        end
    end
    -- owner 账本：报障「小地图下方露出队友提示」真正要回答的是"这个提示是谁开的"。
    -- `毙掉` 开头的那几条 = 我们从停靠框上把幽灵提示收掉了（正常现象，只有一次就够）；
    -- `显示` 开头的是当时真出在屏幕上的提示。复现一次之后再读，不必人蹲在悬停那一刻。
    do
        if #ownerLog == 0 then
            Say("提示 owner 账本：空（本次会话还没出过提示）")
        else
            Say(("提示 owner 账本（最近 %d 条）："):format(#ownerLog))
            for i = 1, #ownerLog do Say("  " .. ownerLog[i]) end
        end
    end
    -- 位置账本：外部改写次数 > 0 是正常的（暴雪每次 SetOwner 都重贴锚点），
    -- 要看的是"当前锚点"是不是我们写的那一份。
    local curPoint, curRel, curOffset = "读不出", "-", "-"
    if tip and type(tip.GetPoint) == "function" then
        local ok, p, r, rp, x, y = pcall(tip.GetPoint, tip, 1)
        if ok and not Secrets.IsSecret(p) and not Secrets.IsSecret(rp) then
            curPoint = tostring(p) .. "→" .. tostring(rp)
            local okN, name = false, nil
            if r and type(r.GetName) == "function" then
                okN, name = pcall(r.GetName, r)
            end
            curRel = (okN and Plain(name)) or tostring(r)
            local nx, ny = Secrets.Number(x), Secrets.Number(y)
            if nx and ny then curOffset = ("%.0f,%.0f"):format(nx, ny) end
        end
    end
    Say(("锚点：外部改写 %d 次｜退回跟随 %d 次｜回读一致=%s｜当前=%s(%s) 偏移=%s｜我们上次写=%s"):format(
        anchorReclaims, panelFallbacks,
        tip and (AnchorIntact(tip) and "是" or "否") or "-",
        curPoint, curRel, curOffset,
        lastAnchor and (tostring(lastAnchor.point) .. "→" .. tostring(lastAnchor.relPoint)
            .. (" %.0f,%.0f"):format(lastAnchor.x, lastAnchor.y)) or "无"))
    -- 可见性一律走 `TooltipVisible`（pcall + Secrets.Bool）：GameTooltip 属于可能被引擎
    -- 临时禁读的框，直接 `tip:IsVisible()` 会抛（AGENTS：三个 Watch 驱动都为此设了这道漏斗）。
    local _, tipVisible = TooltipVisible()
    Say(("驱动提示框：GameTooltip=%s，可见性=%s，我们的小框=%s"):format(
        tip and "有" or "无",
        tip and (tipVisible and "可见" or "不可见/读不出") or "-",
        (box and box:IsShown()) and "显示" or "隐藏"))

    local keys = {}
    for k in pairs(typeLedger) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return (typeLedger[a] or 0) > (typeLedger[b] or 0) end)
    if #keys == 0 then
        Say("type 账本：还没被暴雪回调叫过（悬停一个物品/单位再跑一次）。")
    else
        local shownCount = verbose and #keys or math.min(8, #keys)
        Say(("type 账本（共 %d 种，按次数排）："):format(#keys))
        for i = 1, shownCount do
            Say(("  %-18s ×%d"):format(keys[i], typeLedger[keys[i]]))
        end
        if #keys > shownCount then
            Say(("  ……另 %d 种：/mui tooltip diagnose all"):format(#keys - shownCount))
        end
    end

    -- 落盘（读法同 `compatReport`：**写盘比 /reload 晚 1–2 分钟**，别跑完立刻去读）：
    --   <游戏目录>/WTF/Account/<账号>/SavedVariables/MonetUI.lua 里的 tooltipDiag
    local ok, db = pcall(function() return ns:DB() end)
    if ok and type(db) == "table" then
        db.tooltipDiag = {
            when = (_G.date and _G.date("%Y-%m-%d %H:%M:%S")) or nil,
            processorState = processorState,
            allTypes = allText,
            rows = rows,
        }
        Say(("（全量 %d 行已存 MonetUIDB.tooltipDiag，WTF 里可直接读）"):format(#rows))
    end
end

--- `/mui tooltip which`：把屏幕上**所有**可见的提示框点名（名字 / 锚点 / 相对对象 / 尺寸）。
--- 为什么要有它：报障「副本里队友的提示跑到小地图那儿了」而我们的摆位只管 `_G.GameTooltip`
--- 一个对象 —— 屏幕上那个如果其实是别的框（ItemRefTooltip、引擎的新提示系统），`diagnose`
--- 会一直答「GameTooltip 不对」，看着像"我们没摆位"。先把对象本身钉住，再谈锚点。
function M:Which()
    local game = _G.GameTooltip
    local listed, n = {}, 0
    local function Describe(frame)
        local okS, shown = pcall(frame.IsShown, frame)
        if not okS or not Secrets.Bool(shown, false) then return end
        local okN, name = pcall(frame.GetName, frame)
        if not okN then name = nil end
        local point, relName, offX, offY = "?", "-", "-", "-"
        if type(frame.GetPoint) == "function" then
            local ok, p, r, rp, x, y = pcall(frame.GetPoint, frame, 1)
            if ok and p and not Secrets.IsSecret(p) and not Secrets.IsSecret(rp) then
                point = tostring(p) .. "→" .. tostring(rp)
                if r and type(r.GetName) == "function" then
                    local okR, rn = pcall(r.GetName, r)
                    relName = okR and (rn or "（无名）") or "?"
                end
                local nx, ny = Secrets.Number(x), Secrets.Number(y)
                if nx and ny then offX, offY = ("%.0f"):format(nx), ("%.0f"):format(ny) end
            end
        end
        local w, h = "-", "-"
        local okW, ww = pcall(frame.GetWidth, frame)
        local okH, hh = pcall(frame.GetHeight, frame)
        if okW then w = tostring(Secrets.Number(ww) or "?") end
        if okH then h = tostring(Secrets.Number(hh) or "?") end
        n = n + 1
        listed[n] = ("  %s%s｜%s 相对 %s｜%s,%s｜%s×%s"):format(
            name or "（无名）", frame == game and "  ← GameTooltip" or "",
            point, relName, offX, offY, w, h)
    end
    local enum = _G.EnumerateFrames
    local scanned = 0
    if enum then
        local frame = enum()
        while frame do
            scanned = scanned + 1
            local okN, name = pcall(frame.GetName, frame)
            if okN and name and string.find(name, "Tooltip", 1, true) then
                Describe(frame)
            end
            frame = enum(frame)
        end
    end
    Say(("可见的提示框：%d 个（扫过 %d 个框）"):format(#listed, scanned))
    for i = 1, #listed do Say(listed[i]) end
    if #listed == 0 then
        Say("  一个都没有 —— 先把那个错位的提示叫出来（悬停住不放），再跑这条。")
    end
    local _, visible = TooltipVisible()
    Say(("我们此刻认为：位置=%s｜GameTooltip 可见=%s"):format(
        tostring(mode), visible and "是" or "否/读不出"))
end

-- ============================================================================
-- 生命周期
-- ============================================================================
--- Apply / Initialize / SetEnabled 三个入口共用这一份 —— 加一个键漏一处，
--- 症状是"面板上改了要重载才生效"，静态闸门抓不出来。
local function ReadSettings(self)
    mode        = ResolveMode(self)
    enrich      = self:GetSetting("enrich") and true or false
    idsByAlt    = self:GetSetting("idsByAlt") and true or false
    neutralText = self:GetSetting("neutralText") and true or false
    hideInCombat = self:GetSetting("hideInCombat") ~= false   -- 缺省/旧存档都当 true（战斗中禁用）
    colorUnits  = true     -- 单位 / 标签行的语义配色：属于外观本身，跟着模块开关走
end

function M:Apply()
    ReadSettings(self)
    InvalidatePlacement()   -- 模式 / 开关变了：去重账与锚点账一起作废，别留着旧模式的锚点
    -- 开关变了：记账清零，下一拍按新设置重来。**不 Hide 提示框**（取消勾选不该收掉正在看的框）；
    -- SyncJobs 只收我们自己的小框。
    SuppressHealthBar(true)
    SyncJobs()
    RedrawNow()
end

function M:Initialize()
    ReadSettings(self)
    Install()
end

--- 模块开关：关掉只是让跟随、增强、Alt 与正文染色失效；`TooltipDataProcessor` 那层
--- **没有反注册接口**，所以回调留着（它先问开关），下次打开零成本。
function M:SetEnabled(value)
    if value then
        self:Apply()
        Install()
    else
        mode, enrich, idsByAlt, neutralText = "off", false, false, false
        colorUnits = false
        SuppressHealthBar(false)
        SyncJobs()          -- 订阅整条摘掉 + 我们的小框收掉（Reset 在里面）
    end
end

--- `/mui tooltip probe colors`：把**此刻**提示框每一行的颜色与文字记进 SavedVariables。
--- 为什么要它：正文归一的判据是"按颜色分类"，而 1.60 上到底哪些行是白 / 灰 / 黄、
--- 哪些是品质色与职业色，本仓没有实测过（`docs/api` 快照也不收这些行）。
--- 悬停一件物品、一个单位、一个法术各跑一次，然后读
---   WTF/Account/<账号>/SavedVariables/MonetUI.lua 里的 tooltipProbe
--- 每行给：序号、左右列、颜色四分量、我们把它判成"静态"还是"身份"、文字前 40 字。
--- 判错的行就改 `IsStaticTextColor` 的那四个阈值 —— 有这本账才谈得上调参。
function M:ProbeLineColors()
    local tip = _G.GameTooltip
    local _, visible = TooltipVisible()
    if not tip or not visible then
        ns:Print("提示框此刻没显示：先用鼠标悬停一个物品 / 单位 / 法术，再跑一次。")
        return
    end

    local rows = {}
    local function Handle(fs, i, side)
        if not fs or type(fs.GetText) ~= "function" or type(fs.GetTextColor) ~= "function" then return end
        local okT, text = pcall(fs.GetText, fs)
        local t = (okT and Plain(text)) or ""
        if t ~= "" then
            t = (t:gsub("|c%x+", "")):gsub("|r", "")     -- 行内色码只是噪声，去掉再记账
        else
            t = "(空)"
        end
        local okC, cr, cg, cb, ca = pcall(fs.GetTextColor, fs)
        local r = okC and Secrets.Number(cr) or nil
        local g = okC and Secrets.Number(cg) or nil
        local b = okC and Secrets.Number(cb) or nil
        local a = okC and Secrets.Number(ca) or nil
        local verdict
        if r and g and b then
            verdict = IsStaticTextColor(r, g, b) and "静态" or "身份"
        else
            verdict = "读不出"
        end
        rows[#rows + 1] = ("%2d %-5s %-16s a=%-5s %-6s %s"):format(
            i, side,
            (r and g and b) and ("%.2f,%.2f,%.2f"):format(r, g, b) or "机密/读不出",
            a and ("%.2f"):format(a) or "-",
            verdict, t:sub(1, 40))
    end

    EachTooltipLine(tip, Handle, 1)     -- 探针从第 1 行起（要连标题的身份色一起看）

    local ok, db = pcall(function() return ns:DB() end)
    if ok and type(db) == "table" then
        db.tooltipProbe = {
            when = (_G.date and _G.date("%Y-%m-%d %H:%M:%S")) or nil,
            lines = rows,
        }
    end
    ns:Print(("提示框逐行颜色 %d 行：已存 MonetUIDB.tooltipProbe（WTF 里可直接读，写盘比 /reload 晚 1–2 分钟）"):format(#rows))
    if not linePathOK then
        ns:Print("取行路径没走通：NumLines / GameTooltipTextLeft<i> 在本客户端拿不到 —— 正文归一不会生效。")
    end
end

--- `/mui tooltip diagnose`（另收 `diag`；`all` = 打完整个 type 账本）
function M:HandleCommand(rest)
    local sub = string.lower(rest or "")
    if sub == "diagnose" or sub == "diag" or sub == "" then
        self:Diagnose(false)
        return true
    end
    if sub == "diagnose all" or sub == "diag all" or sub == "all" then
        self:Diagnose(true)
        return true
    end
    if sub == "which" or sub == "which all" then
        self:Which()
        return true
    end
    if sub == "probe" or sub == "probe colors" or sub == "colors" then
        self:ProbeLineColors()
        return true
    end
    if sub == "owners" or sub == "owner" then
        if #ownerLog == 0 then
            ns:Print("提示 owner 账本：空（本次会话还没出过提示；先复现一次那个幽灵提示）")
        else
            ns:Print(("提示 owner 账本（最近 %d 条，新的在上）："):format(#ownerLog))
            for i = 1, #ownerLog do ns:Print("  " .. i .. ". " .. ownerLog[i]) end
        end
        local groups = ns.GetModule and ns:GetModule("GroupFrames")
        if groups and type(groups.IsParkedOwner) == "function" then
            ns:Print("（`毙掉：停靠框幽灵` = 从我们停靠掉的暴雪队伍框上开出来的提示，已当场收掉）")
        else
            ns:Print("（队伍框模块没在：只按名字族拦）")
        end
        return true
    end
    return false
end

ns:Register("Tooltip", M)
