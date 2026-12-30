-- tools/tweaks-defaults-probe.lua
-- 「默认画面快照 + 登录自动对齐」的状态机闸门（2026-11-08）。
--
-- 为什么必须单独测：这套逻辑跨 /reload 才有意义，而且有两条容易写反的纪律 ——
--   ① 对齐必须在 Apply **之后**（否则开着的开关被顶掉，玩家拨开关没反应）；
--   ② 对齐必须**跳过所有开关管辖的条目**（旧快照可能记下 noWeather=0，关掉后不能再写回）；
--   ③ 对齐还必须在 stuck 检查**之后**，否则「开关关但值没还原」这个查灰屏的关键信号
--      会被快照自己抹掉。
-- 另外 Config.wtf 只是落盘值，出厂快照是 seed，实机重采由 /mui tweaks snapshot 负责。
--
-- 用桩件加载**真实** Modules/Tools/Tweaks.lua，多个 chunk 实例共享同一份「存档」模拟 reload。
-- 验证：
--   1) 新存档铺出厂开关组合；老存档只补 SEED_ADDITIONS 点名的**新增**键，玩家拨过的键一个不动
--   2) 出厂快照 seed 进 db.tweakDefaults，auto 默认开
--   3) Initialize 把非开关管辖的 CVar 拉回快照；开着的开关赢过快照
--   3b) 「战斗文字只留伤害」这一条写整批 CVar，含一个本客户端不存在的名字也不拖累其余
--   4) 零写入不刷屏
--   5) defaults off / on / apply（apply 无视 auto 强制对齐）
--   6) snapshot 实机重采：补齐未采样项、记开关状态、点名冲突、之后按新快照对齐
--   7) stuck 诊断不被对齐抹掉
--   8) 浮点 CVar 存成 "0.500000" 时不误报「写了没生效」（2026-11-13：新增的 0.5 目标值）
--   9) defaults / status / restore 命令不抛、提示齐全
--  10) noWeather 开→采样→关→还原→reload，旧快照不得把天气重新关掉
--  11) 写异常 / 静默无效 / 复验缺失或机密均保留原值，解除失败后可重试
--
-- 跑法：lua tools/tweaks-defaults-probe.lua    退出码 0 = 全绿
-- 依赖：lua 5.4（loadfile 三参 env）；无第三方库。

local env = setmetatable({}, { __index = _G })
env._G = env

local CVARS = {}
local FLOAT6 = {}   -- 名单里的 CVar 写入后存成 "0.500000" 形态（客户端差异，见 SetCVar 桩件）
local WRITE_MODE   -- nil=正常；throw=调用抛错；ignore=静默不写；missing=复验 nil；secret=复验机密
local SECRET = {}  -- 机密值哨兵（Lua 5.4 桩件无法制造客户端真机密值）
local function C(name, initial, default)
    CVARS[name] = { value = initial, initial = initial, default = default or initial }
end

-- value = 当前值，default = 客户端默认值，initial = 每个用例的起点
C("gamma",                             "1", "1")
C("brightness",                        "50", "50")
C("contrast",                          "50", "50")
C("ResampleAlwaysSharpen",             "0", "0")
C("particleDensity",                   "100", "100")
-- 2026-11-22：法术密度两档（团队/副本那条出厂实测是 0，要在探针里被开关写成 2）
C("graphicsSpellDensity",              "2", "1")
C("raidGraphicsSpellDensity",          "0", "1")
C("volumefog",                         "1", "1")
C("ffxGlow",                           "1", "1")
C("ffxDeath",                          "1", "1")
C("weatherDensity",                    "2", "3")
C("ResampleQuality",                   "1", "1")
C("RenderScale",                       "1", "1")
C("cameraDistanceMaxZoomFactor",       "1", "1")
C("WorldTextScale_v2",                 "1", "1")
C("outlineModeShowLootEffectWhenDisabled", "0", "0")

-- 浮动战斗文字一族（2026-11-13「只留伤害数字」管辖），出厂全 1。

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
-- 保留项：作者拍板"战斗信息仍要看得见谁在打我"，这三个一个字节都不许动。
C("floatingCombatTextCombatDamage_v2",      "1", "1")
C("floatingCombatTextDodgeParryMiss_v2",    "1", "1")
C("floatingCombatTextDamageReduction_v2",   "1", "1")

local function Reset()
    WRITE_MODE = nil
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
        if WRITE_MODE == "throw" then error("blocked") end
        if WRITE_MODE == "ignore" then return end
        -- FLOAT6：模拟把浮点 CVar 存成 "0.500000" 的客户端形态（本机 RenderScale 就是这样）。
        r.value = FLOAT6[n] and string.format("%.6f", tonumber(v) or 0) or tostring(v)
        if WRITE_MODE == "missing" then r.value = nil end
        if WRITE_MODE == "secret" then r.value = SECRET end
        return true
    end,
}
env.GetMinRenderScale = function() return 0.33 end
env.GetMaxRenderScale = function() return 1.0 end

-- 多个 chunk 实例共享同一份「存档」，模拟 /reload 前后同一份 SavedVariables
local DB = {}
local out = {}
local function MakeNS()
    local ns = {}
    ns.Secrets = { IsSecret = function(v) return v == SECRET end }
    -- Tweaks.lua 的读值已收口到 ns.Compat:ReadCVar（Utils/Compat.lua:316 本质是 pcall(C_CVar.GetCVar)）。
    ns.Compat = { ReadCVar = function(_, name)
        local r = CVARS[name]
        if not r then return nil, false end
        return r.value, true
    end }
    ns.Print = function(_, msg) out[#out + 1] = tostring(msg) end
    ns.DevPrint = function(_, msg) out[#out + 1] = tostring(msg) end   -- 同 Print，诊断文本也要被 Text() 捕获
    ns.DB = function() return DB end
    ns.Register = function() end
    ns.GetModule = function() return nil end
    ns.IsModuleEnabled = function() return false end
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

-- 模拟一份玩家自选的开关组合（不是出厂默认；lootRange 已移除：autoLootRange 在 Forever 1.60 不存在）。
-- damageTextOnly 是 2026-11-13 新加的默认开条目（版本 2），老存档由 SEED_ADDITIONS 补。
local function LiveSwitches()
    return {
        cameraZoom = true, combatText = true, questGlow = true,
        noDeathGray = true, sharpen = false, noWeather = true,
        fewParticles = false, noFog = false, damageTextOnly = true,
        spellDensity = true, raidSpellDensity = true,
    }
end

print("== 1) 新存档 seed，老存档只补新增键 ==")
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
check("新存档 8 条默认开关全部打开（11-22 加法术密度两档；12-20 起 noWeather/fewParticles/noFog 默认关）",
    on == 8, tostring(on) .. " 条开 / 11 个检查键")
check("新存档天气效果默认关闭（稀疏存储不写 false）", not s1.noWeather and DB.tweaks.noWeather == nil,
    tostring(s1.noWeather) .. "/" .. tostring(DB.tweaks.noWeather))
check("新存档没多写别的键", total == 8, tostring(total))
check("新存档记下种子版本", DB.tweakSeed == 4, tostring(DB.tweakSeed))

-- 老存档 = 本机制之前就在的那批。稀疏存里「键不存在」既可能是「关掉」也可能是「没见过」，
-- 所以只有 SEED_ADDITIONS 点过名的新键才允许补；玩家拨过的（combatText = false）绝不回滚。
DB = { tweaks = { sharpen = true, combatText = false } }
local M2 = Load()
local s2 = M2:Settings()
check("老存档不顶掉玩家拨过的键", s2.sharpen == true and s2.combatText == false,
    tostring(s2.sharpen) .. "/" .. tostring(s2.combatText))
check("老存档没见过的旧键不补（cameraZoom 仍是 nil）", s2.cameraZoom == nil, tostring(s2.cameraZoom))
check("老存档补上本版新增的 damageTextOnly", s2.damageTextOnly == true, tostring(s2.damageTextOnly))
check("老存档补上第 3 版新增的法术密度两档", s2.spellDensity == true and s2.raidSpellDensity == true,
    tostring(s2.spellDensity) .. "/" .. tostring(s2.raidSpellDensity))
check("老存档也记下种子版本", DB.tweakSeed == 4, tostring(DB.tweakSeed))

-- 种子标记已是最新时不许再补：否则玩家关掉它之后，每次登录都会被自己开回来。
s2.damageTextOnly = nil
local M2b = Load()
local s2b = M2b:Settings()
check("种子已最新时不再补（玩家关掉后不会自己开回来）", s2b.damageTextOnly == nil,
    tostring(s2b.damageTextOnly))

print("== 2) 出厂快照 seed + Initialize 自动对齐 ==")
Reset()
CVARS.brightness.value = "50"          -- 出厂 55
CVARS.contrast.value = "50"            -- 出厂 55（旧快照是 75，会把暗部压黑）
CVARS.ffxGlow.value = "1"              -- 出厂 0（旧），现 1
CVARS.gamma.value = "1.4"              -- 出厂 1.2（旧快照是 1）
-- 下面五个 CVar 由 TWEAKS 开关管，快照里**没有**它们的条目（2026-11-16 收口，代码审查 #2）。
-- LiveSwitches 里 fewParticles / noFog / sharpen 是**关**的 → 以前会被快照顶回 80/1/1，
-- 现在必须**原样保留玩家自己的值**；noWeather / noDeathGray 是开的 → 由开关写 0。
CVARS.particleDensity.value = "100"
CVARS.volumefog.value = "1"
CVARS.ResampleAlwaysSharpen.value = "1"
CVARS.ffxDeath.value = "1"
CVARS.weatherDensity.value = "3"
CVARS.ffxGlow.value = "0"   -- 快照目标 1（2026-12-20 前是 0，会把亮部溢光关掉），这里必须真的被写一次
DB = { tweaks = LiveSwitches() }
out = {}
local M3 = Load()
M3:Initialize()
check("brightness 拉回 55", CVARS.brightness.value == "55", CVARS.brightness.value)
check("contrast 拉回 55（不再压黑暗部）", CVARS.contrast.value == "55", CVARS.contrast.value)
check("ffxGlow 拉回 1", CVARS.ffxGlow.value == "1", CVARS.ffxGlow.value)
check("gamma 拉回 1.2", CVARS.gamma.value == "1.2", CVARS.gamma.value)
check("法术密度两档都拉到「所有」", CVARS.graphicsSpellDensity.value == "2"
    and CVARS.raidGraphicsSpellDensity.value == "2",
    CVARS.graphicsSpellDensity.value .. "/" .. CVARS.raidGraphicsSpellDensity.value)

-- 快照只裁决「插件不管」的 CVar：被开关管住的一律不进 vision，
-- 否则关掉开关的玩家会被快照写回 0（等于插件替他关），而且开关开时那些数永远不下发。
local store3 = DB.tweakDefaults and DB.tweakDefaults.vision
local stray = ""
if store3 then
    for _, k in ipairs({ "particleDensity", "volumefog", "weatherDensity", "ffxDeath",
                         "ResampleAlwaysSharpen" }) do
        if store3[k] ~= nil then stray = stray .. " " .. k .. "=" .. tostring(store3[k]) end
    end
else
    stray = " (vision 表不存在)"
end
check("快照里不再有被开关管住的 CVar", stray == "", stray)

check("fewParticles 关着 → particleDensity 保留玩家的 100（快照不再顶回 80）",
    CVARS.particleDensity.value == "100", CVARS.particleDensity.value)
check("noFog 关着 → volumefog 保留玩家的 1（快照不再顶回 1=无条件写）",
    CVARS.volumefog.value == "1", CVARS.volumefog.value)
check("sharpen 关着 → ResampleAlwaysSharpen 保留玩家的 1",
    CVARS.ResampleAlwaysSharpen.value == "1", CVARS.ResampleAlwaysSharpen.value)
check("weatherDensity 由 noWeather 写成 0，快照不抢", CVARS.weatherDensity.value == "0",
    CVARS.weatherDensity.value)
check("ffxDeath 由 noDeathGray 写成 0", CVARS.ffxDeath.value == "0", CVARS.ffxDeath.value)

-- 2026-11-13 作者拍板的两条默认：伤害数字 ×0.5、「只留伤害数字」关掉整族战斗文字。
-- 一条开关写多个 CVar 时最怕「只写了主 cvar」或「一个名字不认就整条放弃」，这两项专测那个。
check("WorldTextScale_v2 写成 0.5（伤害数字缩小一半）", CVARS.WorldTextScale_v2.value == "0.5",
    CVARS.WorldTextScale_v2.value)
local allOff, stillOn = true, ""
for i = 1, #FCT do
    if CVARS[FCT[i]].value ~= "0" then
        allOff = false
        stillOn = stillOn .. FCT[i] .. " "
    end
end
check("15 条战斗文字分类全部关掉（治疗 / 吸收 / 能量 / 光环 …）", allOff, stillOn)
check("本客户端不存在的名字（Reactives）不拖累其余 15 条",
    CVARS.floatingCombatTextCombatHealing_v2.value == "0"
    and CVARS.floatingCombatTextLowManaHealth_v2.value == "0")
check("保留项一个字节没动：伤害 / 闪避招架 / 减伤",
    CVARS.floatingCombatTextCombatDamage_v2.value == "1"
    and CVARS.floatingCombatTextDodgeParryMiss_v2.value == "1"
    and CVARS.floatingCombatTextDamageReduction_v2.value == "1",
    CVARS.floatingCombatTextCombatDamage_v2.value .. "/"
    .. CVARS.floatingCombatTextDodgeParryMiss_v2.value .. "/"
    .. CVARS.floatingCombatTextDamageReduction_v2.value)
check("ResampleQuality 未采样 → 跳过，保持 1", CVARS.ResampleQuality.value == "1",
    CVARS.ResampleQuality.value)
check("出厂快照 seed 进 db.tweakDefaults",
    DB.tweakDefaults and DB.tweakDefaults.vision.brightness == "55")
check("auto 默认开（作者拍板）", DB.tweakDefaults.auto == true)
check("对齐汇总打印了一次", Text():find("默认画面对齐", 1, true) ~= nil)
out = {}
M3:HandleCommand("status")
local scaleLine = Text():match("[^\n]*WorldTextScale_v2[^\n]*") or ""
check("status 打实时值，不是记账前读到的旧值（实机判例：显示 2 而实际 0.5）",
    scaleLine:find("当前 0.5", 1, true) ~= nil, scaleLine)

print("== 2b) 旧出厂快照 55/75/1 → 55/55/1.2 迁移 ==")
Reset()
CVARS.brightness.value = "55"
CVARS.contrast.value = "75"
CVARS.gamma.value = "1"
DB = { tweaks = LiveSwitches(), tweakDefaults = {
    vision = { brightness = "55", contrast = "75", gamma = "1", ffxGlow = "1" }, auto = true } }
local M3b = Load()
M3b:Initialize()
check("旧快照 contrast 75 迁到 55", DB.tweakDefaults.vision.contrast == "55",
    tostring(DB.tweakDefaults.vision.contrast))
check("旧快照 gamma 1 迁到 1.2", DB.tweakDefaults.vision.gamma == "1.2",
    tostring(DB.tweakDefaults.vision.gamma))
check("迁移后游戏内 contrast 写为 55", CVARS.contrast.value == "55", CVARS.contrast.value)
check("迁移后游戏内 gamma 写为 1.2", CVARS.gamma.value == "1.2", CVARS.gamma.value)

Reset()
CVARS.brightness.value = "55"
CVARS.contrast.value = "60"
CVARS.gamma.value = "1.1"
DB = { tweaks = LiveSwitches(), tweakDefaults = {
    vision = { brightness = "55", contrast = "60", gamma = "1.1", ffxGlow = "1" }, auto = true } }
local M3c = Load()
M3c:Initialize()
check("自定义快照 contrast 60 不被迁移", DB.tweakDefaults.vision.contrast == "60"
    and CVARS.contrast.value == "60", tostring(CVARS.contrast.value))
check("自定义快照 gamma 1.1 不被迁移", DB.tweakDefaults.vision.gamma == "1.1"
    and CVARS.gamma.value == "1.1", tostring(CVARS.gamma.value))

print("== 3) 零写入不刷屏 ==")
out = {}
local M4 = Load()
M4:Initialize()
check("第二次登录零写入，不打印对齐汇总",
    Text():find("默认画面对齐", 1, true) == nil, Text():gsub("\n", " / "))

print("== 4) defaults off / apply / on ==")
CVARS.brightness.value = "42"
out = {}
local M5 = Load()
M5:HandleCommand("defaults off")
check("defaults off → auto=false", DB.tweakDefaults.auto == false)
out = {}
local M6 = Load()
M6:Initialize()
check("auto 关时登录不写任何 CVar", CVARS.brightness.value == "42", CVARS.brightness.value)
check("auto 关时不打印对齐汇总", Text():find("默认画面对齐", 1, true) == nil)
out = {}
M6:HandleCommand("defaults apply")
check("defaults apply 无视 auto 强制写回 55", CVARS.brightness.value == "55", CVARS.brightness.value)
check("apply 命令自己给了结果", Text():find("已按默认画面对齐", 1, true) ~= nil)
M6:HandleCommand("defaults on")
check("defaults on → auto=true", DB.tweakDefaults.auto == true)

print("== 5) snapshot 实机重采 ==")
CVARS.brightness.value = "60"
CVARS.contrast.value = "80"
CVARS.ffxGlow.value = "1"
CVARS.particleDensity.value = "90"
out = {}
local M7 = Load()
M7:HandleCommand("snapshot")
check("snapshot 把新的 brightness 记进快照", DB.tweakDefaults.vision.brightness == "60",
    tostring(DB.tweakDefaults.vision.brightness))
check("snapshot 补齐了出厂没采样的 ResampleQuality",
    DB.tweakDefaults.vision.ResampleQuality == "1", tostring(DB.tweakDefaults.vision.ResampleQuality))
check("snapshot 逐条打印「更新」", Text():find("更新", 1, true) ~= nil)
check("snapshot 记下当时的开关状态", DB.tweakDefaults.switches.noWeather == true)
check("snapshot 点名开关接管项不参与对齐",
    Text():find("快照值都不参与对齐", 1, true) ~= nil, Text():gsub("\n", " / "))
check("snapshot 不擅自改 auto（尊重 defaults off）", DB.tweakDefaults.auto == true)

CVARS.brightness.value = "50"
CVARS.particleDensity.value = "40"
out = {}
local M8 = Load()
M8:Initialize()
check("之后按新快照写回 60，不是出厂 55", CVARS.brightness.value == "60", CVARS.brightness.value)
check("新快照里的 particleDensity 90 不生效（fewParticles 关着也由开关独立管辖）",
    CVARS.particleDensity.value == "40", CVARS.particleDensity.value)

print("== 6) stuck 诊断不被对齐抹掉 ==")
Reset()
CVARS.volumefog.value = "0"   -- == noFog 的目标值，开关关、无账 → 该报「值没还原」
DB = { tweaks = { noFog = false }, tweakSeed = 4, tweakOrigin = {},
       tweakDefaults = { vision = {}, auto = false } }
out = {}
local M9 = Load()
M9:Initialize()
check("仍报「开关关但值还留在打开时的状态」",
    Text():find("还留在打开时的状态", 1, true) ~= nil, Text():gsub("\n", " / "))

print("== 7) defaults / status 命令不抛、提示齐全 ==")
out = {}
local okD, errD = pcall(M9.HandleCommand, M9, "defaults")
check("defaults 不抛", okD, errD)
check("defaults 标出未采样项", Text():find("未采样", 1, true) ~= nil)
check("defaults 给了 on|off 用法", Text():find("defaults on|off", 1, true) ~= nil)
out = {}
local okS, errS = pcall(M9.HandleCommand, M9, "status")
check("status 不抛", okS, errS)
check("status 提示了 snapshot", Text():find("/mui tweaks snapshot", 1, true) ~= nil)
check("status 点名了本客户端没有的名字条数", Text():find("条本客户端没有", 1, true) ~= nil,
    Text():gsub("\n", " / "))
check("status 把多 CVar 条目合成一行（不铺 16 行）",
    Text():find("damageTextOnly", 1, true) ~= nil and Text():find("条 CVar", 1, true) ~= nil)

print("== 8) 浮点 CVar 存成 0.500000 也不误报「写了没生效」==")
Reset()
FLOAT6.WorldTextScale_v2 = true
CVARS.WorldTextScale_v2.value = "1.000000"
DB = { tweaks = LiveSwitches() }
out = {}
local M10 = Load()
M10:Initialize()
check("0.5 写进去了（按数字比，不是逐字节比）",
    tonumber(CVARS.WorldTextScale_v2.value) == 0.5, CVARS.WorldTextScale_v2.value)
check("没有误报「写了没生效」", Text():find("写了没生效", 1, true) == nil,
    Text():gsub("\n", " / "))
out = {}
M10:HandleCommand("status")
check("再看账本仍以数字形态展示", Text():find("damageTextOnly", 1, true) ~= nil)
FLOAT6.WorldTextScale_v2 = nil

print("== 9) restore 命令不抛、提示齐全 ==")
out = {}
local okR, errR = pcall(M9.HandleCommand, M9, "restore")
check("restore 不抛（多了自动对齐提示）", okR, errR)
check("restore 提醒 reload 会被快照写回", Text():find("defaults off", 1, true) ~= nil)

print("== 10) noWeather 开→采样→关→还原→reload 保持关 ==")
Reset()
CVARS.weatherDensity.value = "3"
DB = { tweaks = { noWeather = true }, tweakSeed = 3, tweakOrigin = {},
       tweakDefaults = { vision = {}, auto = true } }
local M11 = Load()
M11:Initialize()
check("开关打开后 weatherDensity=0，并记住原值 3",
    CVARS.weatherDensity.value == "0" and DB.tweakOrigin.weatherDensity == "3",
    tostring(CVARS.weatherDensity.value) .. "/" .. tostring(DB.tweakOrigin.weatherDensity))
M11:HandleCommand("snapshot")
check("旧快照采到开关值 weatherDensity=0（模拟已存在的脏快照）",
    DB.tweakDefaults.vision.weatherDensity == "0", tostring(DB.tweakDefaults.vision.weatherDensity))
M11:HandleCommand("set noWeather 0")
check("关闭开关恢复原值 3 并清账", CVARS.weatherDensity.value == "3"
    and DB.tweakOrigin.weatherDensity == nil, tostring(CVARS.weatherDensity.value))
local M11Reload = Load()
M11Reload:Initialize()
check("reload 后旧快照不再把天气写回 0", CVARS.weatherDensity.value == "3",
    CVARS.weatherDensity.value)
local forcedWrites, forcedSkips = M11Reload:AlignVision(true, true)
check("强制 apply 也跳过全部开关管辖项", forcedWrites == 0 and forcedSkips == 8
    and CVARS.weatherDensity.value == "3",
    forcedWrites .. "/" .. forcedSkips .. "/" .. tostring(CVARS.weatherDensity.value))

print("== 11) 写失败保留原值，限制解除后重试 ==")
local function ArmedWeather()
    Reset()
    CVARS.weatherDensity.value = "3"
    DB = { tweaks = { noWeather = true }, tweakSeed = 3, tweakOrigin = {},
           tweakDefaults = { vision = {}, auto = true } }
    local m = Load()
    m:Initialize()
    assert(CVARS.weatherDensity.value == "0" and DB.tweakOrigin.weatherDensity == "3")
    return m
end

local M12 = ArmedWeather()
WRITE_MODE = "throw"
M12:HandleCommand("set noWeather 0")
check("SetCVar 抛错不算成功，RestoreOne / Apply 均保留原值",
    DB.tweakOrigin.weatherDensity == "3" and CVARS.weatherDensity.value == "0",
    tostring(DB.tweakOrigin.weatherDensity) .. "/" .. tostring(CVARS.weatherDensity.value))
out = {}
M12:HandleCommand("status")
check("抛错落在账本里，不当成已写", Text():find("写入被拒", 1, true) ~= nil,
    Text():gsub("\n", " / "))
M12:Settings().noWeather = true
M12:Apply()
check("失败后重新打开也不会把插件目标值误存成原值", DB.tweakOrigin.weatherDensity == "3",
    tostring(DB.tweakOrigin.weatherDensity))
M12:Settings().noWeather = false
WRITE_MODE = nil
M12:Apply()
check("限制解除后 Apply 重试还原成功并清账",
    CVARS.weatherDensity.value == "3" and DB.tweakOrigin.weatherDensity == nil,
    tostring(CVARS.weatherDensity.value))

M12:Settings().noWeather = true
M12:Apply()
WRITE_MODE = "ignore"
M12:HandleCommand("set noWeather 0")
check("SetCVar 静默不写、复验仍是目标值时保留原值",
    DB.tweakOrigin.weatherDensity == "3" and CVARS.weatherDensity.value == "0",
    tostring(DB.tweakOrigin.weatherDensity) .. "/" .. tostring(CVARS.weatherDensity.value))
WRITE_MODE = nil
M12:Apply()
check("静默失败解除后重试成功", CVARS.weatherDensity.value == "3"
    and DB.tweakOrigin.weatherDensity == nil, tostring(CVARS.weatherDensity.value))

M12:Settings().noWeather = true
M12:Apply()
M12:Settings().noWeather = false
WRITE_MODE = "missing"
M12:Apply()
check("写后复验 nil 不算成功，Apply 不清账", DB.tweakOrigin.weatherDensity == "3",
    tostring(DB.tweakOrigin.weatherDensity))
WRITE_MODE = nil
CVARS.weatherDensity.value = "0"  -- 模拟限制解除后重新可读，值仍是插件目标值
M12:Apply()
check("复验恢复可读后重试成功", CVARS.weatherDensity.value == "3"
    and DB.tweakOrigin.weatherDensity == nil, tostring(CVARS.weatherDensity.value))

M12:Settings().noWeather = true
M12:Apply()
WRITE_MODE = "secret"
M12:HandleCommand("set noWeather 0")
check("写后复验机密不算成功，且不对机密值比较", DB.tweakOrigin.weatherDensity == "3",
    tostring(DB.tweakOrigin.weatherDensity))
WRITE_MODE = nil
CVARS.weatherDensity.value = "0"  -- 模拟限制解除后机密标记消失
M12:Apply()
check("机密复验解除后重试成功", CVARS.weatherDensity.value == "3"
    and DB.tweakOrigin.weatherDensity == nil, tostring(CVARS.weatherDensity.value))

M12:Settings().noWeather = true
M12:Apply()
WRITE_MODE = "ignore"
local failedDefaultWrites = M12:RestoreToDefault()
check("RestoreToDefault 写失败不计成功且保留原值",
    DB.tweakOrigin.weatherDensity == "3" and CVARS.weatherDensity.value == "0",
    tostring(DB.tweakOrigin.weatherDensity) .. "/" .. tostring(CVARS.weatherDensity.value))
WRITE_MODE = nil
local restoredDefaultWrites = M12:RestoreToDefault()
check("RestoreToDefault 重试成功后才清账", DB.tweakOrigin.weatherDensity == nil
    and CVARS.weatherDensity.value == "3" and restoredDefaultWrites > failedDefaultWrites,
    restoredDefaultWrites .. "/" .. failedDefaultWrites)

Reset()
CVARS.weatherDensity.value = SECRET
DB = { tweaks = { noWeather = true }, tweakSeed = 3, tweakOrigin = {},
       tweakDefaults = { vision = {}, auto = true } }
local M13 = Load()
M13:Initialize()
check("开关初次采样不把机密值写进原值账", DB.tweakOrigin.weatherDensity == nil
    and CVARS.weatherDensity.value == "0", tostring(DB.tweakOrigin.weatherDensity))

print(fail == 0 and "\n全部通过" or ("\n失败 " .. fail .. " 项"))
os.exit(fail == 0 and 0 or 1)


