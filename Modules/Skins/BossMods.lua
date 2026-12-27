-- Modules/Skins/BossMods.lua
-- BOSS 计时条美化：Deadly Boss Mods（DBM）与 BigWigs。
--
-- 两者的接入方式**不同**，原因在源码里：
--   * DBM：计时段是具名框，`DBM-StatusBarTimers/DBT.lua` 的 createBarFrame 写的是
--     `CreateFrame("Frame", "DBT_Bar_" .. fCounter, smallBarsAnchor)`，子件按 `$parent` 派生
--     （`...Bar` / `...BarBackground` / `...BarName` / `...BarTimer`）。没有对外注册表，名字又是
--     按需建的 ⇒ 只能按名字扫 `DBT_Bar_<n>`，再逐个接管。
--   * BigWigs：条是 LibCandyBar 对象，框没有名字（`CreateFrame("Frame", nil, UIParent)`），
--     按名字根本扫不到。但它有官方扩展点 `BigWigsAPI:RegisterBarStyle(key, style)`
--     （Core/API.lua），样式表里的 `ApplyStyle = function(bar)` 会在**每根条每次重绘之后**回调，
--     所以我们在回调里画就永远赢，不需要轮询、也不需要钩任何方法。
--
-- 共同纪律：绝不写第三方对象的字段（一律 ns:Mark 旁表）、绝不 hook 它们的函数槽、
-- 需要"改它们的设置"时记原值（Skin:Record）以便关掉面板能还原。

local ADDON_NAME, ns = ...

local Skin   = ns.Skin
local Widget = ns.Widget
local M      = ns.Skins
local Media  = ns.Media

local GROUP = "第三方插件"

local function Mark(obj, key, value) return ns:Mark(obj, key, value) end
local function Marked(obj, key) return ns:Marked(obj, key) end

local function Palette(key)
    if type(Widget.PaletteColor) ~= "function" then return nil end
    return Widget:PaletteColor(key)
end

--- 只在字体确实不是我们要的时候才写：`SetFont` 每调一次都新建一个字体对象，
--- 在被别人反复重设的场景里逐拍无条件重写就是持续 GC。
local function EnsureFont(fs, size)
    if not fs or type(fs.GetFont) ~= "function" or type(fs.SetFont) ~= "function" then return end
    local want = Media:FontFor("pixel", size)
    local wantFlags = Media:EffectiveFlags(nil, size)
    local ok, path, gotSize, gotFlags = pcall(fs.GetFont, fs)
    if ok and path == want and gotSize == size and gotFlags == wantFlags then return end
    pcall(Skin.Font, Skin, fs, size, "pixel")
end

--- 给一根条加 1px 主题描边：我们自己的子框（CreateFrame 是全局，不往别人对象上写任何东西）。
local function BorderAround(owner, anchorTo, inset)
    if not owner or not anchorTo then return end
    if Marked(owner, "bmBorder") then return end
    local ok, border = pcall(CreateFrame, "Frame", nil, owner, "BackdropTemplate")
    if not ok or not border then return end
    Mark(owner, "bmBorder", border)
    if Widget.Own then Widget:Own(border) end
    local pad = inset or 1
    pcall(border.SetPoint, border, "TOPLEFT", anchorTo, "TOPLEFT", -pad, pad)
    pcall(border.SetPoint, border, "BOTTOMRIGHT", anchorTo, "BOTTOMRIGHT", pad, -pad)
    -- 层级要压在条之上（否则被填充盖住）；读不出来就按 1 级起步，不做算术猜测。
    local okL, level = pcall(anchorTo.GetFrameLevel, anchorTo)
    pcall(border.SetFrameLevel, border, (okL and type(level) == "number" and level or 1) + 2)
    pcall(border.EnableMouse, border, false)
    Widget:Theme(border, { thickness = 1, bgAlpha = 0, borderAlpha = 0.5 })
    return border
end

-- ============================================================
-- Deadly Boss Mods
-- ============================================================

--- DBM 的时段池在建第一根条时才起步，序号一路递增（`fCounter` 只增不减）⇒ 扫一个上限而不是取数量。
local DBM_BAR_SLOTS = 40

local function SkinDbmBar(frame)
    local okN, name = pcall(frame.GetName, frame)
    if not okN or type(name) ~= "string" then return end

    local bar = rawget(_G, name .. "Bar")
    if not bar or type(bar.SetStatusBarTexture) ~= "function" then return end

    if not Marked(bar, "bmDbBar") then
        Mark(bar, "bmDbBar", true)
        -- 填充换成我们的剖面。DBM 每次 SetBar 都会 `bar:SetStatusBarTexture(barOptions.Texture)`
        -- 把它自己的贴图写回来（DBT.lua 的 SetBar 段），所以这里必须带复检 —— 这正是
        -- Widget:StatusBar 的既有职责（它本来就在接管暴雪自己的条）。
        Widget:StatusBar(bar, { watch = 0.5 })
        BorderAround(bar, bar, 1)
    end

    -- 底色：DBM 用 SetColorTexture 画实色块（没有贴图路径，比不出来），逐拍重涂最省事。
    local bg = rawget(_G, name .. "BarBackground")
    if bg then
        local r, g, b = Palette("ambient")
        if r then pcall(bg.SetColorTexture, bg, r, g, b, 0.9) end
    end

    -- 文字：DBM 每次 SetBar 都按它自己的选项 `name:SetFont(barFont, ...)`，所以也要跟着复检。
    EnsureFont(rawget(_G, name .. "BarName"), 11)
    EnsureFont(rawget(_G, name .. "BarTimer"), 11)
end

--- 稳定引用（PollWatch 按函数身份去重）：这个函数每拍扫一遍时段池。
local function SweepDbmBars()
    if not M.active then return end
    for i = 1, DBM_BAR_SLOTS do
        local frame = rawget(_G, "DBT_Bar_" .. i)
        if frame then pcall(SkinDbmBar, frame) end
    end
end

--- DBM 的设置窗：NineSlicePanelTemplate 的金属框 + 羊皮纸，剥掉换我们的板。
--- 不做列表 / 页签的逐控件换肤 —— 那是它自己的两栏列表（左侧分类 + 右侧面板），
--- 按"页签"去换只会把可读性做坏。
local function SkinDbmOptions()
    local frame = Skin:Need("DBM_GUI_OptionsFrame")
    if not frame or Marked(frame, "bmOpt") then return end
    Mark(frame, "bmOpt", true)
    M:SkinWindow(frame, {
        noTitle = true, noClose = true, portrait = false,
        panel = { bgAlpha = 0.96 },
    })
end

local function SkinDeadlyBossMods()
    SkinDbmOptions()
    -- 条是"第一次开计时"才建的 ⇒ 常驻低频扫一遍（40 次哈希查找 / 秒，可忽略）。
    if UIParent then Widget:PollWatch(UIParent, SweepDbmBars, 1) end
    SweepDbmBars()
end

-- ============================================================
-- BigWigs
-- ============================================================

local BW_KEY  = "MonetUI"        -- LSM 里的条剖面名 + 样式键
local BW_NAME = "MonetUI 细条"    -- 样式在 BigWigs 选项里显示的名字

--- `ApplyStyle`：BigWigs 在**每根条每次重绘之后**调（Bars.lua 的 `styleToApply.ApplyStyle(bar)`），
--- 而且它在 `bar:SetTexture` / `bar:SetFont` **之后**调，所以这里写的东西不会被顶掉。
local function StyleBigWigsBar(bar)
    if type(bar) ~= "table" then return end

    -- 填充：直接给 LibCandyBar 换剖面（收的是贴图路径，掺 LSM 名字也行，这里给路径最稳）
    if type(bar.SetTexture) == "function" then
        pcall(bar.SetTexture, bar, Media:Texture("monet_barfill_gradient"))
    end

    -- 底衬
    if type(bar.SetBackgroundColor) == "function" then
        local r, g, b = Palette("ambient")
        if r then pcall(bar.SetBackgroundColor, bar, r, g, b, 0.9) end
    end

    EnsureFont(bar.candyBarLabel, 11)
    EnsureFont(bar.candyBarDuration, 11)

    local statusbar = bar.candyBarBar
    if statusbar then BorderAround(bar, statusbar, 1) end
end

--- 注册条剖面到 LibSharedMedia：BigWigs 只认 LSM 里的**名字**（`LibSharedMedia:Fetch(STATUSBAR, db.texture)`）。
local function RegisterBarMedia()
    local stub = rawget(_G, "LibStub")
    if type(stub) ~= "function" then return nil end
    local ok, lsm = pcall(stub, "LibSharedMedia-3.0", true)
    if not ok or type(lsm) ~= "table" or type(lsm.Register) ~= "function" then return nil end
    pcall(function()
        if not lsm:IsValid("statusbar", BW_KEY) then
            lsm:Register("statusbar", BW_KEY, Media:Texture("monet_barfill_gradient"))
        end
    end)
    return lsm
end

local function SkinBigWigs()
    local api = rawget(_G, "BigWigsAPI")
    local bw  = rawget(_G, "BigWigs")
    if type(api) ~= "table" or type(bw) ~= "table" then return end
    if not RegisterBarMedia() then return end

    -- ① 注册我们的条样式（官方扩展点）。老版本没有这套 API 时整个跳过，走下面的 texture 兜底。
    local hasStyle = type(api.RegisterBarStyle) == "function" and type(api.GetBarStyle) == "function"
    if hasStyle then
        local okGet, existing = pcall(api.GetBarStyle, api, BW_KEY)
        if okGet and not existing then
            pcall(api.RegisterBarStyle, api, BW_KEY, {
                barDecorationEnabled = true,
                barSpacing  = 2,
                barHeight   = 18,
                expBarHeight = 22,
                backgroundName = "None",   -- 底衬我们自己涂，不要它再叠一层 LSM 背景
                borderName  = "None",
                ApplyStyle  = StyleBigWigsBar,
                BarStopped  = function() end,
                GetStyleName = function() return BW_NAME end,
            })
        end
    end

    -- ② 让样式生效。两条都是"改它的设置"：记原值，面板关掉能还原。
    local plugin = type(bw.GetPlugin) == "function" and bw:GetPlugin("Bars", true)
    local db = type(plugin) == "table" and plugin.db and plugin.db.profile
    if type(db) ~= "table" then return end

    local changed = false
    if hasStyle then
        if db.barStyle ~= BW_KEY then
            local old = db.barStyle
            Skin:Record(function() db.barStyle = old end)
            db.barStyle = BW_KEY
            changed = true
        end
    elseif db.texture ~= BW_KEY then
        -- 老版本 BigWigs 没有 barStyle，条纹理直接读 `db.texture`（LSM 名）。
        local old = db.texture
        Skin:Record(function() db.texture = old end)
        db.texture = BW_KEY
        changed = true
    end

    -- 改完要让它自己重跑一遍配置（Bars 订阅的就是这条消息，见 Bars.lua 的 RegisterMessage）。
    if changed and type(bw.SendMessage) == "function" then
        pcall(bw.SendMessage, bw, "BigWigs_ProfileUpdate")
    end
end

-- ============================================================
-- 面板登记
-- ============================================================

-- 两个都按"插件已装"放行：没装时整档是空操作（条是懒建的，装了才有对象）。
M:Panel("dbm", {
    label = "Deadly Boss Mods", group = GROUP, apply = SkinDeadlyBossMods,
    addons = { ["DBM-Core"] = true, ["DBM-StatusBarTimers"] = true, ["DBM-GUI"] = true },
})

M:Panel("bigwigs", {
    label = "BigWigs", group = GROUP, apply = SkinBigWigs,
    -- 条样式在 BigWigs_Plugins 里；只装核心时装完插件还会再来一发 ADDON_LOADED。
    addons = { BigWigs = true, BigWigs_Plugins = true },
})
