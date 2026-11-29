-- Modules/ActionBars/Refresh.lua
-- P4.4b：美术重涂与冷却绘制。排在 ActionBars.lua 之后，靠 ns.AB 共享表。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local Color = ns.Color

-- 库里把暴雪 ActionButtonTemplate 的一堆部件都留着（冷却、堆叠、宏名、射程、闪光、自动施法圈……）。
-- 这里收敛成 MonetUI 的样子：图标内缩 1 像素，露出来的那圈就是描边；多余的美术全部不要。

local RINGS = setmetatable({}, { __mode = "k" })

--- 描边颜色：装着装备的槽位用高亮色，其余用当前边框色。
-- ring 铺满按钮、只在图标外露 1 像素即描边；well 只铺图标范围，空槽时就是"空格子"的底色（有图标时被完全盖住）。
local function RefreshRing(button)
    local parts = RINGS[button]
    if not parts then return end

    local r, g, b = Color:GetBorder()
    parts.ring:SetColorTexture(r, g, b, 0.9)

    -- 空槽底色与背包空格同款：主题 panel 档 · 0.8（Modules/Bags 壳框的 bgAlpha）。
    local pr, pg, pb = Color:GetSurface("panel")
    parts.well:SetColorTexture(pr, pg, pb, 0.8)
end

local ADOPTED_WELLS = setmetatable({}, { __mode = "k" })

local function RefreshAdoptedWells()
    local pr, pg, pb = Color:GetSurface("panel")
    for well in pairs(ADOPTED_WELLS) do
        well:SetColorTexture(pr, pg, pb, 0.8)
    end
end

local function RefreshRings()
    for button in pairs(RINGS) do
        RefreshRing(button)
    end
    RefreshAdoptedWells()
end

--- 冷却：**自己画，但绝不读机密数字**。
--- 用 C_ActionBar.GetActionCooldown 只取 isActive（NeverSecret），计时交给
--- GetActionCooldownDuration 返回的 duration 对象，再 SetCooldownFromDurationObject。
--- 这样在副本/战斗中（冷却被标成机密）也不会触发
--- "Secret values are only allowed during untainted execution"。
--- 用 C_ActionBar.RegisterActionUIButton 是错的：客户端回写我们的冷却框，参数是机密值，必报错
--- （Ellesmere 的注释里也写了它对自建按钮 "paints NOTHING"）。
local function PaintCooldown(button, slot)
    local cooldown = button and button.cooldown
    if not cooldown or type(slot) ~= "number" then return end
    local ok, info = pcall(C_ActionBar.GetActionCooldown, slot)
    local durationObject
    if ok and info and info.isActive and C_ActionBar.GetActionCooldownDuration then -- TAINT-OK: GetActionCooldown().isActive 是 NeverSecret,链里其余是全局表
        local ok2, dur = pcall(C_ActionBar.GetActionCooldownDuration, slot)
        if ok2 then durationObject = dur end
    end


    if durationObject and cooldown.SetCooldownFromDurationObject then
        pcall(cooldown.SetCooldownFromDurationObject, cooldown, durationObject)
    else
        pcall(cooldown.Clear, cooldown)
    end

    -- 把明文 start/duration 告诉冷却文字渲染器（以前靠 SetCooldown 的全局钩子拿，
    -- 那个钩子会污染暴雪调用链，已经拆掉；这里是我们自己的调用点，拿到就给）。
    if ok and info and info.isActive then
        local cooldowns = ns:GetModule("Cooldown")
        if cooldowns and cooldowns.NoteStart then
            pcall(cooldowns.NoteStart, cooldowns, cooldown, info.startTime, info.duration)
        end
    end
end

AB.RINGS = RINGS
AB.ADOPTED_WELLS = ADOPTED_WELLS
AB.RefreshRing = RefreshRing
AB.RefreshRings = RefreshRings
AB.PaintCooldown = PaintCooldown
