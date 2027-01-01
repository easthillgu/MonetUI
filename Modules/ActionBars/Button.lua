-- Modules/ActionBars/Button.lua
-- P4.5c 第二步：按钮构建族。所有跨文件函数都走**运行期转发**，不依赖加载顺序。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local M = AB
local Widget = ns.Widget
local Media = ns.Media
local Color = ns.Color
local Skin = ns.Skin
local Secrets = ns.Secrets
local BORDER = AB.BORDER
local CROP = AB.CROP
local HOTKEY_SIZE = AB.HOTKEY_SIZE
local COUNT_SIZE = AB.COUNT_SIZE
local MACRO_SIZE = AB.MACRO_SIZE
local BUTTON_TEMPLATES = AB.BUTTON_TEMPLATES
local ActionBar = _G.C_ActionBar
-- 下面这些是别的子文件提供的函数：运行期查 AB，加载期拿到 nil 也没关系
local function GetFFD(o) return AB.GetFFD(o) end
local function Toggle(k) return AB.Toggle(k) end
local function SlotOf(b, bar, i) return AB.SlotOf(b, bar, i) end

--- 冷却数字交给 Cooldown 模块渲染（自动缩放 + 紧急变色放大）；模块缺席时退回原纯字体样式。
local function StyleCooldownFrame(cd)
    if not cd then return end
    local cooldowns = ns:GetModule("Cooldown")
    if cooldowns and cooldowns.StyleCooldown then
        cooldowns:StyleCooldown(cd, COUNT_SIZE)
    else
        Widget:StyleCooldownText(cd, COUNT_SIZE, "cooldown")
    end
end

-- 图标件：底色描边（ring/well）、图标本体、织纹。
local function BuildButtonIcon(button)
    -- 图标往后缩 1 像素，露出来的底色就是描边；空槽时 well 顶上（见 RefreshRing）。
    local ring = button:CreateTexture(nil, "BACKGROUND", nil, 0)
    ring:SetAllPoints(button)

    local well = button:CreateTexture(nil, "BACKGROUND", nil, 1)
    well:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    well:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER, BORDER)

    AB.RINGS[button] = { ring = ring, well = well }

    local icon = button:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    icon:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER, BORDER)
    button.icon = icon

    -- 图标自带一圈 8% 的描边（暴雪画的）；不裁掉，我们的 1 像素描边外面还会多一圈黑边。
    -- 收养的宠物条 / 姿态条在 AdoptBar 里裁的是同一份 CROP，两条条看起来才一致。
    Skin:CropIcon(icon, CROP, 1 - CROP, CROP, 1 - CROP)

    -- 美化材质：weave（底纹）铺在图标下方（BACKGROUND/2），sheen（顶亮渐变）也放在
    -- 图标下方（BACKGROUND/3，高于 weave 低于 ARTWORK 图标）。之前 sheen 走默认 OVERLAY/1
    -- —— ADD 混合的近白渐变直接叠在图标上，等于给每个图标蒙一层白，实测隐藏 sheen 后
    -- 图标区域平均像素差 ~11（明显发白），隐藏 weave 则几乎无变化（~0.2）。把 sheen 压到
    -- 图标之下后：空槽仍有"顶亮底沉"的体积感，有图标时图标保持原色不被洗白。
    -- sheen 暂时去掉（alpha=0）；weave 织纹降到 0.25，参考 NDui 的通透感。
    Widget:ButtonMaterial(button, { alpha = 0.06, weaveAlpha = 0.10, layer = "BACKGROUND", sublevel = 3 })
end

-- 热键 / 堆叠数 / 宏名三个文本。
-- 字体：≤13px 的偏小文字走 `Media:FontFor`（热键/堆叠/宏名 → pixel，冷却时间 → cooldown）。
--- 动作条文字色（热键 / 堆叠数 / 宏名）：**跟随边框槽，再提亮一档**。
---
--- 不写死 `edge`：边框色由「边框颜色」设置（`Color:GetBorder()`）决定，写死的话
--- 玩家把设置切到 ambient / highlight 时文字和边框就分家了。
--- 提亮是为了小字压在暗底上看得清；`TEXT_BRIGHTEN` 是向白混合的量（0 = 原色，1 = 纯白）。
local TEXT_BRIGHTEN = 0.35

local function ButtonTextColor()
    local r, g, b = Color:GetBorder()
    -- white 键：边框槽读不到时回退纯白（HUD 文字不随主题变），与全局键表同源。
    if not r then
        local wr, wg, wb, wa = Widget:PaletteColor("white")
        return { r = wr, g = wg, b = wb, a = wa }
    end
    return {
        r = r + (1 - r) * TEXT_BRIGHTEN,
        g = g + (1 - g) * TEXT_BRIGHTEN,
        b = b + (1 - b) * TEXT_BRIGHTEN,
        a = 1,
    }
end

--- 把 ButtonTextColor() 上到字体串。Widget:Font 只在创建时上一次色，没有主题重染链路，
--- 所以主题事件里走 M:UpdateHotkeys 重新上一遍。

--- 文字底衬（§10.1 B3，2026-12-05 作者点名「材质细节增进」）：堆叠数压在亮图标上偶尔读不出。
--- 文字后垫一块**中性黑 α0.45** 直角底衬，锚在 FontString 本体 ±2px —— 文本变化时贴图跟着锚走。
--- **2026-12-13 起只给堆叠数用**：热键的底衬按作者要求去掉，改由字体描边保证可读性。
--- **显隐必须显式同步**（审查员 P1 判例）：FontString 不能当 parent，底衬是挂在 button 上的独立贴图，
--- fs Hide 时它不会跟着藏 —— 空文本路径若不同步 SetShown，按钮角上会留一个失控的黑点。
--- 创建一次、零每帧写入、零新材质。
--- 冷却倒计时是引擎 Cooldown 自绘的文字，垫不进它的绘制层，不在范围（§10.1 B3 裁剪口径）。
local function TextPill(button, fs)
    local pill = button:CreateTexture(nil, "OVERLAY")
    -- 同层压半档：FontString 是 OVERLAY/0，底衬 OVERLAY/-1 垫在文字之下、图标之上。
    pill:SetDrawLayer("OVERLAY", -1)
    pill:SetPoint("TOPLEFT", fs, "TOPLEFT", -2, 2)
    pill:SetPoint("BOTTOMRIGHT", fs, "BOTTOMRIGHT", 2, -2)
    pill:SetColorTexture(0, 0, 0, 0.45)
    pill:Hide() -- 初始按"无文本"处理，等第一次显隐同步给真值
    return pill
end

local function BuildButtonFonts(button)
    -- 热键：**不垫底衬**（2026-12-13 作者点名：快捷键字符后面那个框去掉，只留字符本身）。
    -- 亮图标上读不出来的问题改由**硬描边**解决（与光环倒计时同一口径：pixel + Media.outlineFlags），
    -- 描边是字符的一部分，不占额外面积、也不会在空文本时留黑点。
    local hotkey = Widget:Font(button, HOTKEY_SIZE, "pixel", ButtonTextColor(), "LEFT", nil, Media.outlineFlags)
    hotkey:SetPoint("TOPLEFT", button, "TOPLEFT", 2, -1)
    button.hotkey = hotkey

    -- 堆叠数量
    local count = Widget:Font(button, COUNT_SIZE, "pixel", ButtonTextColor(), "RIGHT")
    count:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -2, 1)
    button.count = count
    button.countPill = TextPill(button, count)

    -- 宏名
    local macro = Widget:Font(button, MACRO_SIZE, "pixel", ButtonTextColor(), "CENTER")
    macro:SetPoint("BOTTOM", button, "BOTTOM", 0, 1)
    button.macro = macro
end

-- 冷却框：**自己建自己的框**，但计时由我们自己从 duration 对象灌进去（见 PaintCooldown）。
local function BuildButtonCooldown(button)
    -- 绝不能用 C_ActionBar.RegisterActionUIButton：客户端回写我们的冷却框时参数是机密值，
    -- 受限环境（副本/战斗）里必报 "Secret values are only allowed during untainted execution"。
    local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
    cooldown:SetAllPoints(button)
    if cooldown.SetDrawEdge then pcall(cooldown.SetDrawEdge, cooldown, false) end
    if cooldown.SetDrawBling then pcall(cooldown.SetDrawBling, cooldown, false) end
    if cooldown.SetDrawSwipe then pcall(cooldown.SetDrawSwipe, cooldown, true) end
    if cooldown.SetHideCountdownNumbers then pcall(cooldown.SetHideCountdownNumbers, cooldown, false) end
    StyleCooldownFrame(cooldown)
    button.cooldown = cooldown
end

-- 按下 / 悬停反馈贴图（默认必须是隐藏的）。
local function BuildButtonFeedback(button)
    -- 按下 / 悬停必须是隐藏的：建出来就 shown 会让 45% 黑 + 15% 白常年压在图标上，整体发灰。
    local pushed = button:CreateTexture(nil, "OVERLAY")
    pushed:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    pushed:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER, BORDER)
    pushed:SetColorTexture(0, 0, 0, 0.45)
    pushed:Hide()
    button.pushed = pushed

    -- 悬停高亮
    local highlight = button:CreateTexture(nil, "OVERLAY")
    highlight:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, -BORDER)
    highlight:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -BORDER, BORDER)
    highlight:SetColorTexture(1, 1, 1, 0.15)
    highlight:Hide()
    button.highlight = highlight
end

--- 画一个按钮的自绘部分（底板、图标、数字、宏名、热键、冷却）。
-- 装配顺序：图标件 → 文本 → 冷却 → 按下/悬停反馈 → 描边状态。
local function SkinButton(button)
    if GetFFD(button).skinned then return end

    BuildButtonIcon(button)
    BuildButtonFonts(button)
    BuildButtonCooldown(button)
    BuildButtonFeedback(button)

    AB.RefreshRing(button)
    GetFFD(button).skinned = true
end

--- 把这一格的内容（图标 / 数字 / 宏名 / 冷却）刷新成槽位 slot 的样子。
local function UpdateButtonContent(button, slot)
    if not button then return end

    -- 图标：文件 ID 不是秘密值，可以直接给贴图。
    local texture = ActionBar and ActionBar.GetActionTexture and ActionBar.GetActionTexture(slot)
    if type(texture) == "number" and texture > 0 then
        pcall(button.icon.SetTexture, button.icon, texture)
        pcall(button.icon.Show, button.icon)
    else
        pcall(button.icon.SetTexture, button.icon, nil)
        pcall(button.icon.Hide, button.icon)
    end

    -- 本客户端 GetActionDisplayCount 返回**字符串**（use count / 充能数，超出上限是 "*"），
    -- 不是数字。受限环境下整体是机密值，而机密串 type() 照样是 "string" ⇒ 判完类型必须再过
    -- issecretvalue，否则 SetText / 比较会抛 invalid value (secret)。
    local count
    if Toggle("showCount") and ActionBar and ActionBar.GetActionDisplayCount
        and not Secrets.CooldownsSecret() then
        count = ActionBar.GetActionDisplayCount(slot)
    end
    if type(count) == "string" and not Secrets.IsSecret(count) and count ~= "" and count ~= "1" then
        pcall(button.count.SetText, button.count, count)
        pcall(button.count.Show, button.count)
        -- 底衬显隐与文字同步（审查员 P1）；nil 前置是仓内不变量：实参求值在 pcall 之外。
        if button.countPill then pcall(button.countPill.SetShown, button.countPill, true) end
    else
        pcall(button.count.SetText, button.count, "")
        pcall(button.count.Hide, button.count)
        if button.countPill then pcall(button.countPill.SetShown, button.countPill, false) end
    end

    -- 宏名
    local macroText
    if Toggle("showMacro") and ActionBar and ActionBar.GetActionText then
        macroText = ActionBar.GetActionText(slot)
    end
    if type(macroText) == "string" and macroText ~= "" then
        pcall(button.macro.SetText, button.macro, macroText)
        pcall(button.macro.Show, button.macro)
    else
        pcall(button.macro.SetText, button.macro, "")
        pcall(button.macro.Hide, button.macro)
    end

    -- 冷却自己画（不读机密数字，见 PaintCooldown）
    AB.PaintCooldown(button, slot)

    -- 这一格现在画的是哪个槽：距离检测靠它（**不读**安全属性 action，那个可能机密）。
    -- 槽位换了就是内容换了，先清掉旧的"超距变暗"（回白）：不清的话翻页 / 拖放之后这一格
    -- 还挂着上一个法术的灰，而战斗里重读距离又是机密值（只能保留上次），等于要等脱战才纠正。
    if GetFFD(button).slot ~= slot then
        GetFFD(button).rangeDim = nil
        if button.icon and button.icon.SetVertexColor then
            pcall(button.icon.SetVertexColor, button.icon, 1, 1, 1)
        end
    end
    GetFFD(button).slot = slot
end

-- CreateFrame 的第 5 个参数（id）只有直接调用才能给，所以按钮不走 NewFrame。
local function CreateSecureButton(name, parent, id, templates)
    for _, template in ipairs(templates or BUTTON_TEMPLATES) do
        local ok, frame
        if template == "" then
            ok, frame = pcall(CreateFrame, "CheckButton", name, parent, nil, id)
        else
            ok, frame = pcall(CreateFrame, "CheckButton", name, parent, template, id)
        end
        if ok and frame then return frame, template end
    end
    return nil
end

-- 托盘提示只打印一次（每个会话），不刷屏。
local hintedFlyout

--- 拖出 / 拖入。动作条走 PickupAction/PlaceAction（受保护全局，战斗中会被拒，先看 InCombatLockdown）。
--- 宠物条不在这里：收养的是暴雪 PetActionButton，拖放由暴雪自己处理。
local function InstallDrag(bar, button, index)
    local data = GetFFD(button)
    if data.dragReady then return true end
    local registered = pcall(button.RegisterForDrag, button, "LeftButton", "RightButton")
    local startOK = pcall(button.SetScript, button, "OnDragStart", function(self)
        if InCombatLockdown() then return end
        local slot = SlotOf(self, bar, index)
        if slot and not IsModifiedClick("PICKUPACTION") then
            local locked = true
            if Settings and Settings.GetValue then
                local ok, value = pcall(Settings.GetValue, "lockActionBars")
                if ok then locked = value end
            end
            if locked then return end
        end
        if slot and PickupAction then pcall(PickupAction, slot) end
    end)
    local receiveOK = pcall(button.SetScript, button, "OnReceiveDrag", function(self)
        if InCombatLockdown() then return end
        local slot = SlotOf(self, bar, index)
        if slot and PlaceAction then pcall(PlaceAction, slot) end
    end)
    data.dragReady = registered and startOK and receiveOK and true or nil
    return data.dragReady == true
end

-- 按钮要实现的最小一份 SpellFlyout（弹出托盘）接口。
-- 暴雪的 SpellFlyout（多阶法术 / 宠物技能那种"弹出托盘"）要求按钮实现
-- FlyoutButtonMixin 的最小一份（Blizzard_Flyout/Flyout.lua:72-116）：
--   GetPopupDirection()  托盘朝哪边展开（SpellFlyout.lua:260 要用）
--   TogglePopup()        挂上 / 摘掉 SpellFlyout（SpellFlyout.lua:350 要用）
--   IsPopupOpen/ClosePopup
-- 裸 SecureActionButtonTemplate 一个都没有 → 点开托盘就报
-- "SpellFlyout.lua:260/350: attempt to call a nil value"。
local function EnsureFlyoutMixin(button)
    button.popupDirection = "UP"
    button.popupOffset = 0
    if not button.GetPopupDirection then
        button.GetPopupDirection = function(self) return self.popupDirection or "UP" end
    end
    if not button.IsPopupOpen then
        button.IsPopupOpen = function(self)
            local popup = _G.SpellFlyout
            return (popup and popup:IsAttachedToButton(self)) and true or false
        end
    end
    if not button.TogglePopup then
        -- 本客户端的边界：托盘挂在我们（插件）的按钮下面时，选项的施法一定是脏的 ——
        -- 实机 ADDON_ACTION_FORBIDDEN MonetUI CastSpellByID（父级改了 UIParent 也没用，
        -- 因为 SpellFlyout:Toggle 在布托盘时就已把法术 ID 通过 SetAttribute 写进脏上下文）。
        -- 所以鼠标点击**不展开**托盘，改成提示用快捷键：那条走暴雪自己的 ActionButton，
        -- 展开的托盘选项可以正常点击（已实机确认）。
        button.TogglePopup = function(self)
            if not hintedFlyout then
                hintedFlyout = true
                ns:Print("这类技能的弹出托盘请用快捷键打开 —— 用鼠标从插件动作条展开的托盘，选项无法施放。")
            end
        end
    end
    if not button.ClosePopup then
        -- 旧版可能把托盘挂在我们身上：这里要能干净放手，否则暴雪按钮再弹会撞 assertsafe。
        button.ClosePopup = function(self)
            local popup = _G.SpellFlyout
            if popup and popup.flyoutButton == self then
                pcall(popup.DetatchFromButton, popup)
            end
        end
    end
    -- 条隐藏 / 换页 / 上载具时按钮会被藏起来：托盘不能留在我们身上，
    -- 否则下一次别人（包括暴雪自己的 ActionButton）要弹托盘就撞断言。
    if not GetFFD(button).flyoutHooked then
        local ok = pcall(button.HookScript, button, "OnHide", function(self) -- TAINT-OK: button 是自建动作按钮（托盘 FlyoutMixin 的旧版残留收尾），实机案已入 AGENTS/PLAN
            local popup = _G.SpellFlyout
            if popup and popup.flyoutButton == self then
                pcall(popup.DetatchFromButton, popup)
            end
        end)
        GetFFD(button).flyoutHooked = ok and true or nil
    end
end

-- 按钮鼠标提示：走轮询（Widget:HoverWatch），**不挂任何脚本钩子**（见 AGENTS 的皮肤原则）。
-- GameTooltip:SetAction 在本客户端可用（实测 function）。
local function EnsureButtonTooltip(button, bar, index)
    if GetFFD(button).tooltip then return end
    Widget:HoverWatch(button, function(self)
        local slot = SlotOf(self, bar, index)
        if not slot then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        if not pcall(GameTooltip.SetAction, GameTooltip, slot) then
            GameTooltip:SetText("")
        end
        GameTooltip:Show()
    end, function()
        GameTooltip:Hide()
    end)
    GetFFD(button).tooltip = true
end

local function BuildButton(bar, index)
    local def  = bar.def
    local name = "MonetUI" .. def.key .. "Button" .. index

    -- 只有自绘条会走到这里（宠物条 / 姿态条在 CreateBar 里提前 return 去收养暴雪按钮），
    -- 所以模板固定用安全动作按钮那一套。失败留下的半成品也登记进条，下一次只补它。
    local button = bar.buttons[index]
    if not button then
        button = CreateSecureButton(name, bar.frame, index)
        if not button then return nil end
        bar.buttons[index] = button
    end
    if GetFFD(button).built then return button end

    -- 安全按钮契约（和 Ellesmere 在 12.x 上验证过的写法一致）：
    --   * SetID(0)：让客户端的 CalculateAction 走"显式 action 属性"这条（path 2），
    --     而不是 id + actionpage；
    --   * type / typerelease：鼠标点击走 up 边（客户端对硬件鼠标强制 useOnKeyDown=false），
    --     键盘走 down 边；
    --   * useOnKeyDown 跟着玩家的 cvar 走，cvar 变化时由 SetUseOnKeyDown 重写；
    --   * **action 属性只由安全片段写**（InstallPageChild / _childupdate-mui-page）。
    --     这是"能不能施法"的分水岭：Lua 写 action → 客户端判插件越权，每次点击弹
    --     "MonetUI 已被禁用，因为该功能只对暴雪的 UI 开放"；片段写 → 正常施法（已实机验证）。
    pcall(button.SetID, button, 0)
    pcall(button.RegisterForClicks, button, "AnyDown", "AnyUp")

    EnsureFlyoutMixin(button)

    -- 类型 / 按下抬起 / 槽位全部由安全片段写（见 InstallSecureInit 的注释）。
    M.secure.InstallSecureInit(button)
    M.secure.InstallPageChild(button, index)

    -- 拖出 / 拖入
    InstallDrag(bar, button, index, false)

    button.bindName = def.bind .. index
    -- bar 必须是**框体**（SetHotkey 之类还会用到）。
    button.bar      = bar.frame

    SkinButton(button)

    -- 热键文字（跟着玩家的按键设置走）
    AB.SetHotkey(button)

    EnsureButtonTooltip(button, bar, index)

    GetFFD(button).built = true
    return button
end

AB.ButtonTextColor = ButtonTextColor
AB.BuildButton = BuildButton
AB.InstallDrag = InstallDrag
AB.UpdateButtonContent = UpdateButtonContent
