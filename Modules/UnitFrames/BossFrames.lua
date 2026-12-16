-- Modules/UnitFrames/BossFrames.lua
-- 首领框架：自建按钮 + visibility 驱动 + Monet 皮肤（血条/能量/名字/选中边框复用 Groups.lua 的样式）。
-- 可逆压制暴雪的 Boss1TargetFrame..Boss5TargetFrame（alpha/鼠标静音，不卸事件、不写脚本）；
-- 自建按钮由客户端受限环境控制显隐（[@bossN,exists] show; hide）。

local ADDON_NAME, ns = ...

local M = { name = "BossFrames" }

-- 延迟取值（防 nil 崩溃）
local function S(k, fb)
    local v = ns and ns[k]
    if v ~= nil then return v end
    return fb
end

local Secrets  = function() return S("Secrets") end
local Widget   = function() return S("Widget") end
local Color    = function() return S("Color") end
local Media    = function() return S("Media") end
local Math     = function() return S("Math") end
local EventBus = function() return S("EventBus") end
local Mover    = function() return S("Mover") end
local Compat   = function() return S("Compat") end

local MAX_BOSS  = 5
local BORDER     = 1
local RANGE_ALPHA = 0.45
local RANGE_INTERVAL = 0.25
local CAST_HEIGHT = 10
local CAST_GAP = 2

-- 施法条倒计时文字格式化（与姓名板同一套 C_StringUtil 对象；没这个 API 时退回纯时钟）
local castFormatter
if type(_G.C_StringUtil) == "table" and type(C_StringUtil.CreateSecondsFormatter) == "function" then
    local ok, f = pcall(C_StringUtil.CreateSecondsFormatter)
    if ok and f then
        castFormatter = f
        local E = _G.Enum
        if E and E.SecondsFormatterAbbreviation and E.SecondsFormatterAbbreviation.OneLetter then
            pcall(f.SetDefaultAbbreviation, f, E.SecondsFormatterAbbreviation.OneLetter)
        end
        pcall(f.SetMillisecondsThreshold, f, 60)
    end
end

-- ================================ 配置 ================================

local function Config()
    local db = ns and type(ns.DB) == "function" and ns:DB()
    return db and db.bossFrames
end

local function InCombat()
    -- 优先用 ns:InCombat()：登录/重载当拍 InCombatLockdown() 会给假的 false（AGENTS 实机判例）。
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

--- 受保护写入门槛与 Core 同源：Map 只加密数据，其余限制延迟写入。
local function Restricted()
    if type(ns.CanRunProtectedWork) == "function" then return not ns:CanRunProtectedWork() end
    if type(ns.IsRestricted) == "function" then return ns.IsRestricted() end
    return InCombat()
end

local function FrameHeight(cfg)
    local b = BORDER
    local power = cfg.power or 0
    return b * 2 + (cfg.health or 16) + (power > 0 and (1 + power) or 0)
end

local function ShowCast(cfg)
    return cfg.showCast ~= false
end

local function SlotHeight(cfg)
    return FrameHeight(cfg) + (ShowCast(cfg) and (CAST_GAP + CAST_HEIGHT) or 0)
end

-- ================================ 复用 Groups.lua 的样式函数 ================================

local function StyleReady()
    local gf = ns and type(ns.GetModule) == "function" and ns:GetModule("GroupFrames")
    return gf and type(gf.StyleButton) == "function"
end

local function GetGroupFrames()
    return ns and type(ns.GetModule) == "function" and ns:GetModule("GroupFrames")
end

-- ================================ 状态更新（首领框独立路径） ================================

local byIndex = {}   -- [1..5] → button
local byUnit = {}    -- "bossN" → button

local UpdateCast   -- 前向声明：状态更新尾部会顺带刷新施法状态

--- 受保护安全按钮不能写 button:SetAlpha（战斗中/受限窗口会被拒）；按 Groups.lua 同一做法，
--- 只把 alpha 落到它里面的子框 / 覆盖层。
local function SetContentAlpha(button, alpha)
    if button.contentAlpha == alpha then return end
    button.contentAlpha = alpha
    if button.health then button.health:SetAlpha(alpha) end
    if button.power then button.power:SetAlpha(alpha) end
    if button.overlay then button.overlay:SetAlpha(alpha) end
    local cast = button.cast
    if cast then
        cast:SetAlpha((alpha or 1) * (cast.visible and 1 or 0))
    end
end

--- 受限期 UnitExists 可能返回机密布尔：真值测试会被拦，这里用 Secrets.Bool；机密时按 true 处理
--- （宁可多刷一次，不可让首领框在战斗中停更）。
local function UnitExistsSafe(unit)
    local ok, exists = pcall(_G.UnitExists, unit)
    if not ok then return false end
    local secrets = Secrets()
    if not secrets then return exists == true end
    return secrets.Bool(exists, true)
end

local function UpdateState(button)
    local unit = button.unit
    if not unit or not UnitExistsSafe(unit) then button.cachedName = nil; return end

    local secrets = Secrets()
    local widget = Widget()
    local color = Color()
    local media = Media()
    local mathm = Math()
    if not secrets or not widget or not color or not media then return end

    -- 血量：战斗中 UnitHealth/UnitHealthMax 是机密值。用 Secrets.SetBar 把**原始机密值**直接喂给
    -- SetMinMaxValues/SetValue（文档标注这两个允许污染代码传机密，引擎渲染）。不要走 Secrets.Number
    -- （对机密返回 nil → 条停在 1/1），也不要做 `> 0` 比较（机密不能比）。
    secrets.SetBar(button.health, UnitHealth(unit), UnitHealthMax(unit))

    -- 能量同上：机密值直接交给 SetBar。
    if button.power then
        secrets.SetBar(button.power, UnitPower(unit), UnitPowerMax(unit))
        local pt = UnitPowerType(unit)
        local pr, pg, pb = 0, 0, 1
        if _G.PowerBarColor and pt and _G.PowerBarColor[pt] then
            local c = _G.PowerBarColor[pt]
            pr, pg, pb = c.r or 0, c.g or 0, c.b or 1
        end
        pcall(button.power.SetStatusBarColor, button.power, pr, pg, pb, 1)
    end

    -- 名字：战斗中 UnitName 是机密值。**直接把机密 name 传给 SetTextToFit/SetText**（文档标注允许传
    -- 机密，引擎渲染）；不能用 FitText（字符串操作会碰机密）。
    if button.name then
        local ok, name = pcall(UnitName, unit)
        if ok and name ~= nil then
            if button.name.SetTextToFit then
                pcall(button.name.SetTextToFit, button.name, name)
            else
                pcall(button.name.SetText, button.name, name)
            end
        end
    end

    -- 职责图标：形状说明职责，颜色说明队长/助理（Color:RoleTint，和 Groups 同一口径）；首领无职责则整块藏掉。
    if button.role and _G.UnitGroupRolesAssigned then
        local ok, role = pcall(UnitGroupRolesAssigned, unit)
        if ok and secrets.CanRead(role) then
            local key
            if role == "TANK" then
                key = "monet_role_tank"
            elseif role == "HEALER" then
                key = "monet_role_heal"
            elseif role == "DAMAGER" then
                key = "monet_role_dps"
            end
            if key then
                button.role:SetTexture(media:Texture(key))
                button.role:SetVertexColor(color:RoleTint(unit))
                button.role:Show()
            else
                button.role:Hide()
            end
        end
    end

    -- 选中边框（selectEdges 由 Widget:Theme 创建）
    local edges = button.selectEdges
    if edges and color and type(color.GetHighlight) == "function" then
        local isTarget = false
        local ok, same = pcall(UnitIsUnit, unit, "target")
        if ok and not secrets.IsSecret(same) and secrets.Bool(same) then
            isTarget = true
        end
        local r, g, b = color:GetHighlight()
        local alpha = isTarget and 1 or 0
        for i = 1, 4 do edges[i]:SetVertexColor(r, g, b, alpha) end
    end

    -- 距离 alpha
    local ok, inRange, checked = pcall(UnitInRange, unit)
    local known, near
    if ok and not secrets.IsSecret(checked) then known = secrets.Bool(checked) end
    if ok and secrets.IsSecret(inRange) then
        near = true
    elseif ok then
        near = secrets.Bool(inRange, true)
    end
    SetContentAlpha(button, (known and not near) and RANGE_ALPHA or 1)

    local gf = GetGroupFrames()
    if gf and type(gf.UpdateHealthText) == "function" then
        gf.UpdateHealthText(button)
    end
    if UpdateCast then UpdateCast(button) end
end

-- ================================ 首领施法条 ================================
-- 挂在按钮正下方（按钮的普通子框）：按钮被 visibility 驱动隐藏时一起消失；
-- 位置只在建框 / Restyle（脱战）时写，战斗中只更新 SetValue / SetText / 顶点色与子框 alpha。

local function HideCastBar(button)
    local cast = button and button.cast
    if not cast or not cast.visible then return end
    cast.visible = false
    cast.engine, cast.engineText = nil, nil
    cast.endClock, cast.startClock = nil, nil
    cast:SetScript("OnUpdate", nil)
    if cast.binding then pcall(cast.binding.SetEnabled, cast.binding, false) end
    if cast.timer then cast.timer:SetText("") end
    cast:SetAlpha(0)
end

local function CastOnUpdate(self)
    local now = _G.GetTime()
    if not self.engine then
        pcall(self.fill.SetValue, self.fill, now * 1000)
    end
    if self.engineText then return end
    local endClock = self.endClock
    if endClock then
        local left = endClock - now
        if left < 0 then left = 0 end
        if left < 10 then
            self.timer:SetText(string.format("%.1f", left))
        else
            self.timer:SetText(string.format("%d", math.floor(left + 0.5)))
        end
    else
        self.timer:SetText("")
    end
end

local function StyleCastBar(button, cfg)
    if not ShowCast(cfg) then
        if button.cast then HideCastBar(button); button.cast:SetAlpha(0) end
        return
    end
    local widget = Widget()
    if not widget then return end
    local cast = button.cast
    local inner = (cfg.width or 180) - BORDER * 2
    if not cast then
        cast = widget:CreateFrame(nil, button, inner, CAST_HEIGHT)
        widget:Theme(cast, { thickness = 1, bgAlpha = 0.92 })
        cast:SetPoint("TOPLEFT", button, "BOTTOMLEFT", BORDER, -CAST_GAP)

        local fill = widget:Bar(cast, inner - 2, math.max(1, CAST_HEIGHT - 2))
        fill:SetPoint("TOPLEFT", cast, "TOPLEFT", BORDER, -BORDER)
        fill:SetPoint("BOTTOMRIGHT", cast, "BOTTOMRIGHT", -BORDER, BORDER)

        local text = widget:Font(cast, 9, "pixel", "white", "LEFT")
        text:SetPoint("LEFT", cast, "LEFT", 4, 0)
        text:SetPoint("RIGHT", cast, "RIGHT", -30, 0)
        text:SetWordWrap(false)

        local timer = widget:Font(cast, 9, "pixel", "neutral", "RIGHT")
        timer:SetPoint("RIGHT", cast, "RIGHT", -3, 0)

        cast.fill, cast.text, cast.timer = fill, text, timer
        cast.unit = button.unit
        cast.visible = false
        cast:SetAlpha(0)

        -- 引擎倒计时（战斗机密施法时间下照常走）；没有这个 API 时由 CastOnUpdate 走时钟。
        if type(_G.C_DurationUtil) == "table" and type(C_DurationUtil.CreateDurationTextBinding) == "function" then
            local okB, binding = pcall(C_DurationUtil.CreateDurationTextBinding)
            if okB and binding and type(binding.SetFontString) == "function" then
                local E = _G.Enum
                if castFormatter and E and E.DurationTextBindingProperty and type(binding.SetTextFormat) == "function" then
                    pcall(binding.SetTextFormat, binding, "{}", {
                        { property = E.DurationTextBindingProperty.RemainingDuration, formatter = castFormatter },
                    })
                elseif castFormatter and type(binding.SetFormatter) == "function" then
                    pcall(binding.SetFormatter, binding, castFormatter)
                end
                if pcall(binding.SetFontString, binding, timer) then
                    pcall(binding.SetEnabled, binding, false)
                    cast.binding = binding
                end
            end
        end
        button.cast = cast
    else
        cast:SetSize(inner, CAST_HEIGHT)
        cast.fill:SetSize(inner - 2, math.max(1, CAST_HEIGHT - 2))
        cast.unit = button.unit
    end
    return cast
end

UpdateCast = function(button)
    local cast = button and button.cast
    if not cast then return end
    local cfg = Config()
    if not cfg or cfg.enabled == false or not ShowCast(cfg) then return HideCastBar(button) end
    local unit = button.unit
    if not unit or not UnitExistsSafe(unit) then return HideCastBar(button) end
    local compat = Compat()
    if not compat or type(compat.CastInfo) ~= "function" then return HideCastBar(button) end

    local name, _, startMS, endMS, notInterruptible = compat:CastInfo(unit, false)
    local channel = false
    if type(name) == "nil" then
        name, _, startMS, endMS, notInterruptible = compat:CastInfo(unit, true)
        channel = true
    end
    if type(name) == "nil" then return HideCastBar(button) end

    local secrets = Secrets()
    local color = Color()
    if not secrets or not color then return HideCastBar(button) end

    cast.visible = true
    cast:SetScript("OnUpdate", CastOnUpdate)
    cast.text:SetText(name)

    -- 原始时间直接交给状态条；机密值不做算术、不比较（同姓名板/目标施法条）。
    local from, to = startMS, endMS
    if not secrets.IsSecret(from) then from = from or 0 end
    if not secrets.IsSecret(to) then to = to or 1 end
    pcall(cast.fill.SetMinMaxValues, cast.fill, from, to)

    local notInt = secrets.Bool(notInterruptible, false)
    if notInt then
        cast.fill:SetStatusBarColor(color:GetNeutral())
    elseif channel then
        cast.fill:SetStatusBarColor(0.62, 0.62, 0.92)
    else
        cast.fill:SetStatusBarColor(color:GetResource())
    end

    local durationObj
    local durationFn = channel and _G.UnitChannelDuration or _G.UnitCastingDuration
    if type(durationFn) == "function" then
        local okD, d = pcall(durationFn, unit)
        if okD then durationObj = d end
    end
    cast.engine, cast.engineText = nil, nil
    if durationObj and type(cast.fill.SetTimerDuration) == "function" then
        local E = _G.Enum
        local dir = channel and E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.RemainingTime
                            or E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.ElapsedTime
        if pcall(cast.fill.SetTimerDuration, cast.fill, durationObj, nil, dir) then
            cast.engine = true
            cast.timer:SetText("")
            local b = cast.binding
            if b and type(b.SetDuration) == "function" then
                pcall(b.SetEnabled, b, true)
                if pcall(b.SetDuration, b, durationObj) then cast.engineText = true end
            end
        end
    end
    if not cast.engine then
        local endClock = secrets.Number(endMS)
        cast.endClock = endClock and (endClock / 1000) or nil
        local startClock = secrets.Number(startMS)
        cast.startClock = (startClock and cast.endClock) and (startClock / 1000) or nil
    else
        cast.endClock, cast.startClock = nil, nil
    end

    cast:SetAlpha(button.contentAlpha or 1)
end
-- ================================ 样式 + 建按钮 ================================

-- 底板压到不透明：面板那档本就比血条暗，半透明会让背后框体透上来吃掉对比度（Theme 不认 bg 键）。
local function ThemeOpaque(button)
    local widget = Widget()
    if widget and button.SetBackdrop then
        widget:Theme(button, { thickness = BORDER, bgAlpha = 1.0 })
    end
end

local function StyleButton(button, cfg)
    if not button then return end

    if StyleReady() then
        local gf = GetGroupFrames()
        if gf and type(gf.StyleButton) == "function" then
            gf.StyleButton(button, cfg, (cfg.width or 180) < 100)
            if type(gf.NameCap) == "function" then
                button.nameCap = gf.NameCap(cfg)
            end
            ThemeOpaque(button)
            StyleCastBar(button, cfg)
        end
        return
    end

    -- 降级：简易皮肤
    local w = cfg.width or 180
    local h = FrameHeight(cfg)
    button:SetSize(w, h)
    local widget = Widget()
    ThemeOpaque(button)

    local inner = w - BORDER * 2
    local healthH = cfg.health or 16

    if not button.health and widget then
        button.health = widget:Bar(button, inner, healthH)
        button.health:SetPoint("TOPLEFT", button, "TOPLEFT", BORDER, BORDER)
    end
    if button.health and widget then
        button.health:SetSize(inner, healthH)
        -- B1 血条刻度线（25/50/75%）：降级路径自己的接入点；GroupFrames 在场时上面 StyleReady()
        -- 已经把样式整个交给 gf.StyleButton → StyleHealthBars，那条路里已接，这里不会重复跑。
        widget:BarTicks(button.health, { width = inner, height = healthH })
    end

    local powerH = cfg.power or 0
    if powerH > 0 and widget then
        if not button.power then
            -- 能量条：纯高亮平涂，不用渐变（和玩家/小队框同一口径）。
            button.power = widget:Bar(button, inner, powerH, "monet_barfill")
        end
        button.power:SetPoint("BOTTOMLEFT", button, "BOTTOMLEFT", BORDER, BORDER)
        button.power:Show()
    end

    if not button.name and widget then
        -- white 键：首领框名字压血条恒纯白（HUD 语义）；10px 功能字号不动。
        button.name = widget:Font(button, 10, "pixel", "white", "LEFT")
        button.name:SetWordWrap(false)
        if button.name.SetShadowColor then
            button.name:SetShadowColor(0, 0, 0, 1)
            button.name:SetShadowOffset(1, -1)
        end
    end
    if button.name then
        button.name:ClearAllPoints()
        button.name:SetPoint("LEFT", button, "LEFT", BORDER + 3, 0)
        button.name:SetSize(inner - 6, 13)
    end
    StyleCastBar(button, cfg)
end

local function CreateButton(index, cfg)
    local unit = "boss" .. index

    -- **必须是 SecureUnitButtonTemplate**：点击由客户端在受限环境里执行（*type1 = target /
    -- *type2 = togglemenu，和 Groups 的 SecureInit 同一套）。普通 Button 上直接 TargetUnit /
    -- ToggleDropDownMenu 是受保护调用，战斗中必被拦成 ADDON_ACTION_FORBIDDEN；建不出来就退回
    -- 普通 Button（只显示不点击，绝不挂受保护的 OnClick）。
    local ok, button = pcall(CreateFrame, "Button", "MonetBossButton" .. index, nil,
        "SecureUnitButtonTemplate")
    local secure = ok and button
    if not secure then
        ok, button = pcall(CreateFrame, "Button", "MonetBossButton" .. index, nil)
        if not ok or not button then return nil end
    end

    button:SetID(0)
    button.unit = unit
    button:RegisterForClicks("AnyDown", "AnyUp")

    if secure then
        pcall(button.SetAttribute, button, "unit", unit)
        pcall(button.SetAttribute, button, "*type1", "target")
        pcall(button.SetAttribute, button, "*type2", "togglemenu")
    end

    StyleButton(button, cfg)

    return button
end

local function RegisterBossDriver(button, unit)
    if type(_G.RegisterStateDriver) == "function" then
        pcall(_G.RegisterStateDriver, button, "visibility",
            "[@" .. unit .. ",exists] show; hide")
    end
end

-- ================================ 容器 / 锚点 ================================

local bossAnchor
local bossButtons = {}
local ticker

local bossActive = false

local function Tick()
    local secrets = Secrets()
    if not secrets then return end
    for i = 1, MAX_BOSS do
        local btn = bossButtons[i]
        -- 绝不拿 IsShown() 当门：受限窗口里它可能是机密布尔，Secrets.Bool 会落回 false，
        -- 首领框就会在整个战斗里停更（这正是 12-16 玩家报「首领框失效」的直接原因）。
        if btn and btn.unit and UnitExistsSafe(btn.unit) then
            UpdateState(btn)
        end
    end
end

local function StartTicker()
    if ticker then return end
    if type(ns.Scheduler) == "table" and type(ns.Scheduler.Every) == "function" then
        ticker = ns.Scheduler:Every(RANGE_INTERVAL * 1000, Tick, "首领框:距离扫描")
    end
end

local function BuildBoss(cfg)
    if bossAnchor then
        bossActive = true
        bossAnchor:Show()
        StartTicker()
        return bossButtons
    end

    local slot = SlotHeight(cfg)
    local spacing = cfg.spacing or 2
    bossAnchor = CreateFrame("Frame", "MonetBossAnchor", UIParent)
    bossAnchor:SetSize(cfg.width or 180, MAX_BOSS * slot + (MAX_BOSS - 1) * spacing)

    for i = 1, MAX_BOSS do
        local btn = CreateButton(i, cfg)
        if btn then
            local unit = btn.unit
            btn:SetParent(bossAnchor)
            local extra = slot - FrameHeight(cfg) + spacing
            if i == 1 then
                btn:SetPoint("TOPLEFT", bossAnchor, "TOPLEFT", 0, 0)
            else
                btn:SetPoint("TOPLEFT", bossButtons[i - 1], "BOTTOMLEFT", 0, -extra)
            end
            btn:Hide()  -- 先隐藏，再挂 visibility 驱动（驱动注册时会立即按当前 bossN 状态评估）
            RegisterBossDriver(btn, unit)
            bossButtons[i] = btn
            byIndex[i] = btn
            byUnit[unit] = btn
        end
    end

    bossActive = true
    StartTicker()
    return bossButtons
end

local function RestyleBoss(cfg)
    if not bossAnchor or not bossActive then return end
    -- **战斗中一个尺寸都不能改**：MonetBossAnchor 挂着 SecureUnitButtonTemplate 子按钮，自身也算
    -- 受保护框（改它的几何等于挪安全子按钮），SetSize 直接被拒（实机曾刷出 6 条 ADDON_ACTION_BLOCKED）。
    -- 主题事件在战斗里照常派发（区域切换 / MonetColor 回调 / 手动 /mui），所以这里必须排队到脱战。
    if Restricted() then
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("bossframes-restyle", function()
                local c = Config()
                if c then RestyleBoss(c) end
            end)
        end
        return
    end
    local slot = SlotHeight(cfg)
    local spacing = cfg.spacing or 2
    bossAnchor:SetSize(cfg.width or 180, MAX_BOSS * slot + (MAX_BOSS - 1) * spacing)
    local extra = slot - FrameHeight(cfg) + spacing
    for i = 1, MAX_BOSS do
        local btn = bossButtons[i]
        if btn then
            StyleButton(btn, cfg)
            btn:ClearAllPoints()
            if i == 1 then
                btn:SetPoint("TOPLEFT", bossAnchor, "TOPLEFT", 0, 0)
            elseif bossButtons[i - 1] then
                btn:SetPoint("TOPLEFT", bossButtons[i - 1], "BOTTOMLEFT", 0, -extra)
            end
            UpdateCast(btn)
        end
    end
end
local StopSuppressTicker   -- 前向声明：TeardownBoss 在定义之前，见下面「压制暴雪首领框」
local RestoreBlizzardBoss
local restoreBlizzardPending = false

local function TeardownBoss()
    if ticker then ns.Scheduler:Unregister(ticker); ticker = nil end
    if StopSuppressTicker then StopSuppressTicker() end
    -- 必须先归还暴雪框，再藏自绘框。恢复按节点独立 pcall；失败的节点留在账本里，
    -- 等限制解除事件重试，不会因某一颗失败而把其余已压制的框永久丢掉。
    restoreBlizzardPending = true
    if RestoreBlizzardBoss then RestoreBlizzardBoss() end
    -- **不要销毁 / 清空按钮与 visibility 驱动**：重新启用时再 CreateFrame 同名安全按钮会撞名，
    -- 旧对象还占着全局名；只把容器藏起来（子按钮全在隐藏父链下），重新启用时直接复用并 Show。
    bossActive = false
    if bossAnchor then bossAnchor:Hide() end
    for i = 1, MAX_BOSS do
        local cast = bossButtons[i] and bossButtons[i].cast
        if cast then HideCastBar(bossButtons[i]) end
    end
end

-- ================================ 压制暴雪首领框 ================================

-- 压制账本必须留住每个实际静音过的节点：子框可能被换父/池化，只在根框做一次 Unmute 会漏掉已离开
-- 根树的子件；故不用 UnregisterAllEvents（无法枚举还原），改为 Widget:Mute 的可逆 alpha/鼠标静音。
local suppressedBlizzard = {}
local suppressedByFrame = {}
local MUTE_OPTS = { depth = 0 }

local function ParkBoss(frame)
    if not frame then return end
    local widget = Widget()
    if not widget or type(widget.Mute) ~= "function" then return end

    local function visit(node)
        if not node then return end
        if not suppressedByFrame[node] then
            suppressedByFrame[node] = true
            suppressedBlizzard[#suppressedBlizzard + 1] = node
        end
        -- 重复压制只补写 alpha/鼠标，不覆盖 Widget 首次保存的原状态。
        pcall(widget.Mute, widget, node, MUTE_OPTS)

        if type(node.GetChildren) == "function" then
            -- GetChildren 是多返回值，必须包成表；单颗读取失败不阻断其余节点。
            local ok, kids = ns.Widget:ChildrenOf(node)
            if ok and type(kids) == "table" then
                for i = 1, #kids do visit(kids[i]) end
            end
        end
    end

    visit(frame)
end

RestoreBlizzardBoss = function()
    local widget = Widget()
    if not widget or type(widget.Unmute) ~= "function" then return false end

    -- 逆序归还：先子后根。只移除确认恢复的节点，部分失败保留到下一次重试。
    for i = #suppressedBlizzard, 1, -1 do
        local frame = suppressedBlizzard[i]
        local ok, restored = pcall(function()
            widget:Unmute(frame, MUTE_OPTS)
            return not widget:IsMuted(frame)
        end)
        if ok and restored then
            suppressedByFrame[frame] = nil
            table.remove(suppressedBlizzard, i)
        end
    end

    if #suppressedBlizzard == 0 then
        restoreBlizzardPending = false
        return true
    end
    return false
end

local function SuppressBlizzardBoss()
    local cfg = Config()
    if cfg and cfg.hideBlizzard == false then
        restoreBlizzardPending = true
        RestoreBlizzardBoss()
        return
    end

    -- **受限窗口里一次都不做**：BossTargetFrameContainer / BossNTargetFrame 都是 protected=true，
    -- 受限期对受保护框的 SetAlpha / EnableMouse 会被拒；压制必须在受限之外做扎实，受限中补不了。
    if Restricted() then return end

    local f = _G.BossTargetFrameContainer
    if f then ParkBoss(f) end
    for i = 1, MAX_BOSS do
        local bf = _G["Boss" .. i .. "TargetFrame"]
        if bf then ParkBoss(bf) end
    end
end

--- 补压 ticker（2 秒，只在脱战跑）。暴雪首领框是懒创建且会自己重设 alpha，而进副本那一刻 Apply
--- 还在战斗里被推迟 —— 只在登录/换区域压一次会漏（实机曾见容器 alpha 仍是 1.00）。脱战每 2 秒兜住两者。
local suppressTicker

local function StartSuppressTicker()
    if suppressTicker then return end
    if type(ns.Scheduler) ~= "table" or type(ns.Scheduler.Every) ~= "function" then return end
    suppressTicker = ns.Scheduler:Every(2000, function()
        if Restricted() then return end
        if type(ns.IsModuleEnabled) == "function"
           and ns:IsModuleEnabled("BossFrames") == false then return end
        SuppressBlizzardBoss()
    end, "首领框:暴雪压制轮询")
end

StopSuppressTicker = function()
    if suppressTicker then ns.Scheduler:Unregister(suppressTicker); suppressTicker = nil end
end
-- ================================ 模块接口 ================================

local function DesiredState()
    if type(ns.IsModuleEnabled) == "function"
       and ns:IsModuleEnabled("BossFrames") == false then
        M:SetEnabled(false)
    else
        M:Apply()
    end
end

function M:Apply()
    local cfg = Config()
    if not cfg then return end

    if Restricted() then
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("bossframes-state", DesiredState)
        end
        return
    end

    restoreBlizzardPending = false
    SuppressBlizzardBoss()

    if cfg.enabled ~= false then
        BuildBoss(cfg)
        RestyleBoss(cfg)
        -- 压制 ticker：暴雪首领框是懒创建且会自己重设 alpha，一次压制盖不住整场。
        -- 它只在脱战跑（受保护框），战斗中什么都不做。
        StartSuppressTicker()
        local mov = Mover()
        if mov and type(mov.Register) == "function" and bossAnchor then
            mov:Register(bossAnchor, "bossFrames", {
                group   = "bossFrames",
                label   = "首领框架",
                default = cfg,
                store   = function() return cfg end,
                isVisible = function()
                    for i = 1, MAX_BOSS do
                        if _G.UnitExists("boss" .. i) then return true end
                    end
                    return false
                end,
            })
        end
    else
        TeardownBoss()
    end
end

function M:RegisterEvents()
    local eb = EventBus()
    if not eb or type(eb.Register) ~= "function" then return end

    eb:Register("PLAYER_ENTERING_WORLD", function() M:Apply() end)
    eb:Register("ZONE_CHANGED_NEW_AREA", function()
        local cfg = Config()
        if cfg then SuppressBlizzardBoss() end
    end)
    eb:Register("MONETUI_RESTRICTION_CHANGED", function()
        -- 只在确实执行过 Teardown/关闭隐藏后补还原；模块仍启用时不能把压制误解除。
        if restoreBlizzardPending and not Restricted() then RestoreBlizzardBoss() end
    end)
    eb:Register("UNIT_TARGET", function()
        for i = 1, MAX_BOSS do
            local btn = bossButtons[i]
            if btn and btn.unit and UnitExistsSafe(btn.unit) then UpdateState(btn) end
        end
    end)

    -- 首领施法事件：只订 boss1..boss5，按单位过滤；事件到就立刻刷对应按钮的施法条，
    -- 不依赖 0.25s 距离扫描（它只做兜底）。受限时事件照常派发，CastInfo 返回机密值由
    -- Compat / 引擎时长对象处理。
    local CAST_EVENTS = {
        "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
        "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_DELAYED",
        "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_UPDATE",
        "UNIT_SPELLCAST_CHANNEL_STOP", "UNIT_SPELLCAST_INTERRUPTIBLE",
        "UNIT_SPELLCAST_NOT_INTERRUPTIBLE",
    }
    for i = 1, MAX_BOSS do
        local unit = "boss" .. i
        local function onCastEvent()
            local btn = byUnit[unit]
            if btn then UpdateCast(btn) end
        end
        for j = 1, #CAST_EVENTS do
            if type(eb.RegisterUnit) == "function" then
                eb:RegisterUnit(CAST_EVENTS[j], unit, onCastEvent)
            else
                eb:Register(CAST_EVENTS[j], onCastEvent)
            end
        end
    end
    eb:Register("MONETUI_THEME_CHANGED", function()
        local cfg = Config()
        if cfg then RestyleBoss(cfg) end
    end)
end

function M:Initialize()
    self:RegisterEvents()
    self:Apply()
end

function M:SetEnabled(enabled)
    if Restricted() then
        if type(ns.AfterCombat) == "function" then
            ns:AfterCombat("bossframes-state", DesiredState)
        end
        return
    end
    if enabled then
        self:Apply()
    else
        TeardownBoss()
    end
end

ns:Register("BossFrames", M)
