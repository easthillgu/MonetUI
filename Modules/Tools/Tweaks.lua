-- Modules/Tools/Tweaks.lua
-- 控制台优化：把流传的一批 `/console` 设置做成逐条开关（CVar + 目标值），关掉还原玩家原值。
-- 画面设置归玩家所有：默认只在全新存档首次初始化时铺一套（或玩家显式点按钮 / 敲命令套用）；
-- 登录、/reload、过图读条一律不再自动写回。拨某条开关只写/还原这一条开关的 CVar。
-- 写 CVar 走安全姿势（C_CVar.GetCVarInfo 先判 secure/readonly/locked，先读后写、写完复验，失败逐条记账）。

local ADDON_NAME, ns = ...

local Secrets = ns.Secrets

local M = { name = "Tweaks" }
ns.Tweaks = M

-- key = 存进 db.tweaks 的开关名；cvar = 控制台变量；value = 打开时写入的目标值（字符串，与 CVar 存储形态一致）；
-- label = 面板 / 探针上给玩家看的一句话；extra = 同一目标值下**一起**写的一批 CVar 名字（浮动战斗文字是一族
-- 二十来个布尔，做成一条开关写整批 —— 写 16 行各自带 value 会改一处漏五处，面板上也没人分得清谁跟谁一伙）。
local TWEAKS = {
    { key = "cameraZoom",  cvar = "cameraDistanceMaxZoomFactor",           value = "4", label = "拉远视距（镜头能拉得更高更远）" },
    -- 0.5 = 客户端允许的最小值（EllesmereUI 的同一条滑杆 min 0.5 / max 2.5，本客户端实测口径）。
    { key = "combatText",  cvar = "WorldTextScale_v2",                     value = "0.5", label = "伤害数字 ×0.5（关掉恢复你原来的大小）" },
    -- 「只留伤害数字」：关掉治疗 / 治疗吸收 / 友方治疗者名字 / 能量 / 周期能量 / 光环 / 声望 / 荣誉 / 进出战斗 / 连击点 /
    -- 宠物伤害 / 周期性法术 / 反应类 / 低蓝低血提示；**保留** 伤害、闪避招架未命中、减伤（名单取自 12.x Blizzard_CombatText）。
    { key = "damageTextOnly", cvar = "floatingCombatTextCombatHealing_v2", value = "0",
      label = "战斗文字只留伤害（关治疗/能量/光环等）",
      extra = {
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
          "floatingCombatTextReactives_v2",
          "floatingCombatTextLowManaHealth_v2",
      } },
    { key = "questGlow",   cvar = "outlineModeShowLootEffectWhenDisabled", value = "1", label = "任务物品发光（关掉高亮也发光）" },
    { key = "noDeathGray", cvar = "ffxDeath",                              value = "0", label = "复活不灰屏（死亡后屏幕不变灰）" },
    -- 实测：RenderScale = 1（1:1 像素映射）时这条**完全无效** —— ResampleAlwaysSharpen 只在发生重采样
    -- （渲染比例 < 100%）时才起作用；留着是因为它仍对「渲染比例拉低」的配置有用，标签必须说实话。
    { key = "sharpen",     cvar = "ResampleAlwaysSharpen",                 value = "1", label = "画面锐化（仅渲染比例 <100% 时有效）" },
    { key = "noWeather",   cvar = "weatherDensity",                        value = "0", label = "关闭雨雪天气（画面干净、帧数更稳）",
      -- 团队/副本那条是分开的 CVar（机制抄自 Fogger 的 WEATHER 表，只取名字不取代码）：
      -- 只写 weatherDensity 时，副本里照样下雪 —— 两条一起管才叫"关天气"。
      extra = { "RAIDweatherDensity" } },
    -- 实机判例（2026-12-20 · 1.60.1 / 71542）：`particleDensity=0` 不是"粒子少一点"而是**全灭** ——
    -- 火雨 / 毒圈 / 暴风雪这类地面范围法术特效整片消失，玩家只看到"放了技能地上什么都没有"，
    -- 而 projectedTextures=1、法术密度=2 都还是正常值，按旧的排查顺序永远怀疑不到它。
    -- 目标值定为 60：粒子量降下来（仍省 GPU），地面范围效果保留；`particleMTDensity` 一起管，
    -- 本机实测这两条会被同一批"优化脚本"同时写成 0，只改一条等于没修。
    { key = "fewParticles",cvar = "particleDensity",                       value = "60", label = "降低法术粒子（60，地面范围效果保留）",
      extra = { "particleMTDensity" } },
    -- 实机：`raidGraphicsSpellDensity=0` 让团队 / 副本里的地面法术效果全部消失；两条都要由开关接管，
    -- 免得快照 / 游戏内设置互相顶。0 = 只显示重要法术、1 = 减少、2 = 所有（Graphics.lua 的 GetSpellDensityOptions）。
    { key = "spellDensity",     cvar = "graphicsSpellDensity",     value = "2", label = "法术密度：所有（普通场景，含地面效果）" },
    { key = "raidSpellDensity", cvar = "raidGraphicsSpellDensity", value = "2", label = "法术密度：所有（团队/副本，含地面效果）" },
    { key = "noFog",       cvar = "volumefog",                             value = "0", label = "去体积雾（远景不蒙灰）" },
}

-- 把作者在本机点过 EllesmereUI「优化系统设置」后的实机值收成一套可选预设：只做机制借鉴（CVar 名是客户端事实），
-- 默认不自动套用，玩家显式命令才写；与 TWEAKS 开关互不接管，带自己的一次性备份 / 还原。
local PERF_PRESET = {
    { "graphicsShadowQuality",      "1" },
    { "graphicsLiquidDetail",       "0" },
    { "graphicsParticleDensity",    "4" },
    { "graphicsSSAO",              "0" },
    { "graphicsDepthEffects",       "0" },
    { "graphicsComputeEffects",     "0" },
    { "graphicsOutlineMode",        "0" },
    { "graphicsTextureResolution",  "2" },
    { "graphicsSpellDensity",       "2" },
    { "graphicsProjectedTextures",  "1" },
    { "graphicsViewDistance",       "0" },
    { "graphicsEnvironmentDetail",  "0" },
    { "graphicsGroundClutter",      "0" },
    { "RAIDsettingsEnabled",        "0" },
    { "ResampleAlwaysSharpen",      "1" },
    { "Sound_EnableReverb",         "0" },
    -- 不再写 contrast：它属于显示器观感（2026-12-30：75 会把暗部压黑），不是性能档该管的事。
}

local function TweakByKey(key)
    for i = 1, #TWEAKS do
        if TWEAKS[i].key == key then return TWEAKS[i] end
    end
    return nil
end

--- 一条开关管辖的全部 CVar：[{ cvar = 名字, value = 目标值 }, ...]（主 cvar 永远排第一，调用点不用分情况）。
--- 返回值只读，别往外写（每条 Apply 都现造，成本就是几个小表，登录 / 拨开关时才跑）。
local function Targets(t)
    local list = { { cvar = t.cvar, value = t.value } }
    local extra = t.extra
    if extra then
        for i = 1, #extra do
            list[#list + 1] = { cvar = extra[i], value = t.value }
        end
    end
    return list
end

-- 出厂默认「画面快照」：值来自本机 Config.wtf 的实盘读数，不是猜的、也不是客户端默认值。
-- ⚠ Config.wtf 是落盘值，可能比游戏内当前值旧 → 这只是 seed，进游戏敲 /mui tweaks snapshot 用实机值覆盖。
-- 快照只裁决「插件不管」的 CVar；**被 TWEAKS 开关管住的一律不进这张表** —— 否则两套默认各说各话，
-- 玩家关掉开关时又会被快照写回 0（等于插件替他关）。没证据的条目（ResampleQuality）留空，不瞎填一个数。
-- 2027-01-01：按本机当前 Config.wtf 实盘读数刷新 —— Gamma 1 / Brightness 55 / Contrast 65；
-- ffxGlow 未落盘（客户端默认 1）。旧的 12-30 手调签名（1.2 / 55 / 55）由 VisionStore 迁移。
local FACTORY_VISION = {
    gamma                 = "1",
    brightness            = "55",
    contrast              = "65",
    -- 原快照写 0 会让亮部不再溢光、整屏发闷发灰；回到客户端默认 1。
    ffxGlow               = "1",
}

-- 出厂默认开关组合（9 条默认开）：只用于**新存档**，老存档按 SEED_ADDITIONS 只补新增的键。
-- 改这里的默认值不影响已在用的存档（SEED_VERSION 不因默认值变了而上调，否则会把玩家亲手关掉的开关重开）。
-- 2027-01-01 按当前存档回读：fewParticles / noWeather 开，noDeathGray / noFog 关，其余 7 条开。
-- 稀疏存：关着的键不写，IsOn 判 nil 就是关；注：lootRange（autoLootRange）已移除，该 CVar 在 1.60 不存在。
local DEFAULT_SWITCHES = {
    cameraZoom = true, combatText = true, questGlow = true,
    noDeathGray = false, sharpen = true,
    damageTextOnly = true,
    spellDensity = true, raidSpellDensity = true,
    fewParticles = true, noWeather = true,
    noFog = false,
}

-- 出厂默认的「增量」版本号。新存档铺一遍 DEFAULT_SWITCHES 就记成当前版本，老存档只补 SEED_ADDITIONS[版本]。
-- 为什么需要这层：db.tweaks 是稀疏存的 —— 键不存在既可能「从没见过」也可能是「玩家自己关掉了」，
-- 两者不能靠 `== nil` 区分，所以**新增的默认开条目必须逐版本点名**，其余一个都不碰。
local SEED_VERSION = 4

local SEED_ADDITIONS = {
    -- 版本 2：浮动战斗文字只留伤害数字。配合 combatText 的目标值 2 → 0.5。
    [2] = { "damageTextOnly" },
    -- 版本 3：法术密度两档都拉到「所有」（团队 / 副本那条实机是 0）。
    [3] = { "spellDensity", "raidSpellDensity" },
    -- 版本 4：三条"灭掉环境"的开关不再默认开；迁移在 MigrateClarityDefaults 里做。
}

-- 每个 CVar 一行账，`/mui tweaks status` 读的就是它。
local cvarLedger = {}
local cvarWarned = {}

local function Text(value)
    -- 从游戏拿来的值要进字符串之前再过一次机密判断：`type()` 判不出来（AGENTS 字符串条）。
    if Secrets.IsSecret(value) then return "机密" end
    if value == nil then return "-" end
    return tostring(value)
end

local function CVarRecord(cvar)
    local rec = cvarLedger[cvar]
    if not rec then
        rec = {}
        cvarLedger[cvar] = rec
    end
    return rec
end

local function ReadCVar(cvar)
    return (ns.Compat:ReadCVar(cvar))
end

--- @return table|nil { value, default, locked, secure, readonly }；nil = 客户端没答
local function CVarInfo(cvar)
    if not (_G.C_CVar and type(_G.C_CVar.GetCVarInfo) == "function") then return nil end
    local ok, value, default, _, _, locked, secure, readonly = pcall(_G.C_CVar.GetCVarInfo, cvar)
    if not ok then return nil end
    return { value = value, default = default, locked = locked,
             secure = secure, readonly = readonly }
end

--- 两个 CVar 值算不算同一个：两边都能当数字看就按数字比（客户端把 default 给成 number 是 `0.5`、给成
--- string 是 `"0.500000"`，逐字节比会假报偏离）。写后复验也走它（`WorldTextScale_v2` 同理）。
local function SameValue(a, b)
    if a == nil or b == nil then return false end
    local na, nb = tonumber(tostring(a)), tonumber(tostring(b))
    if na ~= nil and nb ~= nil then return na == nb end
    return tostring(a) == tostring(b)
end

-- 原值账：`origin[cvar]` = 第一次动这个 CVar 之前玩家的原值（关回去时用）。
-- **必须跨 `/reload` 活着**：只存运行期局部表的话，reload 后重新采样读到的是我们上个会话写进去的值，
-- 于是关掉开关等于把自己写的值再写一遍（"灰蒙蒙关不掉"就是这么来的）。落库到 `db.tweakOrigin`。
local function OriginStore()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.tweakOrigin) ~= "table" then db.tweakOrigin = {} end
    return db.tweakOrigin
end

--- 没记过原值时的兜底：客户端默认值。只在显式 `/mui tweaks restore` 时用，不在 Apply 里自动套（会误伤）。
local function DefaultOf(cvar)
    local info = CVarInfo(cvar)
    if info and not Secrets.IsSecret(info.default) and info.default ~= nil then
        local d = tostring(info.default)
        if d ~= "" then return d end
    end
    return nil
end

--- 同一个 CVar 只印一条（失败一次性警告，不刷屏）；细账在 status 里随时能重看。
local function CVarFlag(cvar, note)
    local rec = CVarRecord(cvar)
    rec.note = note
    if not cvarWarned[cvar] then
        cvarWarned[cvar] = true
        ns:DevPrint(("|cffffa940控制台优化空转|r：%s —— %s（期望 %s）")
            :format(cvar, note, Text(rec.want)))
    end
end

--- @return boolean 写进去了 / 本来就是那个值
local function WriteCVar(cvar, value)
    if value == nil then return false end
    local want = tostring(value)
    local info = CVarInfo(cvar)
    local cur
    if info and info.value ~= nil then cur = info.value else cur = ReadCVar(cvar) end
    local rec = CVarRecord(cvar)
    rec.want, rec.got = want, cur

    -- 两个 getter 都答 nil ⇒ 本客户端没这个 CVar（名字错 / 不存在）。不拦的话会一路走到 SetCVar（不报错）
    -- + 复验读回 nil（旧判据放过）⇒ 假记"已写"（判例：autoLootRange 在 Forever 不存在）。
    if not Secrets.IsSecret(cur) and cur == nil and (not info or info.value == nil) then
        CVarFlag(cvar, "本客户端没有这个 CVar（名字不存在）")
        return false
    end

    -- 先读后写：常态下值没变就不该落一笔。机密值不能比较，但仍可尝试写入后复验。
    if not Secrets.IsSecret(cur) and type(cur) == "string" and SameValue(cur, want) then
        rec.note = "已是"
        return true
    end

    if info and (info.secure or info.readonly or info.locked) then
        CVarFlag(cvar, info.secure and "客户端拒写（isSecure，插件无权改）"
                       or info.readonly and "只读（isReadOnly）"
                       or "玩家已锁定（isLockedFromUser）")
        return false
    end

    local setter = _G.C_CVar and _G.C_CVar.SetCVar or _G.SetCVar
    if type(setter) ~= "function" then return false end
    local ok, err = pcall(setter, cvar, want)
    if not ok then
        CVarFlag(cvar, "写入被拒：" .. Text(err))
        return false
    end

    -- 不报错不等于写进去了：secure / read-only 可能"静默收下、值不动"，复验一次；复验值机密时按失败保留原值账。
    local after = ReadCVar(cvar)
    if Secrets.IsSecret(after) then
        CVarFlag(cvar, "写了复验是机密值（无法确认）")
        return false
    end
    if after == nil then
        CVarFlag(cvar, "写了复验读不到（值没落地）")
        return false
    end
    if not SameValue(after, want) then
        CVarFlag(cvar, "写了没生效（复验仍是 " .. Text(after) .. "）")
        return false
    end
    rec.note = "已写"
    return true
end

--- 图形预设的写入：优先走客户端的 SetGfxCVar（它会让渲染器真正重算），没有时才退到 C_CVar。
local function SetGfxCVar(cvar, value)
    local setter = _G.SetGfxCVar
    if type(setter) == "function" then
        local ok = pcall(setter, cvar, value)
        if not ok then return false end
    else
        C_CVar.SetCVar(cvar, value)
    end
    local after = ReadCVar(cvar)
    return after ~= nil and not Secrets.IsSecret(after) and SameValue(after, value)
end

local function PresetOrigin()
    local db = ns:DB()
    if type(db) ~= "table" then return nil end
    if type(db.tweakPresetOrigin) ~= "table" then db.tweakPresetOrigin = {} end
    return db.tweakPresetOrigin
end

function M:ApplyPerfPreset()
    if InCombatLockdown then
        local ok, fighting = pcall(InCombatLockdown)
        if ok and fighting then
            ns:Print("控制台优化预设：战斗中不写图形 CVar，请脱战后再试。")
            return false
        end
    end
    local origin = PresetOrigin()
    if not origin then return false end
    local wrote, skipped = 0, 0
    for i = 1, #PERF_PRESET do
        local cvar, want = PERF_PRESET[i][1], PERF_PRESET[i][2]
        if origin[cvar] == nil then
            local cur = ReadCVar(cvar)
            if cur ~= nil and not Secrets.IsSecret(cur) then origin[cvar] = cur end
        end
        local cur = ReadCVar(cvar)
        if cur ~= nil and not Secrets.IsSecret(cur) and SameValue(cur, want) then
            skipped = skipped + 1
        elseif SetGfxCVar(cvar, want) then
            wrote = wrote + 1
        end
    end
    ns:Print(("控制台优化预设：已应用 %d 条图形设置（%d 条本来就是目标值）；原值已记入账本。"):format(wrote, skipped))
    ns:Print("  查看 /mui tweaks preset status ｜ 还原 /mui tweaks preset restore")
    return true
end

function M:RestorePerfPreset()
    local origin = PresetOrigin()
    if not origin then return false end
    if InCombatLockdown then
        local ok, fighting = pcall(InCombatLockdown)
        if ok and fighting then
            ns:Print("控制台优化预设：战斗中不还原图形 CVar，请脱战后再试。")
            return false
        end
    end
    local n = 0
    for i = 1, #PERF_PRESET do
        local cvar = PERF_PRESET[i][1]
        local back = origin[cvar]
        if back ~= nil and SetGfxCVar(cvar, back) then
            origin[cvar] = nil
            n = n + 1
        end
    end
    ns:Print(("控制台优化预设：已还原 %d 条图形设置。"):format(n))
    return true
end

function M:PresetStatus()
    local origin = ns:DB() and ns:DB().tweakPresetOrigin or nil
    local active = type(origin) == "table" and next(origin) ~= nil or false
    local rows = {}
    for i = 1, #PERF_PRESET do
        local cvar, want = PERF_PRESET[i][1], PERF_PRESET[i][2]
        local cur = ReadCVar(cvar)
        rows[#rows + 1] = string.format("%s 当前 %s / 目标 %s%s", cvar,
            tostring(cur), want, cur ~= nil and SameValue(cur, want) and " ✓" or "")
    end
    ns:Print("控制台优化预设（作者本机实机值快照）：" .. (active and "|cffffa940已生效|r" or "未生效"))
    for i = 1, #rows do ns:Print("  " .. rows[i]) end
end

--- 老存档里这三条默认是开的，登录时会把 weatherDensity / particleDensity / volumefog 写成 0。只在值**仍是
--- 我们的目标值**时恢复客户端默认并关掉开关；玩家自己改过的数值不碰。
local CLARITY_SWITCHES = { "noWeather", "fewParticles", "noFog" }
local function MigrateClarityDefaults(tweaks)
    local done = 0
    for i = 1, #CLARITY_SWITCHES do
        local key = CLARITY_SWITCHES[i]
        local t = TweakByKey(key)
        if t then
            local cur = ReadCVar(t.cvar)
            if cur == nil or Secrets.IsSecret(cur) or not SameValue(cur, t.value) then
                done = done + 1   -- 已不是我们的旧目标值，视为已处理
            else
                local back = DefaultOf(t.cvar)
                if back and WriteCVar(t.cvar, back) then
                    tweaks[key] = nil
                    done = done + 1
                end
            end
        end
    end
    return done
end

function M:Settings()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.tweaks) ~= "table" then
        db.tweaks = {}
        for k, v in pairs(DEFAULT_SWITCHES) do
            if v then db.tweaks[k] = true end
        end
        db.tweakSeed = SEED_VERSION
        -- 全新存档直接按当前 DEFAULT_SWITCHES 生效，不跑「关掉 clarity 三条」的旧默认迁移。
        db.tweakClaritySeeded = true
        return db.tweaks
    end
    -- 老存档：只补「这个机制出现之后新增」的默认开条目，玩家自己拨过的一个键都不动。
    -- 没有 tweakSeed 的从版本 2 起算（版本 1 那批默认开是既成事实，玩家关掉的就是关掉了）。
    local seeded = tonumber(db.tweakSeed)
    if not seeded or seeded < SEED_VERSION then
        for version = (seeded or 1) + 1, SEED_VERSION do
            local keys = SEED_ADDITIONS[version]
            if keys then
                for i = 1, #keys do
                    if db.tweaks[keys[i]] == nil then db.tweaks[keys[i]] = true end
                end
            end
        end
        db.tweakSeed = SEED_VERSION
    end
    if not db.tweakClaritySeeded then
        if MigrateClarityDefaults(db.tweaks) == #CLARITY_SWITCHES then db.tweakClaritySeeded = true end
    end
    return db.tweaks
end

function M:Tweaks()
    return TWEAKS
end

function M:IsOn(key)
    return self:Settings()[key] and true or false
end

--- 还原单个 CVar（一条开关可能管多个 CVar，见 Targets）。两档：有账 → 玩家原值；没账（旧版遗留）→
--- 只在「当前值 == 我们的目标值、且 ≠ 客户端默认值」时推回默认值，绝不碰玩家自己设的值。
local function RestoreCVar(cvar, want)
    local origin = OriginStore()
    local before = ReadCVar(cvar)
    local back = origin[cvar]
    if back ~= nil then
        if before == nil or Secrets.IsSecret(before) then
            return before, before   -- 当前值读不到：保留账本，等可读时玩家再操作
        elseif SameValue(before, want) then
            -- 值还是我们写进去的 → 还原成玩家的原值；写失败时绝不清账。
            if WriteCVar(cvar, back) then origin[cvar] = nil end
        else
            -- 玩家中途自己改过：不抢他的值，只清账。
            origin[cvar] = nil
        end
    elseif not Secrets.IsSecret(before) and before ~= nil then
        local def = DefaultOf(cvar)
        if def ~= nil
            and SameValue(before, want)
            and not SameValue(def, want) then
            WriteCVar(cvar, def)
        end
    end
    return before, ReadCVar(cvar)
end

--- 还原一条开关（`set <key> 0` / `restore` / `all 0` 走这里）：多 CVar 逐个还原，报**主 CVar** 的写前/写后值。
--- **为什么不并进 Apply 的逐条循环**：Apply 每次都会遍历所有条目，若关着的条目也走「没账就推默认值」，
--- 玩家自己把 volumefog 设成 0 之后，只是去开另一条开关，就会被顺手改成 1 —— 这不是还原，是误伤。
local function RestoreOne(t)
    local list = Targets(t)
    local firstBefore, firstAfter, changed
    for i = 1, #list do
        local before, after = RestoreCVar(list[i].cvar, list[i].value)
        if i == 1 then firstBefore, firstAfter = before, after end
        if Text(before) ~= Text(after) then
            changed = (changed or 0) + 1
        end
    end
    return firstBefore, firstAfter, changed or 0
end

--- @param onlyKey string|nil 传入某条开关 key 时只应用/还原这一条；不传则处理全部（仅显式命令/首次播种用）。
--- 绝不挂在登录 / PLAYER_ENTERING_WORLD / reload 上：玩家在游戏设置里改过的值，下次登录还是他的。
function M:Apply(onlyKey)
    local origin = OriginStore()
    for i = 1, #TWEAKS do
        local t = TWEAKS[i]
        if not onlyKey or t.key == onlyKey then
            local on = self:IsOn(t.key)
            local list = Targets(t)
            for j = 1, #list do
                local cvar, want = list[j].cvar, list[j].value
                if on then
                    if origin[cvar] == nil then
                        local cur = ReadCVar(cvar)
                        -- 机密值既不能比较，也不能落进 SavedVariables；留空账等可读时再记。
                        if not Secrets.IsSecret(cur) and cur ~= nil then origin[cvar] = cur end
                    end
                    WriteCVar(cvar, want)
                elseif origin[cvar] ~= nil then
                    local cur = ReadCVar(cvar)
                    if not Secrets.IsSecret(cur) and cur ~= nil then
                        if SameValue(cur, want) then
                            -- 值还是我们写进去的 → 还原成玩家的原值；写失败时绝不清账。
                            if WriteCVar(cvar, origin[cvar]) then origin[cvar] = nil end
                        else
                            -- 玩家中途自己改过：不抢他的值，只清账
                            origin[cvar] = nil
                        end
                    end
                    -- 读不到 / 机密都说明还原尚未确认，保留原值等限制解除后重试。
                end
            end
        end
    end
end

--- 关掉整个模块 / `/mui tweaks all 0`：所有条目全部走 RestoreOne。
function M:RestoreAll()
    for i = 1, #TWEAKS do
        RestoreOne(TWEAKS[i])
    end
end

--- `/mui tweaks restore`：所有条目推回原值；没记账的用客户端默认值 —— 「画面调不回来」时的最后一道。
function M:RestoreToDefault()
    local origin = OriginStore()
    local n = 0
    for i = 1, #TWEAKS do
        local list = Targets(TWEAKS[i])
        for j = 1, #list do
            local cvar = list[j].cvar
            local back = origin[cvar] or DefaultOf(cvar)
            if back ~= nil then
                if WriteCVar(cvar, back) then
                    n = n + 1
                    origin[cvar] = nil
                end
            end
        end
    end
    return n
end

-- =====================================================================
-- 旧版「脉冲去雾」（每 1–4 帧抖 volumeFogLevel）已因性能开销下线：
-- 不再有定时器、不订阅每帧回调、也不在登录 / 读图 / 退出事件里写这个 CVar。
-- 启动只结算一次旧存档：若停表前留下的值还停在抖动的 0/1 档且记过原值，就一次性还原，然后删掉旧账本。
-- =====================================================================
local function CleanupLegacyFogPulse()
    local db = ns:DB()
    if type(db) ~= "table" or type(db.tweakFog) ~= "table" then return end
    local back = db.tweakFog.origin
    if back ~= nil and not Secrets.IsSecret(back) then
        local cur = ReadCVar("volumeFogLevel")
        if cur == "0" or cur == "1" then
            WriteCVar("volumeFogLevel", back)
        end
    end
    db.tweakFog = nil
end

function M:Initialize()
    self:RegisterCVarOwners()
    CleanupLegacyFogPulse()

    -- 画面设置只在全新存档首次播种时给一套默认；老存档与之后的登录 / reload / 过图都不自动写。
    local db = ns:DB()
    local fresh = type(db) == "table" and type(db.tweaks) ~= "table" and not db.tweakDefaultsSeeded
    self:Settings()   -- 稀疏开关默认表与既有的一次性迁移账本；不等于往游戏里写值
    if fresh then
        db.tweakDefaultsSeeded = true
        self:Apply()
        self:AlignVision(true)
    end
end

--- 模块总开关只在玩家手动切换模块时触发：开启→按当前勾选铺一次；关闭→把仍是目标值的条目还原。
function M:SetEnabled(value)
    if value then
        self:Apply()
    else
        self:RestoreAll()
    end
end

--- 面板（CVar 页）手写了本模块托管的一条：关掉对应开关、销掉原值账 ——
--- 让"玩家刚写的值"成为唯一事实。
--- **只关开关不销账是不行的**：下次 Apply 会走「关闭 + 有账 + 当前值仍是我们的目标值」那条分支
--- 把原值写回去，玩家的新值还是只活一个会话；销账之后走的是「玩家中途自己改过」分支 ——
--- 只清账、不碰值（见 Apply 的 elseif origin[cvar] ~= nil 分支）。
--- @return string|boolean 被关掉的开关 key；cvar 不归本模块时 false
function M:YieldCVar(cvar)
    if type(cvar) ~= "string" then return false end
    local origin = OriginStore()
    for i = 1, #TWEAKS do
        local t = TWEAKS[i]
        local list = Targets(t)
        for j = 1, #list do
            if list[j].cvar == cvar then
                origin[cvar] = nil
                self:Settings()[t.key] = false
                if type(ns.EventBus) == "table" and type(ns.EventBus.Fire) == "function" then
                    ns.EventBus:Fire("MONETUI_SETTING_CHANGED", "tweaks." .. t.key, false)
                end
                return t.key
            end
        end
    end
    return false
end

--- 把本模块管的每条 CVar 登记成"托管"（CVar 页据此标注 + 写入后让开关交权）。
--- 登记在 Initialize 里做：TWEAKS / Targets / Settings 都是文件局部，加载期就位后再登记最稳。
function M:RegisterCVarOwners()
    local CVar = ns.CVar
    if not (type(CVar) == "table" and type(CVar.RegisterOwner) == "function") then return end
    for i = 1, #TWEAKS do
        local t = TWEAKS[i]
        local list = Targets(t)
        for j = 1, #list do
            local cvar, want = list[j].cvar, list[j].value
            CVar.RegisterOwner(cvar, {
                owner = "控制台优化",
                note  = t.label,
                active = function() return self:IsOn(t.key) end,
                -- 玩家写的就是开关的目标值 → 开关留着（它写的也是这个值），否则交权。
                adopt = function(value)
                    if SameValue(value, want) then return true end
                    return self:YieldCVar(cvar) and true or false
                end,
            })
        end
    end
end

--- 「画面整体发灰 / 发白」这一类观感问题，能改它的 CVar 就这几个；只有前三条是本模块会写的。
--- `note` 写的是「偏离默认后往哪个方向变」，判读时不至于看数字猜。
local VISION = {
    { cvar = "gamma",                 key = nil,            note = "伽马：>1 = 整体提亮发白，暗部被拉起来 → 「灰蒙蒙」的头号嫌疑" },
    { cvar = "brightness",            key = nil,            note = "亮度：调太高会让整屏发白、黑变灰" },
    { cvar = "contrast",              key = nil,            note = "对比度：偏高会把暗部压黑（客户端默认 50；当前默认快照 65）" },
    { cvar = "ResampleAlwaysSharpen", key = "sharpen",      note = "强制锐化重采样：只在渲染比例 <100%（发生重采样）时起作用；100% 下开关无差异" },
    { cvar = "particleDensity",       key = "fewParticles", note = "粒子密度：0 = 光效/尘埃/萤火全灭，且火雨/毒圈/暴风雪这类地面范围效果一起消失（2026-12-20 判例）；画面发平" },
    { cvar = "particleMTDensity",     key = "fewParticles", note = "多线程粒子密度：与粒子密度通常被同一批「优化脚本」一起写成 0，只看 particleDensity 会漏" },
    { cvar = "graphicsSpellDensity",  key = "spellDensity",     note = "法术密度（普通）：0 = 只显示重要法术，地面法术效果消失" },
    { cvar = "raidGraphicsSpellDensity", key = "raidSpellDensity", note = "法术密度（团队/副本）：0 = 地面法术效果消失" },
    { cvar = "volumefog",             key = "noFog",        note = "体积雾：关掉失去大气透视，远景发平" },
    { cvar = "ffxGlow",               key = nil,            note = "全屏泛光：关掉亮部不再溢光，画面发闷发灰" },
    { cvar = "ffxDeath",              key = "noDeathGray",  note = "死亡灰度（0 = 复活不灰屏）" },
    { cvar = "weatherDensity",        key = "noWeather",    note = "天气密度（0 = 无雨雪）" },
    { cvar = "ResampleQuality",       key = nil,            note = "重采样质量：偏低 = 放大糊" },
}

--- key → 我们为它写的目标值（判「这条值是不是我们写的」用）。
local function TweakValue(key)
    for i = 1, #TWEAKS do
        if TWEAKS[i].key == key then return TWEAKS[i].value end
    end
    return nil
end

--- 画面观感诊断：当前值 vs 客户端默认值，偏离的标出来，并指出哪几条是本插件写的；只读，比较走 SameValue。

--- 默认画面快照的存档（`db.tweakDefaults`）。只供「手动套用」与「全新存档首次播种」使用，不做登录自动对齐。
local function VisionStore()
    local db = ns:DB()
    if type(db) ~= "table" then return { vision = {}, auto = false } end
    if type(db.tweakDefaults) ~= "table" then db.tweakDefaults = {} end
    local store = db.tweakDefaults
    if type(store.vision) ~= "table" then
        store.vision = {}
        for k, v in pairs(FACTORY_VISION) do store.vision[k] = v end
    end
    -- 老快照里 ffxGlow=0 是旧出厂值；只在游戏里也还是 0 时改回新默认，玩家自己采过的其它值一律保留。
    if SameValue(store.vision.ffxGlow or "", "0") then
        local cur = ReadCVar("ffxGlow")
        if cur ~= nil and not Secrets.IsSecret(cur) and SameValue(cur, "0") then
            store.vision.ffxGlow = FACTORY_VISION.ffxGlow
        end
    end
    -- 旧出厂快照签名迁移（只认整套旧签名，玩家用 /mui tweaks snapshot 采过的自定义值不碰）：
    --   · 2026-12-30 手调版：brightness=55 / contrast=55 / gamma=1.2
    --   · 更早出厂版：     brightness=55 / contrast=75 / gamma=1
    -- 两者都归位到 2027-01-01 按 Config.wtf 读出的 FACTORY_VISION。
    if SameValue(store.vision.brightness or "", "55") and (
        (SameValue(store.vision.contrast or "", "75") and SameValue(store.vision.gamma or "", "1")) or
        (SameValue(store.vision.contrast or "", "55") and SameValue(store.vision.gamma or "", "1.2"))
    ) then
        store.vision.contrast = FACTORY_VISION.contrast
        store.vision.gamma = FACTORY_VISION.gamma
    end
    -- 旧版「登录自动对齐」彻底关闭：老存档里被播种成 true 的 auto 也一并归位为 false。
    store.auto = false
    return store
end

--- 套用画面快照：只在显式手动命令 / 全新存档首次播种时调用（Initialize 之外没有任何自动调用点）。
--- 跳过所有开关管辖的条目（不论开关开还是关）；已等于目标值的只记套用归属、不落笔。
function M:AlignVision(quiet)
    local store = VisionStore()
    local snap = store.vision
    local wrote, skipped = 0, 0
    for i = 1, #VISION do
        local v = VISION[i]
        if v.key then
            skipped = skipped + 1
        else
            local want = snap[v.cvar]
            if want ~= nil then
                local cur = ReadCVar(v.cvar)
                -- 读不到 / 是机密值就跳过：不比较、不写，也不让 WriteCVar 落一笔"空转"警告。
                if cur ~= nil and not Secrets.IsSecret(cur) then
                    if not SameValue(cur, want) then
                        if WriteCVar(v.cvar, want) then
                            wrote = wrote + 1
                            store.applied = store.applied or {}
                            store.applied[v.cvar] = want
                        end
                    else
                        store.applied = store.applied or {}
                        store.applied[v.cvar] = want
                    end
                end
            end
        end
    end
    return wrote, skipped
end

function M:Vision()
    ns:Print("|cffffd100画面观感诊断|r（当前值 vs 客户端默认值，只读）")

    -- 快照项（gamma / brightness / contrast / ffxGlow）没有开关：只有「上次确实由插件套用、且当前仍等于该值」
    -- 才算我们写的；玩家自己改过的值一律标「不是本插件」，绝不把自动对齐的帽子扣回去。
    -- 只读 db，不调 VisionStore()：报告命令不许给存档播种（那个函数会把缺的键补上）。
    local vdb = ns.DB and ns:DB()
    local vstore = type(vdb) == "table" and vdb.tweakDefaults or nil
    local snapApplied = (vstore and type(vstore.applied) == "table") and vstore.applied or nil

    local deviated, ours, oursSwitch, oursSnap, stuck = 0, 0, 0, 0, 0
    -- 偏离默认、又不归我们管的条目：末尾直接给可抄的 /console 行（报告命令本身仍只读，不改 CVar）。
    local fixes = {}
    for i = 1, #VISION do
        local v = VISION[i]
        local info = CVarInfo(v.cvar)
        local cur = (info and info.value) or ReadCVar(v.cvar)
        if cur == nil then
            ns:Print(("  %-22s 本客户端没有这个 CVar"):format(v.cvar))
        else
            local diff = ""
            if info and info.default ~= nil then
                local d = tostring(info.default)
                if not SameValue(cur, info.default) then
                    deviated = deviated + 1
                    diff = "  默认 " .. d
                end
            end

            -- 归属三态：中间那档是「开关已关、值却还是我们的目标值」（旧版原值只存运行期）；以前打「不是本插件」
            -- 等于把真问题盖住。第四档（出厂快照）专给没有开关的那几个。
            local state, isOurs, isStuck
            local isSwitch, isSnap = false, false
            if v.key then
                local want = TweakValue(v.key)
                local looksWritten = want ~= nil and SameValue(cur, want)
                if looksWritten and M:IsOn(v.key) then
                    state, isOurs, isSwitch = "|cff00ff00本插件写|r", true, true
                elseif looksWritten and not M:IsOn(v.key) then
                    state, isStuck = "|cffffa940已关·值没还原|r", true
                    stuck = stuck + 1
                else
                    -- 玩家自己改过（哪怕开关还开着）也算玩家的值，不再自动写回。
                    state = "|cff808080不是本插件|r"
                end
            elseif snapApplied and snapApplied[v.cvar] ~= nil and SameValue(cur, snapApplied[v.cvar]) then
                state, isOurs, isSnap = "|cff00ff00插件默认已套用|r", true, true
            else
                state = "|cff808080不是本插件|r"
            end

            -- 计数**只算真偏离的行**：值落在客户端默认上时它不该进分子（否则会打出「偏离 8 条，其中 9 条」）。
            if diff ~= "" then
                if isOurs then ours = ours + 1 end
                if isSwitch then oursSwitch = oursSwitch + 1 end
                if isSnap then oursSnap = oursSnap + 1 end
            end

            ns:Print(("  %-22s 当前 %-6s %s%s"):format(v.cvar, Text(cur), state, diff))
            if diff ~= "" then
                ns:Print("      └ " .. v.note)
                -- 只给「不归我们管」的条目出 /console：我们写的由开关负责，已关没还原的由 restore 负责。
                if not isOurs and not isStuck and info and info.default ~= nil then
                    fixes[#fixes + 1] = { v.cvar, tostring(info.default) }
                end
            end
        end
    end

    -- 渲染比例：锐化重采样的影响完全取决于它；1:1 时锐化本该没意义，低于 1 就是「先缩小再锐化放大」，最易看出灰。
    local scale = ReadCVar("RenderScale")
    if scale ~= nil then
        local lo, hi = "?", "?"
        if type(_G.GetMinRenderScale) == "function" then
            local ok, a = pcall(_G.GetMinRenderScale)
            if ok then lo = tostring(a) end
        end
        if type(_G.GetMaxRenderScale) == "function" then
            local ok, b = pcall(_G.GetMaxRenderScale)
            if ok then hi = tostring(b) end
        end
        ns:Print(("  %-22s 当前 %-6s 范围 %s–%s"):format("RenderScale", Text(scale), lo, hi))
    end

    ns:Print(("判读：偏离默认 %d 条，其中本插件写的 %d 条。"):format(deviated, ours))
    if stuck > 0 then
        ns:Print(("  |cffffa940注意：%d 条开关已关，但值还是我们的目标值 —— 那次关闭没有还原成功。|r"):format(stuck))
        ns:Print("  一条命令全推回去：/mui tweaks restore")
    end
    if oursSwitch > 0 then
        ns:Print("  逐条关着试（即时生效，不用 reload）：/mui tweaks set <key> 0 —— 会打出「值 A → B」，值没变就是这条本来没生效")
        ns:Print("  全关：/mui tweaks all 0　｜　全推回原值：/mui tweaks restore")
    end
    if oursSnap > 0 then
        ns:Print("  标「插件默认已套用」的只是上次套用后还没被你改过的项；你在游戏里改过的，插件不会再写回。")
    end
    if #fixes > 0 then
        ns:Print(("  另有 %d 条不是本插件写的，想回默认照着敲（即时生效，不用 reload）："):format(#fixes))
        local cap = #fixes < 6 and #fixes or 6
        for i = 1, cap do
            ns:Print(("    /console %s %s"):format(fixes[i][1], fixes[i][2]))
        end
        if #fixes > cap then
            ns:Print(("    …另有 %d 条，见上面标「偏离」的行"):format(#fixes - cap))
        end
    end
end

--- `/mui tweaks status` 逐条读账本；`/mui tweaks set <key> 1|0` 不开面板逐条换，方便对着截图点名。
function M:HandleCommand(rest)
    local arg, value = string.match(rest or "", "^(%a+)%s*(.*)$")

    if arg == "preset" then
        local flag = string.match(value or "", "^(%S+)$")
        if flag == "apply" then
            self:ApplyPerfPreset()
        elseif flag == "restore" then
            self:RestorePerfPreset()
        elseif flag == "status" or flag == nil then
            self:PresetStatus()
        else
            ns:Print("用法：/mui tweaks preset apply|restore|status")
        end
        return true
    end

    if arg == "fog" then
        ns:Print("脉冲去雾（每几帧抖 volumeFogLevel）已因性能开销下线，不再提供；去体积雾可用 noFog 开关。")
        return true
    end

    if arg == "restore" then
        local n = self:RestoreToDefault()
        ns:Print(("已把控制台优化推回原值（%d 条写成功）。"):format(n))
        ns:Print("  记过原值的还原成你原来的值；没记账的（旧版写过的）还原成客户端默认值。")
        ns:Print("  再跑 /mui tweaks vision 对照一眼；默认值不会在 /reload 或读图后自动写回。")
        return true
    end

    if arg == "all" then
        local flag = string.match(value or "", "^(%S+)$")
        local on = (flag == "1" or flag == "on" or flag == "true")
        if flag == nil then
            ns:Print("用法：/mui tweaks all 1|0")
            return true
        end
        for i = 1, #TWEAKS do
            self:Settings()[TWEAKS[i].key] = on
        end
        if on then
            self:Apply()
        else
            self:RestoreAll()
        end
        ns:Print(on and ("控制台优化：" .. tostring(#TWEAKS) .. " 条全部打开。")
                      or ("控制台优化：" .. tostring(#TWEAKS) .. " 条全部关闭并还原。"))
        return true
    end

    if arg == "vision" then
        self:Vision()
        return true
    end

    if arg == "snapshot" then
        local store = VisionStore()
        local old = store.vision or {}
        local nextSnap, n, changed = {}, 0, 0
        ns:Print("|cffffd100把当前画面记为默认|r（实机采样，逐条核对出厂值）")
        for i = 1, #VISION do
            local cvar = VISION[i].cvar
            local cur = ReadCVar(cvar)
            if cur == nil or Secrets.IsSecret(cur) then
                ns:Print(("  %-22s 读不到（本客户端没有 / 是机密），跳过"):format(cvar))
            else
                local s = tostring(cur)
                nextSnap[cvar] = s
                n = n + 1
                local prev = old[cvar]
                local same = prev ~= nil and SameValue(prev, s)
                if not same then changed = changed + 1 end
                ns:Print(("  %-22s %-8s → %-8s %s"):format(
                    cvar, prev or "未采样", s, same and "相同" or "更新"))
            end
        end
        store.vision = nextSnap
        store.switches = {}
        for i = 1, #TWEAKS do
            store.switches[TWEAKS[i].key] = self:IsOn(TWEAKS[i].key)
        end
        ns:Print(("已记下 %d 条（其中 %d 条与出厂快照不同）。"):format(n, changed))
        ns:Print("  快照不会自动写回：只在你手动执行 /mui tweaks defaults apply 时套用一次。")
        -- 开关管辖的条目一律不受快照管辖，得说清楚，否则玩家会以为快照没生效。
        for i = 1, #VISION do
            local v = VISION[i]
            if v.key then
                ns:Print(("  |cffffa940注意|r：%s 由开关 %s 接管，无论开关开还是关，快照值都不参与套用")
                    :format(v.cvar, v.key))
            end
        end
        ns:Print("  查看：/mui tweaks defaults　｜　套用一次：/mui tweaks defaults apply")
        return true
    end

    if arg == "defaults" then
        local flag = string.match(value or "", "^(%S+)$")
        local store = VisionStore()
        if flag == "on" or flag == "1" or flag == "off" or flag == "0" then
            ns:Print("登录/读图自动对齐已彻底关闭（画面归你管）；套默认请用 /mui tweaks defaults apply。")
            return true
        end
        if flag == "apply" then
            local w, s = self:AlignVision(true)
            ns:Print(("已套用一次画面快照：写入 %d 条，跳过 %d 条（开关接管）。之后你手动改的不会再被写回。"):format(w, s))
            return true
        end
        ns:Print("|cffffd100默认画面快照|r（仅手动套用或全新存档首次初始化时写入，绝不自动对齐）")
        for i = 1, #VISION do
            local v = VISION[i]
            local want = store.vision[v.cvar]
            local owned = v.key
            ns:Print(("  %-22s 默认 %-8s %s"):format(
                v.cvar, want or "未采样",
                owned and ("|cffffa940由开关 " .. v.key .. " 接管|r") or "|cff00ff00快照项（手动套用）|r"))
        end
        if type(store.switches) == "table" then
            local on = {}
            for i = 1, #TWEAKS do
                if store.switches[TWEAKS[i].key] then on[#on + 1] = TWEAKS[i].key end
            end
            ns:Print("  记快照时的开关：" .. (#on > 0 and table.concat(on, ", ") or "全关"))
        end
        ns:Print("  改这套值：/mui tweaks snapshot（实机重采）　｜　套用一次：/mui tweaks defaults apply")
        return true
    end

    if not arg or arg == "status" then
        ns:Print("控制台优化（勾选写这一条；插件不在登录/读图时自动写回）：")
        for i = 1, #TWEAKS do
            local t = TWEAKS[i]
            local on = self:IsOn(t.key) and "|cff00ff00开|r" or "|cff808080关|r"
            local list = Targets(t)
            if #list > 1 then
                -- 多 CVar 的条目：打「几条已经等于目标值」比打某一个值有用（缺失数单列，一眼看出哪些名字没有）。
                local atTarget, absent = 0, 0
                for j = 1, #list do
                    local v = ReadCVar(list[j].cvar)
                    if v == nil then
                        absent = absent + 1
                    elseif not Secrets.IsSecret(v) and SameValue(v, list[j].value) then
                        atTarget = atTarget + 1
                    end
                end
                ns:Print(("  %s %-14s %d 条 CVar（%s 起）｜%d 条 = %s%s"):format(
                    on, t.key, #list, t.cvar, atTarget, t.value,
                    absent > 0 and ("，%d 条本客户端没有"):format(absent) or ""))
            else
                -- 读**实时值**，不用账本里的 rec.got（那是「写入之前读到的值」，写过之后就旧了）。
                local rec = cvarLedger[t.cvar] or {}
                ns:Print(("  %s %-14s %s｜当前 %s｜%s"):format(
                    on, t.key, t.cvar, Text(ReadCVar(t.cvar)), rec.note or "-"))
            end
        end
        ns:Print("开关：/mui tweaks set <key> 1|0（如 /mui tweaks set noFog 1）")
        ns:Print("画面发灰/发白：/mui tweaks vision（当前值 vs 默认值，只读）")
        ns:Print("默认画面：/mui tweaks defaults　｜　套用一次：/mui tweaks defaults apply　｜　重采：/mui tweaks snapshot")
        return true
    end

    if arg == "set" then
        local key, flag = string.match(value or "", "^(%S+)%s+(%S+)$")
        local t = key and TweakByKey(key)
        if not t then
            ns:Print("没有这一条：" .. tostring(key) .. "（用 /mui tweaks status 看清单）")
            return true
        end
        local on = (flag == "1" or flag == "on" or flag == "true")
        local list = Targets(t)
        local before = ReadCVar(t.cvar)
        self:Settings()[t.key] = on
        local changed = 0
        if on then
            self:Apply(t.key)   -- 只写这一条，别顺手顶掉玩家改过其它开关的值
        else
            -- 关：只还原这一条（含「旧版遗留、账上没有」的兜底；玩家自己改过的值 RestoreCVar 不动）。
            changed = select(3, RestoreOne(t))
        end
        -- 打印**写前 / 写后**的实际值：以前只打「已关」，玩家无从判断到底写没写进去。没记账时 Apply 会整条
        -- 跳过、命令照样回「已关」，画面一点没变 —— 值一打出来就无处可藏。
        local after = ReadCVar(t.cvar)
        if #list > 1 then
            -- 多 CVar 的条目：主 CVar 打 A→B，再报整批落点（这是判断"客户端认不认这些名字"的唯一入口）。
            local atTarget = 0
            for j = 1, #list do
                local v = ReadCVar(list[j].cvar)
                if v ~= nil and not Secrets.IsSecret(v) and SameValue(v, list[j].value) then
                    atTarget = atTarget + 1
                end
            end
            ns:Print(("%s：%s｜%d 条 CVar　主 %s 值 %s → %s｜%d/%d 条 = %s"):format(
                t.label, on and "已开" or "已关", #list, t.cvar, Text(before), Text(after),
                atTarget, #list, t.value))
            if on and atTarget < #list then
                ns:Print(("  |cffffa940注意|r：%d 条没到 %s —— 有的是本来就在这个值，有的是这个客户端没有那个名字 / 拒写（/mui tweaks status 看逐条账本）。")
                    :format(#list - atTarget, t.value))
            end
            -- 多 CVar 的条目也要明说「值没变」：单 CVar 那条路径一直有，这里以前只报"0/2 条 = 60"，
            -- 玩家读到的是"已关"却看不出插件根本没动他的值（fewParticles 收编 particleMTDensity 后才暴露）。
            if before ~= nil and after ~= nil
                and not Secrets.IsSecret(before) and not Secrets.IsSecret(after)
                and SameValue(before, after) then
                ns:Print(on and "  值没变 —— 本来就是这个值，或者写入被客户端拒了（/mui tweaks status 看账本）。"
                    or "  值没变 —— 没记账（或玩家自己改过），插件不会抢他的值。")
            end
            return true
        end
        ns:Print(("%s：%s｜%s　值 %s → %s"):format(
            t.label, on and "已开" or "已关", t.cvar, Text(before), Text(after)))
        -- 「值没变」这条判据不能拿 Text() 比：机密值会被 Text 拍成同一个 "机密" 字样。
        local unchanged
        if before == nil or after == nil then
            unchanged = (before == nil and after == nil)
        elseif Secrets.IsSecret(before) or Secrets.IsSecret(after) then
            unchanged = false   -- 读不出来就别断言"没变"
        else
            unchanged = SameValue(before, after)
        end
        if unchanged then
            if on then
                ns:Print("  值没变 —— 本来就是这个值，或者写入被客户端拒了（/mui tweaks status 看账本）。")
            else
                ns:Print("  值没变 —— 本来就在你的原值上，这一条没有需要还原的东西。")
            end
        elseif not on and changed > 1 then
            ns:Print(("  这一条管 %d 个 CVar，实际改动了 %d 个。"):format(#list, changed))
        end
        return true
    end

    return false
end

ns:Register("Tweaks", M)
