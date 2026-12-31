-- Modules/Nameplates/Nameplates.lua
-- Nameplates (姓名板) in the Monet slim-bar style: our own bar hung on Blizzard's base plate
-- with their native visuals faded out (the Andromeda / ElvUI / Plater approach, no oUF).
-- Bars and aura containers are fed raw (possibly secret) values.

local ADDON_NAME, ns = ...

local Secrets  = ns.Secrets
local Widget   = ns.Widget
local Color    = ns.Color
local EventBus = ns.EventBus

local M = { name = "Nameplates" }

--- 战斗中为真。**优先问 Core 的 `ns:InCombat()`**：本客户端先派发 PLAYER_REGEN_*、之后才翻
--- `InCombatLockdown()`，而 `ns:AfterCombat` 的排空就跑在那次派发里 —— 拿原始标志当门，
--- 牌子尺寸会把自己再排回队列（"改完尺寸第一次脱战不生效，要再打一场")。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

local function CanCallRestrictedAPI()
    if type(ns.IsRestricted) == "function" then
        return not ns:IsRestricted()
    end
    return not InCombat()
end

local pendingPlateSizeAction
local pendingPlateSizeTick = false

local function ResumePlateSizeAction()
    if not pendingPlateSizeAction or pendingPlateSizeTick or not CanCallRestrictedAPI() then return end
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then return end

    pendingPlateSizeTick = true
    C_Timer.After(0, function()
        pendingPlateSizeTick = false
        if not pendingPlateSizeAction or not CanCallRestrictedAPI() then return end
        local action = pendingPlateSizeAction
        pendingPlateSizeAction = nil
        if action == "restore" then
            M:RestorePlateSize()
        else
            M:ApplyPlateSize()
        end
    end)
end

local plates = {}   -- unit token ("nameplate3") -> our plate frame
local driverHooked = false

--- 本客户端的框体污染是按**键**算的：插件只要往暴雪的框体上写过一个字段，这个框体随后的
--- 暴雪代码就会以我们的名义跑。实机证据（`issecurevariable` 逐键扫 NamePlate1UnitFrame）：
--- 唯一为 false 的键就是 `__monetAuraHook`，紧接着暴雪自己的 `CompactUnitFrame_OnUpdate`
--- 就报 "attempt to compare local 'maxHealth' (a secret number value, while execution tainted
--- by 'MonetUI')"，而且 10 秒一次刷屏；同族的报错还有 SetPoint 被拒的
--- "anchor family connection"。所以姓名板的所有簿记一律走 Core 的旁表（ns:Mark / ns:Marked），
--- 绝不往暴雪的框体（base / UnitFrame / AurasFrame / 它的 debuff 按钮）上写字段。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

local BORDER   = Widget.BORDER   -- 1px Monet 发丝边（单一来源见 Utils/Widget.lua）
local TEXT_GAP = Widget.TEXT_GAP -- the gap the unit frames keep above their bars
local CAST_GAP = 4
-- 团队标记用暴雪自带的 4×4 图标表：索引原样交给 SetSpriteSheetCell，不在 Lua 里比较
-- （格子数 4 由 `Compat:SetRaidTargetIcon` 自己持有，别在这里再抄一份）。
local RAID_ICON_SIZE   = 14
local RAID_ICON_SHEET  = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"

-- ============================================================================
-- 引擎时长 / 曲线（NDui 同源机制）：战斗中施法数据机密，时间戳相减 / `if endTime` 都会被拦，
-- 倒计时与填充交给客户端：StatusBar:SetTimerDuration + C_DurationUtil 的 DurationTextBinding。
-- 名字颜色用 UnitHealthPercent(unit, true, 曲线) 返回的已求值颜色对象，直接 SetTextColor。
-- 全部特性探测：构建没有这些 API 时整条退回原来的时钟算法。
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

-- 名字血量曲线：满血绿 → 半血黄 → 低血红。曲线必须在**加载期**建（运行期建曲线在受限环境会被拒）。
local healthCurve
if type(_G.C_CurveUtil) == "table" and type(C_CurveUtil.CreateColorCurve) == "function" then
    local ok, curve = pcall(C_CurveUtil.CreateColorCurve)
    if ok and curve then
        local E = _G.Enum
        if E and E.LuaCurveType and E.LuaCurveType.Linear then
            pcall(curve.SetType, curve, E.LuaCurveType.Linear)
        end
        pcall(curve.AddPoint, curve, 0, CreateColor(1, 0.25, 0.25))
        pcall(curve.AddPoint, curve, 0.6, CreateColor(1, 0.85, 0.30))
        pcall(curve.AddPoint, curve, 1, CreateColor(0.35, 0.95, 0.45))
        healthCurve = curve
    end
end
-- 当前目标的固定标识：金色描边 + 1.1 倍。金色**不跟主题走** —— 它回答的是"这是我的目标"，
-- 而不是"这个单位现在对我什么威胁"（后者是仇恨色，优先级更高，见 UpdateBorder）。
local TARGET_GOLD  = { 1.00, 0.84, 0.28 }
-- 坦克模式的"稳拉住"绿（沿用血量曲线的绿档；红/黄仍是 UpdateBorder 里那两档）。
local THREAT_TANK_GREEN = { 0.30, 1.00, 0.45 }

--- UTF-8 安全的前 N 字截取：本客户端没有 utf8 库，string.sub 按字节会切碎汉字。
-- 只按首字节判字符宽度；非法字节按 1 字节走，不抛错。机密串由调用方先挡住。
local function HeadChars(text, limit)
    if type(text) ~= "string" or not limit or limit <= 0 then return text end
    local out, count, i, n = {}, 0, 1, #text
    while i <= n and count < limit do
        local b = string.byte(text, i)
        local step = 1
        if b >= 0xF0 then step = 4
        elseif b >= 0xE0 then step = 3
        elseif b >= 0xC0 then step = 2 end
        out[#out + 1] = string.sub(text, i, math.min(i + step - 1, n))
        i = i + step
        count = count + 1
    end
    return table.concat(out)
end

--- 把可能机密的数字交给客户端的 SetFormattedText（C 侧格式化），Lua 不做比较/算术。
local function FormatSecretNumber(fs, fmt, value)
    if not fs or type(fs.SetFormattedText) ~= "function" then return false end
    if Secrets.IsSecret(value) then return pcall(fs.SetFormattedText, fs, fmt, value) end
    if value == nil then return false end
    return pcall(fs.SetFormattedText, fs, fmt, value)
end

-- 新增键的运行时默认表兜底：Core.lua 在本机带 skip-worktree（含作者本地配色私改），
-- 这里把新键同步进 ns.DEFAULTS.nameplates（缺失才补、不覆盖已有值），确保干净 checkout
-- 未带上 Core 默认块时，dev 严格键检查（STRICT_SETTING_SCOPES）和面板 Bind 也不会报错。
-- 提交本文件时仍应把同名默认块一并补进 Core.lua 的 DEFAULTS.nameplates（静态 setting-key-gate 读 Core 文本）。
local NAMEPLATE_DEFAULTS = {
    hitboxMode = "name", hitboxWidthScale = 1, hitboxPad = 2, friendlyClickThrough = false,
    insideScreen = true, verticalSpacing = 0, minPlateAlpha = 0, barOffsetY = 0, stackingFit = true,
    nameColorMode = "reaction", percentPosition = "outside", showThreatText = false,
    showTargetIndicator = true, targetScale = 1.1, friendlyNameOnly = true,
}
if type(ns.DEFAULTS) == "table" and type(ns.DEFAULTS.nameplates) == "table" then
    for k, v in pairs(NAMEPLATE_DEFAULTS) do
        if ns.DEFAULTS.nameplates[k] == nil then ns.DEFAULTS.nameplates[k] = v end
    end
end

--- One setting: what the player saved, else what shipped in Core's DEFAULTS.
local function Setting(key)
    return ns:Setting("nameplates", key)
end

M.Setting = Setting

-- Which units the game gives a plate to is a CVar, not an addon decision, so the module
-- steers these; every call is pcall'd (unknown CVars raise, and they come and go per build).
local CVARS = {
    "nameplateShowFriends", "nameplateShowEnemies", "nameplateShowFriendlyNpcs",
    "nameplateShowEnemyMinus", "nameplateShowEnemyTotems", "nameplateShowFriendlyTotems",
    "nameplateShowSelf", "nameplateMaxDistance",
    -- 显示区域 / 间距 / 远处透明度（可选托管，关掉对应功能时按 savedCVars 还原；不挂 CVAR_SETTINGS 反改）。
    "nameplateOtherTopInset", "nameplateOtherBottomInset", "clampTargetNameplateToScreen",
    "nameplateOverlapV", "nameplateMinAlpha",
}

local savedCVars

--- CVar → 模块设置：这 8 条是 `ApplyCVars` 按设置写出去的（写的是"模块设置"，不是玩家手写的值）。
--- CVar 页允许玩家手写其中一条 —— 那就必须把同一件事的模块设置改成同一个值，否则下一次登录
--- `ApplyCVars` 会按旧设置写回去，玩家看到的是"改了不保存、reload 自动归位"。
--- （2026-12-09 · 1.60.1 / 71346 实测：写 `nameplateShowEnemies=0`，当场读回 0；
---   跑一次 `ApplyCVars()` —— 登录时同一段代码 —— 立刻变回 1。）
local CVAR_SETTINGS = {
    nameplateShowFriends      = { key = "showFriendly", label = "显示友方玩家姓名板" },
    nameplateShowEnemies      = { key = "showEnemy",    label = "显示敌方姓名板" },
    nameplateShowFriendlyNpcs = { key = "showNPC",      label = "显示友方 NPC 姓名板" },
    nameplateShowEnemyMinus   = { key = "showMinor",    label = "显示低等级（minus）敌人" },
    nameplateShowEnemyTotems  = { key = "showTotems",   label = "显示图腾" },
    nameplateShowFriendlyTotems = { key = "showTotems", label = "显示图腾" },
    nameplateShowSelf         = { key = "showSelf",     label = "显示自己的姓名板" },
    nameplateMaxDistance      = { key = "viewDistance", label = "最大显示距离" },
}

--- 每个 CVar 一行账，`/mui nameplates probe cvar` 读的就是它：`WriteCVar` 不再吞 pcall 结果，
--- 8 个 `nameplateShow*` 任一写不进去都会记账（否则设置长期空转、一行红字都不响）。
local cvarLedger = {}

local function Text(value)
    -- 从游戏拿来的值要进字符串（concat / format）之前必须再过一次机密判断：`type()` 判不出来。
    if value == nil then return "-" end
    if Secrets.IsSecret(value) then return "机密" end
    return tostring(value)
end

local function ReadCVar(cvar)
    return (ns.Compat:ReadCVar(cvar))
end

--- 客户端对"这个 CVar 插件能不能写"给了正规问法：`C_CVar.GetCVarInfo(name)` 返回
--- value, defaultValue, isStoredServerAccount, isStoredServerCharacter,
--- isLockedFromUser, isSecure, isReadOnly（快照 `cvardocumentation.lua:91-100`），
--- 而 `C_CVar.SetCVar` 的前置条件写着 `RequiresNonSecureCVar` ——
--- **`isSecure` 的 CVar 我们连写都写不进**，与在不在战斗无关（8.26.6 第 2 条）。
--- @return table|nil { value, default, locked, secure, readonly }；nil = 客户端没答
local function CVarInfo(cvar)
    if not (C_CVar and type(C_CVar.GetCVarInfo) == "function") then return nil end
    local ok, value, default, _, _, locked, secure, readonly = pcall(C_CVar.GetCVarInfo, cvar)
    if not ok then return nil end
    return { value = value, default = default, locked = locked,
             secure = secure, readonly = readonly }
end

local function CVarRecord(cvar)
    local rec = cvarLedger[cvar]
    if not rec then
        rec = {}
        cvarLedger[cvar] = rec
    end
    return rec
end

--- 同一个 CVar 只记一条（细账 /mui nameplates cvars 随时能重看）。
local function CVarFlag(cvar, note)
    local rec = CVarRecord(cvar)
    rec.note = note
end

--- @return boolean 写进去了 / 本来就是那个值
local function WriteCVar(cvar, value)
    -- 期望值来自我们自己的表达式，但"调用点漏了一个 nil"会写成字符串 "nil" ——
    -- 那是真会把客户端设置改坏的，边界上拦一下。
    if value == nil then return false end
    local want = tostring(value)
    local info = CVarInfo(cvar)
    local cur = (info and info.value) or ReadCVar(cvar)
    local rec = CVarRecord(cvar)
    rec.want, rec.got = want, cur

    -- 先读后写（BTP `Core.lua:149` 同一写法）：常态下这 8 个值一个都没变，一笔都不该落。
    if type(cur) == "string" and not Secrets.IsSecret(cur) and cur == want then
        rec.note = "已是"
        return true
    end

    if info and (info.secure or info.readonly or info.locked) then
        CVarFlag(cvar, info.secure and "客户端拒写（isSecure，插件无权改）"
                       or info.readonly and "只读（isReadOnly）"
                       or "玩家已锁定（isLockedFromUser）")
        return false
    end

    if not SetCVar then return false end
    local ok, err = pcall(SetCVar, cvar, want)
    if not ok then
        CVarFlag(cvar, "写入被拒：" .. Text(err))
        return false
    end

    -- 不报错不等于写进去了：secure / read-only 那一类可能就是"静默收下、值不动"。复验一次。
    local after = ReadCVar(cvar)
    if type(after) == "string" and not Secrets.IsSecret(after) and after ~= want then
        CVarFlag(cvar, "写了没生效（复验仍是 " .. Text(after) .. "）")
        return false
    end
    rec.note = "已写"
    return true
end

local function OnOff(value)
    return (value ~= false) and "1" or "0"
end

--- Push the "who gets a plate" settings into the client.
function M:ApplyCVars()
    if not savedCVars then
        -- Saved once, so turning the module off hands the client back exactly as it was
        -- found (for whatever nameplate addon runs next).
        savedCVars = {}
        for _, cvar in ipairs(CVARS) do
            savedCVars[cvar] = ReadCVar(cvar)
        end
    end

    WriteCVar("nameplateShowFriends",       OnOff(Setting("showFriendly")))
    WriteCVar("nameplateShowEnemies",       OnOff(Setting("showEnemy")))
    WriteCVar("nameplateShowFriendlyNpcs",  OnOff(Setting("showNPC")))
    WriteCVar("nameplateShowEnemyMinus",    Setting("showMinor") and "1" or "0")
    WriteCVar("nameplateShowEnemyTotems",   OnOff(Setting("showTotems")))
    WriteCVar("nameplateShowFriendlyTotems", OnOff(Setting("showTotems")))
    WriteCVar("nameplateShowSelf",          Setting("showSelf") and "1" or "0")
    WriteCVar("nameplateMaxDistance",       tostring(Setting("viewDistance") or 40))

    -- 可选显示区域 / 间距 / 不透明度：开启才写，关闭就还原本会话首存的值（不是一律写死默认）。
    local function restoreOptional(cvar)
        local orig = savedCVars and savedCVars[cvar]
        if orig ~= nil then WriteCVar(cvar, orig) end
    end
    if Setting("insideScreen") ~= false then
        WriteCVar("nameplateOtherTopInset", "0.06")
        WriteCVar("nameplateOtherBottomInset", "0.1")
        WriteCVar("clampTargetNameplateToScreen", "1")
    else
        restoreOptional("nameplateOtherTopInset")
        restoreOptional("nameplateOtherBottomInset")
        restoreOptional("clampTargetNameplateToScreen")
    end
    local vSpacing = tonumber(Setting("verticalSpacing")) or 0
    if vSpacing > 0 then
        WriteCVar("nameplateOverlapV", tostring(vSpacing))
    else
        restoreOptional("nameplateOverlapV")
    end
    local minAlpha = tonumber(Setting("minPlateAlpha")) or 0
    if minAlpha > 0 then
        WriteCVar("nameplateMinAlpha", tostring(minAlpha))
    else
        restoreOptional("nameplateMinAlpha")
    end
end

function M:RestoreCVars()
    if not savedCVars then return end
    for cvar, value in pairs(savedCVars) do
        if value ~= nil then WriteCVar(cvar, value) end
    end
    savedCVars = nil
end

--- CVar 页手写了姓名板托管的一条：把**模块设置**改成同一个值（模块才是这几条 CVar 的源）。
--- 不这么做的话，下一次登录 `ApplyCVars` 会按旧设置把它写回去 —— 玩家看到的就是"不保存"。
--- @return boolean 认领成功（cvar 不归本模块 / 值不可解析时 false）
function M:AdoptCVar(cvar, value)
    local spec = CVAR_SETTINGS[cvar]
    if not spec then return false end
    local db = ns:DB()
    if type(db) ~= "table" then return false end
    if type(db.nameplates) ~= "table" then db.nameplates = {} end

    local stored
    if spec.key == "viewDistance" then
        -- 面板给的是普通字符串（编辑框），不是游戏值；仍用 pcall 兜一层，失败就放弃认领。
        local ok, n = pcall(tonumber, tostring(value))
        if not ok or not n then return false end
        stored = n
    else
        stored = (tostring(value) ~= "0") and true or false
    end

    db.nameplates[spec.key] = stored
    if type(ns.EventBus) == "table" and type(ns.EventBus.Fire) == "function" then
        ns.EventBus:Fire("MONETUI_SETTING_CHANGED", "nameplates." .. spec.key, stored)
    end
    self:ApplyCVars()
    return true
end

--- 把这 8 条 CVar 登记成"托管"（CVar 页据此标注 + 写入后让模块设置跟随）。
function M:RegisterCVarOwners()
    local CVar = ns.CVar
    if not (type(CVar) == "table" and type(CVar.RegisterOwner) == "function") then return end
    for cvar, spec in pairs(CVAR_SETTINGS) do
        CVar.RegisterOwner(cvar, {
            owner = "姓名板",
            note  = spec.label,
            active = function() return M.active and true or false end,
            adopt = function(value) return M:AdoptCVar(cvar, value) end,
        })
    end
end

-- Blizzard owns the clickable area; matching it to our box keeps clicks precise (its default
-- is far larger and can target the plate behind).  Three API generations exist; feature-detected.
--
-- EUI 同源口径（EUI_Nameplates_PlatePool.lua RefreshHitboxSize / NP_ApplyHitBounds）：
--   1) C++ 外框从 CENTER 向四周长（SetNamePlateSize(W, H)）；SetNamePlateSize 与
--      SetNamePlateHitTestInsets 都标了 [受限] —— 只在 CanCallRestrictedAPI() 为真时写。
--   2) HitTestInsets 的正数把命中框从外框边缘向内缩，且不会超出外框：
--      命中顶 = H/2 - topInset，命中底 = -H/2 + bottomInset，命中左 = -W/2 + leftInset。
--      所以取「对称包住目标区间的最小外框」，再算一组非负内缩量，就能把命中框精确摆到
--      血条中心（含 barOffsetY 补偿）而不必让旧版那样把名字行/施法条对称摊在血条上下。
--   3) 负数外扩会被夹回外框边界，因此这里外框 W/H 始终不小于目标命中矩形，内缩量恒 >= 0。
local savedPlateSize
local savedHitInsets

local function HitInsets(nameplateType)
    local api = _G.C_NamePlateManager
    if not (api and type(api.GetNamePlateHitTestInsets) == "function") then return nil end
    if nameplateType == nil then return nil end
    local ok, l, r, t, b = pcall(api.GetNamePlateHitTestInsets, nameplateType)
    if not ok or l == nil then return nil end
    if Secrets.IsSecret(l) or Secrets.IsSecret(r) or Secrets.IsSecret(t) or Secrets.IsSecret(b) then
        return nil
    end
    if type(l) ~= "number" or type(r) ~= "number" or type(t) ~= "number" or type(b) ~= "number" then
        return nil
    end
    return { l, r, t, b }
end

local function WriteHitInsets(nameplateType, l, r, t, b)
    local api = _G.C_NamePlateManager
    if not (api and type(api.SetNamePlateHitTestInsets) == "function") then return false end
    return pcall(api.SetNamePlateHitTestInsets, nameplateType, l, r, t, b)
end

--- Pure geometry for offline checks and `/mui nameplates hitbox`:
--- returns outerW, outerH, leftInset, rightInset, topInset, bottomInset（相对暴雪牌中心，命中区间在 [bottomY, topY]）。
local function ComputeHitbox()
    local width   = tonumber(Setting("width")) or 120
    local height  = tonumber(Setting("height")) or 12
    local barY    = tonumber(Setting("barOffsetY")) or 0
    local scaleW  = tonumber(Setting("hitboxWidthScale")) or 1
    local pad     = tonumber(Setting("hitboxPad")) or 2
    local tScale  = tonumber(Setting("targetScale")) or 1
    if scaleW <= 0 then scaleW = 1 end
    if pad < 0 then pad = 0 end
    if tScale < 1 then tScale = 1 end

    local halfBarH = height / 2
    local topY    = barY + halfBarH + pad
    local bottomY = barY - halfBarH - pad
    local mode = Setting("hitboxMode") or "name"
    if mode ~= "bar" and (Setting("showName") ~= false or Setting("showLevel") ~= false) then
        local nameTop = barY + halfBarH + TEXT_GAP + (ns.Media:SnapSize(Setting("nameSize")) or 10)
        if nameTop + pad > topY then topY = nameTop + pad end
    end
    if mode == "full" and Setting("showCast") ~= false then
        local castBottom = barY - halfBarH - CAST_GAP - (tonumber(Setting("castHeight")) or 13)
        if castBottom - pad < bottomY then bottomY = castBottom - pad end
    end

    local hitW = math.floor(width * scaleW + 0.5)
    if hitW < 8 then hitW = 8 end
    local outerW = math.max(width * tScale, hitW)
    local outerH = 2 * math.max(topY, -bottomY, halfBarH)
    local leftInset = (outerW - hitW) / 2
    local topInset = outerH / 2 - topY
    local bottomInset = outerH / 2 + bottomY
    -- 附带返回命中框纵向边界，便于 `/mui nameplates hitbox` 直接打印核对。
    return outerW, outerH, leftInset, leftInset, topInset, bottomInset, topY, bottomY
end

M.ComputeHitbox = ComputeHitbox

local function VisualSize()
    local width, height = ComputeHitbox()
    return width, height
end

local function ApplyHitInsetsForAll()
    local enum = _G.Enum and _G.Enum.NamePlateType
    if not enum then return end
    local _, _, l, r, t, b = ComputeHitbox()
    if enum.Enemy ~= nil then
        WriteHitInsets(enum.Enemy, l, r, t, b)
    end
    if enum.Friendly ~= nil then
        if Setting("friendlyClickThrough") == true then
            -- 正的大内缩把命中区压到 0（EUI RefreshHitboxSize 的 -10000 对称写法）：
            -- 文档保证 insets 会把命中区夹在 [0, W]×[0, H]，10000 即全内缩=不可点。
            WriteHitInsets(enum.Friendly, 10000, 10000, 10000, 10000)
        else
            WriteHitInsets(enum.Friendly, l, r, t, b)
        end
    end
end

--- Resize Blizzard's plate hitbox to the box this module draws.
function M:ApplyPlateSize()
    if Setting("forcePlateSize") == false then
        self:RestorePlateSize()
        return
    end
    if not CanCallRestrictedAPI() then
        pendingPlateSizeAction = "apply"
        return
    end
    pendingPlateSizeAction = nil

    local width, height = VisualSize()

    if not savedPlateSize and C_NamePlate and C_NamePlate.GetNamePlateSize then
        local ok, w, h = pcall(C_NamePlate.GetNamePlateSize)
        -- 原值只在 RestorePlateSize 里原样交回去：机密就别存（存了也只能原样传，
        -- 反而让"保存的原样"变成一串读不出来的值）。
        if ok and not Secrets.IsSecret(w) and not Secrets.IsSecret(h) then
            savedPlateSize = { w, h }
        end
    end

    if not savedHitInsets then
        local enum = _G.Enum and _G.Enum.NamePlateType
        if enum then
            savedHitInsets = {
                enemy = HitInsets(enum.Enemy),
                friendly = HitInsets(enum.Friendly),
            }
        end
    end

    if not C_NamePlate then return end

    if type(C_NamePlate.SetNamePlateSize) == "function" then
        pcall(C_NamePlate.SetNamePlateSize, width, height)
    end
    ApplyHitInsetsForAll()
end

function M:RestorePlateSize()
    if not savedPlateSize and not savedHitInsets then
        if pendingPlateSizeAction == "apply" then pendingPlateSizeAction = nil end
        return
    end
    if not CanCallRestrictedAPI() then
        pendingPlateSizeAction = "restore"
        return
    end
    pendingPlateSizeAction = nil
    if savedPlateSize and C_NamePlate and type(C_NamePlate.SetNamePlateSize) == "function" then
        pcall(C_NamePlate.SetNamePlateSize, savedPlateSize[1], savedPlateSize[2])
    end
    local enum = _G.Enum and _G.Enum.NamePlateType
    if savedHitInsets and enum and savedHitInsets.enemy then
        local e = savedHitInsets.enemy
        WriteHitInsets(enum.Enemy, e[1], e[2], e[3], e[4])
    end
    if savedHitInsets and enum and savedHitInsets.friendly then
        local f = savedHitInsets.friendly
        WriteHitInsets(enum.Friendly, f[1], f[2], f[3], f[4])
    end
    savedPlateSize = nil
    savedHitInsets = nil
end

-- Blizzard's own driver recomputes plate sizes on CVar/settings change and would put its default
-- back; we want ours to win.
--
-- **绝不能 hooksecurefunc(driver, "UpdateNamePlateOptions")**：那是往暴雪方法槽挂函数，驱动框
-- 从此标脏，它建的每块姓名板都在 MonetUI 执行环境里 setup，暴雪随后的更新全报
-- `tainted by 'MonetUI'`：maxHealth 机密比较、secret 键索引、notInterruptible 机密布尔……
-- 改成轮询：读客户端当前牌子尺寸，和我们要的不一致就重设一次（2 秒限一次）。
function M:HookDriver()
    if driverHooked then return end
    driverHooked = true

    local lastTry = 0
    Widget:PollWatch(_G.UIParent, function()
        if pendingPlateSizeAction then
            ResumePlateSizeAction()
            return
        end
        if not M.active then return end
        if Setting("forcePlateSize") == false then return end
        if not CanCallRestrictedAPI() then return end
        if not C_NamePlate or type(C_NamePlate.GetNamePlateSize) ~= "function" then return end
        local ok, w, h = pcall(C_NamePlate.GetNamePlateSize)
        if not ok or type(w) ~= "number" or type(h) ~= "number" then return end
        if Secrets.IsSecret(w) or Secrets.IsSecret(h) then return end
        local wantW, wantH = VisualSize()
        if math.abs(w - wantW) < 0.5 and math.abs(h - wantH) < 0.5 then return end
        local now = _G.GetTime and _G.GetTime() or 0
        if now - lastTry < 2 then return end
        lastTry = now
        M:ApplyPlateSize()
    end)
end

-- Every query is pcall'd: on this client a unit call can be refused outright in
-- a restricted state, and a filter must never take the whole plate down.
local function Query(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, value = pcall(fn, ...)
    if ok then return value end
    return nil
end

-- A unit is a friendly player, a friendly npc, or an enemy (player or npc); friendly npcs get
-- their own CVar, so everything hostile lands under the enemy switch ("all enemies").
-- UnitCanAttack 优先于 UnitIsFriend（NDui / Andromeda 同口径）：可攻击单位归 enemy，避免中立黄名可攻击怪或特殊友方状态漏分。
local function Category(unit)
    local friend = Secrets.Bool(Query(UnitIsFriend, "player", unit), false)
    local player = Secrets.Bool(Query(UnitIsPlayer, unit), false)
    local attackable = Secrets.Bool(Query(UnitCanAttack, "player", unit), false)
    if friend and not attackable then
        return player and "friendly" or "npc"
    end
    if player then return "enemy" end
    if attackable then return "enemy" end
    return "npc"
end

M.Category = Category

-- 生物类型 ID 经官方 C_CreatureInfo 反查一次缓存，不硬编码魔法数字；表不可用再退中英文名字比较。
-- 旧版 hideCritters 同时拦 classification=="minus"，把「显示低等级（minus）敌人」覆盖掉了。
local critterTypeID
local function IsCritterUnit(unit)
    if type(UnitCreatureType) ~= "function" then return false end
    local ok, name, id = pcall(UnitCreatureType, unit)
    if not ok then return false end
    local numID = Secrets.Number(id)
    if numID then
        if critterTypeID == nil then
            local resolved = false
            local infoAPI = _G.C_CreatureInfo
            if infoAPI and type(infoAPI.GetCreatureTypeIDs) == "function"
                and type(infoAPI.GetCreatureTypeInfo) == "function" then
                local okIDs, ids = pcall(infoAPI.GetCreatureTypeIDs)
                if okIDs and type(ids) == "table" then
                    for i = 1, #ids do
                        local okInfo, info = pcall(infoAPI.GetCreatureTypeInfo, ids[i])
                        if okInfo and type(info) == "table"
                            and (info.name == "Critter" or info.name == "小动物") then
                            resolved = ids[i]
                            break
                        end
                    end
                end
            end
            critterTypeID = resolved
        end
        if critterTypeID then return numID == critterTypeID end
    end
    if type(name) == "string" and not Secrets.IsSecret(name) then
        return name == "Critter" or name == "小动物"
    end
    return false
end

local CLASS_TIERS = {
    elite     = { tag = "精英",     r = 1.00, g = 0.80, b = 0.24 },
    rare      = { tag = "稀有",     r = 0.38, g = 0.78, b = 1.00 },
    rareelite = { tag = "稀有精英", r = 1.00, g = 0.64, b = 0.22 },
    boss      = { tag = "首领",     r = 1.00, g = 0.32, b = 0.26 },
}

-- Andromeda 口径：worldboss 或骷髅级 level==-1 都按首领，否则 rareelite / rare / elite。
local function ClassTierFor(unit, level)
    local classification = Query(UnitClassification, unit)
    if type(classification) == "string" and not Secrets.IsSecret(classification) then
        if classification == "worldboss" or level == -1 then return CLASS_TIERS.boss end
        return CLASS_TIERS[classification]
    end
    if level == -1 then return CLASS_TIERS.boss end
    return nil
end

local function RuleFor(category)
    if category == "friendly" then return Setting("showFriendly") end
    if category == "enemy"    then return Setting("showEnemy") end
    return Setting("showNPC")
end

--- Is this unit supposed to show a MonetUI plate at all?
function M:ShouldShow(unit)
    -- 令牌先过两道：`type()` 判不出机密（机密串的 type 照样是 "string"），之后它还要进
    -- Query / 当表键，所以守卫必须前置。
    if type(unit) ~= "string" or Secrets.IsSecret(unit) then return false end

    if not Secrets.Bool(Query(UnitExists, unit), false) then
        return false
    end

    if Setting("hideDead") and Secrets.Bool(Query(UnitIsDeadOrGhost, unit), false) then
        return false
    end

    -- minus 过滤在代码层也判一次：nameplateShowEnemyMinus 若在客户端为 secure，WriteCVar 拒写时这里仍能过滤。
    if Setting("showMinor") == false then
        local classification = Query(UnitClassification, unit)
        if type(classification) == "string" and not Secrets.IsSecret(classification)
            and classification == "minus" then
            return false
        end
    end

    -- 只过滤真正的 Critter（生物类型 ID / 中英文兜底），不再误伤普通 minus 小怪。
    if Setting("hideCritters") ~= false and IsCritterUnit(unit) then
        return false
    end

    return RuleFor(Category(unit)) ~= false
end

--- 名字颜色：reaction = 玩家职业色 + NPC 反应色；white = 纯白高对比；health = 血量曲线。
--- 血量曲线分支允许返回机密色值（直接交 SetTextColor），其余分支恒为普通数值 RGB。
local function NameColorFor(unit)
    local mode = Setting("nameColorMode") or "reaction"
    if mode == "white" then return 1, 1, 1 end

    if Secrets.Bool(Query(UnitIsTapDenied, unit), false)
        and not Secrets.Bool(Query(UnitPlayerControlled, unit), false) then
        return Color:GetNeutral()
    end

    if Setting("classColor") ~= false and Secrets.Bool(Query(UnitIsPlayer, unit), false) then
        local classFile = Query(UnitClassBase, unit)
        if type(classFile) == "string" and not Secrets.IsSecret(classFile) then
            local cr, cg, cb = Color:ClassColor(classFile)
            if cr then return cr, cg, cb end
        end
    end

    local reaction = Secrets.Number(Query(UnitReaction, "player", unit))
    local palette = _G.FACTION_BAR_COLORS
    if reaction and type(palette) == "table" then
        local c = palette[reaction]
        if c and type(c.r) == "number" and not Secrets.IsSecret(c.r) then
            return c.r, c.g, c.b
        end
    end
    local ok, r, g, b = pcall(UnitSelectionColor, unit)
    if ok and type(r) == "number" and not Secrets.IsSecret(r) then return r, g, b end
    return Color:GetNeutral()
end

--- The bar colour: class color for players when enabled, reaction colors otherwise, tapped grey.
local function HealthColor(unit)
    if Secrets.Bool(Query(UnitIsTapDenied, unit), false)
        and not Secrets.Bool(Query(UnitPlayerControlled, unit), false) then
        return Color:GetNeutral()
    end

    if Setting("classColor") ~= false then
        if Secrets.Bool(Query(UnitIsPlayer, unit), false) then
            local classFile = Query(UnitClassBase, unit)
            if type(classFile) == "string" and not Secrets.IsSecret(classFile) then
                local cr, cg, cb = Color:ClassColor(classFile)
                if cr then return cr, cg, cb end
            end
        end
        local ok, r, g, b = pcall(UnitSelectionColor, unit)
        if ok and type(r) == "number" then return r, g, b end
    end

    local reaction = Secrets.Number(Query(UnitReaction, "player", unit))
    if reaction then
        if reaction >= 5 then
            return 0.31, 0.65, 0.35          -- friendly
        elseif reaction == 4 then
            return 0.85, 0.77, 0.36          -- neutral
        elseif reaction == 3 then
            return 0.82, 0.45, 0.22          -- unfriendly
        end
        return 0.78, 0.25, 0.25              -- hostile
    end

    return Color:GetNeutral()
end

-- Elite / rare / boss marks, the same letters Blizzard's own plates use.
local function PlateWidth()  return Setting("width")  or 120 end
local function PlateHeight() return Setting("height") or 12 end

--- One plate: health box, name/level row above, cast bar under -- all off Blizzard's base frame.
local function Build(base)
    local width, height = PlateWidth(), PlateHeight()

    local plate = Widget:CreateFrame(nil, base, width, height)
    Widget:Theme(plate, { thickness = BORDER, bgAlpha = 0.92 })
    plate:SetPoint("CENTER", base, "CENTER", 0, 0)

    local health = Widget:Bar(plate, width - BORDER * 2, height - BORDER * 2)
    health:SetPoint("TOPLEFT", plate, "TOPLEFT", BORDER, -BORDER)
    health:SetPoint("BOTTOMRIGHT", plate, "BOTTOMRIGHT", -BORDER, BORDER)

    -- The *missing* health, drawn under the fill: a plain texture (never a
    -- secret), so it gives the bar a dark "lost" body without reading a value.
    local lost = Widget:LostBarBG(health, 0, 0, 0)

    -- 吸收盾覆盖层：按需建在血条之上，数值由引擎写（见 UpdateAbsorb）。
    local absorb = CreateFrame("StatusBar", nil, health)
    absorb:SetAllPoints(health)
    absorb:SetStatusBarTexture(ns.Media:Texture("monet_barfill"))
    absorb:SetMinMaxValues(0, 1)
    absorb:SetValue(0)
    absorb:SetStatusBarColor(0.55, 0.82, 1.00, 0.45)
    plate.absorb = absorb

    plate.health = health
    plate.healthLost = lost

    local nameSize = ns.Media:SnapSize(Setting("nameSize"))

    -- 白字一律走 "white" 颜色键（Widget:PaletteColor 的恒定纯白档），不再手写 {1,1,1}。
    plate.name = Widget:Font(plate, nameSize, "pixel", "white", "LEFT")
    plate.name:SetPoint("BOTTOMLEFT", plate, "TOPLEFT", 0, TEXT_GAP)
    plate.name:SetWordWrap(false)

    plate.level = Widget:Font(plate, nameSize, "pixel", "neutral", "RIGHT")
    plate.level:SetPoint("BOTTOMRIGHT", plate, "TOPRIGHT", 0, TEXT_GAP)

    -- 挂在牌子右侧、等级之外：不遮名字 / 等级，也不跟下面的施法条抢地方。
    local raidIcon = plate:CreateTexture(nil, "OVERLAY", nil, 2)
    raidIcon:SetTexture(RAID_ICON_SHEET)
    raidIcon:SetSize(ns.Media:SnapUnit(RAID_ICON_SIZE), ns.Media:SnapUnit(RAID_ICON_SIZE))
    raidIcon:SetPoint("BOTTOMLEFT", plate, "TOPRIGHT", 4, TEXT_GAP)
    raidIcon:Hide()
    plate.raidIcon = raidIcon

    -- 目标左右三角标（Andromeda 括号指示 + EUI/NDui 目标箭头思路）：独立于仇恨边框色，
    -- 仇恨红/黄边盖掉金边时，仍能一眼认出当前目标。零材质顶点形状，挂在血条框左右外侧。
    local targetLeft = plate:CreateTexture(nil, "OVERLAY", nil, 4)
    targetLeft:SetTexture(ns.Media:Texture("blank"))
    targetLeft:SetSize(6, 10)
    targetLeft:SetPoint("RIGHT", plate, "LEFT", -4, 0)
    Widget:Shape(targetLeft, "right", { span = 1, color = { TARGET_GOLD[1], TARGET_GOLD[2], TARGET_GOLD[3], 1 } })
    targetLeft:Hide()
    plate.targetLeft = targetLeft

    local targetRight = plate:CreateTexture(nil, "OVERLAY", nil, 4)
    targetRight:SetTexture(ns.Media:Texture("blank"))
    targetRight:SetSize(6, 10)
    targetRight:SetPoint("LEFT", plate, "RIGHT", 4, 0)
    Widget:Shape(targetRight, "left", { span = 1, color = { TARGET_GOLD[1], TARGET_GOLD[2], TARGET_GOLD[3], 1 } })
    targetRight:Hide()
    plate.targetRight = targetRight

    plate.percent = Widget:Font(health, nameSize, "pixel", "white", "LEFT")
    plate.percent:SetPoint("LEFT", health, "RIGHT", 4, 0)

    -- 仇恨百分比：可选紧凑 "%"（showThreatText），放血条左外侧，不再和血条内右侧百分比叠在一起。
    plate.threatText = Widget:Font(health, ns.Media:SnapSize(9), "pixel", "danger", "RIGHT")
    plate.threatText:SetPoint("RIGHT", plate, "LEFT", -5, 0)
    plate.threatText:Hide()

    local castHeight = Setting("castHeight") or 13
    local cast = Widget:CreateFrame(nil, plate, width, castHeight)
    Widget:Theme(cast, { thickness = BORDER, bgAlpha = 0.92 })
    cast:SetPoint("TOPLEFT", plate, "BOTTOMLEFT", 0, -CAST_GAP)

    local fill = Widget:Bar(cast, width - BORDER * 2, castHeight - BORDER * 2)
    fill:SetPoint("TOPLEFT", cast, "TOPLEFT", BORDER, -BORDER)
    fill:SetPoint("BOTTOMRIGHT", cast, "BOTTOMRIGHT", -BORDER, BORDER)

    -- 施法图标放在施法条左外侧独立放大（NDui / EUI 的大图标可读性），不被填充层盖也不挤占法术名宽度。
    local iconSize = math.max(14, castHeight + 4)
    local icon = Widget:Icon(cast, iconSize, "ARTWORK")
    icon:SetPoint("RIGHT", cast, "LEFT", -4, 0)
    ns.Skin:CropIcon(icon, 0.08, 0.92, 0.08, 0.92)

    local timer = Widget:Font(cast, nameSize, "pixel", "neutral", "RIGHT")
    timer:SetPoint("RIGHT", cast, "RIGHT", -3, 0)

    -- 引擎倒计时：DurationTextBinding 自己把剩余秒数刷进 timer（战斗机密期照常走；
    -- 旧路径要 endTime - GetTime()，机密时只能空白）。特性探测，缺 API 时退回原时钟算法。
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
                timer.binding = binding
            end
        end
    end

    -- 「对你施法」：布尔交给 SetAlphaFromBoolean（允许污染代码传机密），战斗里不做真值测试。
    local isYou = Widget:Font(cast, nameSize, "pixel", "danger", "RIGHT")
    isYou:SetPoint("RIGHT", timer, "LEFT", -3, 0)
    isYou:SetText("对你")
    isYou:SetAlpha(0)

    local text = Widget:Font(cast, nameSize, "pixel", "white", "LEFT")
    text:SetPoint("LEFT", cast, "LEFT", 3, 0)
    text:SetPoint("RIGHT", isYou, "LEFT", -3, 0)
    text:SetWordWrap(false)

    -- B3 打断/失败短文字：红闪期间顶替法术名居中显示（同宽约束，不遮外置图标/倒计时位）。
    local flashText = Widget:Font(cast, nameSize, "pixel", "danger", "CENTER")
    flashText:SetPoint("LEFT", cast, "LEFT", 3, 0)
    flashText:SetPoint("RIGHT", isYou, "LEFT", -3, 0)
    flashText:SetWordWrap(false)
    flashText:Hide()

    -- B2 不可打断盾徽：复用 monet_combat_shield 灰阶模具，压在左外置图标右下角，
    -- 法术名从施法条内左缘起画，盾徽不会遮到它。
    local shield = cast:CreateTexture(nil, "OVERLAY", nil, 3)
    shield:SetTexture(ns.Media:Texture("monet_combat_shield"))
    shield:SetVertexColor(0.92, 0.92, 0.95, 1)
    shield:SetSize(iconSize * 0.6, iconSize * 0.6)
    shield:SetPoint("BOTTOMRIGHT", icon, "BOTTOMRIGHT", 2, -2)
    shield:Hide()

    -- B1 三角火花：零材质顶点形状（Widget:Shape，双层的边/芯比例同 CastBar.lua），
    -- 挂在条下沿、尖端顶住填充前沿；位置由现有 CastTick 驱动，不新增每帧驱动。
    local mult = ns.Media:Mult() or 1
    local spark = CreateFrame("Frame", nil, cast)
    spark:SetSize(6 * mult, 3 * mult)
    local sparkEdge = spark:CreateTexture(nil, "OVERLAY", nil, 1)
    sparkEdge:SetAllPoints()
    local sparkFill = spark:CreateTexture(nil, "OVERLAY", nil, 2)
    sparkFill:SetPoint("CENTER", spark, "CENTER", 0, 0)
    sparkFill:SetSize(4 * mult, 2 * mult)   -- 芯比描边小一圈（同 CastBar.lua 的比例）
    Widget:Shape(sparkEdge, "up", { span = 1, color = { 0.10, 0.03, 0.03, 1 } })
    Widget:Shape(sparkFill, "up", { span = 1, color = { 1, 1, 1, 1 } })
    spark.edge, spark.fill = sparkEdge, sparkFill
    spark:SetPoint("TOP", cast, "BOTTOMLEFT", BORDER, 1)
    spark:Hide()

    cast.fill = fill
    cast.icon = icon
    cast.text = text
    cast.timer = timer
    cast.isYou = isYou
    cast.flashText = flashText
    cast.shield = shield
    cast.spark = spark
    cast:Hide()

    plate.cast = cast
    plate.base = base
    plate.layoutDirty = true

    return plate
end

--- Re-apply geometry and fonts (settings can change at any moment), off the per-event path:
--- a plate lays out only when just built or the player changed a setting (layoutDirty).
local SyncPlateAuraLayout
local function Layout(plate)
    local nameSize = ns.Media:SnapSize(Setting("nameSize"))
    local castHeight = Setting("castHeight") or 13
    local barOffsetY = tonumber(Setting("barOffsetY")) or 0
    local nameOnly = plate.unit ~= nil and Category(plate.unit) == "friendly"
        and Setting("friendlyNameOnly") ~= false
    plate.nameOnly = nameOnly
    plate.layoutWidth = PlateWidth()

    -- 目标缩放直接改血条几何宽高（整数像素），不用 plate:SetScale —— 非整数缩放会让像素字发虚，
    -- 且视觉放大后点击框仍停在原位。始终保证我们的牌框缩放为 1。
    local factor = 1
    if plate.isTarget and Setting("highlightTarget") ~= false then
        factor = tonumber(Setting("targetScale")) or 1.1
        if factor < 1 then factor = 1 end
    end
    local width = math.floor(PlateWidth() * factor + 0.5)
    local height = math.floor(PlateHeight() * factor + 0.5)
    plate.barWidth = width
    plate:SetScale(1)
    plate:ClearAllPoints()
    plate:SetPoint("CENTER", plate.base, "CENTER", 0, barOffsetY)

    local iconSize = math.max(14, castHeight + 4)
    local raidSize = ns.Media:SnapUnit(RAID_ICON_SIZE)
    plate.raidIcon:SetSize(raidSize, raidSize)

    if nameOnly then
        local rowH = math.max(12, nameSize + 2)
        plate:SetSize(width, rowH)
        Widget:Theme(plate, { thickness = BORDER, bgAlpha = 0 })
        pcall(plate.SetBackdropColor, plate, 0, 0, 0, 0)
        Widget:BorderColor(plate, 0, 0, 0, 0)
        plate.borderR, plate.borderG, plate.borderB = 0, 0, 0
        plate.health:Hide()
        plate.percent:Hide()
        plate.threatText:Hide()
        plate.cast:Hide()

        plate.name:ClearAllPoints()
        plate.level:ClearAllPoints()
        Widget:SetFont(plate.name, nameSize, "pixel", ns.Media.fontFlags, true)
        plate.name:SetPoint("CENTER", plate, "CENTER", 0, 0)
        plate.name:SetShown(Setting("showName") ~= false)
        plate.level:Hide()
        plate.raidIcon:ClearAllPoints()
        plate.raidIcon:SetPoint("LEFT", plate, "RIGHT", 6, 0)
    else
        plate:SetSize(width, height)
        Widget:Theme(plate, { thickness = BORDER, bgAlpha = 0.92 })
        plate.health:ClearAllPoints()
        plate.health:SetPoint("TOPLEFT", plate, "TOPLEFT", BORDER, -BORDER)
        plate.health:SetPoint("BOTTOMRIGHT", plate, "BOTTOMRIGHT", -BORDER, BORDER)
        plate.health:Show()
        -- 剖面渐变烤在贴图里；按条高选版本（细条 = 上亮下暗的单向剖面）。重排改了条高，
        -- 所以每次重排都重设一次 —— 走 Widget:SyncBarFill（它会同步 fillKey 标记）。
        Widget:SyncBarFill(plate.health, height - BORDER * 2)

        plate.name:SetShown(Setting("showName") ~= false)
        plate.level:SetShown(Setting("showLevel") ~= false)
        Widget:SetFont(plate.name, nameSize, "pixel", ns.Media.fontFlags, true)
        Widget:SetFont(plate.level, nameSize, "pixel", ns.Media.fontFlags, true)
        Widget:SetFont(plate.percent, Setting("percentPosition") == "inside"
            and math.min(nameSize, math.max(8, height - 4)) or nameSize, "pixel", ns.Media.fontFlags, true)
        plate.percent:ClearAllPoints()
        if Setting("percentPosition") == "inside" then
            plate.percent:SetPoint("RIGHT", plate.health, "RIGHT", -3, 0)
        else
            plate.percent:SetPoint("LEFT", plate.health, "RIGHT", 4, 0)
        end
        plate.percent:SetShown(Setting("showPercent") ~= false)

        Widget:SetFont(plate.threatText, ns.Media:SnapSize(math.max(8, nameSize - 1)), "pixel", ns.Media.fontFlags, true)
        plate.threatText:ClearAllPoints()
        plate.threatText:SetPoint("RIGHT", plate, "LEFT", -5, 0)

        -- The name stops where the level starts, so a long name never runs under it.
        plate.name:ClearAllPoints()
        plate.level:ClearAllPoints()
        plate.name:SetPoint("BOTTOMLEFT", plate, "TOPLEFT", 0, TEXT_GAP)
        plate.level:SetPoint("BOTTOMRIGHT", plate, "TOPRIGHT", 0, TEXT_GAP)
        plate.name:SetPoint("RIGHT", plate.level, "LEFT", -4, 0)
        plate.raidIcon:ClearAllPoints()
        plate.raidIcon:SetPoint("BOTTOMLEFT", plate, "TOPRIGHT", 4, TEXT_GAP)
    end

    plate.cast:SetSize(width, castHeight)
    Widget:SyncBarFill(plate.cast.fill, castHeight - BORDER * 2)
    plate.cast.icon:SetSize(iconSize, iconSize)
    plate.cast.icon:ClearAllPoints()
    plate.cast.icon:SetPoint("RIGHT", plate.cast, "LEFT", -4, 0)
    plate.cast.text:ClearAllPoints()
    plate.cast.text:SetPoint("LEFT", plate.cast, "LEFT", 3, 0)
    plate.cast.text:SetPoint("RIGHT", plate.cast.isYou, "LEFT", -3, 0)
    plate.cast.flashText:ClearAllPoints()
    plate.cast.flashText:SetPoint("LEFT", plate.cast, "LEFT", 3, 0)
    plate.cast.flashText:SetPoint("RIGHT", plate.cast.isYou, "LEFT", -3, 0)
    -- 火花/盾徽随重排同步：火花按物理像素定尺寸并钉回起点，盾徽按图标比例。
    local mult = ns.Media:Mult() or 1
    plate.cast.spark:SetSize(6 * mult, 3 * mult)
    plate.cast.spark.edge:SetSize(6 * mult, 3 * mult)
    plate.cast.spark.fill:SetSize(4 * mult, 2 * mult)
    -- 重排后尺寸变了：顶点形状按新尺寸重画，并保留当前染色（施法色 / 延迟黄芯）。
    local function repaintSpark(tex)
        if not tex then return end
        local r, g, b, a = 1, 1, 1, 1
        if type(tex.GetVertexColor) == "function" then
            local okC, cr, cg, cb, ca = pcall(tex.GetVertexColor, tex)
            if okC and type(cr) == "number" then r, g, b, a = cr, cg, cb, ca or 1 end
        end
        Widget:Shape(tex, "up", { span = 1, color = { r, g, b, a } })
    end
    repaintSpark(plate.cast.spark.edge)
    repaintSpark(plate.cast.spark.fill)
    plate.cast.spark:ClearAllPoints()
    plate.cast.spark:SetPoint("TOP", plate.cast, "BOTTOMLEFT", BORDER, 1)
    plate.cast.shield:SetSize(iconSize * 0.6, iconSize * 0.6)
    plate.cast.shield:ClearAllPoints()
    plate.cast.shield:SetPoint("BOTTOMRIGHT", plate.cast.icon, "BOTTOMRIGHT", 2, -2)
    plate.cast:Hide()

    -- 上面那记 SetFont 把名字框的字号打回基准档，UpdateText 里 FitText 缩档的结果随之失效：
    -- 必须让排版缓存判据作废，否则下一次 UpdateText 认为"什么都没变"就跳过。
    plate.fitName, plate.fitLevel, plate.fitMaxW, plate.fitSize = nil, nil, nil, nil
    plate.levelR, plate.levelG, plate.levelB = nil, nil, nil
    plate.borderR, plate.borderG, plate.borderB = nil, nil, nil
    if SyncPlateAuraLayout then SyncPlateAuraLayout(plate) end
end

local function BlizzardUnitFrame(base)
    return base and rawget(base, "UnitFrame") or nil
end

--- 读一个暴雪对象的 alpha：读不出来（机密 / forbidden / 没有这个方法）返回 nil。
--- @return number|nil
local function AlphaOf(obj)
    if not obj or type(obj.GetAlpha) ~= "function" then return nil end
    local ok, value = pcall(obj.GetAlpha, obj)
    if not ok or type(value) ~= "number" or Secrets.IsSecret(value) then return nil end
    return value
end

--- 这一拍要不要压回 0。已知节点逐帧复查，已经是 0 就跳过写入。
--- **读不出来时照旧写**：暴雪把 alpha 顶回 1 正是在战斗中，"读不到"很可能只是"不许判断"，
--- 当成"不用写"会让暴雪牌与自绘牌同屏（实机判例）。宁可多写一次。
local function NeedsFade(obj)
    local a = AlphaOf(obj)
    return a == nil or a ~= 0
end

--- Take the plate over: fade Blizzard's box out (kept and still shown, see below) and borrow its aura list;
--- only faded, so a later Restore gives back exactly what the game drew.
--
-- **压暗范围是 base 上的全部子框（除我们自绘牌）**：只压 `base.UnitFrame` 不够 —— base 上还有
-- 同级匿名容器（StatusBar+Frame，随距离衰减），有减益时暴雪还会动态再建 BuffListFrame 一族；
-- alpha 沿树继承救不了 sibling（实机"暴雪牌没藏掉、同屏"）。一并 SetAlpha(0)（非 Hide：C++
-- 点击区锚在血条/名字上，alpha 不影响命中）。
-- 原生节点按 base 记账：UnitFrame 来自框体池，同一块牌换单位时可能已换对象；交还时恢复
-- 它自己的 alpha，不把暴雪距离衰减统一顶成 1。
local fadedNodes = setmetatable({}, { __mode = "k" })       -- obj -> { base, alpha }
local pendingRestores = setmetatable({}, { __mode = "k" })  -- base -> true
local restoreRetryAt = setmetatable({}, { __mode = "k" })   -- base -> guard clock

local function FadeNativeNode(obj, base, plate, deep)
    if not obj or obj == plate or type(obj.SetAlpha) ~= "function" then return end
    local rec = fadedNodes[obj]
    if rec then
        -- 框体池把节点交给另一块牌时，还原责任跟着节点走，旧 base 不再能改它。
        rec.base = base
    elseif not NeedsFade(obj) then
        return
    else
        rec = { base = base, alpha = AlphaOf(obj) }
        fadedNodes[obj] = rec
    end

    -- 声明 ignoreParentAlpha 的深层节点不受 UnitFrame alpha=0 约束，必须进逐帧列表。
    local fast = not deep
    if deep and type(obj.IsIgnoringParentAlpha) == "function" then
        local ok, ignores = pcall(obj.IsIgnoringParentAlpha, obj)
        fast = ok and Secrets.Bool(ignores, false)
    end
    local list = fast and plate.fastFaded or plate.deepFaded
    local seen = fast and plate.fastSeen or plate.deepSeen
    if not seen[obj] then
        seen[obj] = true
        list[#list + 1] = obj
    end
    if NeedsFade(obj) then pcall(obj.SetAlpha, obj, 0) end
end

-- 取子框统一走 Widget:ChildrenOf（多返回值包表）；本地别名保留给 `pcall(ChildrenOf, frame)` 那些调用点。
local function ChildrenOf(frame)
    local ok, kids = ns.Widget:ChildrenOf(frame)
    if not ok then return nil end
    return kids
end
local function RegionsOf(frame)
    local ok, regions = ns.Widget:RegionsOf(frame)
    if not ok then return nil end
    return regions
end

-- UnitFrame 的 selectionHighlight 等子件声明了 ignoreParentAlpha，根 alpha=0 挡不住它们。
-- 首次接管与低频补扫递归覆盖帧和 region；逐帧只复查已知快节点。
local function FadeNativeTree(frame, base, plate, depth)
    if not frame or frame == plate then return end
    if type(frame.GetChildren) == "function" then
        local ok, kids = pcall(ChildrenOf, frame)
        if ok and type(kids) == "table" then
            for i = 1, #kids do
                local child = kids[i]
                if child ~= plate then
                    FadeNativeNode(child, base, plate, depth > 0)
                    FadeNativeTree(child, base, plate, depth + 1)
                end
            end
        end
    end
    if type(frame.GetRegions) == "function" then
        local ok, regions = pcall(RegionsOf, frame)
        if ok and type(regions) == "table" then
            for i = 1, #regions do
                FadeNativeNode(regions[i], base, plate, true)
            end
        end
    end
end

local function FadeBlizzardTree(base, plate)
    FadeNativeTree(base, base, plate, 0)
end

local function RestoreNativeBase(base)
    local objects = {}
    for obj, rec in pairs(fadedNodes) do
        if rec.base == base then objects[#objects + 1] = obj end
    end
    local failed = false
    for i = 1, #objects do
        local obj = objects[i]
        local rec = fadedNodes[obj]
        local want = rec and rec.alpha ~= nil and rec.alpha or 1
        local ok = pcall(obj.SetAlpha, obj, want)
        local after = AlphaOf(obj)
        -- 读得出来才要求"写进去的值就在那儿"；**读不出来（机密 / 受限）不能当失败**
        -- ——否则战斗中每块离场的牌都变成永远还不掉的重试账（待还原账单调增长，守卫每 0.25s 白试）。
        -- SetAlpha 成功就算还了，真被拒（pcall 失败）才留给守卫重试。
        if ok and (after == nil or after == want) then
            fadedNodes[obj] = nil
        else
            failed = true
        end
    end
    if failed then
        pendingRestores[base] = true
    else
        pendingRestores[base] = nil
        restoreRetryAt[base] = nil
    end
    return not failed
end

local function HideBlizzardPlate(base, plate)
    local uf = BlizzardUnitFrame(base)
    if not uf then return false end

    if plate.blizzardUF and plate.blizzardUF ~= uf then
        RestoreNativeBase(base)
        plate.blizzardUF, plate.blizzardHidden, plate.blizzardAlpha = nil, nil, nil
        plate.fastFaded, plate.fastSeen, plate.deepFaded, plate.deepSeen = {}, {}, {}, {}
    end
    plate.fastFaded = plate.fastFaded or {}
    plate.fastSeen = plate.fastSeen or {}
    plate.deepFaded = plate.deepFaded or {}
    plate.deepSeen = plate.deepSeen or {}

    if plate.blizzardAlpha == nil then plate.blizzardAlpha = AlphaOf(uf) end
    FadeNativeNode(uf, base, plate, false)
    FadeBlizzardTree(base, plate)
    -- Show 是受保护项；战斗中等暴雪下一次 SetUnit / 更新自己补，不发无谓拦截。
    if uf.IsShown and not InCombat()
        and not Secrets.Bool(uf:IsShown(), false) then pcall(uf.Show, uf) end

    plate.blizzardUF = uf
    plate.blizzardHidden = true
    return true
end

--- Hand the plate back as found (module off or unit filtered out): the Blizzard box is shown again
--- （光环仍是它的子帧，跟着一起回来，我们不再借用）。
--- **绝不从我们的上下文触碰 ApplyFrameOptions**：它是暴雪的单位帧生产者（ApplyFrameOptions →
--- SetUpFrame → UpdateMaxHealth / HealPrediction / 写状态条），环境里若仍有秘值，一次
--- secret-compare 被拦就把整条 CUF 生产链标脏，之后暴雪自己的事件处理逐条爆
--- （taint.log 四次取证、三种门全复现）。秘值存活窗口探针测不全（player 明文、姓名板机密
--- 同刻并存）⇒ 干脆不打：还原外观只需要 alpha / Show（被拒只进 BLOCKED 日志），
--- 游戏自己会在下一次 SetUnit / 更新时跑 ApplyFrameOptions 补齐。
--- @param base Blizzard's nameplate base frame
--- @param plate our plate frame that borrowed `base`'s unit frame (may be nil)
-- SetStackingBoundsFrame（快照标记「允许污染代码传机密」，只调方法不写字段）：告诉客户端按我们画出的
-- 血条框做多牌堆叠，而不是按放大后的命中外框（或纯名模式的隐形高框）撑开间距。交还牌体时传 nil 还原。
local function ReleasePlateStackingBounds(plate)
    if not plate or not plate._stackingOn then return end
    local base = plate.base
    if base and type(base.SetStackingBoundsFrame) == "function" then
        pcall(base.SetStackingBoundsFrame, base, nil)
    end
    plate._stackingOn = nil
end

local function SyncPlateStackingBounds(plate)
    if not plate then return end
    local base = plate.base
    local on = Setting("stackingFit") ~= false and plate.blizzardHidden == true and plate.unit ~= nil
        and base and type(base.SetStackingBoundsFrame) == "function"
    if on then
        if not plate._stackingOn then
            if pcall(base.SetStackingBoundsFrame, base, plate) then plate._stackingOn = true end
        end
    else
        ReleasePlateStackingBounds(plate)
    end
end

local function RestoreBlizzardPlate(base, plate)
    local uf = BlizzardUnitFrame(base)
    local restored = RestoreNativeBase(base)
    if uf and not InCombat() then pcall(uf.Show, uf) end
    if plate then
        ReleasePlateStackingBounds(plate)
        plate.blizzardHidden = nil
        plate.blizzardUF = nil
        plate.blizzardAlpha = nil
        plate.fastFaded, plate.fastSeen, plate.deepFaded, plate.deepSeen = nil, nil, nil, nil
    end
    return restored
end

-- UpdateBorder 定义在后面（仇恨/目标描边）；红闪到期要请它恢复边框色，先前向声明这个 local，
-- 否则 CastTick 里引用的是全局 nil（AGENTS：helper 必须在依赖的 local 之后）。
local UpdateBorder

--- B1 火花染色：普通=白芯+深描边，不可打断=中性灰（与灰色填充同一信号）。
--- 只依赖我们自己的旁表状态 plate.castNotInt（UpdateCast 里经 Secrets.Bool 落定的普通布尔）。
local function TintCastSpark(plate)
    local spark = plate.cast and plate.cast.spark
    if not spark then return end
    local r, g, b = 1, 1, 1
    if plate.castNotInt then r, g, b = Color:GetNeutral() end
    spark.fill:SetVertexColor(r, g, b, 1)
    spark.edge:SetVertexColor(0.10, 0.03, 0.03, 1)
end

local function HideCast(plate)
    local cast = plate.cast
    if not cast then return end
    plate.castActive = nil
    plate.castEndClock = nil
    plate.castStartClock = nil
    -- B3/B4 的状态时间戳一并清掉：plate 会被池子复用，残留的 flash 会在下一只怪身上诈尸。
    plate.castFlashUntil = nil
    plate.castDelayUntil = nil
    plate.castNotInt = nil
    plate.castEngine = nil
    plate.castEngineText = nil
    plate:SetScript("OnUpdate", nil)
    -- 引擎倒计时/「对你」一起收掉：绑定停用后保留的最后一帧文字要清空，不然下次 Show 会带旧秒数。
    if cast.timer and cast.timer.binding then pcall(cast.timer.binding.SetEnabled, cast.timer.binding, false) end
    if cast.timer then cast.timer:SetText("") end
    if cast.isYou then cast.isYou:SetAlpha(0) end
    cast.flashText:Hide()
    cast.spark:Hide()
    cast.shield:Hide()
    cast:Hide()
end

-- The fill computes only with GetTime() (our own plain number) and hands SetValue a value the
-- client clamps against the secret start/end; the timer text needs math, only when end came plain.
local function CastTick(plate)
    local cast = plate.cast
    if not cast then return end
    local now = GetTime()

    -- B3：打断/失败红闪期间驱动保持挂载（StartCastFlash 负责挂上）；
    -- 边框约 5Hz 红闪，到期恢复主题描边并走原隐藏路径。纯时间戳，不用 C_Timer。
    if plate.castFlashUntil then
        if now < plate.castFlashUntil then
            local lit = (math.floor(now * 10) % 2) == 0
            Widget:BorderColor(cast, 0.95, 0.16, 0.12, lit and 1 or 0.35)
            return
        end
        plate.castFlashUntil = nil
        UpdateBorder(plate)
        HideCast(plate)
        return
    end

    -- B4：受击退条的尾闪（0.25s 琥珀亮芯），机密期火花钉在起点也照样闪。
    if plate.castDelayUntil then
        if now < plate.castDelayUntil then
            cast.spark.fill:SetVertexColor(1, 0.82, 0.30, 1)
        else
            plate.castDelayUntil = nil
            TintCastSpark(plate)   -- 到期恢复常规染色
        end
    end

    if not plate.castActive then return end

    -- 引擎在跑（SetTimerDuration）时不再写值：条由客户端自己推进，我们写 SetValue 会和它打架。
    if not plate.castEngine then
        pcall(cast.fill.SetValue, cast.fill, now * 1000)
    end

    if plate.castEngineText then
        -- 秒数由 DurationTextBinding 逐帧刷新（战斗机密期也有；旧路径在机密时只能空白）
    elseif plate.castEndClock then
        local left = plate.castEndClock - now
        if left < 0 then left = 0 end
        if left < 10 then
            cast.timer:SetText(string.format("%.1f", left))
        else
            cast.timer:SetText(string.format("%d", math.round(left)))
        end
    else
        cast.timer:SetText("")
    end

    -- B1：火花沿填充前沿移动。进度公式与引擎 StatusBar 的 (value-min)/(max-min) 同形，
    -- 引导（start>end）自然从 1 退到 0，不需要分支；宽度取设置值（普通数），不读框体几何。
    -- 机密施法值时 start/end 钟不存在 → 钉在起点（CastBar.lua:162 先例）。
    local s, e = plate.castStartClock, plate.castEndClock
    local x = BORDER
    if s and e and e ~= s then
        local frac = (now - s) / (e - s)
        if frac < 0 then frac = 0 elseif frac > 1 then frac = 1 end
        x = BORDER + ((Setting("width") or 120) - BORDER * 2) * frac
    end
    cast.spark:SetPoint("TOP", cast, "BOTTOMLEFT", x, 1)
end

-- 投射条驱动只在"有条在走"的那段时间挂在 plate 上（HideCast 摘掉），常驻订阅会让空闲
-- 名板也每帧空转。所以它走外部账：所有 plate 共用一个 key，账合成一路。
-- B3 的红闪期也算"有条"：StartCastFlash 同样挂这个壳，/mui perf 里仍是 nameplates:cast 一路。
local CastTickTracked = ns.Scheduler and ns.Scheduler:Profile("nameplates:cast", "名板投射条", CastTick)
    or CastTick

--- 打断者名字：事件载荷给的是 GUID（受限时也可能是机密串）。逐级 pcall；
--- 名字若读成机密就不拼文案（SetText 吃得下机密串，concat 吃不下）—— 宁可只显示「被打断」。
local function InterrupterName(guid)
    if type(guid) == "nil" then return nil end
    local ok, _, _, _, _, name = pcall(GetPlayerInfoByGUID, guid)
    if not ok then return nil end
    if type(name) == "nil" then
        local okT, token = pcall(UnitTokenFromGUID, guid)
        if okT and type(token) ~= "nil" then
            local okN, unitName = pcall(UnitName, token)
            if okN then name = unitName end
        end
    end
    return name
end

--- B3：打断/失败不再瞬时藏条 —— 置 0.5s 红闪时间戳，渲染与收尾都交给现有 CastTick。
--- 条没在显示（showCast 关 / 本来就没条）时不闪，直接走原隐藏路径。
local function StartCastFlash(plate, label)
    local cast = plate.cast
    if not cast or not cast:IsShown() then return HideCast(plate) end
    plate.castActive = nil
    plate.castEndClock = nil
    plate.castStartClock = nil
    plate.castDelayUntil = nil
    plate.castFlashUntil = GetTime() + ns.Math.FX.castFlash
    cast.spark:Hide()
    cast.shield:Hide()
    cast.text:Hide()
    cast.timer:Hide()
    -- 红闪期间停掉引擎秒数（DurationTextBinding 自己会一直数下去），并收掉「对你」标记。
    if cast.timer.binding then pcall(cast.timer.binding.SetEnabled, cast.timer.binding, false) end
    if cast.isYou then cast.isYou:SetAlpha(0) end
    plate.castEngine, plate.castEngineText = nil, nil
    cast.flashText:SetText(label)
    cast.flashText:Show()
    plate:SetScript("OnUpdate", CastTickTracked)
end

--- Read the cast tuple without letting a restricted call break the plate; `type(name) == "nil"`
--- is the safe "is anything being cast". 返回布局的实测口径见 Utils/Compat.lua:CastInfo
--- 第 8 位才是 notInterruptible（引导也一样），不是第 7 位。
local function CastInfo(channel, unit)
    return ns.Compat:CastInfo(unit, channel)
end

local function UpdateCast(plate)
    local unit = plate.unit
    if not plate.cast then return end
    if Setting("showCast") == false or not unit or plate.nameOnly then return HideCast(plate) end

    local name, texture, startMS, endMS, notInterruptible = CastInfo(false, unit)
    local channel = false
    if type(name) == "nil" then
        name, texture, startMS, endMS, notInterruptible = CastInfo(true, unit)
        channel = true
    end
    if type(name) == "nil" then return HideCast(plate) end

    -- 新施法开始：上一轮可能还挂着红闪（打断后立刻再施法），先收掉闪烁状态。
    plate.castFlashUntil = nil
    plate.cast.flashText:Hide()
    plate.cast.text:Show()
    plate.cast.timer:Show()

    -- Name and texture go straight to the widgets: SetText / SetTexture accept a secret.
    plate.cast.text:SetText(name)
    if type(texture) ~= "nil" then
        plate.cast.icon:SetTexture(texture)
        plate.cast.icon:Show()
    else
        plate.cast.icon:Hide()
    end

    -- Bars take the raw times; no arithmetic of ours touches them.
    -- `startMS or 0` 是机密数字上的一次真值测试（`or` 走 truth test，同族拦截），所以零值
    -- 兜底只对**非机密**做；机密原样交给 widget（SetMinMaxValues 允许机密）。
    local from, to = startMS, endMS
    if not Secrets.IsSecret(from) then from = from or 0 end
    if not Secrets.IsSecret(to) then to = to or 1 end
    pcall(plate.cast.fill.SetMinMaxValues, plate.cast.fill, from, to)
    -- 只存"有条在走"这个普通布尔：存原始 endMS 会让 CastTick 每帧对它做真值测试。
    -- 引擎时长可用时条由客户端自己推进；否则机密/读不到 end 维持旧行为（静态条，保留上次状态）。
    plate.castActive = nil   -- 下面引擎块 / 旧路径判定后落定

    -- Plain end => a real countdown; hidden end => bar moves, number blank (see 4.6 in MonetUI.md).
    local endClock = Secrets.Number(endMS)
    plate.castEndClock = endClock and (endClock / 1000) or nil
    -- B1：起点钟也只在两端都是普通数时存（机密不做算术）；缺任一端火花钉起点。
    local startClock = Secrets.Number(startMS)
    plate.castStartClock = (startClock and plate.castEndClock) and (startClock / 1000) or nil

    -- B2：不可打断判定只落一次普通布尔，灰填充与盾徽共用；机密落回"可打断"（Secrets.Bool 契约）。
    local notInt = Secrets.Bool(notInterruptible, false)
    plate.castNotInt = notInt
    plate.cast.shield:SetShown(notInt)
    if notInt then
        plate.cast.fill:SetStatusBarColor(Color:GetNeutral())
    elseif channel then
        plate.cast.fill:SetStatusBarColor(0.62, 0.62, 0.92)
    else
        plate.cast.fill:SetStatusBarColor(Color:GetResource())
    end

    -- B5：引擎时长对象 —— 战斗里客户端自己读机密施法数据并推进填充/倒计时。
    -- 拿不到（旧构建 / 单位没在施法）就退回旧时钟算法；两条路互斥，绝不双写。
    local durationObj
    do
        local fn = channel and _G.UnitChannelDuration or _G.UnitCastingDuration
        if type(fn) == "function" then
            local okD, d = pcall(fn, unit)
            if okD then durationObj = d end
        end
    end
    plate.castEngine, plate.castEngineText = nil, nil
    if durationObj and type(plate.cast.fill.SetTimerDuration) == "function" then
        local E = _G.Enum
        local dir = channel and E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.RemainingTime
                            or E and E.StatusBarTimerDirection and E.StatusBarTimerDirection.ElapsedTime
        if pcall(plate.cast.fill.SetTimerDuration, plate.cast.fill, durationObj, nil, dir) then
            plate.castEngine = true
            plate.cast.timer:SetText("")
            local b = plate.cast.timer.binding
            if b and type(b.SetDuration) == "function" then
                pcall(b.SetEnabled, b, true)
                if pcall(b.SetDuration, b, durationObj) then
                    plate.castEngineText = true
                end
            end
        end
    end
    plate.castActive = plate.castEngine or (not Secrets.IsSecret(endMS) and endMS ~= nil)

    -- B6：「对你施法」标记。PlayerIsSpellTarget 返回机密布尔 → 只交给 SetAlphaFromBoolean。
    local isYou = plate.cast.isYou
    if isYou then
        if type(PlayerIsSpellTarget) == "function" and type(isYou.SetAlphaFromBoolean) == "function" then
            local okY, you = pcall(PlayerIsSpellTarget, unit)
            if okY then isYou:SetAlphaFromBoolean(you, 1, 0) else isYou:SetAlpha(0) end
        else
            isYou:SetAlpha(0)
        end
    end

    -- B1：火花随条显示（引导也显示），先钉起点，CastTick 每拍把它推到填充前沿。
    TintCastSpark(plate)
    plate.cast.spark:ClearAllPoints()
    plate.cast.spark:SetPoint("TOP", plate.cast, "BOTTOMLEFT", BORDER, 1)
    plate.cast.spark:Show()

    plate.cast:Show()
    plate:SetScript("OnUpdate", CastTickTracked)
end

local function UpdateHealth(plate)
    local unit = plate.unit

    -- A refused unit call skips the write entirely so the bar keeps its last state (Secrets contract).
    -- **守卫必须在 `~= nil` 之前**：受限时 Query 拿到的是机密数字（pcall 成功、不是 nil），
    -- `hp ~= nil` 本身就是一次被拦比较（×8 同一形态）。机密照样交给 SetBar。
    -- （引擎自己读，见 Utils/Secrets.lua 头部），只有"读不到"（普通 nil）才跳过。
    local hp, hpMax = Query(UnitHealth, unit), Query(UnitHealthMax, unit)
    local opaque = Secrets.IsSecret(hp) or Secrets.IsSecret(hpMax)
    if opaque or (hp ~= nil and hpMax ~= nil) then
        local interpolation = (Setting("smooth") ~= false) and Secrets.SMOOTH or nil
        Secrets.SetBar(plate.health, hp, hpMax, interpolation)
    end

    local r, g, b = HealthColor(unit)
    plate.health:SetStatusBarColor(r, g, b)

    -- Dead / disconnected: the client greys the bar, and the "lost" overlay (no value of its
    -- own) is greyed by hand so a corpse reads as one (same rule as the unit frames).
    local connected = Query(UnitIsConnected, unit)
    -- 机密布尔上做 `== nil` 同样被拦：先问 IsSecret，机密就直接交给 Secrets.Bool 落回"算连接着"。
    if not Secrets.IsSecret(connected) and connected == nil then
        connected = true
    end
    local gone = Secrets.Bool(Query(UnitIsDeadOrGhost, unit), false)
        or not Secrets.Bool(connected, true)
    plate.health:SetStatusBarDesaturated(gone)
    if gone then
        local nr, ng, nb = Color:GetNeutral()
        plate.healthLost:SetVertexColor(nr, ng, nb, 1)
    else
        plate.healthLost:SetVertexColor(0, 0, 0, 1)
    end

    -- 百分比：**不要拿 CanMeasureHealth 当门**（C_Secrets 的答案与真实值不一致，实测副本内
    -- 26 块牌子全 false、百分比全空白）。先试普通算术，拿不到就交给客户端的百分比曲线。
    if Setting("showPercent") ~= false then
        local written = Secrets.FormatHealthPercent(plate.percent, unit, hp, hpMax)
        if not written then plate.percent:SetText("") end
    else
        plate.percent:SetText("")
    end
end

--- 吸收盾：机密数值原样交给 SetMinMaxValues/SetValue，Lua 不比较、不算术。
local function UpdateAbsorb(plate)
    local bar = plate.absorb
    if not bar then return end
    local unit = plate.unit
    if type(UnitGetTotalAbsorbs) ~= "function" or not unit
       or not UnitExists(unit) or Setting("showAbsorbs") == false then
        pcall(bar.SetValue, bar, 0)
        return
    end
    local value = UnitGetTotalAbsorbs(unit)
    if not Secrets.IsSecret(value) and not value then value = 0 end
    pcall(bar.SetMinMaxValues, bar, 0, UnitHealthMax(unit))
    pcall(bar.SetValue, bar, value)
end

local function UpdateText(plate)
    local unit = plate.unit

    -- 名字与级别段共享一行：先写 level 段，名字的可用宽再按最新 level 文本量宽避让。
    -- 标签格式：`60` / `60 精英` / `62 稀有精英` / `?? 首领`（去掉冗余 Lv 前缀，窄牌也放得下）。
    local levelText = ""
    local tier
    if Setting("showLevel") ~= false and not plate.nameOnly then
        local level = Secrets.Number(Query(UnitLevel, unit))
        tier = ClassTierFor(unit, level)
        local lvStr = (level and level > 0) and tostring(level) or (level == -1 and "??" or "")
        if lvStr ~= "" and tier then
            levelText = lvStr .. " " .. tier.tag
        elseif lvStr ~= "" then
            levelText = lvStr
        elseif tier then
            levelText = tier.tag
        end
    end
    if plate.levelText ~= levelText then
        plate.levelText = levelText
        plate.level:SetText(levelText)
    end
    do
        local lr, lg, lb
        if tier then
            lr, lg, lb = tier.r, tier.g, tier.b
        else
            lr, lg, lb = Color:GetNeutral()
        end
        if type(lr) == "number" and not Secrets.IsSecret(lr)
            and (plate.levelR ~= lr or plate.levelG ~= lg or plate.levelB ~= lb) then
            plate.levelR, plate.levelG, plate.levelB = lr, lg, lb
            plate.level:SetTextColor(lr, lg, lb, 1)
        end
    end

    -- 「名称截断长度」：明文名字超过 N 字按 UTF-8 边界截前 N 字；机密名不能比较/截取，
    -- 原样交给 FitText 的"不测不缩"分支。名字仍最多占牌子总宽 75%，截断后依旧缩字号。
    local name = Query(UnitName, unit)
    local nameLimit = tonumber(Setting("nameLength"))
    if type(name) == "string" and not Secrets.IsSecret(name) and nameLimit then
        name = HeadChars(name, nameLimit)
    end
    local nameSize = ns.Media:SnapSize(Setting("nameSize"))
    local namePlain = (type(name) == "string" and not Secrets.IsSecret(name)) and name or nil

    local W = plate.barWidth or PlateWidth()
    local maxWidth = plate.nameOnly and W or (W * 0.75)
    if namePlain and not plate.nameOnly and levelText ~= "" then
        local levelW = plate.level:GetStringWidth()
        -- 宽度读回来也可能成机密（与 Widget:FitText 头部同一课：锚在机密几何上时
        -- GetStringWidth 会变机密）—— 对机密宽度比大小就是被拦调用。
        if type(levelW) == "number" and not Secrets.IsSecret(levelW) and levelW > 0 then
            maxWidth = math.min(maxWidth, W - levelW - 4)
        end
    end

    -- 排版判据全等就跳过整段测量：Widget:FitText 里是 SetFont + SetText + GetStringWidth。
    local cacheable = namePlain ~= nil
        and type(maxWidth) == "number" and not Secrets.IsSecret(maxWidth)
        and type(nameSize) == "number" and not Secrets.IsSecret(nameSize)
    local fitSame = cacheable and plate.fitName == namePlain and plate.fitLevel == levelText
        and plate.fitMaxW == maxWidth and plate.fitSize == nameSize
    if not fitSame then
        if cacheable then
            plate.fitName, plate.fitLevel = namePlain, levelText
            plate.fitMaxW, plate.fitSize = maxWidth, nameSize
        else
            plate.fitName, plate.fitLevel, plate.fitMaxW, plate.fitSize = nil, nil, nil, nil
        end
        Widget:FitText(plate.name, type(name) == "string" and name or "", maxWidth, nameSize, nil, 6)
    end

    -- 名字颜色：默认 reaction（玩家职业色 / NPC 反应色）或 white；选 "health" 时才走血量百分比曲线
    -- （Color 对象 col:GetRGB()，与旧路径同一机制，缓存 RGB 判等字符串保留供离线探针核对）。
    if Setting("nameColorMode") == "health" and healthCurve and type(UnitHealthPercent) == "function" then
        local okP, col = pcall(UnitHealthPercent, unit, true, healthCurve)
        if okP and col then
            local okR, r, g, b = pcall(col.GetRGB, col)
            if okR and type(r) == "number" and type(g) == "number" and type(b) == "number"
                and not Secrets.IsSecret(r) and not Secrets.IsSecret(g) and not Secrets.IsSecret(b) then
                if plate.nameR ~= r or plate.nameG ~= g or plate.nameB ~= b then
                    plate.nameR, plate.nameG, plate.nameB = r, g, b
                    plate.name:SetTextColor(r, g, b)
                end
            elseif okR then
                plate.nameR, plate.nameG, plate.nameB = nil, nil, nil
                plate.name:SetTextColor(r, g, b)
            end
        end
    else
        local r, g, b = NameColorFor(unit)
        if r and (plate.nameR ~= r or plate.nameG ~= g or plate.nameB ~= b) then
            plate.nameR, plate.nameG, plate.nameB = r, g, b
            plate.name:SetTextColor(r, g, b, 1)
        end
    end
end

--- 团队标记：设置门在这里，贴图逻辑（索引原样交给客户端、机密值不做比较）在
--- `Utils/Compat.lua:SetRaidTargetIcon`，单位框用的是同一份。
local function UpdateRaidIcon(plate)
    local tex = plate.raidIcon
    if not tex then return end
    if Setting("showRaidIcon") == false then tex:Hide(); return end
    ns.Compat:SetRaidTargetIcon(tex, plate.unit)
end

--- The border says what the unit is doing to you: threat first, then "this is my target".
--- UnitThreatSituation / UnitIsUnit can be secret, so each keeps its previous answer
--- instead of flickering (AGENTS: 受限时保留上次状态).
--- （赋值给文件前部前向声明的 local：CastTick 的红闪到期要调它恢复边框。）
local function UpdateBorder(plate)
    local unit = plate.unit
    local r, g, b = Color:GetBorder()

    -- 当前目标：金色描边 + 放大 1.1 倍（固定信号，不随主题变）。
    -- UnitIsUnit 受限时返回机密 → 落回"上一次的判定"；用 false 会让战斗中每次刷新
    -- 都把牌子缩回 1.0、金边闪一下。
    local isTarget = false
    if Setting("highlightTarget") ~= false then
        isTarget = Secrets.Bool(Query(UnitIsUnit, unit, "target"), plate.isTarget or false)
    end
    plate.isTarget = isTarget

    -- 当前目标：金色描边 + 可选左右三角标 + 几何放大（scale 变时重排宽高，不动 SetScale）。
    local factor = 1
    if isTarget then
        factor = tonumber(Setting("targetScale")) or 1.1
        if factor < 1 then factor = 1 end
    end
    if plate.targetScale ~= factor then
        plate.targetScale = factor
        if plate.unit then
            -- Layout 会隐藏施法条并把字号重置回基准档（PLAYER_TARGET_CHANGED 只调 UpdateBorder，
            -- 不走 UpdatePlate 尾部流程），这里立即补文字与施法条状态，避免切目标瞬间读条消失。
            Layout(plate)
            UpdateText(plate)
            UpdateCast(plate)
        end
    end
    local showIndicator = isTarget and Setting("showTargetIndicator") ~= false and not plate.nameOnly
    if plate.targetLeft then plate.targetLeft:SetShown(showIndicator) end
    if plate.targetRight then plate.targetRight:SetShown(showIndicator) end

    -- 仇恨状态：UnitThreatSituation 受限时返回机密值。**机密就保留上一次的判定**
    -- （AGENTS：受限时保留上次状态）—— 若走 Secrets.Number，机密时拿到 nil、status 变 nil，
    -- 边框落回默认色，战斗中就是"红边一直闪灭"。
    -- 脱战后它返回普通 nil（表示没有该信息），按 0 处理但不算"有仇恨数据" ——
    -- 坦克模式不能把满屏脱战怪都染成"没拉住"的红。
    local status, threatKnown
    if Setting("showThreat") ~= false then
        local raw = Query(UnitThreatSituation, "player", unit)
        if Secrets.IsSecret(raw) then
            status = plate.threatStatus        -- 保留上次
            threatKnown = plate.threatKnown
        else
            local num = Secrets.Number(raw)
            status = num or 0
            threatKnown = num ~= nil
        end
    end
    plate.threatStatus = status
    plate.threatKnown = threatKnown

        -- 仇恨百分比：独立开关 showThreatText，紧凑 "%" 放在血条左外侧，不与百分比/吸收条争位置。
    if plate.threatText then
        local show = Setting("showThreat") ~= false and Setting("showThreatText") == true
            and threatKnown and not plate.nameOnly
            and type(UnitThreatPercentageOfLead) == "function"
        if show then
            local okPct, pct = pcall(UnitThreatPercentageOfLead, "player", unit)
            if not okPct or not FormatSecretNumber(plate.threatText, "%.0f%%", pct) then
                show = false
            end
        end
        plate.threatText:SetShown(show and true or false)
    end

    if threatKnown and Setting("tankMode") == true then
        -- 坦克视角：你稳拉住 = 绿，正在被抢 = 黄，没拉住 = 红（与普通模式相反）。
        if status == 3 then
            r, g, b = THREAT_TANK_GREEN[1], THREAT_TANK_GREEN[2], THREAT_TANK_GREEN[3]
        elseif status == 2 or status == 1 then
            r, g, b = 1.00, 0.72, 0.20
        else
            r, g, b = 1.00, 0.24, 0.22
        end
    elseif threatKnown and status == 3 then
        r, g, b = 1.00, 0.24, 0.22
    elseif threatKnown and (status == 2 or status == 1) then
        r, g, b = 1.00, 0.72, 0.20
    elseif isTarget then
        r, g, b = TARGET_GOLD[1], TARGET_GOLD[2], TARGET_GOLD[3]
    end

    -- 友方纯名模式只画名字，不画血条外框。
    if plate.nameOnly then
        if plate.borderR ~= 0 then
            plate.borderR, plate.borderG, plate.borderB = 0, 0, 0
            Widget:BorderColor(plate, 0, 0, 0, 0)
        end
        return
    end

    if plate.borderR ~= r or plate.borderG ~= g or plate.borderB ~= b then
        plate.borderR, plate.borderG, plate.borderB = r, g, b
        Widget:BorderColor(plate, r, g, b, 1)
        if plate.cast then Widget:BorderColor(plate.cast, r, g, b, 1) end
    end
end

M.UpdateBorder = UpdateBorder

--- Blizzard can show its own UnitFrame again on any update; keep it faded (never hidden — the
-- C++ nameplate hit test is anchored to its bars, see HideBlizzardPlate).
-- 已知快节点逐帧回压；full=true 时补扫动态新建的深层节点和 ignoreParentAlpha region。
local function KeepBlizzardHidden(plate, full)
    local base = plate.base
    local uf = BlizzardUnitFrame(base)
    if not uf then return end
    if plate.blizzardUF ~= uf then
        if not plate.blizzardHidden or not HideBlizzardPlate(base, plate) then return end
    end

    for i = 1, #plate.fastFaded do
        FadeNativeNode(plate.fastFaded[i], base, plate, false)
    end
    if full then
        FadeBlizzardTree(base, plate)
        for i = 1, #plate.deepFaded do
            FadeNativeNode(plate.deepFaded[i], base, plate, true)
        end
    end
end

-- 目标高亮 / 焦点 / 光环更新会重设原生 alpha。逐帧复查已知节点，消掉 250ms 可见窗口；
-- 全树扫描仍限 4Hz，避免几十块牌每帧递归 GetChildren/GetRegions。
local guardJob = nil
local GUARD_SCAN_INTERVAL = 0.25
local RESTORE_RETRY_INTERVAL = 0.25
local guardClock, guardScanElapsed = 0, 0
-- 每帧复查都要列出待还原的 base：模块级复用表，避免每秒 60 次新建（长度按当拍收缩）。
local guardBases = {}

local function GuardTick(elapsed)
    local dt = elapsed or 0
    guardClock = guardClock + dt

    local count = 0
    for base in pairs(pendingRestores) do
        count = count + 1
        guardBases[count] = base
    end
    for i = #guardBases, count + 1, -1 do guardBases[i] = nil end
    local sawPending = count > 0
    for i = 1, count do
        local base = guardBases[i]
        if (restoreRetryAt[base] or 0) <= guardClock then
            RestoreNativeBase(base)
            if pendingRestores[base] then
                restoreRetryAt[base] = guardClock + RESTORE_RETRY_INTERVAL
            end
        end
    end
    if sawPending and not next(pendingRestores) then M:SyncGuard() end
    if not M.active then return end

    guardScanElapsed = guardScanElapsed + dt
    local full = guardScanElapsed >= GUARD_SCAN_INTERVAL
    if full then guardScanElapsed = guardScanElapsed - GUARD_SCAN_INTERVAL end
    for _, plate in pairs(plates) do
        if plate.blizzardHidden and plate.base then KeepBlizzardHidden(plate, full) end
    end
end

--- 回压订阅只在**真有牌压着或还有还原欠账**的时候存在。
function M:SyncGuard()
    local n = 0
    for _ in pairs(pendingRestores) do n = n + 1 end
    for _, plate in pairs(plates) do
        if plate.blizzardHidden and plate.base then n = n + 1 end
    end
    if n == 0 then
        if guardJob then
            ns.Scheduler:Unregister(guardJob)
            guardJob = nil
        end
    elseif not guardJob then
        guardJob = ns.Scheduler:EveryFrame(GuardTick, "姓名板:守卫")
    end
end

-- ============================================================================
-- 姓名板光环（引擎 AuraContainer，依据 HANDOFF §8.143）
-- ----------------------------------------------------------------------------
-- 战斗中客户端把光环数据标成机密、插件硬禁读（`C_UnitAuras.GetAuraDataByIndex` 直接抛），
-- 唯一能画实时 debuff 的是客户端自己：引擎按 `nameplateN` 单位自己解析 / 布局 / 分配按钮，
-- 战斗窗口里也照常跑。三件事必须按原样做，错一件就整块空白且零报错：
--   ① 绑定用事件载荷令牌（`plate.unit` 就是 `nameplateN`），不能从框体名反推大小写；
--   ② 容器出生就要 SetEnabled(true) + UpdateAllAuras，并给一个可渲染的 1×1 矩形；
--   ③ 换单位不是换光环 —— 池子复用后引擎不会自己重读，必须 SetUnit(新令牌) + UpdateAllAuras。
-- 容器**永不销毁**（重建会留下被引擎驱动的上一世代容器，战斗里连环拦截）：模块关闭只是
-- SetEnabled(false) 退出引擎刷新，plate:Hide() 连子树一起藏，并摘掉共享 fit 账。
-- 出生后保持 Show，显示开关用 alpha，不用 Hide（引擎会停更）。
-- ============================================================================

local AURA_OWNER = "monetNameplateAuras"
local AURA_GAP   = 2
local AURA_MAX   = 12
local AURA_W     = 24
local AURA_H     = 18
-- 与 UnitFrames 的目标框同一套矩形裁切：左右不裁，上下各 3/24（AuraIconTexCoord）。
local AURA_TEX   = { 0, 1, 3 / 24, 1 - 3 / 24 }
local auraWarned = false
local auraStyleErr = nil      -- 最近一次换肤异常（探针读它，别再被 pcall 吞掉）

--- 一排能放几个：与暴雪同名公式一致，只是行宽取玩家设的姓名板宽度。
local function AuraPerRow(width)
    return math.max(1, math.floor((PlateWidth() + AURA_GAP) / (width + AURA_GAP)))
end

--- AuraContainer 属于 LoD 插件，没加载时 CreateFrame 拿不到那个模板（加载逻辑见 Utils/Compat.lua）。
local function EnsureAuraContainerAddOn()
    return ns.Compat:EnsureAddOnLoaded("Blizzard_AuraContainer")
end

-- 两代 API：Flow* 是新名字，AuraLayout* 是旧名字；新名优先、旧名兜底、都没有就跳过（实现在 Utils/Compat.lua）。
local function AuraFlowCall(container, newName, oldName, ...)
    return ns.Compat:CallOneOf(container, newName, oldName, ...)
end

--- 贴左下、向右长、满行往上换行（名字上方那一簇的标准朝向）。
local function ApplyPlateAuraFlow(container, width)
    local perRow = AuraPerRow(width)
    -- 引擎判换行时会多算一个 elementSpacing，所以行宽要多给一格间距（同 UnitFrames 的注释）。
    local lineSize = perRow * width + perRow * AURA_GAP

    AuraFlowCall(container, "SetFlowLayoutAnchorPoint", "SetAuraLayoutAnchorPoint", "BOTTOMLEFT")
    local flow = _G.AnchorUtil and _G.AnchorUtil.FlowDirection
    local grown = false
    if type(flow) == "table" and flow.Right ~= nil and flow.Up ~= nil then
        grown = AuraFlowCall(container, "SetFlowLayoutGrowthDirection", "SetAuraLayoutGrowthDirection",
            flow.Right, flow.Up)
    end
    if not grown then
        AuraFlowCall(container, "SetFlowLayoutGrowthDirection", "SetAuraLayoutGrowthDirection", "RIGHT", "UP")
    end
    local axes = _G.AnchorUtil and _G.AnchorUtil.FlowLayoutAxis
    if axes and type(container.SetFlowLayoutAxis) == "function" then
        pcall(container.SetFlowLayoutAxis, container, axes.Horizontal)
    end
    AuraFlowCall(container, "SetFlowLayoutElementSpacing", "SetAuraLayoutElementSpacing", AURA_GAP)
    AuraFlowCall(container, "SetFlowLayoutLineSpacing", "SetAuraLayoutLineSpacing", AURA_GAP)
    AuraFlowCall(container, "SetFlowLayoutMaximumLineSize", "SetAuraLayoutRowWidth", lineSize)
end

-- 容器的锚点与换行都挂在名字行的左上角；姓名板宽度变了要重算每行个数，所以重排时重跑一次。
SyncPlateAuraLayout = function(plate)
    local container = plate.auraContainer
    if not container then return end
    ApplyPlateAuraFlow(container, ns.Media:SnapUnit(AURA_W))
    container:ClearAllPoints()
    container:SetPoint("BOTTOMLEFT", plate.name, "TOPLEFT", 0, AURA_GAP)
end

local function AuraWarn(reason)
    if auraWarned then return end
    auraWarned = true
    ns:Print("姓名板光环：引擎容器不可用（" .. tostring(reason) .. "），本会话不再尝试。")
end

local function SetPlateAuraEnabled(container, enabled)
    if type(container) ~= "table" or type(container.SetEnabled) ~= "function" then return true end
    return pcall(container.SetEnabled, container, enabled and true or false)
end

--- showAuras / 纯名模式统一走这里（幂等）：保持 Show、用 SetEnabled + alpha 控停更与可见，
--- 遵守文件头「出生后不用 Hide 切显示开关（引擎会停更）」的实机约束；只在状态变化时写一次。
local function SyncPlateAuraVisibility(plate)
    if not plate then return end
    local container = plate.auraContainer
    local on = container ~= nil and M.active and Setting("showAuras") ~= false
        and not plate.nameOnly and plate.unit ~= nil
    if on and plate.auraContainerOn == true then return end
    if not on and plate.auraContainerOn == false and plate.auraContainerZeroed == true then return end
    plate.auraContainerOn = on
    if on then
        if SetPlateAuraEnabled(container, true) then
            pcall(container.SetAlpha, container, 1)
            pcall(container.Show, container)
            pcall(container.UpdateAllAuras, container)
            plate.auraContainerZeroed = nil
        end
    else
        SetPlateAuraEnabled(container, false)
        -- 保持 Show（引擎容器 Hide 后可能停更）；alpha 0 让它不可见不占点击。
        if container then pcall(container.Show, container) end
        if container then pcall(container.SetAlpha, container, 0) end
        plate.auraContainerZeroed = true
    end
end

local function DiscardPlateAuraContainer(container)
    if type(container) ~= "table" then return end
    SetPlateAuraEnabled(container, false)
    pcall(container.Hide, container)
    pcall(container.SetParent, container, nil)
end

--- 一块牌子一个容器，挂在**我们自己的牌子**下面（随牌子一起显隐、随模块关闭一起消失）。
--- 只在首次建，建好不再动结构：战斗里建容器对姓名板是允许的。
--- 所以不走 AfterCombat 队列 —— 排队反而会让第一块牌子整场没有 debuff。
local function CreatePlateAuraContainer(plate)
    if not EnsureAuraContainerAddOn() then
        AuraWarn("Blizzard_AuraContainer 未加载")
        return nil
    end
    local iconW, iconH = ns.Media:SnapUnit(AURA_W), ns.Media:SnapUnit(AURA_H)
    local ok, container = pcall(CreateFrame, "AuraContainer", nil, plate, "CustomAuraContainerTemplate")
    if not ok or type(container) ~= "table" then
        AuraWarn("CreateFrame(AuraContainer) 失败（模板可能不存在）")
        return nil
    end

    -- 引擎要一个可渲染的矩形才会跑第一次布局。
    container:SetSize(1, 1)
    ApplyPlateAuraFlow(container, iconW)

    local styleButton = function(button)
        if type(ns.AuraButtonStyle) ~= "function" then return end
        local pad = ns.Media and ns.Media:Mult() or 1
        if type(pad) ~= "number" or pad <= 0 then pad = 1 end
        -- texCoordOnce：图标贴图由引擎写，texcoord **只写一次**且不进裁切驱动（每拍写 = 反复
        -- 往引擎自有贴图上写，实机整排变空白方块；一次都不写又画不出图标）。同 NDui 的做法。
        -- AURA_TEX = 目标框那套 24×18 裁切（上下各去 3/24）。
        local ok, err = pcall(ns.AuraButtonStyle, button, "debuff", {
            width = iconW, height = iconH,
            crop = false,
            texCoordOnce = AURA_TEX,
            iconInset = pad,
            textSize = 10,
            fontKey = "pixel",
            borderInside = true,
        }, AURA_OWNER)
        if not ok then auraStyleErr = tostring(err) end
    end
    local opts = {
        maxFrameCount = AURA_MAX,
        -- 空表 = 不设白名单；只看 filter 里的 PLAYER token（玩家自己施放）。
        candidateFilters = {},
        layout = {
            elementSpacing = AURA_GAP,
            lineSpacing    = AURA_GAP,
            elementWidth   = iconW,
            elementHeight  = iconH,
            layoutIndex    = 1,
        },
        -- 必需件先注册（Auras.lua 的 StyleAuraButton 内部保证），装饰失败不影响图标。
        initializeFrame = styleButton,
    }
    local sortMethod = _G.AuraContainerSortMethod
    if type(sortMethod) == "table" then sortMethod = sortMethod.Expiration or sortMethod.Default end
    if type(sortMethod) == "number" then opts.sortMethod = sortMethod end
    local sortDirection = _G.AuraContainerSortDirection
    if type(sortDirection) == "table" then sortDirection = sortDirection.Normal end
    if type(sortDirection) == "number" then opts.sortDirection = sortDirection end

    -- PLAYER token = 玩家自己施放（NDui 在同客户端用它区别 isFromPlayerOrPlayerPet=任意玩家）。
    -- 不加 !CROWD_CONTROL：作者要的是"玩家放的 debuff"全集，控制技也算。
    -- 过滤串走 Auras:Filter（A5 规范序）：同一组条件换个写法也拿到同一个串，引擎那侧才能认出是同一组。
    local okAdd, err = pcall(container.AddAuraGroup, container, "debuffs", ns.Auras:Filter("HARMFUL|PLAYER"), opts)
    if not okAdd then
        DiscardPlateAuraContainer(container)
        AuraWarn("AddAuraGroup 失败: " .. tostring(err))
        return nil
    end

    pcall(container.SetUnit, container, plate.unit)
    -- 出生就 Enable，让引擎把它纳入自己的刷新流程（出生后 Show/Hide 不影响）。
    if not SetPlateAuraEnabled(container, true) then
        DiscardPlateAuraContainer(container)
        AuraWarn("SetEnabled(true) 失败")
        return nil
    end
    pcall(container.UpdateAllAuras, container)
    if type(container.SetMouseClickEnabled) == "function" then pcall(container.SetMouseClickEnabled, container, false) end
    pcall(container.EnableMouse, container, false)

    -- 锚在名字行的左上角：名字的 BOTTOMLEFT 就是牌子的 TOPLEFT + TEXT_GAP，
    -- 所以名字的 TOPLEFT 正好是"牌子左边缘、名字正上方"，与重排时的 SyncPlateAuraLayout 同一条。
    local okAnchor = pcall(function()
        container:ClearAllPoints()
        container:SetPoint("BOTTOMLEFT", plate.name, "TOPLEFT", 0, AURA_GAP)
    end)
    if not okAnchor then
        DiscardPlateAuraContainer(container)
        AuraWarn("容器锚点失败")
        return nil
    end
    -- 与 BuffFrame 不同：姓名板上这块容器**就是功能本身**，alpha 保持 1、保持 Show。
    pcall(container.SetAlpha, container, 1)
    pcall(container.Show, container)
    plate.auraContainer = container
    return container
end

--- 绑定 / 重绑：同一块牌子被池子换给另一个单位时，引擎不会自己重读，必须显式换绑。
--- 幂等 —— 牌子对象（连同容器）活过模块关闭 / 重开，重开时容器已经在了。
local function BindPlateAuras(plate)
    if not M.active or not plate or not plate.unit then return end
    local container = plate.auraContainer
    if not container then
        if Setting("showAuras") == false then return end
        -- 时长染色曲线必须由**非安全调用方**先建好；机密窗口只创建容器，不创建曲线。
        if not InCombat() and type(ns.PrepareAuraStyle) == "function" then pcall(ns.PrepareAuraStyle) end
        container = CreatePlateAuraContainer(plate)
        if not container then return end
    elseif Setting("showAuras") == false or plate.nameOnly then
        SyncPlateAuraVisibility(plate)
        return
    elseif not SetPlateAuraEnabled(container, true) then
        -- 只恢复仍存活的原容器；恢复失败不重建替代品。
        pcall(container.Hide, container)
        return
    end
    pcall(container.SetUnit, container, plate.unit)
    pcall(container.UpdateAllAuras, container)
    pcall(container.Show, container)
    plate.auraContainerOn = true
    plate.auraContainerZeroed = nil
    pcall(container.SetAlpha, container, 1)
end

--- 焦点 / 悬停高亮：覆盖层只在第一次需要时创建，之后只切颜色和显隐。
-- 不写暴雪框体、不挂 OnEnter/OnShow 脚本，走 Widget 的轮询 Watch。
local function EnsurePlateOverlay(plate)
    local tex = plate.stateOverlay
    if not tex then
        tex = plate:CreateTexture(nil, "OVERLAY", nil, 1)
        tex:SetTexture(ns.Media:Texture("blank"))
        tex:SetPoint("TOPLEFT", plate, "TOPLEFT", -2, 2)
        tex:SetPoint("BOTTOMRIGHT", plate, "BOTTOMRIGHT", 2, -2)
        plate.stateOverlay = tex
    end
    return tex
end

local function SyncPlateOverlay(plate)
    if not plate or not plate.unit then return end
    if plate.nameOnly then
        if plate.stateOverlay then plate.stateOverlay:Hide() end
        return
    end
    local focused = Secrets.Bool(Query(UnitIsUnit, plate.unit, "focus"), false)
    local hovered = plate.hovering == true
    if not focused and not hovered then
        if plate.stateOverlay then plate.stateOverlay:Hide() end
        return
    end
    local tex = EnsurePlateOverlay(plate)
    if focused then
        tex:SetVertexColor(0.55, 0.75, 1.00, 0.28)
    else
        tex:SetVertexColor(1.00, 1.00, 1.00, 0.16)
    end
    tex:Show()
end

local function OnPlateHoverEnter(frame)
    if type(frame) ~= "table" then return end
    frame.hovering = true
    SyncPlateOverlay(frame)
end

local function OnPlateHoverLeave(frame)
    if type(frame) ~= "table" then return end
    frame.hovering = false
    SyncPlateOverlay(frame)
end

local function UpdatePlate(plate)
    local unit = plate.unit
    if not unit or not Secrets.Bool(Query(UnitExists, unit), false) then
        ReleasePlateStackingBounds(plate)
        plate:Hide()
        return false
    end

    if not M:ShouldShow(unit) then
        -- Filtered out: give the unit the plate the game would have drawn (widgets,
        -- soft-target icon, Blizzard's own look) and stand down.
        -- SyncGuard 只在接管状态变化时跑；它是整表重数，不能放进每块牌的 HEALTH 事件。
        if plate.blizzardHidden then
            RestoreBlizzardPlate(plate.base, plate)
            M:SyncGuard()
        end
        ReleasePlateStackingBounds(plate)
        if plate.auraContainer and plate.auraContainerOn ~= false then
            SetPlateAuraEnabled(plate.auraContainer, false)
            plate.auraContainerOn = false
        end
        plate:Hide()
        HideCast(plate)
        return false
    end

    if not plate.blizzardHidden then
        HideBlizzardPlate(plate.base, plate)
        -- 只有这一支接管原生牌，避免每块牌的 HEALTH 事件都触发全表重数。
        M:SyncGuard()
    else
        KeepBlizzardHidden(plate)
    end

    -- **接管失败就别画我们这块**（实机：同一只怪出现两块牌子 —— 暴雪右端冰冻陷阱、
    -- 我们左上猎人标记）。拿不到暴雪 UnitFrame 就无法压暗，两块会叠在屏幕上；
    -- 此时宁可退回暴雪原生那一块。
    if not plate.blizzardHidden then
        ReleasePlateStackingBounds(plate)
        plate:Hide()
        HideCast(plate)
        return false
    end

    if plate.layoutDirty then
        Layout(plate)
        plate.layoutDirty = nil
    end

    SyncPlateAuraVisibility(plate)
    plate:Show()
    SyncPlateStackingBounds(plate)
    UpdateHealth(plate)
    UpdateAbsorb(plate)
    UpdateText(plate)
    UpdateRaidIcon(plate)
    UpdateBorder(plate)
    SyncPlateOverlay(plate)
    UpdateCast(plate)
    return true
end

M.UpdatePlate = UpdatePlate

function M:UpdateAll()
    for _, plate in pairs(plates) do
        UpdatePlate(plate)
    end
end

-- One handler on the plate; unit events register per plate with RegisterUnitEvent, so only
-- on-screen plates cost anything.
local PLATE_EVENTS = {
    UNIT_HEALTH = true, UNIT_MAXHEALTH = true,
    UNIT_NAME_UPDATE = true, UNIT_LEVEL = true,
    UNIT_CLASSIFICATION_CHANGED = true,
    UNIT_FACTION = true, UNIT_CONNECTION = true,
}

local THREAT_EVENTS = {
    UNIT_THREAT_SITUATION_UPDATE = true, UNIT_THREAT_LIST_UPDATE = true,
}

local CAST_EVENTS = {
    UNIT_SPELLCAST_START = true, UNIT_SPELLCAST_STOP = true,
    UNIT_SPELLCAST_FAILED = true, UNIT_SPELLCAST_INTERRUPTED = true,
    UNIT_SPELLCAST_DELAYED = true, UNIT_SPELLCAST_CHANNEL_START = true,
    UNIT_SPELLCAST_CHANNEL_UPDATE = true, UNIT_SPELLCAST_CHANNEL_STOP = true,
    UNIT_SPELLCAST_INTERRUPTIBLE = true, UNIT_SPELLCAST_NOT_INTERRUPTIBLE = true,
}

local UNIT_EVENTS = {
    "UNIT_AURA",
    "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_ABSORB_AMOUNT_CHANGED",
    "UNIT_NAME_UPDATE", "UNIT_LEVEL", "UNIT_CLASSIFICATION_CHANGED", "UNIT_FACTION", "UNIT_CONNECTION",
    "UNIT_THREAT_SITUATION_UPDATE", "UNIT_THREAT_LIST_UPDATE",
    "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
    "UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_DELAYED",
    "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_UPDATE",
    "UNIT_SPELLCAST_CHANNEL_STOP", "UNIT_SPELLCAST_INTERRUPTIBLE",
    "UNIT_SPELLCAST_NOT_INTERRUPTIBLE",
}

local function OnPlateEvent(plate, event, ...)
    if not plate.unit or not plates[plate.unit] then return end

    if event == "UNIT_AURA" then
        -- 暴雪先处理同一事件并创建/重排原生光环子框；我们在注册序之后补扫整棵。
        if plate.blizzardHidden and plate.base then KeepBlizzardHidden(plate, true) end
        return
    end

    if CAST_EVENTS[event] then
        if event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED" then
            -- B3：不再瞬时藏条 —— 0.5s 红闪 + 短文字，到期由 CastTick 走原隐藏路径。
            -- 刚结束的施法可能读回旧值，所以文案来自事件本身，不做新查询。
            local label = event == "UNIT_SPELLCAST_INTERRUPTED" and "被打断" or "失败"
            if event == "UNIT_SPELLCAST_INTERRUPTED" then
                -- B6：载荷 unitTarget, castGUID, spellID, interruptedBy。
                local _, _, _, interruptedBy = ...
                local who = InterrupterName(interruptedBy)
                if type(who) == "string" and not Secrets.IsSecret(who) then
                    label = label .. " > " .. who
                end
            end
            StartCastFlash(plate, label)
        elseif event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_CHANNEL_STOP" then
            -- The cast that just ended can still read back stale, so the end comes from the
            -- event, not a fresh query.
            HideCast(plate)
        else
            if event == "UNIT_SPELLCAST_DELAYED" and plate.cast and plate.cast:IsShown() then
                -- B4：退条只记一个 0.25s 尾闪时间戳；不读 delayTimeMs（第 11 返回是机密）。
                plate.castDelayUntil = GetTime() + ns.Math.FX.castDelay
            end
            UpdateCast(plate)
        end
        return
    end

    if THREAT_EVENTS[event] then
        UpdateBorder(plate)
        return
    end

    if event == "UNIT_ABSORB_AMOUNT_CHANGED" then
        UpdateAbsorb(plate)
        return
    end

    if PLATE_EVENTS[event] then
        UpdatePlate(plate)
    end
end

--- Attach to the base frame Blizzard gave this unit.
-- 令牌是**事件载荷**：它之后要当表键（plates[unit]）又要进 Unit* 查询，两样都会在机密值上
-- 被拦。type() 判不出机密（机密串的 type 照样是 "string"），所以两道都要 —— 判不住就
-- 少画一块牌子，别在索引时炸。
local function Added(unit)
    if type(unit) ~= "string" or Secrets.IsSecret(unit) then return nil end

    local base = C_NamePlate and C_NamePlate.GetNamePlateForUnit
        and Query(C_NamePlate.GetNamePlateForUnit, unit) or nil
    if not base then return nil end

    local plate = Marked(base, "plate")
    if not plate then
        plate = Build(base)
        Mark(base, "plate", plate)
        plate:SetScript("OnEvent", OnPlateEvent)
        Widget:HoverWatch(plate, OnPlateHoverEnter, OnPlateHoverLeave)
    end

    -- base 复用后 UnitFrame 可能已被池子换成新对象；先清旧归属，不能把旧 alpha 快照套给新框。
    if plate.blizzardHidden and plate.blizzardUF ~= BlizzardUnitFrame(base) then
        RestoreBlizzardPlate(base, plate)
    end

    plate.unit = unit
    plate.auraContainerOn = nil
    plate.auraContainerZeroed = nil
    plate.layoutDirty = true
    if Setting("showAuras") ~= false or plate.auraContainer then BindPlateAuras(plate) end
    plate:ClearAllPoints()
    plate:SetPoint("CENTER", base, "CENTER", 0, tonumber(Setting("barOffsetY")) or 0)
    plate:SetFrameLevel(base:GetFrameLevel() + 1)
    -- 同一个 base 会被池子换给另一个单位：目标判定/缩放/仇恨色从头来，别继承上一只的。
    plate.isTarget = nil
    plate.targetScale = nil
    plate.threatStatus = nil
    plate.borderR, plate.borderG, plate.borderB = nil, nil, nil
    plate.nameR, plate.nameG, plate.nameB = nil, nil, nil
    plate.levelR, plate.levelG, plate.levelB = nil, nil, nil
    plate.levelText = nil
    plate.hovering = false
    if plate.stateOverlay then plate.stateOverlay:Hide() end
    plate.threatKnown = nil

    for _, event in ipairs(UNIT_EVENTS) do
        plate:RegisterUnitEvent(event, unit)
    end

    plates[unit] = plate
    UpdatePlate(plate)
    return plate
end

M.Added = Added

local function Removed(unit)
    if type(unit) ~= "string" or Secrets.IsSecret(unit) then return false end
    local plate = plates[unit]
    if not plate then return false end

    -- 原生 UnitFrame 马上要回池；先恢复我们压过的节点，失败则留下 pending 账由守卫重试。
    if plate.blizzardHidden and plate.base then RestoreBlizzardPlate(plate.base, plate) end
    ReleasePlateStackingBounds(plate)
    plates[unit] = nil
    plate.unit = nil
    SyncPlateAuraVisibility(plate) -- 单位离场即停引擎光环刷新，别让它在隐藏框上继续跑旧单位
    plate.auraContainerOn = nil
    plate.auraContainerZeroed = nil
    plate:UnregisterAllEvents()
    -- HideCast 一并清掉施法状态与 B1-B4 新增键（spark/shield/flashText 随框隐藏），
    -- plate 被池子换给下一只单位时不带残留。
    HideCast(plate)
    plate:Hide()
    M:SyncGuard()
    return true
end

M.Removed = Removed

function M:RegisterEvents()
    if self.eventsRegistered then return end
    self.eventsRegistered = true

    EventBus:Register("NAME_PLATE_UNIT_ADDED", function(_, unit)
        if not M.active then return end
        Added(unit)
    end)

    EventBus:Register("NAME_PLATE_UNIT_REMOVED", function(_, unit)
        if not M.active then return end
        Removed(unit)
    end)

    -- A new target re-tints every plate's border; 换目标同时会把新目标的暴雪牌点亮
    -- （目标高亮重设 UnitFrame alpha，见上面的守卫注释）—— 这里即时回压一记。
    EventBus:Register("PLAYER_TARGET_CHANGED", function()
        if not M.active then return end
        for _, plate in pairs(plates) do
            if plate.blizzardHidden and plate.base then KeepBlizzardHidden(plate, true) end
            UpdateBorder(plate)
        end
    end)

    EventBus:Register("PLAYER_FOCUS_CHANGED", function()
        if not M.active then return end
        for _, plate in pairs(plates) do
            if plate.blizzardHidden and plate.base then KeepBlizzardHidden(plate, true) end
            SyncPlateOverlay(plate)
        end
    end)

    -- 团队标记事件没有载荷；牌子的单位令牌不变，所以全量重画一次就够。
    EventBus:Register("RAID_TARGET_UPDATE", function()
        if not M.active then return end
        M:UpdateAll()
    end)

    EventBus:Register("PLAYER_ENTERING_WORLD", function()
        if not M.active then return end
        M:HookDriver()
        M:ApplyPlateSize()
        M:AbsorbExisting()
        M:UpdateAll()
    end)

    EventBus:Register("PLAYER_REGEN_ENABLED", function()
        ResumePlateSizeAction()
        if not M.active then return end
        M:UpdateAll()
    end)

    -- Once a restriction lifts the numbers come back.
    EventBus:Register("MONETUI_RESTRICTION_CHANGED", function()
        ResumePlateSizeAction()
        if not M.active then return end
        M:UpdateAll()
    end)

    -- The theme listener in Utils/Widget.lua runs first (registered at load), so borders are
    -- re-tinted here after it, in the same tick.
    EventBus:Register("MONETUI_THEME_CHANGED", function()
        if not M.active then return end
        M:UpdateAll()
    end)
end

--- Pick up plates already up when the module (re)loaded: nameplate tokens run in a fixed
--- range, so asking for each and attaching to whatever exists is enough.
function M:AbsorbExisting()
    for i = 1, 40 do
        local unit = "nameplate" .. i
        if Secrets.Bool(Query(UnitExists, unit), false) then
            Added(unit)
        end
    end
end

--- Re-apply every setting: CVars, hitbox, then repaint the plates on screen.
--- 每块牌子先"交还暴雪"再由下一轮 UpdatePlate 重新接管：尺寸 / 字号 / 显隐这类结构改动
--- 只有重建（Restore → Hide）才吃得到。
function M:Apply()
    if not ns:IsModuleEnabled("Nameplates") then return end

    for _, plate in pairs(plates) do
        plate.layoutDirty = true
        if plate.blizzardHidden and plate.base then
            RestoreBlizzardPlate(plate.base, plate)
        end
        if Setting("showAuras") ~= false and plate.unit then
            BindPlateAuras(plate)
        else
            SyncPlateAuraVisibility(plate)
        end
    end

    self:ApplyCVars()
    self:ApplyPlateSize()
    self:HookDriver()
    self:UpdateAll()
    self:SyncGuard()
end

function M:Initialize()
    self.active = true
    -- 诊断口：`/mui` 探针要读当前名牌表（plates 是文件局部，改这里不导入其它引用）。
    self.plates = plates
    self:RegisterEvents()
    self:HookDriver()
    self:RegisterCVarOwners()
    self:ApplyCVars()
    self:ApplyPlateSize()
    self:AbsorbExisting()
end

--- Turning the module off is a real handover: plates go back to Blizzard, and every CVar and
--- the plate size the module steered are restored.
function M:SetEnabled(enabled)
    enabled = enabled and true or false

    if enabled then
        self.active = true
        self:RegisterEvents()
        self:HookDriver()
        self:ApplyCVars()
        self:ApplyPlateSize()
        self:AbsorbExisting()
        self:UpdateAll()
        self:SyncGuard()
        if type(ns.AuraFitMounted) == "function" then pcall(ns.AuraFitMounted, true, AURA_OWNER) end
        return
    end

    self.active = false
    for unit, plate in pairs(plates) do
        if plate.base then RestoreBlizzardPlate(plate.base, plate) end
        -- 容器随 plate 保留供下次复用，但模块关闭时必须退出引擎刷新。
        SetPlateAuraEnabled(plate.auraContainer, false)
        plate.unit = nil
        plate:UnregisterAllEvents()
        HideCast(plate)   -- 模块关闭同样清干净施法状态（含红闪/尾闪时间戳）
        plate:Hide()
        plates[unit] = nil
    end

    self:SyncGuard()      -- 一块牌都不剩：摘掉回压订阅，Scheduler 主框跟着隐藏
    -- 容器不销毁（重建会让引擎驱动的旧世代容器留在场），只把共享 fit 账摘掉。
    if type(ns.AuraFitMounted) == "function" then pcall(ns.AuraFitMounted, false, AURA_OWNER) end
    self:RestoreCVars()
    self:RestorePlateSize()
end

-- Which objects this module assumes exist on *this* client: functions check against the API
-- manual, frames do not -- so the probe asks the running client (compare `/mui skins diagnose`).
local PROBED = {
    "C_NamePlate",
    "C_NamePlate.GetNamePlateForUnit",
    "C_NamePlate.GetNamePlateSize",
    "C_NamePlate.SetNamePlateSize",
    "C_NamePlateManager.GetNamePlateHitTestInsets",
    "C_NamePlateManager.SetNamePlateHitTestInsets",
    "C_CreatureInfo.GetCreatureTypeIDs",
    "C_CreatureInfo.GetCreatureTypeInfo",
    "C_CVar.GetCVarInfo",
    "NamePlateDriverFrame",
    "NamePlateDriverFrame.UpdateNamePlateOptions",
}

--- 实机探针（`/mui nameplates probe cvar`）：一次把 8 个 CVar 读全 ——
--- 客户端答"能不能写"（isSecure / isReadOnly / isLockedFromUser）、当前值、默认值、
--- 我们要的值、以及本会话上一次写入的判决。
--- 为什么要这条：`WriteCVar` 若吞掉 pcall 结果，「设置项长期空转」这种病一行红字都不响。
--- 光看代码看不出来；而按约定不能发长 `/run` 去现场摸，所以把它做成一条子命令。
function M:ProbeCVars()
    ns:Print(("姓名板 CVar 探针（%d 个）· 客户端 %s")
        :format(#CVARS, Text(GetBuildInfo and GetBuildInfo())))
    local unwritable = 0
    for _, cvar in ipairs(CVARS) do
        local info = CVarInfo(cvar)
        local rec = cvarLedger[cvar]

        local flags = "可写"
        if not info then
            flags = "GetCVarInfo 无答复"
        elseif info.secure then
            flags, unwritable = "isSecure（插件写不进）", unwritable + 1
        elseif info.readonly then
            flags, unwritable = "isReadOnly", unwritable + 1
        elseif info.locked then
            flags = "isLockedFromUser（玩家已锁）"
        end

        local got = (info and info.value) or ReadCVar(cvar)
        ns:Print(("%s = %s · 默认 %s · %s · 期望 %s · %s")
            :format(cvar, Text(got), Text(info and info.default), flags,
                    Text(rec and rec.want), Text(rec and rec.note or "本会话没写过")))
    end
    if unwritable > 0 then
        ns:Print(("|cffff6b6b%d 个不可写|r：这些设置项在本客户端只能由暴雪自己改（CVar 界面 / 控制台命令），"
            .. "插件写了不生效 —— 设置面板里该把它们标掉，别留成「看起来能调」的开关。")
            :format(unwritable))
    else
        ns:Print("全部可写。")
    end
end

-- 只读探针：`/mui nameplates siblings` 把每块牌 `base:GetChildren()` 的真名 + alpha 落进账本
-- （五家参考件都没有 BuffListFrame，只能实机读）。纪律：一个属性都不写、不 Hide、
-- 不 SetAlpha、不挂脚本；名字过 Text()（机密串进 concat 会抛）、alpha 走 AlphaOf()（读不到记 nil）。
local SIBLING_ROW_CAP = 400
local SIBLING_PRINT   = 8

--- 模块关掉时 `plates` 是空的，探针仍要能独立清点暴雪牌 —— 否则"还原有没有做"无从验。
local function IndependentNameplateBases()
    local out = {}
    local api = _G.C_NamePlate
    local fn = api and api.GetNamePlates
    if type(fn) == "function" then
        local ok, list = pcall(fn)
        if ok and type(list) == "table" then
            for i = 1, #list do
                local base = list[i]
                if base then out[#out + 1] = base end
            end
        end
    end
    return out
end

--- 在子树里找名字含 needle 的框（`BuffListFrame` 不一定挂在 base 直属层 —— 暴雪把它建在
--- UnitFrame 下面时，只看 base:GetChildren() 会永远数到 0）。限深 4 层 / 节点预算 400。
local function SubtreeNameHits(root, needle)
    local hits, budget = 0, 400
    local function walk(frame, depth)
        if depth > 4 or budget <= 0 then return end
        local ok, kids = pcall(ChildrenOf, frame)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            budget = budget - 1
            if budget <= 0 then return end
            local child = kids[i]
            local name
            if type(child.GetName) == "function" then
                local okN, raw = pcall(child.GetName, child)
                if okN then name = Text(raw) end
            end
            if name and name ~= "-" and name ~= "nil"
                and string.find(string.lower(name), needle) then hits = hits + 1 end
            walk(child, depth + 1)
        end
    end
    walk(root, 0)
    return hits
end

function M:ProbeSiblings()
    local stamp
    if type(_G.date) == "function" then
        local okDate, s = pcall(_G.date, "%Y-%m-%d %H:%M:%S")
        if okDate then stamp = s end
    end

    local rows = {}
    local plateCount, unreadable, buffListHits, buffListDeep = 0, 0, 0, 0

    for unit, plate in pairs(plates) do
        local base = plate and plate.base
        if type(base) == "table" then
            plateCount = plateCount + 1
            local baseName
            if type(base.GetName) == "function" then
                local okN, raw = pcall(base.GetName, base)
                if okN then baseName = Text(raw) end
            end
            local uf = BlizzardUnitFrame(base)
            -- 多返回值：直接 `pcall(base.GetChildren, base)` 只接到第一个子框，
            -- `type(kids) == "table"` 恒假 → 这份兄弟框报告永远 0 行（用 ChildrenOf 包表）。
            local okKids, kids = pcall(ChildrenOf, base)
            if okKids and type(kids) == "table" and #kids > 0 then
                for i = 1, #kids do
                    if #rows >= SIBLING_ROW_CAP then break end
                    local c = kids[i]
                    local name
                    if type(c.GetName) == "function" then
                        local okC, raw = pcall(c.GetName, c)
                        if okC then name = Text(raw) end
                    end
                    if name == nil or name == "-" or name == "nil" then name = "（匿名）" end
                    if string.find(string.lower(name), "bufflist") then buffListHits = buffListHits + 1 end
                    local rec = fadedNodes[c]
                    rows[#rows + 1] = {
                        unit      = Text(unit),
                        base      = baseName,
                        index     = i,
                        name      = name,
                        alpha     = AlphaOf(c),
                        ours      = (c == plate) or nil,
                        unitFrame = (c == uf) or nil,
                        fadedByUs = rec and rec.base == base or nil,
                        priorAlpha = rec and rec.alpha,
                    }
                end
            elseif okKids and type(kids) == "table" then
                -- 有 base、一个子框都没有：要么牌刚出生还没装配，要么这一路的 alpha 全靠 base 继承
                rows[#rows + 1] = { unit = Text(unit), base = baseName, name = "（无子框）" }
            else
                unreadable = unreadable + 1
                rows[#rows + 1] = { unit = Text(unit), name = "（base 子树读不出）" }
            end
            -- 直属层没命中不等于没有：暴雪常把光环容器建在 UnitFrame 下面（整棵子树再数一次）。
            buffListDeep = buffListDeep + SubtreeNameHits(base, "bufflist")
        end
    end

    -- 模块关掉 / 我们的牌还没建时，独立清点暴雪牌：base 与 UnitFrame 的 alpha 就是"还原"的直接读数。
    local independent = 0
    if plateCount == 0 then
        local bases = IndependentNameplateBases()
        for i = 1, #bases do
            if #rows >= SIBLING_ROW_CAP then break end
            local base = bases[i]
            independent = independent + 1
            buffListDeep = buffListDeep + SubtreeNameHits(base, "bufflist")
            local uf = BlizzardUnitFrame(base)
            rows[#rows + 1] = {
                unit  = "独立清点",
                base  = "暴雪牌 " .. i,
                index = i,
                name  = "（暴雪牌 base）",
                alpha = AlphaOf(base),
            }
            if uf and #rows < SIBLING_ROW_CAP then
                local rec = fadedNodes[uf]
                rows[#rows + 1] = {
                    unit      = "独立清点",
                    base      = "暴雪牌 " .. i,
                    index     = i,
                    name      = "UnitFrame",
                    alpha     = AlphaOf(uf),
                    unitFrame = true,
                    priorAlpha = rec and rec.alpha,
                    fadedByUs = (rec and rec.base == base) or nil,
                }
            end
        end
    end

    local fadedCount, pendingCount = 0, 0
    for _ in pairs(fadedNodes) do fadedCount = fadedCount + 1 end
    for _ in pairs(pendingRestores) do pendingCount = pendingCount + 1 end
    local moduleOn = true
    if type(ns.IsModuleEnabled) == "function" then
        moduleOn = ns:IsModuleEnabled("Nameplates") and true or false
    end

    local lockdown = false
    if type(InCombatLockdown) == "function" then
        local okL, v = pcall(InCombatLockdown)
        lockdown = (okL and v) and true or false
    end

    local report = {
        when           = stamp,
        plates         = plateCount,
        independentBases = independent,
        fadedNodes     = fadedCount,
        pendingRestores = pendingCount,
        moduleEnabled  = moduleOn,
        unreadableBases = unreadable,
        buffListHits   = buffListHits,
        buffListDeep   = buffListDeep,
        lockdown       = lockdown,
        truncated      = (#rows >= SIBLING_ROW_CAP) or nil,
        rows           = rows,
        note           = "只读：GetName 过 Text() 防机密串，alpha 走 AlphaOf（nil=读不出）。"
            .. "buffListHits>0 就是 BlizzardBasePlate 下确有同级光环容器，FadeBlizzardTree 的覆盖面判据。"
            .. "pendingRestores 只剩 SetAlpha 真被拒的欠账（读不出 alpha 不再算失败，见 RestoreNativeBase）。",
    }

    local saved = false
    if type(ns.DB) == "function" then
        local okDb, db = pcall(function() return ns:DB() end)
        if okDb and type(db) == "table" then
            local okSet = pcall(function() db.nameplateSiblings = report end)
            saved = okSet and true or false
        end
    end

    if plateCount == 0 then
        if independent > 0 then
            ns:Print(string.format(
                "姓名板 siblings：我们的牌 0 块 —— 改为独立清点暴雪牌 %d 块（模块=%s）。",
                independent, moduleOn and "开" or "关"))
        else
            ns:Print("姓名板 siblings：既没有我们的牌、也看不到暴雪牌（不在战斗中/附近没有红名）——空转，账本已写。")
        end
    end
    for i = 1, math.min(#rows, SIBLING_PRINT) do
        local r = rows[i]
        local tag = r.ours and "（我们自绘）" or (r.unitFrame and "（暴雪 UnitFrame）") or ""
        local prior = r.priorAlpha and string.format("（原 %.2f）", r.priorAlpha) or ""
        ns:Print(string.format("  #%d %-28s α=%-6s%s%s%s",
            i, r.name, (r.alpha and string.format("%.2f", r.alpha)) or "读不出",
            tag, r.fadedByUs and " [我们压过]" or "", prior))
    end
    if #rows > SIBLING_PRINT then
        ns:Print(string.format("  …另有 %d 行只在账本里。", #rows - SIBLING_PRINT))
    end
    ns:Print(string.format("判据：牌 %d 块 / 独立清点 %d 块 / 读不出 %d / buffList 直属 %d · 子树 %d —— %s",
        plateCount, independent, unreadable, buffListHits, buffListDeep,
        (buffListDeep > 0) and "确有光环容器（子树里有 BuffList），需确认压暗覆盖到它及子框"
            or "本趟子树里都没有 BuffListFrame（目标没光环，或客户端不建这个容器）"))
    local restore
    if moduleOn then
        restore = "模块开着：账面节点正被压暗，属正常"
    elseif fadedCount == 0 and pendingCount == 0 then
        restore = "还原完成：模块关闭后账本已清空"
    else
        restore = "还原未完成：仍有节点记在账上（等脱战或下一次补扫）"
    end
    ns:Print(string.format("账本：压下节点 %d 个 / 待还原 %d 块牌 / 模块=%s / 战斗中=%s —— %s",
        fadedCount, pendingCount, moduleOn and "开" or "关", lockdown and "是" or "否", restore))
    ns:Print(saved
        and "全量已存 MonetUIDB.nameplateSiblings —— 写入比 /reload 晚 1–2 分钟，别立刻读（登出后再读最稳）。"
        or "账本没打开，只有聊天框这几行。")
end

--- 实机探针（`/mui nameplates auras`）：只读清点每块牌子的引擎光环容器 —— 存在与否、
--- 绑到哪个单位、子框数、宽度。判别法（§8.143）：**子框 0 个 = 引擎从没分配过**（绑定写错 /
--- 容器没被纳入刷新），**宽度是 SECRET = 引擎真的排版过**。全部读数走 Query / Text 漏斗。
--- 引擎那三行 `SetTexture` 的可判读出口是 `GetTextureFilePath`（引擎在 `auraData.icon` 为 nil 时
--- 写 `QUESTION_MARK_ICON`，见 `Blizzard_AuraContainerUtil.lua` 的 `SetIconTextureForAura`）——
--- 但这条在**姓名板上两头都读不出内容**（见下），所以分档只对能读到路径的框体有意义。
---
--- **1.60 实测**：引擎写过的姓名板图标，`GetTextureFilePath` 在两种执行上下文都拿不到内容 ——
--- `try`/`run`（ForceTaint_Strong）里返回机密字符串，`/mui` 路径里直接读不到。
--- 同一批纹理读数相反 ⇒「机密」只代表"这条读数来自被污染的调用"，不是"引擎写了图标"的证据。
--- ⇒ 真/问号/空三档对姓名板不可达；图标有没有画出来只认 `显`、`子框`、`宽=机密` 和截图。
local function IconReport(container, limit)
    local kids = Query(ChildrenOf, container)
    if not kids then return "子框读不到" end
    local seen, shown, shownUnread = 0, 0, 0
    local real, question, blank, secret, forbidden = 0, 0, 0, 0, 0
    local samples = {}
    for i = 1, #kids do
        local button = kids[i]
        local icon = Marked(button, "auraIcon")
        if icon then
            seen = seen + 1
            local vis = Query(icon.IsShown, icon)
            if vis == nil or Secrets.IsSecret(vis) then
                shownUnread = shownUnread + 1
            elseif Secrets.Bool(vis, false) then
                shown = shown + 1
            end
            local path = Query(icon.GetTextureFilePath, icon)
            local tag
            if Secrets.IsSecret(path) then
                secret = secret + 1
                tag = "机密"
            elseif type(path) ~= "string" then
                forbidden = forbidden + 1
                tag = "读不到"
            elseif path == "" then
                blank = blank + 1
                tag = "空"
            elseif string.contains(string.upper(path), "QUESTIONMARK") then
                question = question + 1
                tag = "问号"
            else
                real = real + 1
                -- 只留文件名尾巴，整条路径太长会把聊天行挤断。
                tag = path:match("([^\\/]+)$") or path
            end
            if seen <= limit then samples[#samples + 1] = tag end
        end
    end
    if seen == 0 then return "无图标纹理", samples end
    return string.format("图标 %d（显 %d / 显?%d / 真 %d / 问号 %d / 空 %d / 机密 %d / 读不到 %d）",
        seen, shown, shownUnread, real, question, blank, secret, forbidden), samples
end

function M:ProbeAuras()
    local stamp
    if type(_G.date) == "function" then
        local okDate, s = pcall(_G.date, "%Y-%m-%d %H:%M:%S")
        if okDate then stamp = s end
    end

    local rows, total, bound, laidOut, missing = {}, 0, 0, 0, 0
    for unit, plate in pairs(plates) do
        total = total + 1
        local container = plate.auraContainer
        if not container then
            missing = missing + 1
            rows[#rows + 1] = { unit = Text(unit), container = false, kids = 0 }
        else
            bound = bound + 1
            local kids = Query(ChildrenOf, container)
            local kidCount = kids and #kids or -1
            local width = Query(container.GetWidth, container)
            local alpha = Query(container.GetAlpha, container)
            local shown = Query(container.IsShown, container)
            local secretWidth = Secrets.IsSecret(width)
            if secretWidth or (type(width) == "number" and width > 1) then laidOut = laidOut + 1 end
            local iconText, samples = IconReport(container, 6)
            rows[#rows + 1] = {
                unit = Text(unit), container = true, kids = kidCount,
                width = Text(width), secretWidth = secretWidth,
                alpha = Text(alpha), shown = Text(shown),
                plateShown = Text(Query(plate.IsShown, plate)),
                icons = iconText, iconSamples = samples,
            }
        end
    end

    local enabled = Setting("showAuras") ~= false
    local report = {
        when = stamp,
        showAuras = enabled,
        plates = total,
        withContainer = bound,
        withoutContainer = missing,
        engineLaidOut = laidOut,
        auraWarned = auraWarned or nil,
        auraStyleError = auraStyleErr or nil,
        rows = rows,
        note = "只读。子框 0 = 引擎没分配过；宽度=机密 或 >1 = 引擎已排版（§8.143 判别法）。" ..
               " 图标：显 = 图标纹理 IsShown（能读到就有意义）；真/问号/空 只在路径读得到时才可能命中；" ..
               "机密 = 读数来自被污染调用（ForceTaint_Strong），不是「引擎写了图标」的证据；" ..
               "读不到 = nil/forbidden/抛错。1.60/71037 上姓名板图标路径两头都读不出内容，别拿它判断有无图标。",
    }
    local saved = false
    if type(ns.DB) == "function" then
        local okDb, db = pcall(function() return ns:DB() end)
        if okDb and type(db) == "table" then
            saved = pcall(function() db.nameplateAuras = report end) and true or false
        end
    end

    ns:Print(string.format("姓名板光环：开关 %s · 牌 %d 块 · 有容器 %d / 无 %d · 引擎已排版 %d%s",
        enabled and "开" or "关", total, bound, missing, laidOut,
        auraWarned and " · 本会话建容器失败过" or ""))
    if auraStyleErr then
        ns:Print("  换肤抛错：" .. auraStyleErr)
    end
    for i = 1, math.min(#rows, 12) do
        local r = rows[i]
        if r.container then
            ns:Print(string.format("  #%d %-12s 子框=%-3s 宽=%-6s α=%-5s 容器显=%-5s 牌显=%s",
                i, r.unit, tostring(r.kids), r.width, r.alpha, r.shown, r.plateShown))
            ns:Print(string.format("     %s%s", tostring(r.icons),
                (r.iconSamples and #r.iconSamples > 0)
                    and ("  " .. table.concat(r.iconSamples, " ")) or ""))
        else
            ns:Print(string.format("  #%d %-12s （没有容器）", i, r.unit))
        end
    end
    if #rows > 12 then ns:Print(string.format("  …另有 %d 块只在账本里。", #rows - 12)) end
    if total == 0 then
        ns:Print("  当前没有牌 —— 走到怪边上（或战斗中）再跑一次，空转读数说明不了问题。")
    end
    ns:Print(saved and "全量已存 MonetUIDB.nameplateAuras（落盘比 /reload 晚 1–2 分钟）。"
        or "账本没打开，只有聊天框这几行。")
end

function M:HandleCommand(rest)
    local sub = string.lower(rest or "")

    -- `/mui nameplates probe cvar`（也收 `/mui nameplates cvar`，客户端里少敲两个词）
    if sub:find("^probe%s+cvar") or sub:find("^cvar") then
        self:ProbeCVars()
        return true
    end

    -- `/mui nameplates siblings`：只读清点 base 下的同级子框（真名 + alpha）→ 账本
    if sub:find("^siblings") or sub:find("^probe%s+siblings") then
        self:ProbeSiblings()
        return true
    end

    -- `/mui nameplates auras`：只读清点引擎光环容器（存在 / 绑定 / 子框数 / 宽度）
    if sub:find("^auras") or sub:find("^probe%s+auras") then
        self:ProbeAuras()
        return true
    end

    -- `/mui nameplates hitbox`：打印当前点击外框与敌方/友方 insets 实读值，核对点击范围是否按预期内缩。
    if sub:find("^hitbox") then
        local w, h, l, r, t, b, topY, bottomY = ComputeHitbox()
        ns:Print(string.format("姓名板点击范围：模式 %s · 外框 %.1f×%.1f · 内缩 L/R=%.1f T=%.1f B=%.1f · 命中纵向 [%+.1f, %+.1f]（相对牌中心）",
            tostring(Setting("hitboxMode") or "name"), w, h, l, r, t, b, bottomY, topY))
        ns:Print(string.format("  forcePlateSize=%s · friendlyClickThrough=%s · barOffsetY=%s",
            tostring(Setting("forcePlateSize")), tostring(Setting("friendlyClickThrough")),
            tostring(Setting("barOffsetY") or 0)))
        local enum = _G.Enum and _G.Enum.NamePlateType
        if enum then
            for label, tp in pairs({ ["敌方"] = enum.Enemy, ["友方"] = enum.Friendly }) do
                local got = HitInsets(tp)
                if got then
                    ns:Print(string.format("  实读 %s insets：L=%.1f R=%.1f T=%.1f B=%.1f", label, got[1], got[2], got[3], got[4]))
                end
            end
        end
        return true
    end

    if sub ~= "diagnose" and sub ~= "diag" and sub ~= "probe" then return false end

    -- 同一本账：确认 + 打印交给 `Skin:Verify`，`/mui skins diagnose` 才会一起带上这些名字。
    local _, missing = ns.Skin:Verify("nameplates", PROBED, "姓名板对象自检（本客户端实测）：")
    if missing > 0 then
        ns:Print(string.format("%d 个缺失：全部已按特性探测跳过，不会报错；"
            .. "`NamePlateDriverFrame` 缺失时点击区仍会在设置/区域变化时重设。", missing))
    end
    ns:Print("  另：|cffffd100/mui nameplates probe cvar|r 读托管 CVar 的可写性与写入判决账；|cffffd100/mui nameplates hitbox|r 看点击框实读。")
    return true
end

ns:Register("Nameplates", M)
