-- Modules/ActionBars/Create.lua
-- P4.5b：建条 / 显隐 / 退出载具 / 容器解析 / 释放。排在 ActionBars.lua 之后、PetBar.lua 之前。
-- 安全片段本体一个字节都没改；这里只搬挂载它们的 Lua 代码。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local M = AB
local bars = AB.bars
local NewFrame = AB.NewFrame
local CONTAINER_TEMPLATES = AB.CONTAINER_TEMPLATES
local Locked = AB.ProtectedLocked
local BuildButton = AB.BuildButton
local LayoutBar = AB.LayoutBar
local PositionBar = AB.PositionBar
local RefreshBar = AB.RefreshBar
local ButtonSize = AB.ButtonSize
local BORDER = AB.BORDER
local CROP = AB.CROP
local Anchor = AB.Anchor
local StoredPosition = AB.StoredPosition
local BUTTONS_PER_BAR = AB.BUTTONS_PER_BAR
local Widget = ns.Widget
local Skin = ns.Skin
local RegisterStateDriver = _G.RegisterStateDriver
local UnregisterStateDriver = _G.UnregisterStateDriver

local function CreateBar(def)
    local bar = bars[def.key]
    if bar and bar.complete then return bar end
    if bar and bar.unavailable then return nil end

    local frame = bar and bar.frame
    local template
    if not frame then
        frame, template = NewFrame("Frame", "MonetUI" .. def.key, UIParent, CONTAINER_TEMPLATES,
            function(f) return type(f.WrapScript) == "function" end)
        if not frame then
            AB.buildFailure = AB.buildFailure or "header"
            return nil
        end
        -- 模板串里有 SecureHandlerStateTemplate 不等于安全处理器真的装上了：以 WrapScript 为准。
        if not template:find("SecureHandlerStateTemplate") or type(frame.WrapScript) ~= "function" then
            AB.buildFailure = AB.buildFailure or "header"
            bar = { def = def, frame = frame, buttons = {}, unavailable = true }
            bars[def.key] = bar
            pcall(frame.Hide, frame)
            return nil
        end
        bar = {
            def        = def,
            index      = def.index,
            frame      = frame,
            buttons    = {},
            visibility = def.paged and M.secure.VISIBILITY_MAIN or M.secure.VISIBILITY_OTHER,
        }
        bars[def.key] = bar
    end

    if not bar.headerReady then
        local snippetOK = pcall(frame.SetAttributeNoHandler, frame, "_onstate-page", M.secure.ON_STATE_PAGE)
        -- 初始页号也必须在安全环境里写，Lua 直接 SetAttribute 会留下脏值。
        local pageOK = pcall(frame.Execute, frame, ("self:SetAttribute('actionpage', %d)"):format(def.page))
        local levelOK = pcall(frame.SetFrameLevel, frame, def.level or 60)
        bar.headerReady = snippetOK and pageOK and levelOK and true or nil
        if not bar.headerReady then return nil end
    end

    -- 宠物条只收养暴雪按钮；姿态条同理。容器建好后，收养事务由 Apply 在自由窗口执行。
    if def.pet then
        M.petbar.BuildPetBar(bar, frame, def)
        bar.complete = true
        return bar
    end
    if def.stance then
        AB.BuildStanceBar(bar, frame, def)
        bar.complete = true
        return bar
    end

    for index = 1, (def.count or BUTTONS_PER_BAR) do
        if not BuildButton(bar, index) then
            AB.buildFailure = AB.buildFailure or "button"
            return nil
        end
    end

    if Locked() then return nil end
    if RegisterStateDriver then
        pcall(RegisterStateDriver, frame, "page", def.paged and M.secure.FULL_PAGE or tostring(def.page))
    end

    LayoutBar(bar)
    PositionBar(bar)
    M.secure.PushPageToChildren(bar)
    M.secure.PushSecureInit(bar, "action")
    M.dragdrop.EnsureDropCatcher(bar)
    bar.page = tonumber(frame:GetAttribute("actionpage")) or def.page
    RefreshBar(bar)
    bar.complete = true
    return bar
end

local function SetBarShown(bar, shown)
    if shown then
        if RegisterStateDriver then
            pcall(RegisterStateDriver, bar.frame, "visibility", bar.visibility)
        end
        pcall(bar.frame.Show, bar.frame)
    else
        if UnregisterStateDriver then
            pcall(UnregisterStateDriver, bar.frame, "visibility")
        end
        pcall(bar.frame.Hide, bar.frame)
    end

end

-- 暴雪的下车按钮长在主菜单条上，而那条已经被我们藏起来了，所以自己做一个：飞行途中请求提前
-- 落地，坐骑 / 载具里则直接下车（点击脚本参考同类插件）。

local function CreateLeaveVehicle()
    if AB.leaveVehicle then return AB.leaveVehicle end
    if not CanExitVehicle or not RegisterStateDriver then return nil end

    local frame, template = NewFrame("Frame", "MonetUIActionBarExit", UIParent, CONTAINER_TEMPLATES)
    if not frame then return nil end
    if not template:find("SecureHandlerStateTemplate") then
        pcall(frame.Hide, frame)
        return nil
    end

    local size = ButtonSize()
    frame:SetSize(size + 2 * BORDER, size + 2 * BORDER)
    Widget:Theme(frame, { thickness = BORDER, bgAlpha = 0.55 })

    -- pcall returns (ok, result): capturing only one value would leave `button` a boolean, and button:SetPoint below would index it.
    local okButton, button = pcall(CreateFrame, "CheckButton", "MonetUILeaveVehicleButton", frame,
        "SecureHandlerClickTemplate")
    if not okButton or not button then
        pcall(frame.Hide, frame)
        return nil
    end
    button:SetPoint("TOPLEFT", frame, "TOPLEFT", BORDER, -BORDER)
    button:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -BORDER, BORDER)
    button:RegisterForClicks("AnyUp")

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints(button)
    icon:SetTexture("Interface\\Vehicles\\UI-Vehicles-Button-Exit-Up")
    Skin:CropIcon(icon, CROP, 1 - CROP, CROP, 1 - CROP)

    button:SetScript("OnClick", function(self)
        if UnitOnTaxi and UnitOnTaxi("player") then
            if TaxiRequestEarlyLanding then pcall(TaxiRequestEarlyLanding) end
        elseif CanExitVehicle() and VehicleExit then
            pcall(VehicleExit)
        end
        self:SetChecked(false)
    end)

    button:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not tip then return end
        tip:SetOwner(self, "ANCHOR_RIGHT")
        tip:SetText(_G.LEAVE_VEHICLE or "离开载具")
        tip:Show()
    end)
    button:SetScript("OnLeave", function()
        local tip = _G.GameTooltip
        if tip then tip:Hide() end
    end)

    -- 能不能下车由客户端判定；这里只负责显隐。
    pcall(frame.SetAttribute, frame, "_onstate-exit", M.secure.EXIT_SNIPPET)
    pcall(RegisterStateDriver, frame, "exit", "[canexitvehicle]c;[mounted]m;n")
    if not CanExitVehicle() then frame:Hide() end

    Anchor(frame, StoredPosition({ point = "CENTER", relativeTo = "UIParent",
        relativePoint = "CENTER", x = 0, y = -300 }, "BarExit"),
        { point = "CENTER", relativeTo = "UIParent", relativePoint = "CENTER", x = 0, y = -300 })

    AB.leaveVehicle = { frame = frame, button = button, icon = icon }
    return AB.leaveVehicle
end

-- 这两条条不重画：只把暴雪的动作条从被藏起来的父框体里搬出来、缩放到和自绘按钮一样大、放到
-- 存档里的位置；图标更新、自动施法光圈、当前形态环、冷却全都还是暴雪自己的代码在管，永远不会失同步。

--- 取 def.containers 里第一个真正存在的框体（优先最外层）。
local function ResolveContainer(def)
    for _, name in ipairs(def.containers) do
        local frame = _G[name]
        if frame then return frame, name end
    end
    return nil
end

--- 零售 12.x 的姿态条 / 宠物条外面套了一层编辑模式管理的框体（StanceBar / PetActionBar）：
--- 直接搬它会被暴雪的布局改回去，还会把框体弄成"强污染"（暴雪自己再动它就报
--- ADDON_ACTION_BLOCKED 一片刷屏）。真正装按钮的是里面的按钮容器
--- （StanceBarButtonContainer1…），它们不受布局管：搬容器，外层框体留在原地（它没有美术）。
---
--- 注意每个容器**只装一个按钮**（1..10 号各一个），而且都锚在外层壳的 BOTTOMLEFT 上、按 32
--- 递增排开。所以不能只搬 1 号容器 —— 2..10 号还挂在壳的老位置上，表现就是"宠物条 /
--- 姿态条只显示一个按钮"。这里把整串容器都取出来，由调用方按 1 号的位置重新排。

--- 把 1 号之外的容器串到 1 号旁边：宠物条右对齐、往左长，姿态条往右长。
---
--- 间距要换算成**壳的虚拟坐标系**里的单位：外面看着 30（自绘按钮 28 + 间隙 2），而这一串容器
--- 带着 0.9333 的缩放，真实落点 = 虚拟 × scale，所以虚拟步距 = 30 / scale ≈ 32.14。
--- 写死 32（暴雪自己的值）会让 10 个按钮累计右偏 1.2 个单位 —— 肉眼能看出来。

--- 受保护写入的"签名"：只有这些值变了，才值得去碰暴雪的受保护框体。

--- 已经就位了吗：签名一致 + 实测锚点/步距/缩放都没被暴雪动过。
--- 这里只读不写（GetPoint / GetScale），所以每来一个宠物事件都问一遍也不产生任何 BLOCKED。


--- 放开接管：交还给暴雪原来的大小。位置留给下一次暴雪的排版去纠正，因为插件不能替暴雪写它自己的布局。
-- 缩放归 1：交还后的宠物条不再是自绘按钮的大小，像素环的点距要按未缩放重算（见 SyncPetGlow）。
local function ReleaseBar(entry)
    local bar = entry and entry.frame
    if not bar then return end
    pcall(bar.SetScale, bar, 1)
    entry.scale = 1
    -- 接管时把壳的鼠标关掉了（它 1303×1193，会把屏幕中间整块吃掉），交还时要开回来，
    -- 否则退回暴雪宠物条之后那圈按钮点不动。
    if not InCombatLockdown() then
        pcall(bar.EnableMouse, bar, true)
    end
end

AB.CreateBar = CreateBar
AB.SetBarShown = SetBarShown
AB.CreateLeaveVehicle = CreateLeaveVehicle
AB.ResolveContainer = ResolveContainer
AB.ReleaseBar = ReleaseBar
