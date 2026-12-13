-- Modules/Tools/KeyFeeder.lua
-- 施法成功反馈：屏幕中央显示刚成功释放的技能图标（64px），0.3s 线性渐隐，不碰任何暴雪框体。
-- 监听 UNIT_SPELLCAST_SUCCEEDED(player) → C_Spell.GetSpellTexture；只在动画活着时挂一条每帧回调，空闲零开销。
-- 值级守卫：本客户端在受限状态下把 spellID 标机密（不能当表键 / 比较 / 进 format），读不出就这一拍不画，绝不猜。
-- 过滤（防"屏幕上一直闪"）：① 自动攻击类 ID 拉黑；② **只显示玩家学会的法术**
-- （服务端区域 / 城镇 / 飞行点法术每秒自己施放，不进口袋书）；③ 同一法术 0.5s 内只播一次；
-- ④ 噪声护栏：同一法术 6s 内 5 次以上静音 45s。诊断入口 `/mui keyfeeder diag`。

local ADDON_NAME, ns = ...

local Widget    = ns.Widget
local Media     = ns.Media
local EventBus  = ns.EventBus
local Scheduler = ns.Scheduler
local Secrets   = ns.Secrets

local M = { name = "KeyFeeder" }
ns.KeyFeeder = M

local SIZE  = 64     -- 图标类材质建议 64x64（本仓材质规范）
local FADE  = 0.3    -- 用户点名的渐隐时长（秒）
local X, Y  = 0, 80  -- 屏幕中央偏上一点，免得压住角色 / 施法条

--- 自动攻击类不发反馈：`UNIT_SPELLCAST_SUCCEEDED` 对它们**每一下平砍 / 每发自动射击都发一次**，
--- 屏幕上就变成"同一个图标一直闪"（0.3s 渐隐 + 2s 一次的节奏）。
--- 6603 自动攻击 / 75 自动射击 / 5019 射击 / 2764 投掷。
--- 另外把服务端那些"客户端自己每秒施放一次"的城镇 / 飞行点法术按 ID 拉黑：
--- 1303872 = 加基森（2026-12-13 实机 diag：约 1 秒一条，`UnitOnTaxi` 为假，说明它是区域/城镇法术
--- 而不是飞行途中施放的）。遇到同类新 ID 直接加这里，`/mui keyfeeder diag` 会给出 ID。
local IGNORE_IDS = {
    [6603]    = true,
    [75]      = true,
    [5019]    = true,
    [2764]    = true,
    [1303872] = true,
}

--- 同一个法术在这个窗口内重复成功只播一次：连点宏、自动重复、事件被刷时不该把屏幕变成跑马灯。
local REPEAT_GUARD = 0.5

--- 诊断用的最近触发环形缓冲（不刷屏；`/mui keyfeeder diag` 才读）。
local LOG_N = 8

--- "噪声法术"自动静音：同一个法术在 6 秒里成功 5 次以上就说明它不是玩家按键放出来的
--- （客户端自己反复施放的飞行点 / 传送 / 区域法术，比如服务端把飞行目的地做成 1 秒一次的法术），
--- 把它静音 45 秒并**一次性**告知。这条是通用护栏，不靠枚举 ID —— 新服的怪 ID 也拦得住。
local NOISE_WINDOW  = 6
local NOISE_LIMIT   = 4
local MUTE_SECONDS  = 45

local frame, icon, driverId
local startedAt     -- 绝对起始时刻；nil = 不在播
local lastID, lastAt = nil, 0
local logRing, logAt = {}, 0
local dumps = 0      -- 累计触发次数（诊断里看"到底有没有在刷"）
local stats = {}     -- [spellID] = { win, n, mute } —— 噪声统计与静音
local muted = {}     -- 当前静音中的法术（诊断用）
local announced = {} -- 已经播过"已静音"说明的法术（同一条只说一次）

local SpellLabel   -- 前向声明：OnCast 的静音提示要用它

local function Stop()
    if driverId then
        Scheduler:Unregister(driverId)
        driverId = nil
    end
    startedAt = nil
    if frame then frame:Hide() end
end

--- 每帧只推 alpha。用绝对时钟（GetTime）而不是累加 elapsed：订阅刚挂上时 master frame 从隐藏转显示，
--- 第一拍 elapsed 会异常大（实机抓到 0.295s），累加口径会把 0.3s 动画一拍跑完。驱动壳不 pcall、不改实参。
local function Tick()
    if not frame or not startedAt then return end
    local now = GetTime and GetTime() or nil
    if type(now) ~= "number" then return end
    local left = 1 - (now - startedAt) / FADE
    if left <= 0 then
        Stop()
        return
    end
    frame:SetAlpha(left)
end

local function EnsureFrame()
    if frame then return true end
    if not Widget or not Widget.CreateFrame then return false end
    frame = Widget:CreateFrame("MonetUIKeyFeeder", _G.UIParent, SIZE, SIZE)
    if not frame then return false end
    frame:SetFrameStrata("HIGH")
    frame:SetPoint("CENTER", _G.UIParent, "CENTER", X, Y)
    frame:EnableMouse(false)
    frame:SetAlpha(0)
    frame:Hide()
    Widget:Theme(frame, { thickness = 1, bgAlpha = 0.35 })
    icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints(frame)
    return true
end

--- 播一次：spellID 已由调用点做过 CanRead。
local function Play(spellID)
    if not EnsureFrame() then return end
    local getter = C_Spell and C_Spell.GetSpellTexture
    if type(getter) ~= "function" then return end
    local ok, texture = pcall(getter, spellID)
    if not ok or texture == nil then return end
    icon:SetTexture(texture)
    frame:SetAlpha(1)
    frame:Show()
    startedAt = GetTime and GetTime() or 0
    if not driverId then
        local tick = Tick
        if Scheduler and type(Scheduler.Profile) == "function" then
            tick = Scheduler:Profile("keyfeeder:fade", "按键反馈:渐隐", Tick)
        end
        driverId = Scheduler:EveryFrame(tick, "按键反馈:渐隐")
    end
end

local function OnCast(_, unit, _, spellID)
    -- 只看玩家自己：其它单位 / 宠物的成功施法不该弹我们屏幕中间的图标。
    if unit ~= "player" then return end
    -- 坐飞行点 / 船上时客户端自己会"施法"（把目的地当法术），那不是按键反馈。
    if UnitOnTaxi and Secrets.Bool(UnitOnTaxi("player"), false) then return end
    if not Secrets.CanRead(spellID) then return end
    local id = Secrets.Number(spellID)
    if type(id) ~= "number" or id <= 0 then return end
    -- 自动攻击类：平砍 / 自动射击每一下都发事件，播了就是"图标一直闪"。
    if IGNORE_IDS[id] then return end
    -- **只显示玩家学会的法术**（这道门的原因是 1303872「加基森」这类服务端区域 / 城镇法术：
    -- 客户端每秒自己施放一次，进不了口袋书）。代价是饰品 / 炸弹这类物品法术也不弹（玩家 2026-12-13 定的口径）。
    local known = C_SpellBook and C_SpellBook.IsSpellKnownOrInSpellBook
    if type(known) == "function" then
        local ok, isKnown = pcall(known, id)
        -- 读不出来（API 被拒 / 受限）就不拦，交给下面的噪声护栏兜底，绝不让整条反馈哑掉。
        if ok and isKnown == false then return end
    end
    local now = GetTime and GetTime() or 0
    if type(now) ~= "number" then now = 0 end

    -- 噪声法术：6 秒内成功 5 次以上 ⇒ 静音 45 秒（每个法术只告知一次）。
    local st = stats[id]
    if st and st.mute and now < st.mute then return end
    if not st then st = {}; stats[id] = st end
    if not st.win or (now - st.win) > NOISE_WINDOW then
        st.win, st.n = now, 0
    end
    st.n = st.n + 1
    if st.n > NOISE_LIMIT then
        st.mute, st.n = now + MUTE_SECONDS, 0
        muted[id] = st.mute
        -- 每个法术只播一次说明（反复静音不刷屏）。
        if not announced[id] then
            announced[id] = true
            ns:Print(("按键反馈：%s 触发过密（%d 秒内 %d 次），已静音 %d 秒 —— 它不是玩家按键放出来的技能。")
                :format(SpellLabel(id), NOISE_WINDOW, NOISE_LIMIT + 1, MUTE_SECONDS))
        end
        return
    end

    -- 同一法术的重复事件：短窗口内只播一次（连点宏 / 自动重复）。
    if id == lastID and (now - lastAt) < REPEAT_GUARD then return end
    lastID, lastAt = id, now

    dumps = dumps + 1
    logAt = logAt % LOG_N + 1
    logRing[logAt] = { id = id, t = now }

    Play(id)
end

function M:Initialize()
    if EventBus and type(EventBus.RegisterUnit) == "function" then
        EventBus:RegisterUnit("UNIT_SPELLCAST_SUCCEEDED", "player", OnCast)
    elseif EventBus then
        EventBus:Register("UNIT_SPELLCAST_SUCCEEDED", OnCast)
    end
end

function M:SetEnabled(value)
    if value then
        if frame and frame:IsShown() then return end
    else
        Stop()
    end
end

--- 诊断：`/mui keyfeeder diag` 打印"最近触发"和累计次数 —— 报"一直闪"时先看是谁在刷。
--- 名字走 `C_Spell.GetSpellName`，机密读不出就只印 ID（绝不猜）。
function SpellLabel(id)
    local getter = C_Spell and C_Spell.GetSpellName
    if type(getter) ~= "function" then return tostring(id) end
    local ok, name = pcall(getter, id)
    if not ok or type(name) ~= "string" then return tostring(id) end
    if not Secrets.CanRead(name) then return tostring(id) end
    return ("%s(%d)"):format(name, id)
end

function M:HandleCommand(rest)
    local sub = string.lower((tostring(rest or ""):match("^(%S*)") or ""))
    if sub ~= "" and sub ~= "diag" and sub ~= "diagnose" and sub ~= "log" then return false end

    local now = GetTime and GetTime() or 0
    ns:Print(("按键反馈：累计触发 %d 次，最近 %d 条（新→旧）："):format(dumps, math.min(dumps, LOG_N)))
    for i = 1, LOG_N do
        local e = logRing[(logAt - i) % LOG_N + 1]
        if e then
            local ago = (type(now) == "number" and type(e.t) == "number") and (now - e.t) or nil
            ns:Print(("  %s  %s"):format(SpellLabel(e.id), ago and ("%.2fs 前"):format(ago) or "-"))
        end
    end
    local anyMute = false
    for id, until_ in pairs(muted) do
        if type(until_) == "number" and until_ > now then
            if not anyMute then ns:Print("静音中："); anyMute = true end
            ns:Print(("  %s  还有 %.0fs"):format(SpellLabel(id), until_ - now))
        end
    end
    ns:Print("（只显示玩家学会的法术；自动攻击 / 自动射击 / 射击 / 投掷已过滤；同一法术 0.5s 内只播一次；噪声法术自动静音）")
    return true
end

ns:Register("KeyFeeder", M)
