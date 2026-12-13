-- Modules/Skins/CooldownViewer.lua
-- 冷却管理器（Blizzard_CooldownViewer）A 档：**只改已有 region 的静态外观**，不新增子框、不动几何。
--
-- 驱动方式：**事件驱动 + 即时整趟**，没有定时器、没有 hook。
--   * 不用 hook：item 是 `itemFramePool:Acquire()` 在**同一条调用栈里**造出来的，钩池 = 让引擎在
--     "被算作 MonetUI 的执行"里建帧，就是 `NamePlateDriverFrame` 那个判例（驱动一脏，它造出来的
--     每块牌子都脏）；钩 item 自己的 `SetCooldownID` / `SetAuraInstanceID` 更糟 —— 那是每次数据
--     刷新都跑的路径，频率高于 1 秒轮询，而且正压在机密 aura 上。
--   * 不用轮询：池复用会重写图标与 alpha，但**我们写的这三样（swipe 色 / bar 色 / 字体）暴雪没有
--     任何代码会重设**，写一次即持久 ⇒ 只需要"新帧出现时补一趟"，不需要每帧盯着。
--     每趟连池里 **inactive** 的框一起染好，之后被 acquire 也已经是我们的配色。
--
-- 触发点（都是已有事件，稳态零开销）：
--   1. 面板 Apply：登录 / `ADDON_LOADED Blizzard_CooldownViewer` / 过图 / 面板开关 / viewer 首显
--      （`Skins:Apply` 对藏着的档自己挂 ShowWatch，首显会重跑）；
--   2. `SPELLS_CHANGED`：学新技能 / 换专精 —— item 集合变动、池可能扩容；
--   3. `MONETUI_RESTRICTION_CHANGED`：限制解除（含脱战）后补一趟，把战斗中新建的帧补上色。
--
-- 边界（判据见 `docs/cdm-skin-research.md`）：
--   * item 模板带 `ignoreChildrenForBounds`（防止机密图标把设置 UI 整块变 secret）⇒ 不给 item
--     加子框 / 子纹理；
--   * `auraInstanceIDToItemFramesMap` 两张表是 `settablesecurity` 的 ⇒ 只读 frame 句柄，不读表；
--   * 几何归编辑模式（`EditModeCooldownViewerSystemTemplate`）⇒ 不 SetSize / SetPoint；
--   * 限制期（六类窗口）一个字节都不写。
--
-- 不做（留给 B 档）：换扫掠图贴图、接管倒计时数字、viewer 落位底衬（要往 Blizzard 框上加 region）。

local ADDON_NAME, ns = ...

local M      = ns.Skins
local Skin   = ns.Skin
local Widget = ns.Widget
local Color  = ns.Color
local Media  = ns.Media
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local SCOPE  = "冷却管理器"

--- 四个 viewer（`CooldownViewer.xml`）。模板名不登记：它们 virtual，世界里没有实例。
local VIEWERS = {
    "EssentialCooldownViewer",
    "UtilityCooldownViewer",
    "BuffIconCooldownViewer",
    "BuffBarCooldownViewer",
}

--- 数字字号按 item 模板原始尺寸定（Essential 50px / Utility 30px / BuffIcon 40px / BuffBar 30px）。
local FONT_SIZE = {
    EssentialCooldownViewer = 12,
    UtilityCooldownViewer   = 10,
    BuffIconCooldownViewer  = 11,
    BuffBarCooldownViewer   = 11,
}
local FONT_FALLBACK = 11

--- 文字色：跟随「边框颜色」再提亮一档（与动作条按钮同口径，`Modules/ActionBars/Button.lua` 的 TEXT_BRIGHTEN）。
local TEXT_BRIGHTEN = 0.35

--- 冷却扫掠：暴雪给 Essential / Utility 的 SwipeTexture 是**纯白 a=1.0**（BuffIcon 才是黑 0.7），
--- 压在图标上发白；改深色就是"冷却中变暗"。只改颜色不改贴图（换贴图属 B 档）。
local SWIPE_R, SWIPE_G, SWIPE_B, SWIPE_A = 0, 0, 0, 0.75

local function IsRestricted()
    return type(ns.IsRestricted) == "function" and ns:IsRestricted()
end

local function TextColor()
    local r, g, b = Color:GetBorder()
    if not r then return 1, 1, 1 end
    return r + (1 - r) * TEXT_BRIGHTEN, g + (1 - g) * TEXT_BRIGHTEN, b + (1 - b) * TEXT_BRIGHTEN
end

--- 把 item 上要碰的 region 找出来缓存一次（`ns:Mark` 旁表，不往 Blizzard 对象写字段）。
--- 字段名全部来自 `CooldownViewer.xml` 的 parentKey：
---   图标件  item.ChargeCount.Current（充能数）、item.Applications.Applications（层数）
---   Buff 条 item.Icon.Applications、item.Bar.{BarBG, Pip, Name, Duration}、item.Cooldown
local function Parts(item)
    local parts = Marked(item, "cdmParts")
    if parts then return parts end

    parts = { texts = {} }

    local charge = item.ChargeCount
    if charge and charge.Current then
        parts.texts[#parts.texts + 1] = charge.Current
    end

    -- 层数：图标件是「框里同名 FontString」，Buff 条是「直接挂在 item.Icon 上的 FontString」。
    local apps = item.Applications
    if apps then
        parts.apps = apps.Applications or apps
    elseif item.Icon and item.Icon.Applications then
        parts.apps = item.Icon.Applications
    end
    if parts.apps then parts.texts[#parts.texts + 1] = parts.apps end

    local bar = item.Bar
    if bar then
        parts.bar      = bar
        parts.bg       = bar.BarBG
        parts.pip      = bar.Pip
        parts.name     = bar.Name
        parts.duration = bar.Duration
        if parts.name then parts.texts[#parts.texts + 1] = parts.name end
        if parts.duration then parts.texts[#parts.texts + 1] = parts.duration end
    end

    parts.cd = item.Cooldown

    Mark(item, "cdmParts", parts)
    return parts
end

--- 单块 item：字号只在"没设过 / 字号变了"时重设（`SetFont` 要重建字集，是最贵的一步），
--- 颜色与扫掠每趟重写（纯 SetColor，无分配，跟着主题走）。
local function StyleItem(item, size)
    local parts = Parts(item)

    local tr, tg, tb = TextColor()
    if Marked(item, "cdmFont") ~= size then
        for i = 1, #parts.texts do
            local fs = parts.texts[i]
            Widget:SetFont(fs, size, "pixel", Media.outlineFlags, true)
            pcall(fs.SetShadowOffset, fs, 0, 0)
        end
        Mark(item, "cdmFont", size)
    end
    for i = 1, #parts.texts do
        local fs = parts.texts[i]
        pcall(fs.SetTextColor, fs, tr, tg, tb, 1)
    end

    -- Buff 条：填充走边框色（暴雪是橙 1/0.5/0.25），底槽压成主题 panel 档，进度点用高亮色。
    local r, g, b = Color:GetBorder()
    if parts.bar then pcall(parts.bar.SetStatusBarColor, parts.bar, r, g, b, 0.95) end
    local pr, pg, pb = Color:GetSurface("panel")
    if parts.bg then pcall(parts.bg.SetVertexColor, parts.bg, pr, pg, pb, 1) end
    local hr, hg, hb = Color:GetHighlight()
    if parts.pip then pcall(parts.pip.SetVertexColor, parts.pip, hr, hg, hb, 1) end

    if parts.cd and parts.cd.SetSwipeColor then
        pcall(parts.cd.SetSwipeColor, parts.cd, SWIPE_R, SWIPE_G, SWIPE_B, SWIPE_A)
    end
end

local function ViewerFontSize(viewer)
    if type(viewer.GetName) == "function" then
        local ok, name = pcall(viewer.GetName, viewer)
        if ok and type(name) == "string" and FONT_SIZE[name] then return FONT_SIZE[name] end
    end
    return FONT_FALLBACK
end

local function StyleLoose(item, size)
    if item and (item.Cooldown or item.Bar) then pcall(StyleItem, item, size) end
end

--- 一个 viewer 的全部 item：**active + inactive**。先把池里闲置的框也染好，
--- 是"没有轮询也补得上新帧"的关键一步（之后 acquire 到的帧直接是我们的配色）。
local function SweepViewer(viewer)
    if not viewer then return end

    local size = ViewerFontSize(viewer)

    local pool = viewer.itemFramePool
    if pool then
        local count = 0
        pcall(function()
            for _, method in ipairs({ "EnumerateActive", "EnumerateInactive" }) do
                local iter = pool[method]
                if type(iter) == "function" then
                    for item in iter(pool) do
                        count = count + 1
                        StyleLoose(item, size)
                    end
                end
            end
        end)
        if count > 0 then return end
    end

    -- 兜底：池接口拿不到（或池里还没东西）时直接翻 viewer 的直接子框 —— item 就是 viewer 的子框。
    local ok, kids = pcall(viewer.GetChildren, viewer)
    if not ok or type(kids) ~= "table" then return end
    for i = 1, #kids do
        StyleLoose(kids[i], size)
    end
end

--- 四个 viewer 各过一遍。稳定引用（`M:OnEvent` / 面板 apply 都要长期持有同一个函数）。
local function SweepAll()
    if IsRestricted() then return end
    Skin.With(SCOPE, function()
        for i = 1, #VIEWERS do
            local viewer = Skin:Need(VIEWERS[i])
            if viewer then pcall(SweepViewer, viewer) end
        end
    end)
end

M:Panel("cooldownViewer", {
    label  = "冷却管理器",
    group  = "系统",
    apply  = SweepAll,
    -- Blizzard_CooldownViewer 是独立暴雪插件（登录时不一定已加载）：ADDON_LOADED 到了再跑。
    addons = { Blizzard_CooldownViewer = true },
    frames = VIEWERS,
})

-- 学新技能 / 换专精：item 集合变动、池可能扩容。
M:OnEvent("SPELLS_CHANGED", SweepAll)
-- 限制解除（含脱战）后补一趟：限制期整段跳过了，这里把战斗中新建的帧补上色。
M:OnEvent("MONETUI_RESTRICTION_CHANGED", SweepAll)