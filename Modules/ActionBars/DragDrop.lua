-- Modules/ActionBars/DragDrop.lua
-- 拖放接住器：每条条一只"只在手里拿着东西时才开鼠标"的透明接住器，
-- 按光标坐标算出目标格再 PlaceAction（普通 Frame 收不到 OnReceiveDrag，见下方长注释）。
-- 接口面：
--   * 输入：M.SlotOf（格子 → 动作槽位）；
--   * 输出：M.dragdrop.EnsureDropCatcher(bar)。

local ADDON_NAME, ns = ...
local Scheduler = ns.Scheduler

local M = ns:GetModule("ActionBars")
if not M then return end

local SlotOf = M.SlotOf
-- 共享守卫首先调用 ns:IsRestricted() 覆盖六类限制，再补登录 / reload 当拍的原生战斗标志。
local Locked = M.ProtectedLocked

local Secrets = ns.Secrets

-- ---------------------------------------------------------------------------
-- 拖放接住器
--
-- 为什么需要它：把技能拖到格子上时，客户端是按"光标下最上层的可点框体"派发 OnReceiveDrag 的。
-- 我们的按钮虽然 level 61，但暴雪主条（MainActionBar，alpha 0、鼠标还开着、level 50）
-- 的矩形 786,45 562×45 正好压住 bar1 上半截和 bar2 整条 —— 实测 bar2 整排收不到
-- OnReceiveDrag（日志里只有 dstart，没有一次 receive），表现就是"bar2 放不进去、
-- 其它两排要对准一点"。
--
-- 解法：每条条上挂一只**只在手里拿着东西时才开鼠标**的透明接住器（level 70，压住整条），
-- 放下时按光标坐标**算**出目标格（不再依赖命中判定），再 PlaceAction。
-- 平时它关着鼠标，所以点击照旧落在我们自己的按钮上。
local dropCatchers = setmetatable({}, { __mode = "k" })
-- 接住器也是安全框；鼠标持有状态进弱旁表，不往对象上写 holding 字段。
local catcherStates = setmetatable({}, { __mode = "k" })

local function CursorUI()
    local x, y = GetCursorPosition()
    if not x then return nil end
    local scale = UIParent:GetEffectiveScale() or 1
    if scale == 0 then scale = 1 end
    return x / scale, y / scale
end

--- 光标落在这一条的第几格（1..n），不在条上返回 nil。
--- **按每个按钮自己的矩形判断**，不再用"条的左下角 + 格子间距"推算：
---   * GetLeft/GetBottom 已经是屏幕（UIParent 缩放后）坐标，再乘一次缩放会整体偏移；
---   * 间距/内边距一旦和 LayoutBar 不一致，推算出来的格子就会错位。
--- 逐格命中不存在这两个问题，而且天然支持将来每条不同的格子尺寸。
local function IndexAtCursor(bar)
    local cx, cy = CursorUI()
    if not cx or not cy then return nil end
    local upScale = UIParent:GetEffectiveScale() or 1
    for index, button in ipairs(bar.buttons) do
        local left, bottom = button:GetLeft(), button:GetBottom()
        if left and bottom then
            local s = (button:GetEffectiveScale() or upScale) / upScale
            local w = (button:GetWidth() or 0) * s
            local h = (button:GetHeight() or 0) * s
            if cx >= left and cx <= left + w and cy >= bottom and cy <= bottom + h then
                return index
            end
        end
    end
    return nil
end

-- ---- 接住器的鼠标结算：一条共享轮询，不是每条动作栏一条 ------------------------
-- 旧写法给每颗接住器各注册一条 100ms 订阅且从不注销（弱键表抓不住闭包）：3–8 条常驻
-- 30–80 拍/秒，每拍 InCombatLockdown + UnitAffectingCombat + IsShown + GetCursorInfo。
-- 现在整个模块只有一条：战斗门只判一次，账空了就摘订阅；有新接住器再由 EnsurePoller 挂回来。
local pollId = nil
local PollCatchers, EnsurePoller
local pendingCatchers = {}
local EnsureDropCatcher
local function RetryDropCatchers()
    if Locked() then return false end
    local pending = pendingCatchers
    pendingCatchers = {}
    for bar in pairs(pending) do
        if M.enabled ~= false and M.own then EnsureDropCatcher(bar) end
    end
    return true
end

PollCatchers = function()
    -- 六类限制统一由 Core 记账；限制期一个字节都不写，接住器保持现状，下一拍再结算。
    -- 但**不能只是 return**：模板自带事件会把接住器的鼠标打开，而它是 α0 / level 70、
    -- 压住整条动作条，鼠标一开就把所有点击吞掉（12-27 实机「动作条鼠标点击无法动作」）。
    -- 战斗中 EnableMouse 是受保护写入（必被拒），所以排一条解禁补做，由 Core 的排空队列
    -- 在脱战那一拍重跑本函数把它关回去；同 key 去重，限制期反复排也不叠加。
    if Locked() then
        ns:AfterCombat("actionbars-drop-catchers-mute", PollCatchers, "regen")
        return
    end

    local any = false
    local cursorHolding = nil    -- 懒算：一颗接住器都不显示时，这一拍根本不用问光标
    for bar, catcher in pairs(dropCatchers) do
        any = true
        local frame = bar.frame
        -- IsShown 在受限环境可能是机密值：走 Secrets.Bool，读不出来按"没显示"（= 关鼠标，更安全）。
        -- **条隐藏着也要结算**（不能提前 return）：接住器压在条的矩形上、level 70，
        -- 模板自带的事件会把它的鼠标打开；不给它结算就永远停在 mouse=true
        -- 实机：bar4 的接住器压在姿态条上，姿态那几格点下去变成"动作条第 1 格"。
        local active = false
        if frame and Secrets.Bool(frame:IsShown(), false) then
            if cursorHolding == nil then cursorHolding = (GetCursorInfo() ~= nil) end
            active = cursorHolding
        end
        local state = catcherStates[catcher]
        if not state then state = {}; catcherStates[catcher] = state end
        if active ~= state.holding then
            state.holding = active
            pcall(catcher.EnableMouse, catcher, active)
        end
    end

    -- 账空了（模块关掉 / 条重建把弱键条目放掉）就摘订阅，别留一条空转的 10Hz。
    if not any and pollId then
        Scheduler:Unregister(pollId)
        pollId = nil
    end
end

EnsurePoller = function()
    if pollId then return end
    pollId = Scheduler:Every(100, PollCatchers, "动作条:拖放接收器")
end

EnsureDropCatcher = function(bar)
    if dropCatchers[bar] then return dropCatchers[bar] end
    if Locked() then
        -- CreateBar 可以在登录 / reload 的受限当拍先建普通容器；安全接住器必须整笔推迟。
        pendingCatchers[bar] = true
        ns:AfterCombat("actionbars-drop-catchers", RetryDropCatchers, "regen")
        return nil
    end
    pendingCatchers[bar] = nil
    local frame = bar.frame
    -- **必须用暴雪模板建**：实机证明普通 Frame 收不到 OnReceiveDrag（一次都没有），
    -- 而之前那版 ActionBarButtonTemplate 做的透明代理是能收到拖放的。所以接住器也用它。
    -- **必须带名字**：ActionButtonTemplate 的 OnLoad -> UpdateHotkeys 会拼 GetName()，
    -- 匿名框体会抛 "ActionButton.lua:489: attempt to concatenate a nil value"（日志里 16 次）。
    local catcherName = "MonetUIDropCatcher" .. tostring(bar.index or 0)
    local catcher
    for _, tmpl in ipairs({ "ActionBarButtonTemplate, SecureActionButtonTemplate",
                            "ActionButtonTemplate, SecureActionButtonTemplate",
                            "SecureActionButtonTemplate" }) do
        local ok, made = pcall(CreateFrame, "CheckButton", catcherName, UIParent, tmpl)
        if ok and made then catcher = made break end
    end
    if not catcher then return nil end
    catcherStates[catcher] = {}
    -- **它只是接住拖放，绝不能施法、也不该有提示框。**
    -- ActionBarButtonTemplate 会带来暴雪 ActionButton 的 OnClick / OnEnter：
    --   * OnClick 在它没有 action 属性时会按 CalculateAction(id=0) 算成"动作条第 1 格"，
    --     于是点在它上面会放出 1 号格的法术（实机：宠物条 10 格全放"奥术射击"，
    --     提示框也写着"奥术射击"—— 因为鼠标其实落在它身上，它在 level 70，压着我们的按钮）；
    --   * OnEnter/OnLeave 会挂一个跟我们按钮无关的提示框。
    -- 我们只要它的 OnReceiveDrag / OnMouseUp（下面自己设），所以把模板带来的脚本全摘掉。
    pcall(catcher.SetScript, catcher, "OnClick", nil)
    pcall(catcher.SetScript, catcher, "OnEnter", nil)
    pcall(catcher.SetScript, catcher, "OnLeave", nil)
    pcall(catcher.SetAttribute, catcher, "type", nil)
    pcall(catcher.SetAttribute, catcher, "action", nil)
    if catcher.RegisterForClicks then pcall(catcher.RegisterForClicks, catcher) end
    catcher:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    catcher:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
    catcher:SetFrameStrata("MEDIUM")
    catcher:SetFrameLevel(70)
    catcher:SetAlpha(0)
    -- **必须 Show**：OnUpdate 只在 Show 的框体上跑，隐藏的框体也不参与鼠标命中 ——
    -- 之前没 Show，结果它既不轮询也收不到放下事件（拖放依旧全废）。
    catcher:Show()
    catcher:EnableMouse(false)
    catcher:SetScript("OnReceiveDrag", function(self)
        if Locked() then return end
        local index = IndexAtCursor(bar)
        local button = index and bar.buttons[index]
        local slot = button and SlotOf(button, bar, index)
        if slot and PlaceAction then pcall(PlaceAction, slot) end
        catcherStates[self].holding = false
        pcall(self.EnableMouse, self, false)
    end)
    -- **OnReceiveDrag 在这个客户端不派发给普通框体**（实机：接住器 mouse=true、光标确实拿着法术，
    -- 但一次 RECV 都没有）。所以真正的落点走 OnMouseUp：松手时只要手里还有东西，就按坐标算格子
    -- 再 PlaceAction —— 这也是"点一下把技能放进格子"的标准行为。
    catcher:SetScript("OnMouseUp", function(self)
        if Locked() then return end
        if GetCursorInfo() == nil then return end
        local index = IndexAtCursor(bar)
        local button = index and bar.buttons[index]
        local slot = button and SlotOf(button, bar, index)
        if slot and PlaceAction then pcall(PlaceAction, slot) end
    end)
    -- 10Hz 轮询：只在"这条条显示着"**并且**手里拿着东西（法术/物品/宏）时才开鼠标。
    -- 早期写法是"条不显示就直接 return"——那会漏掉最重要的那一拍：接住器是挂在**条的矩形**上的
    -- （level 70，压过我们的按钮），而模板自带的事件会把它鼠标打开；条隐藏时不给它结算，
    -- 它就永远停在 mouse=true。实机后果：bar4..8 只有 3 组却开着接住器，
    -- bar4 的接住器正好压在姿态条上，姿态那几格点下去变成"动作条第 1 格"。
    -- 所以每一拍都算出一个**期望状态**，和当前状态不一致就写过去（包括"关掉"）。
    -- 这条轮询现在是**整个模块共用一条**（见上面 PollCatchers），不再每颗接住器各挂一条。
    dropCatchers[bar] = catcher
    EnsurePoller()
    return catcher
end

M.dragdrop = {
    EnsureDropCatcher = EnsureDropCatcher,
}
