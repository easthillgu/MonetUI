-- Modules/Minimap/Drawer.lua
-- 小地图「LDB 抽屉」：把 LibDBIcon 那批第三方图标收进一个 6 列飞出面板，点一下就触发原插件。
--
-- 为什么不是"搬框"：本仓硬规矩是不 SetParent 别人的框、不替别人排版（Rurutia 那课）。
-- 这里改成"读数据 + 代点"：
--   · 名单来自 `LibStub("LibDBIcon-1.0").objects`（每项带 `dataObject.icon / OnClick /
--     OnTooltipShow`），不是我们自己维护的插件名单；
--   · 点击时按 LDB 契约调 `dataObject.OnClick(button, mouseButton)` —— 这正是 LibDBIcon
--     自己那颗小地图按钮在做的事，我们只是换了个入口；
--   · 小地图上那批图标由 Buttons.lua 的收录逻辑压掉（登记进客户端隔间 + Hide），
--     抽屉是**第二条**入口，不改变收纳行为。不含 LibDBIcon 的插件（直接往
--     `AddonCompartmentFrame:RegisterAddon` 登记的那些）仍走客户端自己的隔间按钮。
--
-- 2026-12-08 实机修正：**本客户端没有 LibDBIcon**（`/mui minimapdrawer probe` → `LibDBIcon=没有`），
-- 第三方图标全是插件自己往 `AddonCompartmentFrame:RegisterAddon(...)` 登记的（TOC 的
-- `## AddonCompartmentFunc` 那条路）。所以名单有第二个来源：隔间注册表
-- `AddonCompartmentFrame.registeredAddons`（条目带 `text / icon / func`）。
-- 那边同样只"读数据 + 代点"，不建代理去点别人的按钮、不搬框：
-- 点击就是调条目自己的 `func(按钮, 鼠标键)` —— 客户端点隔间里的按钮时做的也是这一句。
--
-- 面板每次打开都重建行：图标数量/顺序会随插件加载变化，缓存一份反而会显示过期条目。

local ADDON_NAME, ns = ...

local Widget = ns.Widget
local Secrets = ns.Secrets
local EventBus = ns.EventBus

local M = { name = "MinimapDrawer" }
ns.MinimapDrawer = M

local COLS      = 6
local CELL      = 24
local GAP       = 4
local PAD       = 8
local HEADER    = 20
local MAX_ROWS  = 8

local button      -- 小地图边上的入口
local panel
local catcher
local rows = {}   -- 复用的行按钮
local entries = {}  -- 本次打开时的数据对象快照

local function DB()
    local root = ns:DB()
    local m = root.minimap
    if type(m) ~= "table" then m = {} root.minimap = m end
    if m.drawer == nil then m.drawer = true end
    return m
end

local function On()
    -- 不读 M.active：Core 只在"模块开始跑"之后才置它，而 Sync 在 PLAYER_LOGIN 就可能被调；
    -- 关掉模块时 Core 会走 SetEnabled(false) 把入口收掉，所以这里只看设置与 Minimap 模块。
    if DB().drawer == false then return false end
    local minimap = ns:GetModule("Minimap")
    if minimap and minimap.active == false then return false end
    return true
end

local function LibDBIcon()
    local stub = _G.LibStub
    if type(stub) ~= "table" or type(stub.GetLibrary) ~= "function" then return nil end
    local ok, lib = pcall(stub.GetLibrary, stub, "LibDBIcon-1.0", true)
    if ok and type(lib) == "table" then return lib end
    return nil
end

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

--- 客户端隔间注册表。条目字段按客户端实际给的取（`text / icon / func` 是文档口径，
--- 另外几个名字当兜底 —— 同一个字段在不同客户端版本换过名，取到哪个算哪个）。
local function CompartmentFrame()
    local frame = _G.AddonCompartmentFrame
    if type(frame) ~= "table" then return nil end
    return frame
end

--- 名字里带 Atles 的贴图当 atlas 处理（`SetTexture` 认不了 atlas 会把画面留空）。
local function SetEntryIcon(texture, icon)
    if type(icon) ~= "string" or icon == "" then
        texture:SetTexture(FALLBACK_ICON)
        return
    end
    if icon:find("^%d+:%d+") or not icon:find("[/\\]") then
        -- 不是文件路径 → 当 atlas 试一次；失败再退回问号图标（不留空框）。
        local ok = pcall(texture.SetAtlas, texture, icon)
        if not ok then texture:SetTexture(FALLBACK_ICON) end
        return
    end
    texture:SetTexture(icon)
end

--- 收集条目：LibDBIcon 注册表（有就用）+ 客户端隔间注册表（本客户端的主要来源）。
local function Collect()
    local out = {}
    local seen = {}

    local lib = LibDBIcon()
    if lib and type(lib.objects) == "table" then
        for name, object in pairs(lib.objects) do
            local data = type(object) == "table" and object.dataObject or nil
            if type(data) == "table" and data.icon ~= nil and type(data.OnClick) == "function" then
                local label = type(data.label) == "string" and data.label or name
                local host = type(lib.GetMinimapButton) == "function"
                    and lib:GetMinimapButton(name) or nil
                seen[label] = true
                out[#out + 1] = {
                    label = label,
                    icon = data.icon,
                    host = host,
                    tip = type(data.OnTooltipShow) == "function" and data.OnTooltipShow or nil,
                    call = function(btn, mouseButton)
                        return data.OnClick(btn, mouseButton)
                    end,
                }
            end
        end
    end

    local frame = CompartmentFrame()
    local regs = frame and frame.registeredAddons
    if type(regs) == "table" then
        for i = 1, #regs do
            local entry = regs[i]
            if type(entry) == "table" then
                local label = (type(entry.text) == "string" and entry.text)
                    or (type(entry.name) == "string" and entry.name)
                    or nil
                local fn = entry.func or entry.click or entry.OnClick or entry.onClick
                local icon = entry.icon or entry.texture or entry.atlas
                if label and type(fn) == "function" and not seen[label] then
                    seen[label] = true
                    out[#out + 1] = {
                        label = label,
                        icon = icon,
                        -- 隔间条目没有 tooltip 回调，只有那行文字，悬停时我们自己写。
                        tip = nil,
                        call = function(host, mouseButton)
                            return fn(host, mouseButton)
                        end,
                    }
                end
            end
        end
    end

    table.sort(out, function(a, b) return tostring(a.label) < tostring(b.label) end)
    return out
end

-- ---------------------------------------------------------------- 界面

local function HideTip()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

local function ShowTip(owner, entry)
    local tip = _G.GameTooltip
    if not tip then return end
    local ok = false
    if type(entry.tip) == "function" then
        -- LDB 契约：由插件自己往 GameTooltip 里写字
        pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
        ok = pcall(entry.tip, tip)
    end
    if not ok then
        pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, tostring(entry.label))
        pcall(tip.AddLine, tip, "左键触发 · 右键多数插件是打开设置", 0.75, 0.75, 0.75)
    end
    pcall(tip.Show, tip)
end

local function Click(owner, entry, mouseButton)
    if type(entry.call) ~= "function" then return end
    -- LDB 那批插件习惯把"触发用的按钮"当 self 收（有的会读它的位置画菜单），
    -- 所以优先给库自己那颗小地图按钮；隔间条目给我们的代理按钮即可（客户端也是这么传的）。
    local host = entry.host or owner
    local ok, err = pcall(entry.call, host, mouseButton or "LeftButton")
    if not ok then
        ns:Print("触发 " .. tostring(entry.label) .. " 失败：" .. tostring(err))
    end
    M:Hide()
end

local function MakeCatcher()
    if catcher then return catcher end
    catcher = CreateFrame("Frame", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    catcher:SetFrameStrata("FULLSCREEN")
    catcher:EnableMouse(true)
    catcher:SetScript("OnMouseDown", function() M:Hide() end)
    catcher:Hide()
    return catcher
end

local function MakeRow(parent, index)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(CELL, CELL)
    Widget:Theme(btn, { thickness = 1, bgAlpha = 0.28, borderAlpha = 0.9 })
    btn.icon = btn:CreateTexture(nil, "ARTWORK")
    btn.icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 2, -2)
    btn.icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
    btn.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    btn:SetScript("OnEnter", function(self)
        if self.entry then ShowTip(self, self.entry) end
    end)
    btn:SetScript("OnLeave", HideTip)
    btn:SetScript("OnClick", function(self, mouseButton)
        if self.entry then Click(self, self.entry, mouseButton) end
    end)
    rows[index] = btn
    return btn
end

local function EnsurePanel()
    if panel then return panel end
    panel = CreateFrame("Frame", "MonetUIMinimapDrawer", UIParent, "BackdropTemplate")
    Widget:Theme(panel, { thickness = 1, bgAlpha = 0.96, borderAlpha = 1 })
    panel:SetFrameStrata("DIALOG")
    panel:EnableMouse(true)
    panel:SetClampedToScreen(true)

    local title = Widget:Font(panel, 11, "pixel", "bright", "LEFT")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, -5)
    title:SetText("插件")

    local close = Widget:CloseButton(panel, 14)
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() M:Hide() end)

    panel:Hide()
    return panel
end

--- 按条目数重排 6 列网格（每次打开都做：条目会随插件加载变化）。
local function Layout()
    local count = #entries
    if count > COLS * MAX_ROWS then count = COLS * MAX_ROWS end
    local shownRows = math.max(1, math.ceil(count / COLS))
    local width = PAD * 2 + COLS * CELL + (COLS - 1) * GAP
    local height = HEADER + shownRows * CELL + (shownRows - 1) * GAP + PAD
    panel:SetSize(width, height)

    for i = 1, COLS * MAX_ROWS do
        local row = rows[i]
        local entry = entries[i]
        if entry then
            row = row or MakeRow(panel, i)
            local col = (i - 1) % COLS
            local line = math.floor((i - 1) / COLS)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + col * (CELL + GAP),
                -(HEADER + line * (CELL + GAP)))
            row.entry = entry
            SetEntryIcon(row.icon, entry.icon)
            row:Show()
        elseif row then
            row.entry = nil
            row:Hide()
        end
    end

    -- 面板挂在入口按钮左上方：小地图在右上角，飞出方向朝内，不会顶出屏幕。
    panel:ClearAllPoints()
    panel:SetPoint("BOTTOMRIGHT", button, "TOPRIGHT", 0, 6)
end

function M:Show()
    if not On() then return end
    local host = EnsurePanel()
    entries = Collect()
    if #entries == 0 then
        ns:Print("抽屉里没有条目：LibDBIcon 与客户端隔间注册表都空着。")
        return
    end
    Layout()
    MakeCatcher():Show()
    host:Show()
end

function M:Hide()
    if panel then panel:Hide() end
    if catcher then catcher:Hide() end
    HideTip()
end

function M:Toggle()
    if panel and panel:IsShown() then
        M:Hide()
    else
        M:Show()
    end
end

-- ---------------------------------------------------------------- 入口按钮

local function MakeButton()
    if button then return button end
    local anchor = _G.AddonCompartmentFrame or _G.Minimap
    if not anchor then return nil end

    button = CreateFrame("Button", "MonetUIMinimapDrawerButton", UIParent, "BackdropTemplate")
    button:SetSize(18, 18)
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.55, borderAlpha = 1 })
    if anchor == _G.AddonCompartmentFrame then
        button:SetPoint("RIGHT", anchor, "LEFT", -4, 0)
    else
        button:SetPoint("TOPLEFT", anchor, "TOPLEFT", -4, 4)
    end
    button:SetFrameStrata("MEDIUM")

    local text = Widget:Font(button, 10, "pixel", "edge", "CENTER")
    text:SetPoint("CENTER", button, "CENTER", 0, 0)
    text:SetText("▦")

    button:SetScript("OnClick", function() M:Toggle() end)
    button:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not tip then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, "插件抽屉（客户端隔间 + LibDBIcon）")
        pcall(tip.Show, tip)
    end)
    button:SetScript("OnLeave", HideTip)
    return button
end

local function Sync()
    local want = On()
    if want then
        if not button then MakeButton() end
        if button and not button:IsShown() then button:Show() end
    else
        M:Hide()
        if button and button:IsShown() then button:Hide() end
    end
end

function M:Initialize()
    Sync()
    if not EventBus then return end
    EventBus:Register("PLAYER_LOGIN", Sync)
    -- 插件隔间 / 小地图按钮集通常在别的插件初始化完之后才齐：进世界再补一次入口。
    EventBus:Register("PLAYER_ENTERING_WORLD", Sync)
    EventBus:Register("MONETUI_MODULE_STATE_CHANGED", function(_, name)
        if name == "Minimap" then Sync() end
    end)
end

function M:SetEnabled(value)
    if not value then M:Hide() end
    Sync()
end

-- ---------------------------------------------------------------- 自查（`/mui drawer`）

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    if sub ~= "" and sub ~= "probe" and sub ~= "diag" then return false end
    local lib = LibDBIcon()
    local count = 0
    if lib and type(lib.objects) == "table" then
        for _ in pairs(lib.objects) do count = count + 1 end
    end
    local frame = CompartmentFrame()
    local regs = frame and frame.registeredAddons
    local regCount = type(regs) == "table" and #regs or 0
    ns:Print("抽屉：开关=" .. tostring(DB().drawer)
        .. " | 生效=" .. tostring(On())
        .. " | 入口=" .. (button and (button:IsShown() and "显示" or "隐藏") or "未建")
        .. " | 面板=" .. (panel and (panel:IsShown() and "打开" or "已建") or "未建"))
    ns:Print("LibDBIcon=" .. (lib and "有" or "**没有**")
        .. " | objects=" .. count
        .. " | 隔间=" .. (frame and "有" or "没有")
        .. " | 隔间条目=" .. regCount
        .. " | 可用条目=" .. #Collect())
    -- 隔间注册表的结构每版客户端都可能改字段名，这里把前几条的真实字段印出来，
    -- 省掉"猜字段 → 再要一次输出"的两个来回。
    if regCount > 0 then
        for i = 1, math.min(regCount, 5) do
            local e = regs[i]
            if type(e) == "table" then
                local keys = {}
                for k in pairs(e) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                ns:Print(("  #%d text=%s · icon=%s · func=%s · registerForAnyClick=%s · 字段=[%s]"):format(
                    i, tostring(e.text), tostring(e.icon), type(e.func),
                    tostring(e.registerForAnyClick), table.concat(keys, ",")))
            else
                ns:Print(("  #%d 不是表：%s"):format(i, type(e)))
            end
        end
    end
    return true
end

ns:Register("MinimapDrawer", M)
