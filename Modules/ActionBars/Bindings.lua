-- Modules/ActionBars/Bindings.lua
-- P4.2：从 ActionBars.lua 原样搬出的按键改道逻辑。排在 ActionBars.lua 之后，靠 ns.AB 取共享件。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end

local Locked             = AB.ProtectedLocked
local BindingFor         = AB.BindingFor
local IsAdopted          = AB.IsAdopted
local bars               = AB.bars

-- 暴雪那排按钮还在（只是藏起来了），玩家的按键其实按的是它们。这里把同一批键**改道**到
-- 暴雪自己的动作命令上（"ACTIONBUTTON1"、"MULTIACTIONBAR1BUTTON1"……）：
--
-- 为什么不用 SetOverrideBindingClick（"按下去就点我们这个按钮"）：
-- 客户端的 SecureActionButton_OnClick 里 clickAction = (down and useOnKeyDown) or
-- (not down and not useOnKeyDown) —— 按键触发的"点击"没有 down 事件，而零售默认
-- ActionButtonUseKeyDown = 1，于是 clickAction 永远是 false，**按下去什么也不会发生**。
-- 走动作命令则和暴雪自己的绑定完全一致（ActionButtonDown → down = true → 动作触发）。
--
-- 键名从暴雪绑定名（ACTIONBUTTON<i>、MULTIACTIONBAR1BUTTON<i>…）反查；
-- 玩家没给这一格绑键就不接管，战斗中只打标记，PLAYER_REGEN_ENABLED 后再补。
local function ReassignBindings()
    if Locked() then
        -- 战斗中写不了 override binding：排队到脱战（ns:AfterCombat）。
        ns:AfterCombat("actionbars-bindings", ReassignBindings)
        return
    end
    if not (SetOverrideBinding and ClearOverrideBindings) then return end

    for _, bar in pairs(bars) do
        -- 宠物条 `/` 姿态条都不走 override binding：它们的键位本来就绑在暴雪的动作命令上
        -- （BONUSACTIONBUTTON1..10 / SHAPESHIFTBUTTON1..10），再包一层会让客户端把整条
        -- `PetActionBar:Show → UpdateVisibility → 重排` 的链记成我们的（taint.log 里 19:12:41
        -- 那一串：BONUSACTIONBUTTON2 → PetActionButtonDown → PetActionBar:Show →
        -- ClearAllPointsBase BLOCKED）。鼠标点击用我们收养的按钮，键盘交给暴雪。
        if not IsAdopted(bar) then
            pcall(ClearOverrideBindings, bar.frame)
            for _, button in ipairs(bar.buttons) do
                local key = BindingFor(button.bindName)
                if key then
                    -- bindName 就是暴雪的动作命令名（ACTIONBUTTON1 / MULTIACTIONBAR1BUTTON1…）
                    pcall(SetOverrideBinding, bar.frame, false, key, button.bindName)
                end
            end
        end
    end
end

local function ClearBindings()
    if Locked() then
        -- 旧实现借 bindingsDirty 让 PLAYER_REGEN_ENABLED 重跑 ReassignBindings，保持一致。
        ns:AfterCombat("actionbars-bindings", ReassignBindings)
        return
    end
    if not ClearOverrideBindings then return end
    for _, bar in pairs(bars) do
        if not IsAdopted(bar) then
            pcall(ClearOverrideBindings, bar.frame)
        end
    end
end

AB.ReassignBindings = ReassignBindings
AB.ClearBindings = ClearBindings
