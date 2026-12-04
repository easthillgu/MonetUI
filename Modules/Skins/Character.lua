-- Modules/Skins/Character.lua
-- The character sheet and the inspect sheet: window, side tabs and sub panels (paper doll, reputation, currency, skills, PvP) are plated; item/slot icons are never touched (SkinButtonsIn skips buttons that carry an icon).

local ADDON_NAME, ns = ...

local M     = ns.Skins
local Skin  = ns.Skin
local Widget = ns.Widget

-- 1.60 实测：`CharacterFrameTab1..3` 在本客户端不存在，真正的页签是 `CharacterFrameTabIndicators`
-- 容器**运行期**建的子件（点名会漏）⇒ 只点容器名，整棵子树走 deep 扫。
local CHARACTER_TAB_WIDGET = "CharacterFrameTabIndicators"

local CHARACTER_PANELS = {
    "ReputationFrame", "TokenFrame",
}

-- 装备格单独一档：`slotInfo` 给每格挂等级数字 + 冷却遮罩 + 耐久（11-27 作者点名）；
-- 声望 / 货币 / 检视 / 商人一律不开。
local PAPERDOLL_PANEL = {
    panel = { bgAlpha = 0.96 }, deep = true,
    -- inventory：装备槽不写 .link/.itemID，物品键要取 GetInventoryItemLink("player", slot)（仅此一档）。
    slotInfo = { ilvl = true, cd = true, dura = true, inventory = true },
}

local INSPECT_TABS = { "InspectFrameTab1", "InspectFrameTab2" }

-- `InspectTalentFrame` 在本客户端不存在（天赋已折成独立系统）⇒ 只留纸娃娃 + PVP 两页。
local INSPECT_PANELS = { "InspectPaperDollFrame", "InspectPVPFrame" }

-- 子面板不剥标题/关闭：只剥自己的原美术 + 挂底衬 + 扫直接子控件（懒建件由 Dress 显示时再扫）。
local SUB_PANEL = { panel = { bgAlpha = 0.96 }, deep = true }

-- **漏斗在 `ns.Skin` 上，不在本模块 `M`**：`ns.Skins` 只导出 Panel/Dress/HookShow，`M:Need` / `M:Mark`
-- 是 nil，写成 `M:` 会抛错让 `SkinCharacter` 整条中断。肖像压方形已上收到窗口档（M:SkinWindow →
-- Skin:SquarePortrait），这里不再自己找 CharacterFramePortrait。

-- **角色窗剥背景（11-05 作者指定）**：1.60 的 `CharacterFrame` 自身 `GetRegions()` = 0，装饰全挂在子帧上，
-- 实机还剩 17 类大贴图、其中 51 张 noAtlas（`GetTexture()` 是数字 fileID 的老式底板）。
-- `Fade` 的"隐藏一次"标记会被暴雪换页抬回的 alpha 挡住 ⇒ 走每趟都写的 `FadeAtlasBackdrop(..., 0)`
-- （`0` 在 Lua 是真值，走 SetAlpha 不走 Fade）。
local FADE_CHARACTER_ATLAS = {
    "ui%-character%-info",          -- UI-Character-Info-* 全族：General-BG / Stat-BG / ScrollLine×7 / StatTab×4
    "common%-sidetab$", "common%-sidetab%-hover", "common%-sidetab%-mask",
    "common%-framedivider",         -- 两栏之间的金色分隔线
    "common%-insideframe",          -- 统计框那圈金边
    "_ui%-frame%-innertoptile", "_ui%-frame%-toptilestreaks",
    -- 整窗 1330x1044 的 BACKGROUND 金属大底（最外圈棕金边），技能页名单已收同条；递归 8 层扫得到。
    "gamepad%-uiframemetal",
    -- 11-14 全量普查补漏的装饰族：AzeriteArmor-CharacterInfo-*（护甲边框光晕）/ GearEnchant*（附魔光环）/
    -- Nzoth 腐化紫光 / PvP 侧栏与转服记录底 —— 都是纯装饰，图标与数值不受影响。
    "azeritearmor%-characterinfo%-",
    "gearenchant",
    "nzoth%-charactersheet%-item%-glow",
    "pvpqueue%-sidebar%-honorbar%-background",
    "transfer%-log%-background",
}
local SWAP_CHARACTER_ATLAS = {
    -- 侧边钮统一 = 收藏窗的美化（Skin:Tab 下划线），选中金框由 Skin:SideTabArt 压掉 ⇒ swap 留空。
}
local TINT_CHARACTER_ATLAS = {
}

-- 1.60 实机：20 个装备槽全在，19 个带 `BorderFrame` 斜角底板（`CharacterAmmoSlot` 是裸 ItemButton）；
-- 只压子框，图标由 `Skin:IconWidget` 的方边接住。
local EQUIPMENT_SLOTS = {
    "CharacterHeadSlot", "CharacterNeckSlot", "CharacterShoulderSlot", "CharacterBackSlot",
    "CharacterChestSlot", "CharacterShirtSlot", "CharacterTabardSlot", "CharacterWristSlot",
    "CharacterHandsSlot", "CharacterWaistSlot", "CharacterLegsSlot", "CharacterFeetSlot",
    "CharacterFinger0Slot", "CharacterFinger1Slot", "CharacterTrinket0Slot", "CharacterTrinket1Slot",
    "CharacterMainHandSlot", "CharacterSecondaryHandSlot", "CharacterRangedSlot", "CharacterAmmoSlot",
}

-- 六颗侧页签（1.60 实机 54×54，SidePanelTabButtonMixin）：统一走 `Skin:SideTabArt`。
local CHARACTER_MODE_TABS = {
    "CharacterFrameModeTab1", "CharacterFrameModeTab2", "CharacterFrameModeTab3",
    "CharacterFrameModeTab4", "CharacterFrameModeTab5", "CharacterFrameModeTab6",
}

-- 纸娃娃顶部暴雪横带 `tex:374155`（398×36，ARTWORK 层）：`FadePlainBackdrops` 只收 BACKGROUND/BORDER，
-- 收不到它 ⇒ 按 fileID + 尺寸单独认，每趟写 α0（实测暴雪会抬回 1.00）。`CurrencyTransferLog` 的
-- 374155 是 331×347 大图且在 TokenFrame 下，不会被误压。
local function PressCharacterTitleBand(host, d)
    if not host or d > 3 then return end
    local okR, regs = pcall(function() return { host:GetRegions() } end)
    if okR and regs then
        for i = 1, #regs do
            local reg = regs[i]
            pcall(function()
                if reg:GetObjectType() ~= "Texture" then return end
                local okT, tx = pcall(reg.GetTexture, reg)
                if not (okT and tx == 374155) then return end
                local w, h = 0, 0
                pcall(function() w, h = reg:GetWidth() or 0, reg:GetHeight() or 0 end)
                if w > 300 and h > 20 and h < 60 then Skin:FadeHold(reg) end
            end)
        end
    end
    local okC, kids = ns.Widget:ChildrenOf(host)
    if okC and kids then
        for i = 1, #kids do PressCharacterTitleBand(kids[i], d + 1) end
    end
end

-- 模块级稳定引用：PollWatch 按引用去重。
local function StyleCharacterArt()
    local f = Skin:Need("CharacterFrame")
    if not f then return end
    -- fadePatterns 传空表：纯淡出交给下面那趟「每趟都写」的 FadeAtlasBackdrop，两趟职责不重叠。
    Skin:StyleAtlasBackdrop(f, {}, SWAP_CHARACTER_ATLAS, TINT_CHARACTER_ATLAS)
    Skin:FadeAtlasBackdrop(f, FADE_CHARACTER_ATLAS, nil, 0)
    -- 只收「认不出名字」的数字 fileID 大贴图（Aurora HidePaneArt 的两层粒度）。
    Skin:FadePlainBackdrops(f, { depth = 1, minSize = 120 })
    -- 纸娃娃模型场景的 4 张拼图背景（131105/106/107/108）在 CharacterModelScene（d2），
    -- 上面 depth=1 扫不到 ⇒ 点名 scene 单跑一趟 depth=0，不碰模型本身与我们的 skinPlate。
    local pd = Skin:Need("PaperDollFrame")
    if pd then
        local scene = pd.CharacterModelScene
        if scene then Skin:FadePlainBackdrops(scene, { depth = 0, minSize = 120 }) end
        -- 标题横带 tex:374155 压掉（ARTWORK，FadePlainBackdrops 收不到）。
        PressCharacterTitleBand(pd, 0)
    end
    -- 标题下补发丝线（HeaderRule 自带 key 早退；11-17 作者拍板）。
    local title = Skin:AdoptTopTitle(f)
    if title and Widget and Widget.HeaderRule then
        Widget:HeaderRule(f, title, { pad = 8, gap = 3 })
    end
    for i = 1, #EQUIPMENT_SLOTS do
        local slot = Skin:Need(EQUIPMENT_SLOTS[i])
        local bf = slot and slot.BorderFrame
        if bf and type(bf.SetAlpha) == "function" then pcall(bf.SetAlpha, bf, 0) end
    end
    -- 六颗侧页签：幂等，1s 复涂里重复进来只是 Skin:Tab 的标记早退。
    for i = 1, #CHARACTER_MODE_TABS do
        local tab = Skin:Need(CHARACTER_MODE_TABS[i])
        if tab then pcall(Skin.SideTabArt, Skin, tab, 1) end
    end
end

local function SkinCharacter()
    M:Dress("CharacterFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 }, portrait = true })
    -- `M:SkinWindow` 按 `<name>CloseButton` 运行期拼出关闭钮，静态扫描看不到那次查找 ⇒ 显式登记一次。
    Skin:Need("CharacterFrameCloseButton")
    -- 肖像由 Dress(..., { window = true }) 那一步统一压方形。
    M:Dress(CHARACTER_TAB_WIDGET, { deep = true })
    M:Dress(CHARACTER_PANELS, SUB_PANEL)
    M:Dress("PaperDollFrame", PAPERDOLL_PANEL)
    -- 剥信息栏底图 + 美化侧页签（与专业窗共用 Skin:StyleAtlasBackdrop）。
    StyleCharacterArt()
    local cf = Skin:Need("CharacterFrame")
    -- 1s（Aurora 同处是 0.5s OnUpdate）：三趟压法都幂等「每趟都写」，周期短一档才追得上 alpha 回潮。
    if cf then Widget:PollWatch(cf, StyleCharacterArt, 1) end
end

local function SkinInspect()
    M:Dress("InspectFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 }, portrait = true })
    M:Dress(INSPECT_TABS, { as = "tab" })
    M:Dress(INSPECT_PANELS, SUB_PANEL)
end

M:Panel("character", {
    label = "角色界面",
    group = "角色",
    apply = SkinCharacter,
    frames = {
        "CharacterFrame", "CharacterFrameCloseButton",
        CHARACTER_TAB_WIDGET,
        -- 名单与取用路径同源（CHARACTER_MODE_TABS）。
        "CharacterFrameModeTab1", "CharacterFrameModeTab2", "CharacterFrameModeTab3",
        "CharacterFrameModeTab4", "CharacterFrameModeTab5", "CharacterFrameModeTab6",
        "PaperDollFrame", "ReputationFrame", "TokenFrame",
    },
})

M:Panel("inspect", {
    label = "观察 / 装备对比",
    group = "角色",
    apply = SkinInspect,
    frames = {
        "InspectFrame", "InspectFrameCloseButton",
        "InspectFrameTab1", "InspectFrameTab2",
        "InspectPaperDollFrame", "InspectPVPFrame",
    },
})
