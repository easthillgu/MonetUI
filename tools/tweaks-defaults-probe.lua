-- tools/tweaks-defaults-probe.lua
-- 控制台优化的「默认只给一套，之后绝不强制写回」状态机闸门。
--
-- 契约（2026-12-31 作者拍板：把画面设置还给玩家）：
--   1) 全新存档（db.tweaks 尚不存在）首次 Initialize：铺一次默认开关 + 画面快照（gamma 1 / brightness 55 /
--      contrast 65 / ffxGlow 1），记 tweakDefaultsSeeded，快照 auto 一律 false；
--   2) 老存档 Initialize、模拟 PLAYER_ENTERING_WORLD：不写任何开关 CVar，也不写 gamma/brightness/contrast/ffxGlow，
--      即使对应开关还开着，只要玩家在游戏里改了值就原样保留；
--   3) 面板 / 命令拨某条开关（Apply(key) / set <key>）：只写或还原这一条，绝不顺手覆盖其它开关下的玩家自改值；
--   4) 快照只在显式 `defaults apply` 时写一次（apply 跳过所有开关管辖项）；`defaults on` 不再开启自动写回；
--   5) 脉冲去雾（volumeFogLevel）已删除：不挂每帧定时器、不订阅事件、status/fog 命令不抛；旧存档 tweakFog 账本
--      只在仍是抖动 0/1 值时一次性还原原值并清空；
--   6) 写失败（抛错 / 静默不写 / 复验 nil / 机密）保留原值账，解除失败后可重试。

local env = setmetatable({}, { __index = _G })
env._G = env

local CVARS = {}
local FLOAT6 = {}
local WRITE_MODE
local SECRET = {}
local SET_CALLS = 0
local function C(name, initial, default)
    CVARS[name] = { value = initial, initial = initial, default = default or initial }
end

C("gamma",                             "1", "1")
C("brightness",                        "50", "50")
C("contrast",                          "50", "50")
C("ResampleAlwaysSharpen",             "0", "0")
C("particleDensity",                   "100", "100")
C("particleMTDensity",                 "100", "100")
C("graphicsSpellDensity",              "2", "1")
C("raidGraphicsSpellDensity",          "0", "1")
C("volumefog",                         "1", "1")
C("volumeFogLevel",                    "4", "4")
C("ffxGlow",                           "1", "1")
C("ffxDeath",                          "1", "1")
C("weatherDensity",                    "3", "3")
C("RAIDweatherDensity",                "3", "3")
C("ResampleQuality",                   "1", "1")
C("RenderScale",                       "1", "1")
C("cameraDistanceMaxZoomFactor",       "1", "1")
C("WorldTextScale_v2",                 "1", "1")
C("outlineModeShowLootEffectWhenDisabled", "0", "0")

local FCT = {
    "floatingCombatTextCombatHealing_v2",
    "floatingCombatTextCombatHealingAbsorbTarget_v2",
    "floatingCombatTextCombatHealingAbsorbSelf_v2",
    "floatingCombatTextFriendlyHealers_v2",
    "floatingCombatTextEnergyGains_v2",
    "floatingCombatTextPeriodicEnergyGains_v2",
    "floatingCombatTextAuras_v2",
    "floatingCombatTextRepChanges_v2",
    "floatingCombatTextHonorGains_v2",
    "floatingCombatTextCombatState_v2",
    "floatingCombatTextComboPoints_v2",
    "floatingCombatTextPetMeleeDamage_v2",
    "floatingCombatTextPetSpellDamage_v2",
    "floatingCombatTextCombatLogPeriodicSpells_v2",
    "floatingCombatTextLowManaHealth_v2",
}
for i = 1, #FCT do C(FCT[i], "1", "1") end
C("floatingCombatTextCombatDamage_v2",      "1", "1")
C("floatingCombatTextDodgeParryMiss_v2",    "1", "1")
C("floatingCombatTextDamageReduction_v2",   "1", "1")

local function Reset()
    WRITE_MODE = nil
    SET_CALLS = 0
    for _, r in pairs(CVARS) do
        r.value = r.initial
    end
end

env.C_CVar = {
    GetCVar = function(n) local r = CVARS[n]; return r and r.value or nil end,
    GetCVarInfo = function(n)
        local r = CVARS[n]
        if not r then return nil end
        return r.value, r.default, nil, nil, nil, false, false, false
    end,
    SetCVar = function(n, v)
        local r = CVARS[n]
        if not r then return false end
        SET_CALLS = SET_CALLS + 1
        if WRITE_MODE == "throw" then error("blocked") end
        if WRITE_MODE == "ignore" then return end
        r.value = FLOAT6[n] and string.format("%.6f", tonumber(v) or 0) or tostring(v)
        if WRITE_MODE == "missing" then r.value = nil end
        if WRITE_MODE == "secret" then r.value = SECRET end
        return true
    end,
}
env.GetMinRenderScale = function() return 0.33 end
env.GetMaxRenderScale = function() return 1.0 end

local DB = {}
local EVENTS = {}
local SCHEDULER_CALLS = 0
local out = {}
local function MakeNS()
    local ns = {}
    ns.Secrets = { IsSecret = function(v) return v == SECRET end }
    ns.Compat = { ReadCVar = function(_, name)
        local r = CVARS[name]
        if not r then return nil, false end
        return r.value, true
    end }
    ns.Print = function(_, msg) out[#out + 1] = tostring(msg) end
    ns.DevPrint = function(_, msg) out[#out + 1] = tostring(msg) end
    ns.DB = function() return DB end
    ns.Register = function() end
    ns.GetModule = function() return nil end
    ns.IsModuleEnabled = function() return false end
    ns.EventBus = {
        Register = function(_, ev, fn) EVENTS[ev] = fn end,
        Fire = function() end,
    }
    ns.Scheduler = {
        EveryFrame = function() SCHEDULER_CALLS = SCHEDULER_CALLS + 1; return 1 end,
        Unregister = function() end,
    }
    return ns
end

local function Load()
    local ns = MakeNS()
    local chunk = assert(loadfile("Modules/Tools/Tweaks.lua", "t", env))
    chunk("MonetUI", ns)
    return assert(ns.Tweaks, "ns.Tweaks 未导出")
end

local fail = 0
local function check(name, cond, extra)
    if not cond then
        print("  ✗ " .. name .. (extra and ("  [" .. tostring(extra) .. "]") or ""))
        fail = fail + 1
    else
        print("  ✓ " .. name)
    end
end
local function Text() return table.concat(out, "\n") end

local function LiveSwitches()
    return {
        cameraZoom = true, combatText = true, questGlow = true,
        noDeathGray = true, sharpen = false, noWeather = true,
        fewParticles = false, noFog = false, damageTextOnly = true,
        spellDensity = true, raidSpellDensity = true,
    }
end

print("== 1) 新存档 Settings 种子与老存档增量补键 ==")
Reset()
DB = {}
local M1 = Load()
local s1 = M1:Settings()
local SEEDED = {
    "cameraZoom", "combatText", "questGlow", "noDeathGray", "sharpen",
    "noWeather", "fewParticles", "noFog", "damageTextOnly",
    "spellDensity", "raidSpellDensity",
}
local on, total = 0, 0
for _, key in ipairs(SEEDED) do
    if s1[key] then on = on + 1 end
end
for _ in pairs(s1) do total = total + 1 end
check("新存档 9 条默认开关打开", on == 9 and total == 9, on .. "/" .. total)
check("种子版本 4", DB.tweakSeed == 4, tostring(DB.tweakSeed))

DB = { tweaks = { sharpen = true, combatText = false } }
local M2 = Load()
local s2 = M2:Settings()
check("老存档不顶掉玩家拨过的键（combatText=false 保留）", s2.sharpen == true and s2.combatText == false)
check("老存档补新增默认键且不重复补（tweakSeed=4）", s2.spellDensity == true and DB.tweakSeed == 4)
s2.damageTextOnly = nil
check("玩家关掉的种子键不再自动补回", M2:Settings().damageTextOnly == nil)

print("== 2) 老存档 Initialize / 过图事件：零写入，玩家改的值不回写 ==")
Reset()
DB = { tweaks = LiveSwitches(), tweakSeed = 4 }
CVARS.gamma.value, CVARS.brightness.value, CVARS.contrast.value = "1.4", "42", "60"
CVARS.ffxGlow.value, CVARS.ffxDeath.value, CVARS.weatherDensity.value = "0", "1", "2"
CVARS.WorldTextScale_v2.value = "1.8"
SET_CALLS = 0
EVENTS = {}
local M3 = Load()
M3:Initialize()
check("老存档 Initialize 零 SetCVar 写入", SET_CALLS == 0, "calls=" .. SET_CALLS)
check("gamma/brightness/contrast/ffxGlow 全部保留玩家当前值",
    CVARS.gamma.value == "1.4" and CVARS.brightness.value == "42"
    and CVARS.contrast.value == "60" and CVARS.ffxGlow.value == "0")
check("开关开着的 weatherDensity / ffxDeath / WorldTextScale_v2 也不被强写",
    CVARS.weatherDensity.value == "2" and CVARS.ffxDeath.value == "1"
    and CVARS.WorldTextScale_v2.value == "1.8",
    CVARS.weatherDensity.value .. "/" .. CVARS.ffxDeath.value .. "/" .. CVARS.WorldTextScale_v2.value)
check("没有注册任何自动写 CVar 的事件回调（PLAYER_ENTERING_WORLD 等）",
    next(EVENTS) == nil, tostring(next(EVENTS)))
if EVENTS.PLAYER_ENTERING_WORLD then EVENTS.PLAYER_ENTERING_WORLD() end
check("即便触发过图事件也不写 CVar", SET_CALLS == 0, "calls=" .. SET_CALLS)

print("== 3) 全新存档首次初始化：只给一套默认，之后玩家接管 ==")
Reset()
DB = {}
SET_CALLS = 0
local MF = Load()
MF:Initialize()
check("全新存档首次 Initialize 写入默认快照 1/55/65 与 ffxGlow 1",
    CVARS.brightness.value == "55" and CVARS.contrast.value == "65"
    and CVARS.gamma.value == "1" and CVARS.ffxGlow.value == "1")
check("默认开开关联带 CVar 生效（法术密度 2、伤害数字 0.5、天气 0、粒子 60）",
    CVARS.graphicsSpellDensity.value == "2" and tonumber(CVARS.WorldTextScale_v2.value) == 0.5
    and CVARS.weatherDensity.value == "0" and CVARS.RAIDweatherDensity.value == "0"
    and CVARS.particleDensity.value == "60" and CVARS.particleMTDensity.value == "60")
check("默认关的开关不碰当前值（ffxDeath 保持 1、volumefog 保持 1）",
    CVARS.ffxDeath.value == "1" and CVARS.volumefog.value == "1")
check("damageTextOnly 整批写 0（缺名不拖累其余），保留项不动",
    CVARS.floatingCombatTextCombatHealing_v2.value == "0"
    and CVARS.floatingCombatTextLowManaHealth_v2.value == "0"
    and CVARS.floatingCombatTextCombatDamage_v2.value == "1")
check("记下首次播种标记且 auto=false", DB.tweakDefaultsSeeded == true and DB.tweakDefaults.auto == false)
local firstCalls = SET_CALLS

-- 玩家在游戏设置里改了伽马/亮度/锐化，随后 /reload（新建 chunk，同一 DB）。
CVARS.gamma.value = "1.0"
CVARS.brightness.value = "48"
CVARS.ResampleAlwaysSharpen.value = "0"   -- sharpen 默认开关仍是 true！
SET_CALLS = 0
local MF2 = Load()
MF2:Initialize()
check("玩家改过的值在 reload Initialize 后原样保留，且零写入",
    SET_CALLS == 0 and CVARS.gamma.value == "1.0" and CVARS.brightness.value == "48"
    and CVARS.ResampleAlwaysSharpen.value == "0",
    SET_CALLS .. "/" .. CVARS.gamma.value .. "/" .. CVARS.brightness.value)

print("== 4) 单条开关只动自己，不连带覆盖其它开关的玩家值 ==")
-- 上例 sharpen 开关开着但玩家把值改成了 0；现在玩家打开 noFog：
MF2:HandleCommand("set noFog 1")
check("set noFog 1 只写 volumefog=0，绝不碰玩家改过的 ResampleAlwaysSharpen=0",
    CVARS.volumefog.value == "0" and CVARS.ResampleAlwaysSharpen.value == "0",
    CVARS.volumefog.value .. "/" .. CVARS.ResampleAlwaysSharpen.value)
-- 玩家之后自己把 volumefog 改成 2（不再是我们写的 0），再关 noFog 不得抢回 1：
CVARS.volumefog.value = "2"
MF2:HandleCommand("set noFog 0")
check("关开关时若玩家已自改值（volumefog=2），不还原不覆盖、只清账",
    CVARS.volumefog.value == "2" and DB.tweakOrigin.volumefog == nil,
    tostring(CVARS.volumefog.value))

print("== 5) 快照：显式 apply 才写一次，defaults on / snapshot 不开启自动写回 ==")
out = {}
MF2:HandleCommand("defaults apply")
check("手动 defaults apply 写回快照值（brightness 48→55），不动开关接管项",
    CVARS.brightness.value == "55" and CVARS.weatherDensity.value == "0")
check("手动 apply 记录了套用归属 applied", DB.tweakDefaults.applied.brightness == "55")
MF2:HandleCommand("defaults on")
check("defaults on 不再开启自动写回（auto 仍 false）", DB.tweakDefaults.auto == false)

CVARS.brightness.value = "61"
CVARS.contrast.value = "62"
MF2:HandleCommand("snapshot")
check("snapshot 只采值不自动写回（当前 61/62 保留），并补齐 ResampleQuality",
    CVARS.brightness.value == "61" and CVARS.contrast.value == "62"
    and DB.tweakDefaults.vision.brightness == "61"
    and DB.tweakDefaults.vision.ResampleQuality == "1")
CVARS.brightness.value = "50"
MF2:HandleCommand("defaults apply")
check("重采后再 apply 写的是新快照 61，不是旧出厂 55", CVARS.brightness.value == "61")
CVARS.brightness.value = "45"
SET_CALLS = 0
local MF3 = Load()
MF3:Initialize()
check("手动套用过快照后，玩家再改成 45 并在下次登录依然不被写回",
    SET_CALLS == 0 and CVARS.brightness.value == "45")

print("== 6) 脉冲去雾已删除：无定时器、旧账一次性还原清理、fog 命令不碰 CVar ==")
Reset()
SCHEDULER_CALLS = 0
DB = { tweaks = { noFog = false }, tweakSeed = 4,
       tweakFog = { pulse = 2, origin = "7" } }
CVARS.volumeFogLevel.value = "0"   -- 停在上次脉冲抖到的 0 档
local MFG = Load()
MFG:Initialize()
check("旧脉冲账本只在值为 0/1 时一次性还原 origin=7 并删除 tweakFog",
    CVARS.volumeFogLevel.value == "7" and DB.tweakFog == nil,
    tostring(CVARS.volumeFogLevel.value) .. "/" .. tostring(DB.tweakFog))
check("没有任何每帧定时器（Scheduler.EveryFrame 零调用）", SCHEDULER_CALLS == 0, tostring(SCHEDULER_CALLS))
CVARS.volumeFogLevel.value = "5"   -- 玩家自己设的其它值
SET_CALLS = 0
out = {}
local okFog, errFog = pcall(MFG.HandleCommand, MFG, "fog 1")
check("旧命令 /mui tweaks fog 1 只提示已下线，零写入不抛",
    okFog and SET_CALLS == 0 and Text():find("已因性能开销下线", 1, true) ~= nil, errFog or Text())
out = {}
MFG:HandleCommand("status")
check("status 不抛且不再含清雾脉冲行/命令推广",
    Text():find("volumeFogLevel", 1, true) == nil and Text():find("/mui tweaks fog", 1, true) == nil)

print("== 7) 写失败保留原值，限制解除后可重试 ==")
local function ArmedWeather()
    Reset()
    CVARS.weatherDensity.value = "3"
    DB = { tweaks = { noWeather = true }, tweakSeed = 4, tweakOrigin = {} }
    local m = Load()
    m:Apply("noWeather")
    assert(CVARS.weatherDensity.value == "0" and DB.tweakOrigin.weatherDensity == "3")
    return m
end

local M12 = ArmedWeather()
WRITE_MODE = "throw"
M12:HandleCommand("set noWeather 0")
check("SetCVar 抛错保留原值账与目标值",
    DB.tweakOrigin.weatherDensity == "3" and CVARS.weatherDensity.value == "0")
out = {}
M12:HandleCommand("status")
check("status 多 CVar 行不抛（单 CVar 拒写账本行另验）", Text():find("noWeather", 1, true) ~= nil)
WRITE_MODE = nil
M12:HandleCommand("set noWeather 0")
check("失败解除后关开关重试还原成功并清账",
    CVARS.weatherDensity.value == "3" and DB.tweakOrigin.weatherDensity == nil)

local M12b = ArmedWeather()
WRITE_MODE = "missing"
M12b:Settings().noWeather = false
M12b:Apply("noWeather")
check("复验 nil 不算成功，Apply 保留原值账", DB.tweakOrigin.weatherDensity == "3")
WRITE_MODE = nil
CVARS.weatherDensity.value = "0"   -- 模拟限制解除后重新可读，值仍是插件目标值
M12b:Apply("noWeather")
check("复验恢复后 Apply 重试还原成功",
    CVARS.weatherDensity.value == "3" and DB.tweakOrigin.weatherDensity == nil)

FLOAT6.WorldTextScale_v2 = true
Reset()
DB = {}
local M10 = Load()
M10:Initialize()
check("0.5 被量化成 0.500000 时不误报「写了没生效」",
    tonumber(CVARS.WorldTextScale_v2.value) == 0.5 and Text():find("写了没生效", 1, true) == nil)
FLOAT6.WorldTextScale_v2 = nil

print("== 8) defaults / restore 命令不抛 ==")
out = {}
check("defaults 无参不抛", pcall(MF.HandleCommand, MF, "defaults") and Text():find("手动", 1, true) ~= nil)
out = {}
check("restore 不抛且说明 reload 不自动写回",
    pcall(MF.HandleCommand, MF, "restore") and Text():find("自动写回", 1, true) ~= nil)

print(fail == 0 and "\n全部通过" or ("\n失败 " .. fail .. " 项"))
os.exit(fail == 0 and 0 or 1)
