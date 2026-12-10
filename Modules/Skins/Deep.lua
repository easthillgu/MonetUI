-- Modules/Skins/Deep.lua
-- 针对 Forever 常用但容易漏掉的暴雪窗口做深一层补皮。
-- 参考 EllesmereUI 的覆盖范围；实现只调用 MonetUI 自有 Skin 原语。

local ADDON_NAME, ns = ...
local M = ns.Skins
local Skin = ns.Skin

local function SkinStable()
    local frame = Skin:Need("PetStableFrame")
    if not frame then return end
    M:Dress(frame, { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })

    -- 模型区是内容，不剥模型；只补一层凹槽和边框语言。
    local scene = frame.modelScene or frame.ModelScene
    if scene then
        Skin:InsetWell(scene, { bgAlpha = 0.28, borderAlpha = 0.65 })
    end
    for _, name in ipairs({
        "PetStableCurrentPet", "PetStableStabledPet1", "PetStableStabledPet2",
        "PetStablePurchaseButton",
    }) do
        local button = Skin:Need(name)
        if button then M:Dress(button, { as = "button" }) end
    end
    local bar = frame.expBar or frame.ExperienceBar
    if bar and type(bar.SetStatusBarTexture) == "function" then
        ns.Widget:StatusBar(bar)
    end
end

local function SkinShardTransfer()
    M:Dress("ShardTransferImminentFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true,
    })
end

local BAG_BUTTONS = {
    "MainMenuBarBackpackButton", "CharacterBag0Slot", "CharacterBag1Slot",
    "CharacterBag2Slot", "CharacterBag3Slot", "CharacterReagentBag0Slot",
    "KeyRingButton",
}

local function SkinBagBar()
    local bar = Skin:Need("BagsBar")
    if bar then Skin:Strip(bar) end
    for i = 1, #BAG_BUTTONS do
        local button = Skin:Need(BAG_BUTTONS[i])
        if button then
            -- 物品图标保留，按钮边框和底板统一使用 MonetUI 的 item/button 原语。
            Skin:FadeButtonArt(button)
            Skin:ControlBg(button, { inset = 1, bgAlpha = 0.42, borderAlpha = 0.72 })
        end
    end
end

M:Panel("stabledeep", {
    label = "兽栏深度美化", group = "系统", apply = SkinStable,
    addons = { Blizzard_StableUI = true }, frames = {
        "PetStableFrame", "PetStableCurrentPet", "PetStableStabledPet1",
        "PetStableStabledPet2", "PetStablePurchaseButton",
    },
})

M:Panel("shardtransfer", {
    label = "世界刷新提示", group = "系统", apply = SkinShardTransfer,
    frames = { "ShardTransferImminentFrame" },
})

M:Panel("bagbar", {
    label = "背包栏深度美化", group = "系统", apply = SkinBagBar,
    frames = { "BagsBar", BAG_BUTTONS },
})

