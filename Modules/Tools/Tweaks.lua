-- Modules/Tools/Tweaks.lua
-- 控制台优化（console tweaks）：把《无限》服流传的一批 `/console` 设置做成逐条开关。
-- 每条 = 一个 CVar + 目标值；打开就写入，关掉还原成玩家原来的值（第一次动它时先存一份原值）。
--
-- 写 CVar 走姓名板模块同一套安全姿势（Modules/Nameplates/Nameplates.lua:89-162）：
-- `C_CVar.GetCVarInfo` 先判 secure / readonly / locked，先读后写、写完复验，失败一次性警告 +
-- 逐条账本。名字在本客户端不存在或被拒写时，只会在账本里落一行 ✗，不报错、不静默空转。
--
-- 名单来自 2026-11-06 的常用优化截图。`nameplateMaxDistance`（姓名板可视距离）已由姓名板模块
-- 负责（Core.lua 的 viewDistance），这里不重复。**默认全开**（2026-11-16 按作者实机存档对齐）：
-- 九条都是作者自己长期在用的画质 / 手感组合，新存档即拿到同一套观感；玩家仍可逐条关掉，
-- 关掉后不会再被登录补回来（见 SEED_ADDITIONS 的说明）。
--
-- 2026-11-08 作者拍板：另加一层「默认画面快照」—— 把当时调好的整套观感 CVar 设为出厂默认，
-- 每次登录自动对齐。快照只裁决插件不管的 CVar，开关管辖项一律跳过（见 AlignVision）。
-- 记录当前画面用 /mui tweaks snapshot，查看 / 停掉自动对齐用 /mui tweaks defaults。

local ADDON_NAME, ns = ...

local Secrets = ns.Secrets

local M = { name = "Tweaks" }
ns.Tweaks = M

-- key = 存进 db.tweaks 的开关名；cvar = 客户端控制台变量；value = 打开时写入的目标值（字符串，
-- 和 CVar 的存储形态一致）；label = 面板 / 探针上给玩家看的一句话。
-- extra = 同一目标值下**一起**写的一批 CVar 名字（只写名字，值共用本条的 `value`）。
--   2026-11-13 加：浮动战斗文字是一族二十来个独立的布尔 CVar，一个分类一行开关会在面板上
--   铺满一屏；「只留伤害数字」是玩家心里的一件事，所以做成一条开关写一整批。
--   为什么不写 16 行各自带 value：改一处漏五处，而且面板上没人分得清哪行和哪行是一伙的。
local TWEAKS = {
    { key = "cameraZoom",  cvar = "cameraDistanceMaxZoomFactor",           value = "4", label = "拉远视距（镜头能拉得更高更远）" },
    -- 0.5 = 客户端允许的最小值（EllesmereUI 的同一条滑杆 min 0.5 / max 2.5，本客户端实测口径）。
    { key = "combatText",  cvar = "WorldTextScale_v2",                     value = "0.5", label = "伤害数字 ×0.5（关掉恢复你原来的大小）" },
    -- 「只留伤害数字」：关掉治疗 / 治疗吸收 / 友方治疗者名字 / 能量 / 周期能量 / 光环 / 声望 /
    -- 荣誉 / 进出战斗 / 连击点 / 宠物伤害 / 周期性法术 / 反应类 / 低蓝低血提示。
    -- **保留** `floatingCombatTextCombatDamage_v2`（伤害）、`...DodgeParryMiss_v2`（闪避招架未命中）、
    -- `...DamageReduction_v2`（减伤）—— 作者 2026-11-13 拍板"战斗信息仍要看得见谁在打我"。
    -- 名单取自 12.x 的 Blizzard_CombatText（`CombatTextTypeInfo.*.cvar`）+ 本机 Config.wtf 实盘读数；
    -- 本客户端不存在的名字只会在账本里落一行 ✗（WriteCVar 的 nil 守卫），不影响其余条目。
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
    -- 2026-11-07 实测：RenderScale = 1（1:1 像素映射）时这条**完全无效** ——
    -- `ResampleAlwaysSharpen` 只在发生重采样（渲染比例 < 100%）时才起作用，
    -- 玩家实测开/关画面零差异。留着是因为它仍会在「渲染比例拉低」的配置上有用，
    -- 但标签必须说实话，不能让 100% 渲染的人以为开了就更清晰。
    { key = "sharpen",     cvar = "ResampleAlwaysSharpen",                 value = "1", label = "画面锐化（仅渲染比例 <100% 时有效）" },
    { key = "noWeather",   cvar = "weatherDensity",                        value = "0", label = "关闭雨雪天气（画面干净、帧数更稳）" },
    { key = "fewParticles",cvar = "particleDensity",                       value = "0", label = "降低法术粒子" },
    -- 2026-11-22 实机：`raidGraphicsSpellDensity=0`（默认 1）让团队/副本里的地面法术效果全部消失；
    -- 普通场景那条本来是 2，但两条都要由开关接管，免得快照 / 游戏内设置再和它互相顶。
    -- 0 = 只显示重要法术、1 = 减少、2 = 所有（`Graphics.lua` 的 GetSpellDensityOptions）。
    { key = "spellDensity",     cvar = "graphicsSpellDensity",     value = "2", label = "法术密度：所有（普通场景，含地面效果）" },
    { key = "raidSpellDensity", cvar = "raidGraphicsSpellDensity", value = "2", label = "法术密度：所有（团队/副本，含地面效果）" },
    { key = "noFog",       cvar = "volumefog",                             value = "0", label = "去体积雾（远景不蒙灰）" },
}

-- 2026-12-03：把作者在本机点过 EllesmereUI「优化系统设置」后的**当前实机值**收成一套可选预设。
-- 只做机制借鉴（CVar 名是客户端事实），不复制它的代码；本插件默认不自动套用，玩家显式命令才写。
-- 与 TWEAKS 开关互不接管：这一套是整体图形档，带自己的一次性备份/还原。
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
    { "contrast",                   "75" },
}

local function TweakByKey(key)
    for i = 1, #TWEAKS do
        if TWEAKS[i].key == key then return TWEAKS[i] end
    end
    return nil
end

--- 一条开关管辖的全部 CVar：[{ cvar = 名字, value = 目标值 }, ...]（主 cvar 永远排第一）。
--- 单 CVar 的条目也走这里，调用点不用分两种情况。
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

-- 出厂默认「画面快照」（2026-11-08 作者拍板：把当时调好的那套设为默认，登录自动对齐）。
-- 值来自本机 `_forever_/WTF/Config.wtf` 的实盘读数，不是猜的、也不是客户端默认值：
--   Brightness 55 / Contrast 75 / ffxGlow 0 / Gamma 1
-- （RenderScale / 锐化 / 粒子 / 雾 / 天气 / 死亡灰度都归开关管了，见下面的说明。）
-- ⚠ Config.wtf 是落盘值，可能比游戏内当前值旧（刚 /console 改过还没写盘）。所以这只是 seed：
--   进游戏敲一次 `/mui tweaks snapshot` 用实机值覆盖，命令会逐条打「旧 → 新」供核对。
--   没证据的条目（ResampleQuality）留空，对齐时跳过，等 snapshot 补 —— 不瞎填一个数。
-- 快照只裁决「插件不管」的 CVar；开关管辖的条目一律交给开关，见 AlignVision。
-- 2026-11-16 收口（代码审查）：**被 TWEAKS 开关管住的一律不进这张表** ——
-- 以前这里还写着 particleDensity 80 / volumefog 1 / weatherDensity 3 / ffxDeath 0 /
-- ResampleAlwaysSharpen 1，和「开关默认全开」正面冲突：AlignVision 跳过开关管辖的条目，
-- 于是新存档实际落到开关写的 0/0/0，快照那几个数**永远不下发** —— 两套默认各说各话，
-- 玩家关掉开关时又会被快照写回 0（等于插件替他关）。作者实机复核同样是 0/0/0。
local FACTORY_VISION = {
    gamma                 = "1",
    brightness            = "55",
    contrast              = "75",
    -- 2026-12-03：原快照写 0 会让亮部不再溢光、整屏发闷发灰；回到客户端默认 1。
    ffxGlow               = "1",
}

-- 出厂默认开关组合（2026-11-16 按作者实机存档对齐：9 条全部默认开）。
-- 只用于**新存档**（db.tweaks 还不存在时）；老存档按 SEED_ADDITIONS 只补新增的键，见 Settings()。
-- 改这里的默认值**不影响已在用的存档**：那是玩家自己的开关状态，SEED_VERSION 不因"默认值变了"而上调 ——
-- 版本号只用来给「这个机制之后新增的键」补默认开，否则会把玩家亲手关掉的开关重新打开。
-- 稀疏存：关着的键不写，IsOn 判 nil 就是关，跟 Core 的 StripDefaults 不冲突（这个表不在 DEFAULTS 里）。
-- 注：`lootRange`（cvar=autoLootRange）已移除 —— 该 CVar 在 Forever 1.60 不存在（§Tweaks），留着只会
-- 在账本里落一行 ✗ 空转，对面板 / 玩家零价值。
local DEFAULT_SWITCHES = {
    cameraZoom = true, combatText = true, questGlow = true,
    noDeathGray = true, sharpen = true,
    damageTextOnly = true,
    spellDensity = true, raidSpellDensity = true,
    -- noWeather / fewParticles / noFog 已从默认关掉：三条把天气、空气粒子和体积雾全灭，
    -- 实机表现就是"灰蒙蒙、发平"。开关本身保留，玩家想要极简画面仍可自己打开。
}

-- 出厂默认的「增量」版本号。新存档铺一遍 DEFAULT_SWITCHES 就记成当前版本；
-- 老存档只补 `SEED_ADDITIONS[版本]` 里点名的键。
--
-- 为什么需要这层（2026-11-13）：db.tweaks 是稀疏存的 —— 键不存在既可能是「从没见过」
-- （老存档早于这个开关），也可能是「玩家自己关掉了」。两者不能靠 `== nil` 区分，
-- 所以**新增的默认开条目必须逐版本点名**：只有这里记过的键才允许被补成 true，
-- 其余一个都不碰（否则玩家亲手关掉的开关会被每次登录重新打开）。
local SEED_VERSION = 4

local SEED_ADDITIONS = {
    -- 版本 2（2026-11-13）：浮动战斗文字只留伤害数字。配合 combatText 的目标值 2 → 0.5。
    [2] = { "damageTextOnly" },
    -- 版本 3（2026-11-22）：法术密度两档都拉到「所有」（团队/副本那条实机是 0）。
    [3] = { "spellDensity", "raidSpellDensity" },
    -- 版本 4（2026-12-03）：三条"灭掉环境"的开关不再默认开；迁移在 MigrateClarityDefaults 里做。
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
    local getter = _G.C_CVar and _G.C_CVar.GetCVar or _G.GetCVar
    if type(getter) ~= "function" then return nil end
    local ok, value = pcall(getter, cvar)
    if ok then return value end
    return nil
end

--- @return table|nil { value, default, locked, secure, readonly }；nil = 客户端没答
local function CVarInfo(cvar)
    if not (_G.C_CVar and type(_G.C_CVar.GetCVarInfo) == "function") then return nil end
    local ok, value, default, _, _, locked, secure, readonly = pcall(_G.C_CVar.GetCVarInfo, cvar)
    if not ok then return nil end
    return { value = value, default = default, locked = locked,
             secure = secure, readonly = readonly }
end

--- 两个 CVar 值算不算同一个。
--- 值比较：两边都能当数字看就按数字比。
--- 客户端把 default 给成 number 时是 `0.5`，给成 string 时是 `"0.500000"` —— 直接 tostring
--- 比会把这两个判成「不同」，于是 brightness / contrast / gamma 这类浮点 CVar 永远假报偏离
--- （2026-11-07：vision 探针在数字型 default 形态下报 9 条，真值 7 条）。
--- 2026-11-13 起**写后复验也走它**：`WorldTextScale_v2` 的目标值是 `0.5`，本客户端若把它
--- 存成 `"0.500000"`（`RenderScale` 就是这种形态），逐字节比会误报「写了没生效」。
local function SameValue(a, b)
    if a == nil or b == nil then return false end
    local na, nb = tonumber(tostring(a)), tonumber(tostring(b))
    if na ~= nil and nb ~= nil then return na == nb end
    return tostring(a) == tostring(b)
end

-- 原值账：`origin[cvar]` = 第一次动这个 CVar 之前玩家的原值（关回去时用）。
--
-- **必须跨 `/reload` 活着**（2026-11-07 判例）：原值以前只存在运行期局部表里，reload 后
-- 重新采样时读到的是「我们上个会话写进去的值」，于是关掉开关等于把自己写的值再写一遍 ——
-- 玩家看到勾已经取消、画面一点没变（"灰蒙蒙关不掉"就是这么来的）。
-- 现在落库到 `db.tweakOrigin`，一个 CVar 一条。
local function OriginStore()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.tweakOrigin) ~= "table" then db.tweakOrigin = {} end
    return db.tweakOrigin
end

--- 没记过原值时的兜底：用客户端默认值。
--- 只在玩家显式要求还原（`/mui tweaks restore`）时用，不在 Apply 里自动套 ——
--- 玩家若真自己设过目标值，自动改成默认值就是误伤。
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

    -- 两个 getter 都答 nil ⇒ 本客户端没这个 CVar（名字错 / 不存在）。不拦的话会一路走到
    -- SetCVar（不报错）+ 复验读回 nil（不是 string，旧判据放过）⇒ 假记"已写"。
    -- 实机判例 1.60：autoLootRange 这个 CVar 在 Forever 不存在，旧版就把它记成了"已写"；
    -- 此守卫对所有条目生效，不再把不存在的 CVar 误记成功（lootRange 子项已据此外删）。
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

    -- 不报错不等于写进去了：secure / read-only 可能"静默收下、值不动"。复验一次。
    -- 复验值机密时无法确认落点，必须按失败保留原值账，等限制解除后重试。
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

--- 老存档里这三条默认是开的，登录时会把 weatherDensity/particleDensity/volumefog 写成 0。
--- 只在值**仍是我们的目标值**时恢复客户端默认并关掉开关；玩家自己改过的数值不碰。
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
        -- 新存档铺一遍出厂开关组合。
        for k, v in pairs(DEFAULT_SWITCHES) do
            if v then db.tweaks[k] = true end
        end
        db.tweakSeed = SEED_VERSION
        if not db.tweakClaritySeeded then
            if MigrateClarityDefaults(db.tweaks) == #CLARITY_SWITCHES then db.tweakClaritySeeded = true end
        end
        return db.tweaks
    end
    -- 老存档：只补「这个机制出现之后新增」的默认开条目，玩家自己拨过的一个键都不动。
    -- 没有 tweakSeed 的（本机制之前的存档）从版本 2 起算 —— 版本 1 那批默认开是既成事实，
    -- 玩家关掉的就是关掉了，不许再补一遍。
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

--- 给设置面板用：逐条清单（key / cvar / value / label）。
function M:Tweaks()
    return TWEAKS
end

function M:IsOn(key)
    return self:Settings()[key] and true or false
end

--- 还原单个 CVar（一条开关可能管多个 CVar，见 Targets）。
--- 两档：有账 → 玩家原值；没账（旧版遗留）→ 只在「当前值 == 我们的目标值、且 ≠ 客户端默认值」
--- 时推回默认值，绝不碰玩家自己设的值（他设 55，既非目标也非默认，一个字节不动）。
--- @return string|nil before, string|nil after
local function RestoreCVar(cvar, want)
    local origin = OriginStore()
    local before = ReadCVar(cvar)
    local back = origin[cvar]
    if back ~= nil then
        -- 写失败 / 复验不通过时保留原值，限制解除后还能重试。
        if WriteCVar(cvar, back) then origin[cvar] = nil end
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

--- 还原一条开关（`set <key> 0` / `restore` / `all 0` 走的就是它）。
--- 多 CVar 的条目逐个还原，报的是**主 CVar** 的写前/写后值 + 实际变了几个。
---
--- **为什么不并进 Apply 的逐条循环**（2026-11-07 判例）：Apply 每次都会遍历所有条目，
--- 若关着的条目也走「没账就推默认值」这档，玩家自己把 volumefog 设成 0 之后，
--- 只是去开另一条开关，就会被顺手改成 1 —— 这不是还原，是误伤。
--- 所以兜底只在**玩家显式关这一条**时发生。
--- @return string|nil before, string|nil after, number changed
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

--- 逐条对齐：开的写入目标值（先存原值），关的若之前写过就还原成原值。
function M:Apply()
    local origin = OriginStore()
    for i = 1, #TWEAKS do
        local t = TWEAKS[i]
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

--- 关掉整个模块 / `/mui tweaks all 0`：所有条目全部走 RestoreOne。
function M:RestoreAll()
    for i = 1, #TWEAKS do
        RestoreOne(TWEAKS[i])
    end
end

--- `/mui tweaks restore`：所有条目全部推回原值；没记账的用客户端默认值。
--- 这是「画面调不回来」时的最后一道 —— 旧版没记账、值却被写过的那批，只有这条能救。
--- @return number 实际写成功的条数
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

--- ElvUI 同款口径：暴雪会在 reload / 进世界后重置部分 CVar，登录期的那次写入不算数。
--- 在 PLAYER_ENTERING_WORLD 再断言一遍；顺序仍是 Apply（开关）→ AlignVision（快照）。
function M:RegisterEvents()
    if type(ns.EventBus) ~= "table" or type(ns.EventBus.Register) ~= "function" then return end
    ns.EventBus:Register("PLAYER_ENTERING_WORLD", function()
        self:Apply()
        self:AlignVision()
    end)
end

function M:Initialize()
    self:RegisterEvents()
    self:Apply()

    -- 历史遗留检查（2026-11-07 判例）：开关是关的、账上没有原值，值却还是我们的目标值 ——
    -- 旧版把原值只存在运行期，reload 后"还原"还原到自己写的值，于是这个状态会一直留着。
    -- 不自动改（玩家可能自己就喜欢那个值），只点名 + 给一条命令。
    local origin = OriginStore()
    local stuck = {}
    for i = 1, #TWEAKS do
        local t = TWEAKS[i]
        if not self:IsOn(t.key) then
            local list = Targets(t)
            for j = 1, #list do
                local cvar, want = list[j].cvar, list[j].value
                if origin[cvar] == nil then
                    local cur = ReadCVar(cvar)
                    local def = DefaultOf(cvar)
                    if cur ~= nil and def ~= nil and not Secrets.IsSecret(cur)
                        and SameValue(cur, want)
                        and not SameValue(def, want) then
                        stuck[#stuck + 1] = cvar
                    end
                end
            end
        end
    end
    if #stuck > 0 then
        ns:DevPrint(("|cffffa940控制台优化：%d 条开关是关的，值却还留在打开时的状态|r（%s）")
            :format(#stuck, table.concat(stuck, ", ")))
        ns:DevPrint("  旧版没把原值记下来造成的。一条命令全推回去：/mui tweaks restore")
    end

    -- 默认画面对齐放在最后（2026-11-08）：
    -- ① 必须在 Apply 之后 —— 开关的写入 / 还原先完成，快照只补插件不管的项；
    -- ② 必须在 stuck 检查之后 —— 否则快照把值一写，这条诊断就被自己抹掉了
    --    （「开关关但值没还原」是查灰屏的关键信号，不能因为加了默认就看不见）。
    -- AlignVision 定义在文件后半，这里走 self: 表查找：chunk 整份加载完才轮到 Initialize，
    -- 不会踩「引用了还没声明的 local」那种静默失效。
    self:AlignVision()
end

function M:SetEnabled(value)
    if value then
        self:Apply()
    else
        self:RestoreAll()
    end
end

--- 「画面整体发灰 / 发白」这一类观感问题，能改它的 CVar 就这几个（2026-11-07 排查用）。
--- 只有前三条是本模块会写的；其余是玩家自己或在设置里可能被动过的，一起列出来才能对照。
--- `note` 写的是「偏离默认后往哪个方向变」，判读时不至于看数字猜。
local VISION = {
    { cvar = "gamma",                 key = nil,            note = "伽马：>1 = 整体提亮发白，暗部被拉起来 → 「灰蒙蒙」的头号嫌疑" },
    { cvar = "brightness",            key = nil,            note = "亮度：调太高会让整屏发白、黑变灰" },
    { cvar = "contrast",              key = nil,            note = "对比度：偏低 = 黑的不黑、画面糊成一片灰" },
    { cvar = "ResampleAlwaysSharpen", key = "sharpen",      note = "强制锐化重采样：只在渲染比例 <100%（发生重采样）时起作用；100% 下开关无差异" },
    { cvar = "particleDensity",       key = "fewParticles", note = "粒子密度：0 = 光效/尘埃/萤火全灭，画面发平" },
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

--- 画面观感诊断：当前值 vs 客户端默认值，偏离的标出来，并指出哪几条是本插件写的。
--- 只读，不改任何 CVar（报告命令不许有副作用）。
--- 值比较走文件前面的 `SameValue`（数字型 / 字符串型 default 都能对上，见那里的注释）。

--- 默认画面快照的存档（`db.tweakDefaults`）。
--- **不进 Core.DEFAULTS**：那样 StripDefaults 会在落盘前把「等于默认值」的键删掉，
--- 而且改出厂值得 bump schema + Migrate 才能传给老玩家。这里自己管：缺什么补什么，
--- 玩家用 `/mui tweaks snapshot` 覆盖后就以他的为准。
--- @return table { vision = { [cvar]=value }, switches = {...}, auto = boolean }
local function VisionStore()
    local db = ns:DB()
    if type(db) ~= "table" then return { vision = {}, auto = true } end
    if type(db.tweakDefaults) ~= "table" then db.tweakDefaults = {} end
    local store = db.tweakDefaults
    if type(store.vision) ~= "table" then
        store.vision = {}
        for k, v in pairs(FACTORY_VISION) do store.vision[k] = v end
    end
    -- 老快照里 ffxGlow=0 是旧出厂值（亮部不再溢光、画面发闷）。只在游戏里也还是 0 时改回
    -- 新默认；玩家自己用 /mui tweaks snapshot 采过的其它值一律保留。
    if SameValue(store.vision.ffxGlow or "", "0") then
        local cur = ReadCVar("ffxGlow")
        if cur ~= nil and not Secrets.IsSecret(cur) and SameValue(cur, "0") then
            store.vision.ffxGlow = FACTORY_VISION.ffxGlow
        end
    end
    if store.auto == nil then store.auto = true end  -- 作者拍板：登录自动对齐
    return store
end

--- 登录自动对齐：把快照写回「插件不管」的 CVar。
---
--- 两条纪律（2026-11-08）：
--- ① 顺序在 Apply() **之后** —— Apply 会按开关写目标值 / 还原原值，快照最后裁决。
---    反过来（快照先、Apply 后）玩家拨开关那一拍会被 Apply 顶掉，开关看起来失灵。
--- ② **跳过所有开关管辖的条目（不论开关开还是关）** —— 旧快照可能采到过开关值，
---    例如 noWeather 开着采到 weatherDensity=0；只看开关状态会在关闭并还原后又被写回 0。
--- 只写确实不同的值；零写入不打印，避免每次登录刷一行。
--- @param quiet boolean|nil true = 不打印汇总（命令里自己打）
--- @param force boolean|nil true = 忽略 auto 开关（`/mui tweaks defaults apply` 用）
--- @return number 实际写入条数, number 由开关接管的条数
function M:AlignVision(quiet, force)
    local store = VisionStore()
    if store.auto == false and not force then return 0, 0 end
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
                if cur ~= nil and not Secrets.IsSecret(cur) and not SameValue(cur, want) then
                    if WriteCVar(v.cvar, want) then wrote = wrote + 1 end
                end
            end
        end
    end
    if not quiet and wrote > 0 then
        ns:DevPrint(("|cff00ff00默认画面对齐|r：写入 %d 条（另有 %d 条由开关接管）。")
            :format(wrote, skipped))
        ns:DevPrint("  想把新画面留作默认：/mui tweaks snapshot　｜　不想自动对齐：/mui tweaks defaults off")
    end
    return wrote, skipped
end

function M:Vision()
    ns:Print("|cffffd100画面观感诊断|r（当前值 vs 客户端默认值，只读）")

    -- 出厂快照管着的那几个（gamma / brightness / contrast / ffxGlow）：它们**没有**开关键，
    -- 但登录时 AlignVision 会把快照值写回去。归属必须照实说 —— 否则这里一边打「不是本插件」、
    -- 一边给 /console 建议，玩家照敲之后下次登录又被我们写回来（两套说法打架，2026-11-16 判例：
    -- FACTORY_VISION 收口成「只管插件不管的 CVar」之后，这四个就只剩快照这一条归属了）。
    -- 只读 db，不调 VisionStore()：报告命令不许给存档播种（那个函数会把缺的键补上）。
    local vdb = ns.DB and ns:DB()
    local vstore = type(vdb) == "table" and vdb.tweakDefaults or nil
    local snap = vstore and vstore.vision or nil
    local autoAlign = not (vstore and vstore.auto == false)

    local deviated, ours, oursSwitch, oursSnap, stuck = 0, 0, 0, 0, 0
    -- 偏离默认、又不归我们管的条目：末尾直接给可抄的 /console 行。
    -- 报告命令本身仍然只读（不改 CVar），只是把「照着敲什么」算给玩家看。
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

            -- 归属三态。中间那一档是 2026-11-07 判例：开关已关、值却还是我们的目标值
            -- （旧版原值只存运行期，reload 后"还原"还原到自己写的值）。以前这里打
            -- 「不是本插件」，等于把真问题盖住了 —— 玩家会觉得"关了没用，不是它"。
            -- 第四档（出厂快照）专给"没有开关、但登录会被写回"的那几个，见上面 vstore 的注释。
            local state, isOurs, isStuck
            local isSwitch, isSnap = false, false
            if v.key then
                local want = TweakValue(v.key)
                local looksWritten = want ~= nil and SameValue(cur, want)
                if M:IsOn(v.key) then
                    state, isOurs, isSwitch = "|cff00ff00本插件写|r", true, true
                elseif looksWritten then
                    state, isStuck = "|cffffa940已关·值没还原|r", true
                    stuck = stuck + 1
                else
                    state = "|cff808080不是本插件|r"
                end
            elseif snap and snap[v.cvar] ~= nil and autoAlign then
                state, isOurs, isSnap = "|cff00ff00出厂快照|r", true, true
            else
                state = "|cff808080不是本插件|r"
            end

            -- 计数**只算真偏离的行**：`ours` 是"偏离里我们占几条"，值就落在客户端默认上时
            -- 它不该进这个分子（实机判例：gamma 当前 1 = 默认 1、却算成我们写的，
            -- 于是打出「偏离 8 条，其中本插件写的 9 条」这种自相矛盾的汇总）。
            if diff ~= "" then
                if isOurs then ours = ours + 1 end
                if isSwitch then oursSwitch = oursSwitch + 1 end
                if isSnap then oursSnap = oursSnap + 1 end
            end

            ns:Print(("  %-22s 当前 %-6s %s%s"):format(v.cvar, Text(cur), state, diff))
            if diff ~= "" then
                ns:Print("      └ " .. v.note)
                -- 只给「不归我们管」的条目出 /console：我们写的那些由开关负责，
                -- 已关没还原的由 restore 负责，混进去只会互相打架。
                if not isOurs and not isStuck and info and info.default ~= nil then
                    fixes[#fixes + 1] = { v.cvar, tostring(info.default) }
                end
            end
        end
    end

    -- 渲染比例：锐化重采样的影响完全取决于它。1:1 时锐化本该没有意义，低于 1 就是
    -- 「先缩小再锐化放大」，最容易看出灰和脏。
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
        ns:Print("  标「出厂快照」的那些没有开关可拨：登录时按默认画面快照写回。")
        ns:Print("  想换成你现在的画面：/mui tweaks snapshot　｜　不想被写回：/mui tweaks defaults off")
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

--- `/mui tweaks status` —— 逐条读账本：开关、目标值、当前值、写没写成。
--- `/mui tweaks set <key> 1|0` —— 不开面板逐条换，方便对着截图点名。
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

    if arg == "restore" then
        local n = self:RestoreToDefault()
        ns:Print(("已把控制台优化全部推回原值（%d 条写成功）。"):format(n))
        ns:Print("  记过原值的还原成你原来的值；没记账的（旧版写过的）还原成客户端默认值。")
        ns:Print("  再跑 /mui tweaks vision 对照一眼。")
        ns:Print("  |cffffa940注意|r：登录自动对齐开着的话，/reload 后会按默认快照写回；要彻底停掉 /mui tweaks defaults off")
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
        if on then self:Apply() else self:RestoreAll() end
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
        ns:Print("  登录自动对齐：" .. (store.auto ~= false
            and "|cff00ff00开|r" or "|cff808080关|r（/mui tweaks defaults on 打开）"))
        -- 开关管辖的条目一律不受快照管辖，得说清楚，否则玩家会以为快照没生效。
        for i = 1, #VISION do
            local v = VISION[i]
            if v.key then
                ns:Print(("  |cffffa940注意|r：%s 由开关 %s 接管，无论开关开还是关，快照值都不参与对齐")
                    :format(v.cvar, v.key))
            end
        end
        ns:Print("  查看：/mui tweaks defaults　｜　停掉自动对齐：/mui tweaks defaults off")
        return true
    end

    if arg == "defaults" then
        local flag = string.match(value or "", "^(%S+)$")
        local store = VisionStore()
        if flag == "on" or flag == "1" or flag == "off" or flag == "0" then
            store.auto = (flag == "on" or flag == "1")
            ns:Print(("默认画面：登录自动对齐已%s"):format(
                store.auto and "|cff00ff00打开|r" or "|cff808080关闭|r"))
            ns:Print(store.auto
                and "  之后每次 /reload 会按快照写回；手动改的画面设置会被顶回去。"
                or "  之后登录不再写任何 CVar，画面交给客户端自己持久化。")
            return true
        end
        if flag == "apply" then
            local w, s = self:AlignVision(true, true)
            ns:Print(("已按默认画面对齐：写入 %d 条，跳过 %d 条（开关接管）。"):format(w, s))
            return true
        end
        ns:Print("|cffffd100默认画面快照|r（登录自动对齐：" ..
            (store.auto ~= false and "|cff00ff00开|r" or "|cff808080关|r") .. "）")
        for i = 1, #VISION do
            local v = VISION[i]
            local want = store.vision[v.cvar]
            local owned = v.key
            ns:Print(("  %-22s 默认 %-8s %s"):format(
                v.cvar, want or "未采样",
                owned and ("|cffffa940由开关 " .. v.key .. " 接管|r") or "|cff00ff00快照对齐|r"))
        end
        if type(store.switches) == "table" then
            local on = {}
            for i = 1, #TWEAKS do
                if store.switches[TWEAKS[i].key] then on[#on + 1] = TWEAKS[i].key end
            end
            ns:Print("  记快照时的开关：" .. (#on > 0 and table.concat(on, ", ") or "全关"))
        end
        ns:Print("  改这套值：/mui tweaks snapshot（实机重采）　｜　立刻应用：/mui tweaks defaults apply")
        ns:Print("  自动对齐开关：/mui tweaks defaults on|off")
        return true
    end

    if not arg or arg == "status" then
        ns:Print("控制台优化（开=写入，关=还原你原来的值）：")
        for i = 1, #TWEAKS do
            local t = TWEAKS[i]
            local on = self:IsOn(t.key) and "|cff00ff00开|r" or "|cff808080关|r"
            local list = Targets(t)
            if #list > 1 then
                -- 多 CVar 的条目：打「几条已经等于目标值」比打某一个值有用 ——
                -- 本客户端少几个名字时，这里就直接看得出是哪几条（缺失数单列）。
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
                -- 这里读**实时值**，不用账本里的 rec.got：那个是「写入之前读到的值」，
                -- 写过之后它就旧了 —— 实机就出过「当前 2｜已写」，而实际早就是 0.5。
                local rec = cvarLedger[t.cvar] or {}
                ns:Print(("  %s %-14s %s｜当前 %s｜%s"):format(
                    on, t.key, t.cvar, Text(ReadCVar(t.cvar)), rec.note or "-"))
            end
        end
        ns:Print("开关：/mui tweaks set <key> 1|0（如 /mui tweaks set noFog 1）")
        ns:Print("画面发灰/发白：/mui tweaks vision（当前值 vs 默认值，只读）")
        ns:Print("默认画面：/mui tweaks defaults　｜　把当前画面记为默认：/mui tweaks snapshot")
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
            self:Apply()
        else
            -- 关：先按这一条显式还原（含「旧版遗留、账上没有」的兜底），再跑一遍全量对齐。
            changed = select(3, RestoreOne(t))
            self:Apply()
        end
        -- 打印**写前 / 写后**的实际值：以前只打「已关」，玩家无从判断到底写没写进去。
        -- 2026-11-07 判例：这一条在账上没记录时 Apply 会整条跳过，命令照样回「已关」，
        -- 画面一点没变 —— 玩家只会以为「这个开关没用」。值一打出来就无处可藏。
        local after = ReadCVar(t.cvar)
        if #list > 1 then
            -- 多 CVar 的条目：主 CVar 打 A→B，再报整批的落点（这是判断"客户端认不认这些名字"的唯一入口）。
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
