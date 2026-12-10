-- Modules/Map/Map.lua
-- 世界地图增强（1.60 实机基线）：
--   ① 窗口缩放：拖右下角小把手把地图整体缩放 50%–150%（步进 5%），右键把手复位 100%；
--   ② 任务区域强化：把任务目标区域（QuestBlobPin）的填充 / 描边透明度与描边粗细调亮加粗；
--   ③ 区域等级悬停：鼠标停在地图上任何一处，提示条给出「所属区域名 + 等级范围 + 是否已探索」。
--
-- 明确**不做**的两件，理由写在这里免得下一个人重开：
--   · 任务区域**换色**：`QuestPOIFrame`（QuestBlobPinTemplate）只有
--     `SetFillTexture / SetBorderTexture / SetBorderAlpha / SetBorderScalar`（见
--     framexml-source/.../FrameAPIBlobDocumentation.lua），**没有颜色 API** ——
--     颜色完全由贴图决定。换色必须自带彩色贴图（Naowh 就是这么做的，`Media/QuestArea/*_fill.blp`），
--     而本仓"资源全部自绘"不搬外部贴图 ⇒ 只做透明度 / 描边强度，不改色。
--   · 未探索区域**变暗**：客户端只给"已探索"那套 `C_MapExplorationInfo.GetExploredMapTextures`
--     的**正向**贴图（暴雪 MapExplorationPin 把它们当美术层画出来），拿不到反向遮罩；
--     用 MOD 混合硬凑会把地图美术一起压黑 ⇒ 只在悬停提示里标「未探索」，不动画面。
--   · 区域等级的原生实现：`AreaLabelDataProviderMixin` 会调 `C_Map.GetMapLevels` 把
--     "区域名 (10-20)" 按难度染色印在**区域名标签**上；③ 补的是"鼠标指着哪儿就说哪儿"。
--
-- 与 OpenMap 插件共存：它整套接管世界地图（窗口化 + 缩放 + 拖动）。检测到它加载就整个特性让位，
-- 只打印一行说明，不跟它抢 SetScale。

local ADDON_NAME, ns = ...

local Widget  = ns.Widget
local EventBus = ns.EventBus

local M = { name = "Map" }
ns.Map = M

local MIN_PCT, MAX_PCT, STEP_PCT = 50, 150, 5
local GRIP_SIZE = 14
local SAME      = 0.001

local grip
local baseScale        -- 100% 对应的原生 scale（登录 / 首次应用时记一次）
local dragging = false
local dragStartDist, dragStartPct
local blobApplied      -- 已经写过强化值（关开关时要还原一次）
local conflictNoted    -- OpenMap 让位提示只打一次

-- ---------------------------------------------------------------- 设置

local function DB()
    local root = ns:DB()
    local m = root.map
    if type(m) ~= "table" then
        m = {}
        root.map = m
    end
    m.percent = tonumber(m.percent) or 100
    if m.percent < MIN_PCT then m.percent = MIN_PCT end
    if m.percent > MAX_PCT then m.percent = MAX_PCT end
    if m.questBlob == nil then m.questBlob = true end
    if m.hover == nil then m.hover = true end
    if m.reveal == nil then m.reveal = false end
    return m
end

--- 与别的地图插件冲突？（只认"整套接管地图窗口"的那一类）
local function Conflicting()
    local isLoaded = _G.C_AddOns and _G.C_AddOns.IsAddOnLoaded
    if type(isLoaded) ~= "function" then return false end
    local ok, loaded = pcall(isLoaded, "OpenMap", false)
    return ok and loaded and true or false
end

local function On()
    return M.active and not Conflicting()
end

-- ---------------------------------------------------------------- ① 窗口缩放

local function MapFrame()
    return _G.WorldMapFrame
end

-- 战争迷雾是 MapExplorationPin 的覆盖层；这里只改变本地画面，
-- 不写角色探索状态，也不会伪造探索成就。
local revealAlpha = setmetatable({}, { __mode = "k" })
local function ApplyReveal(on)
    local wm = MapFrame()
    if not wm or type(wm.EnumeratePinsByTemplate) ~= "function" then return 0 end
    local n = 0
    pcall(function()
        for pin in wm:EnumeratePinsByTemplate("MapExplorationPinTemplate") do
            n = n + 1
            if on then
                if revealAlpha[pin] == nil and type(pin.GetAlpha) == "function" then
                    local ok, alpha = pcall(pin.GetAlpha, pin)
                    if ok and type(alpha) == "number" then revealAlpha[pin] = alpha end
                end
                pcall(pin.SetAlpha, pin, 0)
            elseif revealAlpha[pin] ~= nil then
                pcall(pin.SetAlpha, pin, revealAlpha[pin])
                revealAlpha[pin] = nil
            end
        end
    end)
    return n
end

local function IsMaximized(wm)
    local fn = wm and wm.IsMaximized
    if type(fn) ~= "function" then return false end
    local ok, v = pcall(fn, wm)
    return ok and v and true or false
end

local function MapScale(pct)
    if not baseScale then
        local wm = MapFrame()
        baseScale = (wm and type(wm.GetScale) == "function" and select(2, pcall(wm.GetScale, wm))) or 1
        if type(baseScale) ~= "number" or baseScale <= 0 then baseScale = 1 end
    end
    return baseScale * pct / 100
end

--- 写缩放：**绕开受保护 / 受限的两拍**（战斗里不动，地图最大化时不动）。
--- 锚点补偿与 Nawoh 同一算法：单点 TOPLEFT 锚定时把偏移按新旧比例缩放，视觉上"原地放大"。
local function SetMapScale(scale)
    local wm = MapFrame()
    if not wm or type(wm.SetScale) ~= "function" then return end
    if InCombatLockdown and InCombatLockdown() then return end
    local okOld, old = pcall(wm.GetScale, wm)
    if not okOld or type(old) ~= "number" then return end
    if math.abs(old - scale) < SAME then return end

    local okP, point, relative, relPoint, x, y = pcall(wm.GetPoint, wm, 1)
    local okN, points = pcall(wm.GetNumPoints, wm)
    pcall(wm.SetScale, wm, scale)
    if okP and okN and points == 1 and type(point) == "string" and type(x) == "number" and old > 0 then
        pcall(wm.ClearAllPoints, wm)
        pcall(wm.SetPoint, wm, point, relative, relPoint, x * old / scale, y * old / scale)
    end
end

--- 应用当前设置（显示 / 设置变更 / 最大化切换后都走这里）。
local function ApplyScale()
    local wm = MapFrame()
    if not wm then return end
    local pct = On() and DB().percent or 100
    if IsMaximized(wm) then pct = 100 end   -- 最大化交给暴雪自己的全屏尺寸
    SetMapScale(MapScale(pct))
end

local function CursorToTopLeft(wm)
    local x, y = GetCursorPosition()
    local okS, s = pcall(wm.GetEffectiveScale, wm)
    local okL, left = pcall(wm.GetLeft, wm)
    local okT, top = pcall(wm.GetTop, wm)
    if not (okS and okL and okT and s and left and top) then return nil end
    local dx, dy = x - left * s, top * s - y
    return math.sqrt(dx * dx + dy * dy)
end

local function OnGripUpdate()
    if not dragging then return end
    local wm = MapFrame()
    if not wm then return end
    local dist = CursorToTopLeft(wm)
    if not dist or not dragStartDist or dragStartDist <= 0 then return end
    local pct = dragStartPct * dist / dragStartDist
    pct = math.floor(pct / STEP_PCT + 0.5) * STEP_PCT
    if pct < MIN_PCT then pct = MIN_PCT end
    if pct > MAX_PCT then pct = MAX_PCT end
    DB().percent = pct
    SetMapScale(MapScale(pct))
end

local function MakeGrip(wm)
    if grip then return grip end
    grip = CreateFrame("Button", "MonetUIMapGrip", wm, "BackdropTemplate")
    grip:SetSize(GRIP_SIZE, GRIP_SIZE)
    grip:SetPoint("BOTTOMRIGHT", wm, "BOTTOMRIGHT", -4, 4)
    -- 不设 strata（子框体的 strata 跟父框，写了也只是被钳回）；抬 frame level 才真的盖在边框之上。
    grip:SetFrameLevel((wm:GetFrameLevel() or 1) + 40)
    grip:EnableMouse(true)
    Widget:Theme(grip, { thickness = 1, bgAlpha = 0.55, borderAlpha = 1 })

    local text = Widget:Font(grip, 10, "pixel", "muted", "CENTER")
    text:SetPoint("CENTER", grip, "CENTER", 0, 0)
    text:SetText("◢")

    grip:SetScript("OnMouseDown", function(self, button)
        if button == "RightButton" then
            -- 右键：复位 100%（清掉记忆值，下次登录也是 100%）
            DB().percent = 100
            dragging = false
            ApplyScale()
            M:PrintPercent()
            return
        end
        local w = MapFrame()
        local dist = w and CursorToTopLeft(w)
        if not dist then return end
        dragging = true
        dragStartDist = dist
        dragStartPct = DB().percent
        self:SetScript("OnUpdate", OnGripUpdate)
    end)
    grip:SetScript("OnMouseUp", function(self)
        if not dragging then return end
        dragging = false
        self:SetScript("OnUpdate", nil)
        M:PrintPercent()
    end)
    grip:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not tip then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, "拖动缩放世界地图（50%–150%）")
        pcall(tip.AddLine, tip, "右键复位 100%", 0.8, 0.8, 0.8)
        pcall(tip.Show, tip)
    end)
    grip:SetScript("OnLeave", function()
        local tip = _G.GameTooltip
        if tip then pcall(tip.Hide, tip) end
    end)
    return grip
end

--- 把手显隐：只在"特性开着 + 地图显示着 + 没有最大化"时出现。
local function SyncGrip()
    local wm = MapFrame()
    if not wm or not grip then return end
    local okS, shown = pcall(wm.IsShown, wm)
    local show = On() and okS and shown and not IsMaximized(wm)
    if show then
        if not grip:IsShown() then grip:Show() end
    elseif grip:IsShown() then
        grip:Hide()
    end
end

function M:PrintPercent()
    local pct = DB().percent
    ns:Print(("世界地图缩放：%d%%%s"):format(pct, (not On()) and "（特性未启用）" or ""))
end

-- ---------------------------------------------------------------- ② 任务区域强化

local FILL_ALPHA   = 150   -- 原生 128
local BORDER_ALPHA = 235   -- 原生 192
local BORDER_SCALAR = 1.6  -- 原生 1.0

--- 遍历世界地图上所有任务区域 pin，把填充 / 描边调亮加粗；off 时还原原生值。
--- 返回 pin 数量（探针用）。
local function ApplyQuestBlobs(on)
    local wm = MapFrame()
    if not wm or type(wm.EnumeratePinsByTemplate) ~= "function" then return nil end
    local n = 0
    pcall(function()
        for pin in wm:EnumeratePinsByTemplate("QuestBlobPinTemplate") do
            n = n + 1
            if on then
                pcall(pin.SetFillAlpha, pin, FILL_ALPHA)
                pcall(pin.SetBorderAlpha, pin, BORDER_ALPHA)
                pcall(pin.SetBorderScalar, pin, BORDER_SCALAR)
            else
                pcall(pin.SetFillAlpha, pin, 128)
                pcall(pin.SetBorderAlpha, pin, 192)
                pcall(pin.SetBorderScalar, pin, 1.0)
            end
        end
    end)
    blobApplied = on
    return n
end

local function RefreshBlobs()
    local want = On() and DB().questBlob
    if want or blobApplied then ApplyQuestBlobs(want and true or false) end
end

-- ---------------------------------------------------------------- ③ 区域等级悬停
--
-- 鼠标在画布上任何位置 → 提示条写「区域名（等级范围）+ 探索状态」。
-- 三个口径：
--   ① 覆盖层是**我们自己的框**（EnableMouse false），只 SetAllPoints 到暴雪画布上做几何跟随，
--      不往画布里塞子框、不改它的脚本（暴雪画布的 OnUpdate 是它自己的生产路径）。
--   ② 位置用 `WorldMapFrame:GetNormalizedCursorPosition()`（本客户端有），区域用
--      `C_Map.GetMapInfoAtPosition`（比扫 pin 便宜，也不受 pin 是否加载影响）。
--   ③ 每 0.15 秒才查一次；区域没变就一个字节都不写，避免提示条每帧重建（会闪、也费）。

local hover   -- 覆盖层
local hoverAreaId, hoverHidden
local hoverAcc = 0
local HOVER_INTERVAL = 0.15

local function GetLevelRange(mapID)
    local levels = _G.C_Map and _G.C_Map.GetMapLevels
    if type(levels) ~= "function" or type(mapID) ~= "number" then return nil end
    local ok, lo, hi = pcall(levels, mapID)
    if not ok then return nil end
    local loN = tonumber(lo)
    local hiN = tonumber(hi)
    if not loN and not hiN then return nil end
    if loN and hiN and hiN > 0 then return ("%d-%d"):format(loN, hiN) end
    return nil
end

--- 这个位置算不算"已探索"：拿区域的 areaID 去问探索接口；读不到就不下结论（nil）。
local function IsExplored(areaID)
    local api = _G.C_MapExplorationInfo
    if type(api) ~= "table" or type(api.GetExploredAreaIDsAtPosition) ~= "function" then return nil end
    local wm = MapFrame()
    if not wm or type(wm.GetMapID) ~= "function" then return nil end
    local okID, mapID = pcall(wm.GetMapID, wm)
    if not okID or type(mapID) ~= "number" then return nil end
    local okPos, x, y = pcall(wm.GetNormalizedCursorPosition, wm)
    if not okPos or type(x) ~= "number" or type(y) ~= "number" then return nil end
    -- 客户端要的是 vector2，不是两个数
    local ok, ids = pcall(api.GetExploredAreaIDsAtPosition, mapID, { x = x, y = y })
    if not ok or type(ids) ~= "table" then return nil end
    for _, id in ipairs(ids) do
        if id == areaID then return true end
    end
    return false
end

local function HideHoverTip()
    local tip = _G.GameTooltip
    if not tip then return end
    pcall(tip.Hide, tip)
end

--- OnUpdate 的实参是 (self, elapsed)：节流放在函数里，别指望驱动帮我们限频。
local function HoverTick(_, elapsed)
    hoverAcc = hoverAcc + (tonumber(elapsed) or 0)
    if hoverAcc < HOVER_INTERVAL then return end
    hoverAcc = 0
    if not hover or not M.active or not DB().hover then return end
    local wm = MapFrame()
    if not wm then return end
    local okShow, shown = pcall(wm.IsShown, wm)
    if not okShow or not shown then
        if not hoverHidden then
            hoverHidden = true
            hoverAreaId = nil
            HideHoverTip()
        end
        return
    end

    -- 别人（任务 pin / 暴雪自己的区域标签）正占着提示条时让位，下个 tick 再看。
    local tip = _G.GameTooltip
    if tip and tip.GetOwner then
        local okOwn, owner = pcall(tip.GetOwner, tip)
        local okShown, tipShown = pcall(tip.IsShown, tip)
        if okOwn and okShown and tipShown and owner and owner ~= hover then return end
    end

    local okOver, over = pcall(hover.IsMouseOver, hover)
    if not okOver or not over then
        if not hoverHidden then
            hoverHidden = true
            hoverAreaId = nil
            HideHoverTip()
        end
        return
    end

    local okPos, x, y = pcall(wm.GetNormalizedCursorPosition, wm)
    if not okPos or type(x) ~= "number" or type(y) ~= "number" then return end
    local okID, mapID = pcall(wm.GetMapID, wm)
    if not okID or type(mapID) ~= "number" then return end

    local get = _G.C_Map and _G.C_Map.GetMapInfoAtPosition
    if type(get) ~= "function" then return end
    local okInfo, info = pcall(get, mapID, x, y)
    local areaID = okInfo and type(info) == "table" and info.mapID or nil
    if areaID == hoverAreaId and not hoverHidden then return end   -- 还在同一块区域，什么都不做

    hoverAreaId, hoverHidden = areaID, false
    local tip = _G.GameTooltip
    if not tip then return end
    pcall(tip.SetOwner, tip, hover, "ANCHOR_CURSOR")
    if type(areaID) ~= "number" then
        pcall(tip.AddLine, tip, "未知区域", 0.7, 0.7, 0.7)
        pcall(tip.Show, tip)
        return
    end

    local name = (type(info.name) == "string" and info.name ~= "") and info.name or "未命名区域"
    pcall(tip.AddLine, tip, name)
    local range = GetLevelRange(areaID)
    if range then pcall(tip.AddLine, tip, "等级 " .. range, 0.85, 0.85, 0.85) end
    local explored = IsExplored(areaID)
    if explored == false then
        pcall(tip.AddLine, tip, "未探索", 0.75, 0.65, 0.45)
    elseif explored then
        pcall(tip.AddLine, tip, "已探索", 0.65, 0.8, 0.65)
    end
    pcall(tip.Show, tip)
end

--- 覆盖层只建一次：铺在画布上、不吃鼠标（IsMouseOver 仍可用）。
local function MakeHover(wm)
    if hover then return hover end
    local canvas
    if type(wm.GetCanvasContainer) == "function" then
        local ok, c = pcall(wm.GetCanvasContainer, wm)
        if ok then canvas = c end
    end
    hover = CreateFrame("Frame", "MonetUIMapHover", wm)
    if canvas then
        hover:SetAllPoints(canvas)
    else
        hover:SetAllPoints(wm)
    end
    hover:SetFrameLevel((wm:GetFrameLevel() or 1) + 30)
    pcall(hover.EnableMouse, hover, false)
    local track = ns.Scheduler and ns.Scheduler:Profile("map:hover", "世界地图悬停取区", HoverTick) or HoverTick
    hover:SetScript("OnUpdate", track)   -- 我们自己的框，脚本槽随便用
    return hover
end

-- ---------------------------------------------------------------- 生命周期

--- 地图显示 / 更新 / 最大化切换后统一收一次（事件都延后一帧：暴雪自己的布局还在事件之后）。
local function ApplyAll()
    if not M.active then return end
    local after = _G.C_Timer and _G.C_Timer.After
    local function run()
        if not M.active then return end
        ApplyScale()
        RefreshBlobs()
        ApplyReveal(On() and DB().reveal)
        SyncGrip()
    end
    if after then pcall(after, 0, run) else run() end
end

--- 地图显示期的低频同步（稳定引用：`Widget:PollWatch` 按函数身份去重，窗口藏着时一拍都不跑）。
--- 为什么不用 `WORLD_MAP_UPDATE`：本客户端快照里**没有这个事件**（`docs/api/EVENTS.md` 只有
--- `WORLD_MAP_OPEN`），注册它等于永远不触发；地图换页 / 放大的真实信号在画布自己身上，
--- 而我们只需要"显示着的时候把状态对齐"，0.5 秒一趟、且只在开着地图时跑。
local function MapTick()
    if not M.active then return end
    local wm = MapFrame()
    if not wm then return end
    local okShown, shown = pcall(wm.IsShown, wm)
    if not okShown or not shown then
        if hover and not hoverHidden then
            hoverHidden = true
            hoverAreaId = nil
            HideHoverTip()
        end
        return
    end
    RefreshBlobs()
    ApplyReveal(On() and DB().reveal)
    SyncGrip()
end

--- 地图框第一次能拿到的时刻（LoD 包：登录时 `WorldMapFrame` 可能还不存在）把把手与轮询装上。
--- `ADDON_LOADED("Blizzard_WorldMap")` 是最早的确定信号；`WORLD_MAP_OPEN` / 登录都再兜一次。
local viewReady = false
local function Ensure()
    if viewReady or not M.active then return end
    local wm = MapFrame()
    if not wm then return end
    viewReady = true
    MakeGrip(wm)
    MakeHover(wm)
    -- 记下原生 scale 作为 100% 基准（只记一次，之后再改都是相对它算）
    local ok, s = pcall(wm.GetScale, wm)
    if ok and type(s) == "number" and s > 0 then baseScale = s end
    SyncGrip()
    if Widget and Widget.PollWatch and Widget:Readable(wm) then
        Widget:PollWatch(wm, MapTick, 0.5)
    end
end

function M:Initialize()
    Ensure()
    if not EventBus then return end
    EventBus:Register("ADDON_LOADED", function(_, addonName)
        if addonName == "Blizzard_WorldMap" then Ensure() end
    end)
    EventBus:Register("WORLD_MAP_OPEN", function() Ensure(); ApplyAll() end)
    EventBus:Register("PLAYER_ENTERING_WORLD", function() Ensure(); ApplyAll() end)
    if On() and Conflicting() and not conflictNoted then
        conflictNoted = true
        ns:Print("世界地图增强：检测到 OpenMap 正在接管地图窗口，缩放特性自动让位（其余项照常）。")
    end
end

function M:Apply()
    Ensure()
    ApplyAll()
end

function M:SetReveal(enabled)
    DB().reveal = enabled and true or false
    Ensure()
    ApplyReveal(On() and DB().reveal)
end

function M:SetEnabled(value)
    if not value then
        -- 关掉时把缩放与区域强化都还原，别把玩家留在一个 120% 的地图上
        SetMapScale(MapScale(100))
        if blobApplied then ApplyQuestBlobs(false) end
        ApplyReveal(false)
        if grip then grip:Hide() end
    else
        ApplyAll()
    end
end

-- ---------------------------------------------------------------- 自查（`/mui map`）

local function Safe(value)
    if value == nil then return "nil" end
    local ok, text = pcall(tostring, value)
    return ok and text or "secret"
end

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    if sub == "reveal" then
        local value = string.lower((rest or ""):match("^%s*%S+%s*(%S*)") or "")
        if value == "on" or value == "1" or value == "true" then
            self:SetReveal(true)
        elseif value == "off" or value == "0" or value == "false" then
            self:SetReveal(false)
        end
        ns:Print("世界地图揭示：" .. (DB().reveal and "开启" or "关闭") .. "（/reload 后仍保留）")
        return true
    end
    if sub ~= "" and sub ~= "probe" and sub ~= "diag" and sub ~= "diagnose" then return false end

    local wm = MapFrame()
    ns:Print("世界地图：" .. (wm and "已加载" or "不存在")
        .. " | 显示=" .. (wm and Safe(select(2, pcall(wm.IsShown, wm))) or "-")
        .. " | 最大化=" .. Safe(wm and IsMaximized(wm))
        .. " | 当前 scale=" .. Safe(wm and select(2, pcall(wm.GetScale, wm))))
    ns:Print("特性：缩放=" .. tostring(On()) .. "（" .. DB().percent .. "%）"
        .. " | 任务区域强化=" .. tostring(DB().questBlob)
        .. " | 区域等级悬停=" .. tostring(DB().hover)
        .. " | 地图揭示=" .. tostring(DB().reveal)
        .. " | 悬停层=" .. (hover and "已建" or "未建")
        .. " | 把手=" .. (grip and (grip:IsShown() and "显示" or "隐藏") or "未建"))
    ns:Print("与 OpenMap 冲突：" .. tostring(Conflicting()))
    ns:Print("画布 API：EnumeratePinsByTemplate=" .. Safe(wm and wm.EnumeratePinsByTemplate)
        .. " | AddDataProvider=" .. Safe(wm and wm.AddDataProvider)
        .. " | GetNormalizedCursorPosition=" .. Safe(wm and wm.GetNormalizedCursorPosition))
    local n = ApplyQuestBlobs(DB().questBlob and On() and true or false)  -- 顺手重写一遍，读回 pin 数
    ns:Print("任务区域 pin：" .. Safe(n) .. " 个（QuestBlobPinTemplate）")

    local cur = nil
    if wm and type(wm.GetMapID) == "function" then cur = select(2, pcall(wm.GetMapID, wm)) end
    local levels = _G.C_Map and _G.C_Map.GetMapLevels
    local okL, lo, hi = false, nil, nil
    if type(levels) == "function" and cur then okL, lo, hi = pcall(levels, cur) end
    ns:Print(("区域等级（原生 C_Map.GetMapLevels）：可用=%s | 当前地图=%s | 等级=%s-%s")
        :format(tostring(type(levels) == "function"), Safe(cur), Safe(lo), Safe(hi)))
    return true
end

ns:Register("Map", M)
