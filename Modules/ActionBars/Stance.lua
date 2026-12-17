-- Modules/ActionBars/Stance.lua
-- P4.5a：姿态条收养生命周期与悬停透明度。排在 ActionBars.lua 之后，靠 ns.AB 取共享件。
-- 安全片段字符串一个字节都不改：可见性驱动的条件串原样留在本文件。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local Widget = ns.Widget
local Secrets = ns.Secrets
local Media = ns.Media
local GetFFD = AB.GetFFD
local ButtonSize = AB.ButtonSize
local Spacing = AB.Spacing
local SkinAdoptedButton = AB.SkinAdoptedButton
local PositionBar = AB.PositionBar

--- 姿态条按钮的高宽比（与宠物条同一档）：宽度不动、高度压到 0.75，整条看起来是"扁的一排"。
--- 图标按同一个比例做竖向裁切（`iconCropV`），所以画面不会拉长变形。
local STANCE_HEIGHT_RATIO = 0.75

--- 宠物条 / 姿态条"悬停高亮"的静默透明度。**用 alpha 而不是 Hide**：alpha 不为 0 的帧在客户端
--- 眼里仍然是"显示着"的，鼠标照样进得来（暴雪自己收 HUD 帧也是这招），也不会和 [pet] 状态驱动的
--- Show/Hide 打架（补一刀 Show 会被它顶回来，屏幕上一闪一闪）。
--- 0.3 而不是 0：平时要看得见、悬停变清晰，0 会让两个关键条平时完全隐形。
local HOVER_IDLE_ALPHA = 0.3

--- 判定走轮询（`Widget:HoverWatch`，0.1 秒一次）：**绝不往暴雪的受保护按钮上挂 OnEnter**，
--- 那是往它的脚本槽里写我们的函数（AGENTS 污染模型第一条）。宠物条和姿态条共用这一套。
local function SetupHoverOnly(bar, enabled)
    local frame = bar.frame
    if not enabled then
        -- 关掉悬停模式：恢复常显（配置面板把勾去掉时走这条）。
        -- 回调是常驻登记的（bar.hoverReady），所以先关开关，否则下次鼠标进出又会被拉回 0.3。
        bar.hoverOnly = false
        pcall(frame.SetAlpha, frame, 1)
        return
    end

    bar.hoverOnly = true
    if not bar.hoverReady then
        bar.hoverReady = true
        -- 框体自己得开鼠标：不开的话，鼠标落在子按钮上时 `IsMouseOver()` 对父框体不成立。
        -- 这是**我们自己的**框体（按钮只是换了父），不写暴雪的框。
        pcall(frame.EnableMouse, frame, true)
        Widget:HoverWatch(frame,
            function() if bar.hoverOnly then pcall(frame.SetAlpha, frame, 1) end end,
            function() if bar.hoverOnly then pcall(frame.SetAlpha, frame, HOVER_IDLE_ALPHA) end end)
    end

    -- 立刻按当前鼠标位置定一次：鼠标本来就在条上时不会触发 OnEnter，否则一进来是半透明的。
    local ok, inside = pcall(frame.IsMouseOver, frame)
    local over = ok and Secrets.Bool(inside, false)
    pcall(frame.SetAlpha, frame, over and 1 or HOVER_IDLE_ALPHA)
end

--- 姿态条的可见性：宠物对战 / 载具 / 超控条时交给暴雪自己藏（它不比我们少算一步）。
local STANCE_VISIBILITY = "[petbattle][overridebar][vehicleui][possessbar] hide; show"

--- 当前职业有几个形态（德鲁伊 3、死骑 3、战士 3、盗贼 1、猎人/牧师 0…）。
--- 0 就是"这个职业没有姿态条"：我们的条不显示，暴雪的壳也放开（它本来就是空的）。
--- 上一次读到的形态数：读不到时沿用，绝不让机密数流进调用点的 `> 0` 比较。
local lastForms = 0

local function MuteStanceButton(btn)
    local data = GetFFD(btn)
    if not data.stanceMuted then
        local ok, alpha = pcall(btn.GetAlpha, btn)
        data.stanceAlpha = ok and Secrets.CanRead(alpha) and alpha or 1
        data.stanceMuted = true
    end
    pcall(btn.SetAlpha, btn, 0)
    pcall(btn.EnableMouse, btn, false)
    if btn.EnableMouseClicks then pcall(btn.EnableMouseClicks, btn, false) end
    if btn.EnableMouseMotion then pcall(btn.EnableMouseMotion, btn, false) end
end

local function UnmuteStanceButton(btn)
    local data = GetFFD(btn)
    if not data.stanceMuted then return end
    pcall(btn.SetAlpha, btn, data.stanceAlpha or 1)
    pcall(btn.EnableMouse, btn, true)
    if btn.EnableMouseClicks then pcall(btn.EnableMouseClicks, btn, true) end
    if btn.EnableMouseMotion then pcall(btn.EnableMouseMotion, btn, true) end
    data.stanceMuted = nil
    data.stanceAlpha = nil
end

local function StanceFormCount()
    -- 本客户端只有复数那个全局（`GetNumShapeshiftForms`，实机返回 3）；单数名不存在。
    if not GetNumShapeshiftForms then return lastForms end
    local ok, count = pcall(GetNumShapeshiftForms)
    -- **`type()` 判不出机密**：机密数字的 type 照样是 "number"，而调用点的 `count > 0`
    -- 是机密值比较，会抛（dev 版 EventBus 把回调里的错吞成一条聊天提示，日志里一条红字都没有）。
    -- 读不到就沿用上一次：返回 0 会让 Apply 走"还给暴雪"那条路，姿态条整体换回原生样子。
    if ok and type(count) == "number" and Secrets.CanRead(count) then
        lastForms = count
    end
    return lastForms
end

--- 把暴雪 StanceButton1..10 收养进我们自己的条。**幂等**：重复调用只是按当前尺寸重摆一遍，
--- 玩家关掉自绘条（Apply 里 ReleaseStance）后再打开时也走这里。
---
--- 为什么收养而不是像 ElvUI 那样自建 `StanceButtonTemplate` 按钮：ElvUI 的做法在正式服没问题
--- （模板的 OnClick 调 `StanceBar:Select` → `CastShapeshiftForm`），但它要求"我们自己建的受保护
--- 按钮点下去能施法"，这恰恰是本客户端踩过坑的地方（自绘 `type="pet"` 按钮属性全对、点击没反应）。
--- 收养得到的是原生按钮 + 原生施法路径，和宠物条已经验证过的那条完全一致；Ellesmere 在本客户端
--- 也是这么做的（`EllesmereUIActionBars.lua:3136` "Stance bar: reuse StanceButton1-N"）。
local function AdoptStanceButtons(bar)
    local frame = bar.frame
    local size, spacing = ButtonSize(), Spacing()
    -- 高 = 宽 × 0.75（吸附像素格）：横向步进仍按**宽**算，所以每格是"扁的"、条整体矮一格。
    local height = Media:SnapUnit(size * STANCE_HEIGHT_RATIO)

    -- 先数一遍一共几个（暴雪固定建 10 个；缺哪个就到此为止，不要在中间留空洞）。
    local total = 0
    for i = 1, 10 do
        if not _G["StanceButton" .. i] then break end
        total = i
    end
    if total == 0 then return 0 end

    -- 只显示当前职业实际有的形态数（暴雪自己也会 SetShown，但它的那一步在战斗里可能被拒，
    -- 所以我们在**脱战**的这次排布里把状态写对：多出来的格子直接藏掉，不留一排空格子）。
    local forms = StanceFormCount()

    for i = 1, total do
        local btn = _G["StanceButton" .. i]
        bar.buttons[i] = btn
        pcall(btn.SetParent, btn, frame)
        pcall(btn.ClearAllPoints, btn)
        pcall(btn.SetSize, btn, size, height)
        pcall(btn.SetScale, btn, 1)
        -- 排布：**左对齐**，第 1 个形态贴条的左端，后面依次往右；藏起来的 N+1..10 排在更右边
        -- （会被 Hide，看不见也不响应鼠标），所以可见的那几格左端永远和 3 号条左边对齐。
        local step = size + spacing
        local offset = (i - 1) * step
        -- 竖直方向锚**底边**对齐条底边（不是中心）：这样即使条的尺寸没设上，这一排也和 3 号条同一行。
        pcall(btn.SetPoint, btn, "BOTTOMLEFT", frame, "BOTTOMLEFT", offset, 0)
        if forms >= 1 and i > forms then
            MuteStanceButton(btn)
        else
            UnmuteStanceButton(btn)
        end
        -- 竖向裁切比例先登记再换肤：`EnsureAdoptedIcon` 按它把图标取中间 0.75 那条，
        -- 画面因此不拉伸（与宠物条同一套机制，宠物条另有更紧的采样范围）。
        ns:Mark(btn, "iconCropV", STANCE_HEIGHT_RATIO)
        SkinAdoptedButton(btn)
        -- 放开过一次（ReleaseStance 藏了边框）再收养回来时，边框要重新露出来。
        local border = GetFFD(btn).adoptedBorder
        if border then pcall(border.Show, border) end
    end
    -- pcall 的第一个参数是**函数**，`self` 还得显式再传一遍（漏了就是静默失败：实机表现为
    -- 这条条宽高停在 2×2、按钮全挂在框外 —— 反而是"按钮位置看着对、条的矩形是错的"）。
    -- 宽度只算**可见的**形态数：藏起来的格子挂在框外更右边，不用占地方。
    local visible = (forms >= 1) and forms or total
    pcall(frame.SetSize, frame, visible * size + math.max(visible - 1, 0) * spacing, height)
    return total
end

--- 姿态条本体：Build 只建容器，受保护收养 / 壳静音 / 排版由脱战路径 EnsureStanceAdoption 做。
local function BuildStanceBar(bar, frame, def)
    bar.page = 0
    return bar
end

local function EnsureStanceAdoption(bar)
    if AdoptStanceButtons(bar) == 0 then
        -- 一个按钮都没拿到：**别动暴雪那条**，让它照原生方式显示（宁可丑，不能没有）。
        pcall(bar.frame.Hide, bar.frame)
        return nil
    end

    -- **不再压壳的 alpha / 鼠标**（2026-12-06 实机）：按钮全部搬走之后，壳里只剩
    -- `StanceBarButtonContainer1..10` 这些空容器，alpha 置 1 截图里一个像素都看不见
    -- （rogue / Stealth 一个形态时实测）。而往壳上写 alpha 会把它标脏 —— 之后暴雪自己的
    -- `StanceBar:Update → UpdateState → UpdateGridLayout → EditModeManager:UpdateActionBarLayout`
    -- 就带着我们的名义跑，战斗里被拦成 `MainActionBar:ClearAllPointsBase()` 一屏红字
    -- （taint.log 10:24:10：`IsInitialized` 读 `self.systemInfo` 已是 tainted，紧接一条
    -- "blocked in combat because of taint from MonetUI"）。壳留干净、事件照跑，布局就不被拒。

    bar.visibility = STANCE_VISIBILITY
    if RegisterStateDriver then
        pcall(RegisterStateDriver, bar.frame, "visibility", STANCE_VISIBILITY)
    end
    PositionBar(bar)
    bar.page = 0
    return bar
end

--- 把收养的姿态按钮还给暴雪（外壳也放开）：玩家关掉自绘条时，原生姿态条要能照常显示。
local function ReleaseStance(bar)
    if bar then
        for i, btn in ipairs(bar.buttons) do
            UnmuteStanceButton(btn)
            -- 我们自己的边框子框体藏起来（按钮回到原生样子时不该多一圈）。
            local border = GetFFD(btn).adoptedBorder
            if border then pcall(border.Hide, border) end
            -- 容器优先用按钮自己记的（`ActionBarMixin:ActionBar_OnLoad` 写的 `actionButton.container`），
            -- 名字只是兜底：`StanceBarButtonContainer1..10`。
            local container = btn.container or _G["StanceBarButtonContainer" .. i]
            if container then
                pcall(btn.SetParent, btn, container)
                pcall(btn.ClearAllPoints, btn)
                pcall(btn.SetSize, btn, 30, 30)
                pcall(btn.SetPoint, btn, "CENTER", container, "CENTER", 0, 0)
            end
            -- 交还时连同竖向裁切一起还回去：不清的话原生姿态条还按 0.75 采样（图标上下一截）。
            ns:Mark(btn, "iconCropV", nil)
        end
    end
    -- 壳从来不再压 alpha（见 EnsureStanceAdoption 的头注），所以这里没有 Unmute 要补。
end

AB.SetupHoverOnly = SetupHoverOnly
AB.StanceFormCount = StanceFormCount
AB.BuildStanceBar = BuildStanceBar
AB.EnsureStanceAdoption = EnsureStanceAdoption
AB.ReleaseStance = ReleaseStance
