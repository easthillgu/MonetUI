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
--
-- 2026-12-08 第二次实机修正：隔间注册表只有 1 条（无限工坊）。也就是说本机真正"散在小地图边缘"
-- 的第三方图标既不在 LibDBIcon（这台没装/没加载），也没登记隔间 —— 它们是插件自己
-- `CreateFrame` 挂到 `Minimap` 上的。于是补第三路：**扫结构**（`Minimap`/`MinimapCluster` 的子框，
-- 有 OnClick、不是暴雪那几颗、不是我们的），按用户点名的做法处理 ——
-- 「代理按钮 + 压 alpha」：真框一个字节都不搬，只 alpha 0 + `EnableMouse(false)`（原值记在
-- 我们自己的弱键旁表里，关模块时还原），抽屉里点代理行时转调 `真框:Click(鼠标键)`。

local ADDON_NAME, ns = ...

local Widget = ns.Widget
local Secrets = ns.Secrets
local Scheduler = ns.Scheduler
local EventBus = ns.EventBus

local M = { name = "MinimapDrawer" }
ns.MinimapDrawer = M

local COLS      = 6
local CELL      = 24
local GAP       = 4
local PAD       = 8
local HEADER    = 20
local MAX_ROWS  = 8

local button      -- 兜底入口（没有暴雪收纳按钮时才用；有收纳按钮时被透明覆盖层取代）
local overlay     -- 盖在暴雪「插件收纳」按钮上的透明入口（2026-12-08 合并：不再并排多一颗 ▦）
local compartmentMousePrior
local Anchor      -- 前向声明：Layout 在它定义之前就要用（写成全局 nil 会静默掉锚点）
local AnchorTick  -- 同上：2 秒轮询在它定义之前就已经在跑
local panel
local catcher
local rows = {}   -- 复用的行按钮
local entries = {}  -- 本次打开时的数据对象快照

local function DB()
    local root = ns:DB()
    local m = root.minimap
    if type(m) ~= "table" then m = {} root.minimap = m end
    if m.drawer == nil then m.drawer = true end
    if m.drawerScatter == nil then m.drawerScatter = true end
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
    if type(stub) ~= "table" then return nil end
    local get = stub.GetLibrary
    if type(get) == "function" then
        local ok, lib = pcall(get, stub, "LibDBIcon-1.0", true)
        if ok and type(lib) == "table" then return lib end
    end
    -- 兜底：直接看库注册表（`GetLibrary` 在某些 LibStub 变体上会因 silent 语义返回 nil）。
    local libs = stub.libs
    if type(libs) == "table" and type(libs["LibDBIcon-1.0"]) == "table" then
        return libs["LibDBIcon-1.0"]
    end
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

-- ------------------------------------------------- 散落按钮（不用 LibDBIcon 的插件）
--
-- 有一批插件（本机的 Questie / Polestar / DungeonMaster / WoWBridge / QuestChainTip / OpenMap …）
-- 自己 `CreateFrame` 一颗按钮挂在小地图上，既不在 `LibDBIcon.objects` 里、也没进隔间注册表，
-- 所以"按库名单收"永远收不到它们。这一路改成**看结构**：扫 `Minimap` / `MinimapCluster`
-- 的子框，凡是"有 OnClick 脚本、不是暴雪自己那几颗、也不是我们自己的"就算第三方图标。
-- 处理方式仍是"代理 + 压 alpha"：真框不搬、不 SetParent、不写它的字段（旁表记原值），
-- 只是 alpha 压到 0 + 关掉鼠标命中；点击由抽屉里的代理行转调 `frame:Click(鼠标键)`。

local BLIZZARD_MINIMAP = {
    MinimapZoomIn = true, MinimapZoomOut = true, MinimapNorthTag = true,
    MiniMapTracking = true, MiniMapTrackingButton = true, MiniMapTrackingFrame = true,
    MiniMapMailFrame = true, MiniMapMailIcon = true, GameTimeFrame = true,
    ExpansionLandingPageMinimapButton = true, AddonCompartmentFrame = true,
    MinimapBackdrop = true, MinimapBorder = true, MinimapCompassTexture = true,
    MinimapButtonFrame = true, MinimapCluster = true, Minimap = true,
}

local function NameOf(frame)
    if type(frame) ~= "table" or type(frame.GetName) ~= "function" then return nil end
    local ok, name = pcall(frame.GetName, frame)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

local function IsObjectType(frame, kind)
    if type(frame) ~= "table" or type(frame.IsObjectType) ~= "function" then return false end
    local ok, value = pcall(frame.IsObjectType, frame, kind)
    if not ok then return false end
    return Secrets.Bool(value, false)
end

local function HasOnClick(frame)
    if type(frame) ~= "table" or type(frame.GetScript) ~= "function" then return false end
    local ok, fn = pcall(frame.GetScript, frame, "OnClick")
    return ok and type(fn) == "function"
end

--- 框上第一张有贴图的纹理（图标按钮都是这么画的）。只取路径，不持有别人的纹理对象。
local function FirstTexture(frame)
    if type(frame) ~= "table" or type(frame.GetRegions) ~= "function" then return nil end
    local ok, regions = pcall(frame.GetRegions, frame)
    if not ok or type(regions) ~= "table" then return nil end
    for i = 1, #regions do
        local region = regions[i]
        if IsObjectType(region, "Texture") then
            local okG, tex = pcall(region.GetTexture, region)
            if okG and tex ~= nil then return tex end
        end
    end
    return nil
end

-- 以框为弱键的旁表：不往别人的框上写字段（本仓硬规矩），也不让这张表拦住它们被回收。
local suppressed = setmetatable({}, { __mode = "k" })

local function Remember(frame)
    local rec = suppressed[frame]
    if rec then return rec end
    rec = { alpha = 1, mouse = true }
    local okA, alpha = pcall(frame.GetAlpha, frame)
    if okA then rec.alpha = alpha end
    local okM, mouse = pcall(frame.IsMouseEnabled, frame)
    if okM then rec.mouse = Secrets.Bool(mouse, true) end
    suppressed[frame] = rec
    return rec
end

local function SuppressScattered(frame)
    Remember(frame)
    pcall(frame.SetAlpha, frame, 0)
    if pcall(frame.IsMouseEnabled, frame) then pcall(frame.EnableMouse, frame, false) end
end

local function RestoreScattered()
    for frame, rec in pairs(suppressed) do
        pcall(frame.SetAlpha, frame, rec.alpha)
        if rec.mouse then pcall(frame.EnableMouse, frame, true) end
    end
    suppressed = setmetatable({}, { __mode = "k" })
end

--- 扫小地图上的第三方按钮。`visibleOnly` 为真时只收"当前显示着"的（代理列表要这些）。
local function ScanScattered(visibleOnly)
    local out = {}
    local seen = {}
    local function Walk(parent)
        if type(parent) ~= "table" or type(parent.GetChildren) ~= "function" then return end
        local ok, kids = pcall(parent.GetChildren, parent)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local frame = kids[i]
            if type(frame) == "table" and not seen[frame] then
                seen[frame] = true
                local name = NameOf(frame)
                local ours = name and name:find("^MonetUI") ~= nil
                if not ours and not (name and BLIZZARD_MINIMAP[name])
                    and IsObjectType(frame, "Button") and HasOnClick(frame) then
                    local shown = true
                    if visibleOnly then
                        local okS, value = pcall(frame.IsShown, frame)
                        shown = okS and Secrets.Bool(value, false) or false
                    end
                    if shown then
                        out[#out + 1] = {
                            frame = frame,
                            label = name or "插件按钮",
                            icon = FirstTexture(frame),
                        }
                    end
                end
            end
        end
    end
    Walk(_G.Minimap)
    Walk(_G.MinimapCluster)
    return out
end

local suppressSubId

local function ScatterOn()
    return DB().drawerScatter ~= false
end

local function SuppressTick()
    if not On() then return end
    -- 入口（把自己盖到暴雪收纳按钮上）也要在这里纠一次：那个框可能被换对象/搬位置。
    if AnchorTick then AnchorTick() end
    if not ScatterOn() then return end
    local list = ScanScattered(false)
    for i = 1, #list do SuppressScattered(list[i].frame) end
end

local function StartSuppress()
    SuppressTick()
    if not suppressSubId then
        -- 插件迟建按钮、或者它自己 Refresh 又把图标亮回来，都靠这条低频轮询纠回（只遍历子框，很便宜）。
        suppressSubId = Scheduler:Every(2000, SuppressTick, "小地图:抽屉散落图标")
    end
end

local function StopSuppress()
    if suppressSubId then
        Scheduler:Unregister(suppressSubId)
        suppressSubId = nil
    end
    RestoreScattered()
end

--- 收集条目：LibDBIcon 注册表（有就用）+ 客户端隔间注册表 + 散落在小地图上的第三方按钮。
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

    -- 散落在小地图上的第三方按钮：标签就是框名（无名时给个序号），图标取它自己的贴图。
    local scatter = ScanScattered(false)
    for i = 1, #scatter do
        local item = scatter[i]
        local label = item.label
        if seen[label] then label = label .. " #" .. i end
        if not seen[label] then
            seen[label] = true
            out[#out + 1] = {
                label = label,
                icon = item.icon,
                tip = nil,
                call = function(_, mouseButton)
                    -- 真按钮是别人的框：不搬它，只让客户端替我们点一下（C 侧 Click 会走它自己的 OnClick）。
                    return item.frame:Click(mouseButton)
                end,
            }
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
    -- 2026-12-08 实机判例：这里原来是 FULLSCREEN，而面板是 DIALOG —— 客户端的分层是
    -- BACKGROUND < LOW < MEDIUM < HIGH < DIALOG < **FULLSCREEN** < TOOLTIP，
    -- 于是"点面板外关闭"的接住器盖在面板**上面**，点图标只会把抽屉关掉，
    -- 一颗插件都点不开（而且零报错）。两层放进同一 strata、靠 frame level 分先后。
    catcher:SetFrameStrata("DIALOG")
    catcher:SetFrameLevel(1)
    catcher:EnableMouse(true)
    catcher:SetScript("OnMouseDown", function() M:Hide() end)
    catcher:Hide()
    return catcher
end

local function MakeRow(parent, index)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(CELL, CELL)
    btn:RegisterForClicks("AnyUp")   -- 左键开面板、右键调试窗这类条目都要接得到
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
    panel:SetFrameLevel(50)   -- 高出接住器（level 1），否则点击全被"点外面关闭"吞掉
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

    -- 面板挂在入口左上方：小地图在右上角，飞出方向朝内，不会顶出屏幕。
    local anchor = Anchor()
    panel:ClearAllPoints()
    if anchor then
        panel:SetPoint("BOTTOMRIGHT", anchor, "TOPRIGHT", 0, 6)
    else
        panel:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMRIGHT", -200, 200)
    end
end

function M:Show()
    if not On() then return end
    local host = EnsurePanel()
    entries = Collect()
    if #entries == 0 then
        ns:Print("抽屉里没有条目：LibDBIcon / 隔间注册表都空，小地图上也没扫到第三方按钮。")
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

--- 兜底入口：没有暴雪收纳按钮时才画一颗独立的小按钮。
local function MakeButton()
    if button then return button end
    local anchor = _G.Minimap
    if not anchor then return nil end

    button = CreateFrame("Button", "MonetUIMinimapDrawerButton", UIParent, "BackdropTemplate")
    button:SetSize(18, 18)
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.55, borderAlpha = 1 })
    button:SetPoint("TOPLEFT", anchor, "TOPLEFT", -4, 4)
    button:SetFrameStrata("MEDIUM")

    local text = Widget:Font(button, 10, "pixel", "edge", "CENTER")
    text:SetPoint("CENTER", button, "CENTER", 0, 0)
    text:SetText("▦")

    button:SetScript("OnClick", function() M:Toggle() end)
    button:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not tip then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, "插件收纳（点开插件图标）")
        pcall(tip.Show, tip)
    end)
    button:SetScript("OnLeave", HideTip)
    return button
end

--- 把暴雪收纳按钮的鼠标收掉（它自己那张列表我们不用了，改由抽屉出图）。
--- 只动 EnableMouse，不碰 alpha/尺寸/badge —— Buttons.lua 那颗徽章还挂在这个框上，得留着。
local function CompartmentMouse(enabled)
    local frame = _G.AddonCompartmentFrame
    if not frame or type(frame.EnableMouse) ~= "function" then return end
    if compartmentMousePrior == nil then
        local ok, mouse = pcall(frame.IsMouseEnabled, frame)
        compartmentMousePrior = ok and Secrets.Bool(mouse, true) or true
    end
    pcall(frame.EnableMouse, frame, enabled)
end

local overlayFor  -- 覆盖层当前跟的是哪个框（框被换成新对象时才重挂）

--- 盖在收纳按钮上的透明入口：位置/尺寸每次同步都跟它对齐（别的模块会搬它）。
local function EnsureOverlay(anchor)
    if not overlay then
        overlay = CreateFrame("Button", "MonetUIMinimapDrawerEntry", UIParent)
        overlay:SetFrameStrata("MEDIUM")
        overlay:SetScript("OnClick", function() M:Toggle() end)
        overlay:SetScript("OnEnter", function(self)
            local tip = _G.GameTooltip
            if not tip then return end
            pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
            pcall(tip.AddLine, tip, "插件收纳")
            pcall(tip.AddLine, tip, "左键展开插件图标（6 列）", 0.75, 0.75, 0.75)
            pcall(tip.Show, tip)
        end)
        overlay:SetScript("OnLeave", HideTip)
    end
    if overlayFor == anchor and overlay:IsShown() then return overlay end
    overlay:ClearAllPoints()
    overlay:SetAllPoints(anchor)
    local ok, level = pcall(anchor.GetFrameLevel, anchor)
    if ok and type(level) == "number" then overlay:SetFrameLevel(level + 5) end
    overlayFor = anchor
    return overlay
end

--- 低频纠偏：收纳按钮被换成新对象、或者它的显隐变了，这里补一次（不动别的状态）。
local CompartmentShown

AnchorTick = function()
    if not On() then return end
    local compartment = _G.AddonCompartmentFrame
    if not compartment or not CompartmentShown() then
        if overlay and overlay:IsShown() then overlay:Hide() end
        if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
        if not button then MakeButton() end
        if button and not button:IsShown() then button:Show() end
        return
    end
    if button and button:IsShown() then button:Hide() end
    EnsureOverlay(compartment)
    if not overlay:IsShown() then overlay:Show() end
    CompartmentMouse(false)
end

Anchor = function()
    local compartment = _G.AddonCompartmentFrame
    if overlay and overlay:IsShown() and compartment then return overlay end
    if button and button:IsShown() then return button end
    if compartment then return compartment end
    return button
end

--- 收纳按钮现在显示着没有（Minimap 模块可以把它整颗关掉，那时覆盖层也不能留在原地吃点击）。
CompartmentShown = function()
    local frame = _G.AddonCompartmentFrame
    if not frame then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    if not ok then return false end
    return Secrets.Bool(shown, false)
end

local function Sync()
    local want = On()
    local compartment = _G.AddonCompartmentFrame
    if want then
        if compartment and CompartmentShown() then
            -- 合并模式：入口就是收纳那颗按钮本身，不再并排多一颗 ▦。
            if button and button:IsShown() then button:Hide() end
            EnsureOverlay(compartment):Show()
            CompartmentMouse(false)
        else
            if overlay then overlay:Hide() end
            if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
            if not button then MakeButton() end
            if button and not button:IsShown() then button:Show() end
        end
        StartSuppress()
    else
        M:Hide()
        StopSuppress()
        if overlay then overlay:Hide() end
        if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
        if button and button:IsShown() then button:Hide() end
    end
end

function M:Initialize()
    Sync()
    if not EventBus then return end
    -- 登录只派发一次而模块跨帧初始化：直接订阅 PLAYER_LOGIN 会永久错过（init-login-gate）。
    if ns.OnLogin then ns:OnLogin(Sync) end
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
    -- `click <序号>`：不开面板直接触发第 n 条（查"点了没反应"用，成功/失败都会印）。
    if sub == "click" then
        local index = tonumber(((rest or ""):match("^%s*%S+%s+(%d+)")) or "")
        if not index then
            ns:Print("用法：/mui minimapdrawer click <序号>（序号见 probe 的列表）")
            return true
        end
        local list = Collect()
        local entry = list[index]
        if not entry then
            ns:Print(("没有第 %d 条（当前共 %d 条）"):format(index, #list))
            return true
        end
        local ok, err = pcall(entry.call, entry.host or panel, "LeftButton")
        ns:Print(("触发 #%d %s：%s"):format(index, tostring(entry.label), ok and "已调用" or tostring(err)))
        return true
    end
    if sub ~= "" and sub ~= "probe" and sub ~= "diag" and sub ~= "scan" then return false end
    local lib = LibDBIcon()
    local count = 0
    if lib and type(lib.objects) == "table" then
        for _ in pairs(lib.objects) do count = count + 1 end
    end
    local frame = CompartmentFrame()
    local regs = frame and frame.registeredAddons
    local regCount = type(regs) == "table" and #regs or 0
    local scatter = ScanScattered(false)
    local entryState
    if overlay and overlay:IsShown() then
        entryState = "收纳按钮上（合并）"
    elseif button and button:IsShown() then
        entryState = "独立 ▦（兜底）"
    else
        entryState = "未建/隐藏"
    end
    ns:Print("抽屉：开关=" .. tostring(DB().drawer)
        .. " | 生效=" .. tostring(On())
        .. " | 入口=" .. entryState
        .. " | 收纳按钮鼠标=" .. tostring(_G.AddonCompartmentFrame and compartmentMousePrior)
        .. " | 面板=" .. (panel and (panel:IsShown() and "打开" or "已建") or "未建"))
    ns:Print("LibDBIcon=" .. (lib and "有" or "**没有**")
        .. " | objects=" .. count
        .. " | 隔间=" .. (frame and "有" or "没有")
        .. " | 隔间条目=" .. regCount
        .. " | 散落按钮=" .. #scatter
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
    -- `scan`：把扫到的散落按钮逐颗印出来（判据：我们是否会把它压掉 + 它现在的可见性）。
    if sub == "scan" then
        if #scatter == 0 then
            ns:Print("  散落按钮：一颗都没扫到（Minimap / MinimapCluster 的子框里没有带 OnClick 的第三方按钮）。")
        end
        for i = 1, #scatter do
            local item = scatter[i]
            local f = item.frame
            local okS, shown = pcall(f.IsShown, f)
            local okZ, width = pcall(f.GetWidth, f)
            local okZ2, height = pcall(f.GetHeight, f)
            local okA, alpha = pcall(f.GetAlpha, f)
            ns:Print(("  %d. %s · 显示=%s · 尺寸=%sx%s · alpha=%s · 图标=%s · 已压=%s"):format(
                i, item.label,
                okS and tostring(Secrets.Bool(shown, false)) or "读不出",
                okZ and tostring(math.floor(width + 0.5)) or "?",
                okZ2 and tostring(math.floor(height + 0.5)) or "?",
                okA and tostring(alpha) or "?",
                item.icon and "有" or "无",
                tostring(suppressed[f] ~= nil)))
        end
    end
    return true
end

ns:Register("MinimapDrawer", M)
