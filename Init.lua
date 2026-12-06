-- Init.lua
-- 启动前置配置层：把「所有模块都要依赖的布局设置」在插件主体加载之前统一调整好，
-- 然后才放行 ns:StartModules()。这样各模块读到的第一份几何就是最终值，
-- 不需要在运行期反复重贴 / 自愈（动态 Mover 以后再做）。
--
-- 启动被 Async 切成数帧（Init:Run → Core 的 Boot），而 PLAYER_LOGIN 只派发一次：
-- 模块 Initialize 里不许直接订阅它（必然错过），统一用 ns:OnLogin(fn) —— 事件已过就当场跑。
-- tools/init-login-gate.js 对这条做离线闸门。
--
-- 2026-11-10 判例：默认聊天框底边 145（暴雪编辑模式预设「现代」，来自
--   Blizzard_EditMode/Camelot/EditModePresetLayoutConstants.lua 的
--   CHAT_FRAME_ANCHOR_OFFSET_Y = 145），而我们动作条 / 小地图面板统一用
--   Utils/Layout.lua 的 bottom = 31 ⇒ 差 114 UI 单位。
-- Utils/Layout.lua 的旧注释说「聊天框对齐 ChatFrame1 的底边」，但
-- Modules/Skins/Social.lua 在 2026-10-29 已把聊天框贴底整个移除：
-- ChatFrame1 是 EditMode 系统帧（system=8），对它 ClearAllPoints/SetPoint/
-- SetClampRectInsets 会把帧永久标脏，编辑模式 secureexecuterange 遍历系统帧时
-- 整条执行被带脏（AGENTS / HANDOFF §3.1 的 taint 链）。
--
-- 因此这里走的是暴雪自己的官方路径：C_EditMode 的「另存布局」流程
-- （清旧同名 → 插进 layoutInfo → EditModeManagerFrame:SaveLayouts → OnLayoutAdded），
-- 把当前预设深拷贝成一份玩家布局、只改种子里列的系统锚点 / 设置，然后激活。
-- 不走 MakeNewLayout：它内部依赖仅在进入编辑模式后才建成的下拉索引表，headless
-- 登录当拍为 nil 会直接抛错。全程不对任何系统帧 SetPoint、不覆写暴雪方法、不改预设表。

local ADDON_NAME, ns = ...

local Init = {}
ns.Init = Init

--- 所有前置设置的单一声明处。新增启动期设置往这里加，别散到各模块里再各自兜底。
Init.SETUP = {
    -- 贴底基线：动作条 Bar1、小地图面板、聊天框底边都用它（Utils/Layout.lua）。
    bottom = 31,
    -- 另存出来的布局名；C_EditMode.IsValidLayoutName 校验过。
    chatLayoutName = "MonetUI",
    -- 聊天框左边距沿用暴雪当前预设，不改水平位置。
    keepChatOffsetX = true,
    -- 布局种子版本：改锚点 / settings 表就 +1。老版本生成的同名布局会从预设整套重建，
    -- 不会在原位只补两条（玩家对其他系统的手动拖动也一并回到预设基准）。
    layoutSeed = 4,
    -- 种子补丁（2026-12-06 从已保存的 MonetUI 布局在线采回，pre-scale 存储口径）。
    -- 只列需要偏离预设的系统；其余系统深拷贝「现代」预设原样继承。
    -- anchor 缺省字段沿用预设；settings 按 setting 号原地更新，缺则追加。
    --
    -- 冷却查看器（system=20）不进本补丁：前三条（Essential/Utility/BuffIcon）是
    -- FrameManager 托管帧，isInDefaultPosition 时被 BottomManagedFrameContainer 收走统一
    -- 排版，anchorInfo 被忽略；脱离托管要把该标志置 false，而这是污染判例明令禁止代写
    -- 的脏值（写脏整条编辑模式执行链）。位置/外观交回引擎容器与玩家编辑模式拖动，模块只
    -- 保留 Cooldown.lua 的开关两道门（开则放还、关则静音压制）。
    layoutSeedPatches = {
        TimerBars = {
            anchor = { point = "TOP", relativeTo = "UIParent", relativePoint = "TOP", offsetX = 0, offsetY = -62 },
            settings = { [0] = 0 },
        },
        LossOfControl = {
            anchor = { point = "BOTTOMLEFT", relativeTo = "StanceBar", relativePoint = "BOTTOMRIGHT", offsetX = 3.4, offsetY = 19 },
            settings = { [0] = 2 },
        },
    },
}

Init.reason = "未运行"
Init.lastAlign = "未运行"
Init.lastCleanup = "未运行"

local LEGACY_COMBAT_CVARS = {
    floatingCombatTextCombatDamage_v2 = true,
    floatingCombatTextCombatDamage = true,
    floatingCombatTextCombatHealing_v2 = true,
    floatingCombatTextCombatHealing = true,
    floatingCombatTextDodgeParryMiss_v2 = true,
    floatingCombatTextDodgeParryMiss = true,
    floatingCombatTextCombatState_v2 = true,
    floatingCombatTextCombatState = true,
}

local function CanRead(value)
    local S = ns.Secrets
    return not (S and S.IsSecret and S.IsSecret(value))
        and not (S and S.CanRead and not S.CanRead(value))
end

local function CVarText(value)
    if not CanRead(value) then return nil end
    if type(value) == "string" or type(value) == "number" then return tostring(value) end
    return nil
end

local function SameCVar(a, b)
    a, b = CVarText(a), CVarText(b)
    if not a or not b then return false end
    local na, nb = tonumber(a), tonumber(b)
    if na and nb then return na == nb end
    return a == b
end

local function ReadCVar(name)
    return ns.Compat:ReadCVar(name)
end

local function CVarInfo(name)
    local api = _G.C_CVar
    if not api or type(api.GetCVarInfo) ~= "function" then return nil end
    local ok, value, default, _, _, locked, secure, readonly = pcall(api.GetCVarInfo, name)
    if not ok then return nil end
    return { value = value, default = default, locked = locked, secure = secure, readonly = readonly }
end

local function CurrentCVar(name)
    local value, ok = ReadCVar(name)
    if ok then return value, true end
    local info = CVarInfo(name)
    if info and CanRead(info.value) and type(info.value) ~= "nil" then return info.value, true end
    return nil, false
end

local function CVarExists(name)
    local info = CVarInfo(name)
    return info ~= nil and (type(info.value) ~= "nil" or type(info.default) ~= "nil")
end

local function WriteCVar(name, value)
    value = CVarText(value)
    if not value then return false, "原值不可读" end
    local info = CVarInfo(name)
    local S = ns.Secrets
    if info and (S.Bool(info.locked, false) or S.Bool(info.secure, false) or S.Bool(info.readonly, false)) then
        return false, "客户端禁止写入"
    end
    local api = _G.C_CVar
    local setter = api and api.SetCVar or _G.SetCVar
    if type(setter) ~= "function" then return false, "SetCVar 不可用" end
    local ok = pcall(setter, name, value)
    if not ok then return false, "写入被拒" end
    local after, known = ReadCVar(name)
    if not known or not CanRead(after) then return false, "复验值不可读" end
    if not SameCVar(after, value) then return false, "写入未生效" end
    return true
end

--- 数值漏斗：机密值 / 非数字一律不采信（12.x 判例）。
local function Num(v)
    local S = ns.Secrets
    if type(v) ~= "number" then return nil end
    if S and S.IsSecret and S.IsSecret(v) then return nil end
    return v
end

local function DeepCopy(value)
    if type(value) ~= "table" then return value end
    local out = {}
    for k, v in pairs(value) do out[DeepCopy(k)] = DeepCopy(v) end
    return out
end

--- ① 静态阶段：文件加载期就跑，不依赖暴雪 UI / SavedVariables。
---    所有模块（ActionBars / Minimap / Skins）读 ns.Layout.bottom 时拿到的都是这个值。
function Init:ApplyStatic()
    if type(ns.Layout) ~= "table" then return end
    ns.Layout.bottom = self.SETUP.bottom
end

Init:ApplyStatic()

--- CVar 到底能不能读了。
--- `C_CVar.AreCVarsLoaded` 有些 build 在登录后一直答 false —— 2026-11-26 在 1.60.1 · 71139 实测：
--- PLAYER_LOGIN 与 25 分钟后的 `/mui init status` 两次都是 false，而 GetCVar 早就读得出东西。
--- 把那个答案当"永久不可读"会让清理永远卡在等待，所以补一条等价判据：已知 CVar 读得出即可。
local function CVarsReady()
    local api = _G.C_CVar
    if api and type(api.AreCVarsLoaded) == "function" then
        local ok, loaded = pcall(api.AreCVarsLoaded)
        local S = ns.Secrets
        if ok and S and S.Bool and S.Bool(loaded, false) then return true end
    end
    -- API 说没加载（或压根没有这个 API）时，再看一次真实读数：读得出就当已经就绪。
    local value, known = ReadCVar("uiScale")
    return known and value ~= nil and CanRead(value)
end

--- 已删除模块留下的 CVar 账目必须在 Tweaks / Nameplates 接管之前结算。
--- 只恢复“当前仍是旧模块写入值”的情况；玩家改过或值机密时绝不覆盖。
function Init:CleanupLegacyCVars()
    if not CVarsReady() then
        self.lastCleanup = "等待：CVar 尚未加载"
        return false
    end

    local db = ns:DB()
    local restored, removed, deferred = 0, 0, 0
    local legacy = type(db.combatText) == "table" and db.combatText.saved
    if type(legacy) == "table" then
        local saved = {}
        for key, value in pairs(legacy) do
            if CanRead(key) and type(key) == "string" and LEGACY_COMBAT_CVARS[key] then
                saved[key] = value
            else
                removed = removed + 1
            end
        end
        legacy = saved
        for name in pairs(LEGACY_COMBAT_CVARS) do
            local original = legacy[name]
            if not CanRead(original) then
                deferred = deferred + 1
            elseif original ~= nil then
                if not CVarText(original) then
                    legacy[name] = nil
                    removed = removed + 1
                else
                    local current, known = CurrentCVar(name)
                    if not known or not CanRead(current) then
                        deferred = deferred + 1
                    elseif not CVarExists(name) or not SameCVar(current, "0") then
                        legacy[name] = nil
                        removed = removed + 1
                    else
                        local ok = WriteCVar(name, original)
                        if ok then
                            legacy[name] = nil
                            restored = restored + 1
                        else
                            deferred = deferred + 1
                        end
                    end
                end
            end
        end
        if next(legacy) == nil then
            db.combatText = nil
        else
            db.combatText = { saved = legacy }
        end
    else
        db.combatText = nil
    end

    local tweaks = type(db.tweaks) == "table" and db.tweaks or nil
    local origin = type(db.tweakOrigin) == "table" and db.tweakOrigin or nil
    if tweaks then tweaks.lootRange = nil end
    if origin then
        local original = origin.autoLootRange
        if not CanRead(original) then
            deferred = deferred + 1
        elseif original ~= nil then
            local current, known = CurrentCVar("autoLootRange")
            if not known or not CanRead(current) then
                deferred = deferred + 1
            elseif not CVarExists("autoLootRange") or not SameCVar(current, "1") then
                origin.autoLootRange = nil
                removed = removed + 1
            elseif WriteCVar("autoLootRange", original) then
                origin.autoLootRange = nil
                restored = restored + 1
            else
                deferred = deferred + 1
            end
        end
    end
    if origin and next(origin) == nil then db.tweakOrigin = nil end
    if tweaks and next(tweaks) == nil then db.tweaks = nil end

    self.lastCleanup = ("恢复 %d 条，清理 %d 条，待重试 %d 条"):format(restored, removed, deferred)
    return deferred == 0
end

--- ADDON_LOADED / PLAYER_LOGIN 先做轻量迁移；未就绪的项在事件与定时器上补试。
--- 2026-11-26 实机（1.60.1 · 71139）：只挂 MONETUI_RESTRICTION_CHANGED 一个重试口时，进城挂机
--- 25 分钟都不会有第二次尝试，`lastCleanup` 永远停在"等待：CVar 尚未加载"。所以四条都挂：
--- 进入世界 / 脱战 / 限制状态变化（这条仍留，用于副本里读不到的时机）＋ 登录后 3 s / 10 s 定时兜底。
function Init:Prepare()
    if self.cleanupComplete then return true end
    self.cleanupComplete = self:CleanupLegacyCVars()
    if not self.cleanupComplete and not self.cleanupWatching then
        self.cleanupWatching = true

        local function retry()
            if self.cleanupComplete then return end
            -- 战斗中不写 CVar，下一次脱战再算；ns:InCombat 由 Core 提供，离线桩里可能没有。
            if type(ns.InCombat) == "function" and ns:InCombat() then return end
            self:Prepare()
        end

        -- 定时兜底独立于事件：CVars 可能晚于 PLAYER_LOGIN 才落地，而进程事件里没有"CVars 好了"这一条。
        if _G.C_Timer and _G.C_Timer.After then
            _G.C_Timer.After(3, retry)
            _G.C_Timer.After(10, retry)
        end

        if ns.EventBus and ns.EventBus.Register then
            local function viaTimer()
                if _G.C_Timer and _G.C_Timer.After then
                    _G.C_Timer.After(0, retry)
                else
                    retry()
                end
            end
            pcall(ns.EventBus.Register, ns.EventBus, "PLAYER_ENTERING_WORLD", viaTimer)
            pcall(ns.EventBus.Register, ns.EventBus, "PLAYER_REGEN_ENABLED", viaTimer)
            pcall(ns.EventBus.Register, ns.EventBus, "MONETUI_RESTRICTION_CHANGED", viaTimer)
        end
    end
    return self.cleanupComplete
end

--- 只读几何诊断：聊天框底边 / 动作条底边 / 差值。
function Init:Geometry()
    local out = { bottom = self.SETUP.bottom }
    local cf = _G.ChatFrame1
    if cf and type(cf.GetBottom) == "function" then
        local ok, b = pcall(cf.GetBottom, cf)
        out.chatBottom = ok and Num(b) or nil
    end
    local bar = _G.MonetUIBar1
    if bar and type(bar.GetBottom) == "function" then
        local ok, b = pcall(bar.GetBottom, bar)
        out.barBottom = ok and Num(b) or nil
    end
    if out.chatBottom and out.barBottom then
        out.delta = out.chatBottom - out.barBottom
    end
    local em = _G.EditModeManagerFrame
    if em and type(em.GetActiveLayoutInfo) == "function" then
        local ok, cur = pcall(em.GetActiveLayoutInfo, em)
        if ok and type(cur) == "table" then
            out.layoutName = cur.layoutName
            out.layoutType = cur.layoutType
        end
    end
    return out
end

--- 按名找我们另存的布局，返回 (数组索引, layoutInfo)；找不到返回 nil。
local function FindLayout(name)
    local em = _G.EditModeManagerFrame
    if not em or type(em.layoutInfo) ~= "table"
        or type(em.layoutInfo.layouts) ~= "table" then return nil end
    for index, layout in ipairs(em.layoutInfo.layouts) do
        if type(layout) == "table" and layout.layoutName == name then return index, layout end
    end
    return nil
end

--- 是否已有我们另存的布局（防止重复新建）。
local function HasAlignedLayout(name)
    return FindLayout(name) ~= nil
end

--- 是否已经过接入确认：新标记 confirmed；老存档 chatAligned=true 兜底视为已确认，不再打扰。
local function isConfirmed(db)
    return db and (db.confirmed == true or db.chatAligned == true)
end

--- 首次接入欢迎框：自建面板，不碰暴雪 StaticPopup（本客户端无该接口）。
--- 纯自建框体，脚本槽挂在我们自己的按钮上；不写任何暴雪对象字段。
local confirmDialog
local function BuildConfirmDialog()
    if confirmDialog then return confirmDialog end
    local Widget = ns.Widget
    local panel = Widget:CreateFrame("MonetUIInitConfirm", _G.UIParent, 340, 176, "BackdropTemplate")
    panel:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 0)
    panel:EnableMouse(true)
    Widget:Theme(panel, { thickness = 1, bgAlpha = 0.92 })

    local title = Widget:Font(panel, 14, "pixel", "highlight", "LEFT")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, 16)
    title:SetText("欢迎使用 MonetUI")

    local body = Widget:Font(panel, 12, "pixel", "neutral", "LEFT")
    body:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, 12)
    body:SetPoint("RIGHT", panel, "RIGHT", -16, 0)
    body:SetWordWrap(true)
    body:SetText("将按内置基准另存一份编辑模式布局，对齐聊天框与动作条底边。\n也可稍后输入 /mui init run 重新应用。")

    local Skin = ns.Skin
    local accept = _G.CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    accept:SetSize(116, 26)
    accept:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -16, 16)
    accept:SetText("应用布局")
    if Skin then pcall(Skin.Button, Skin, accept, { size = 12, textKey = "bright" }) end

    local later = _G.CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
    later:SetSize(92, 26)
    later:SetPoint("BOTTOMRIGHT", accept, "BOTTOMLEFT", -10, 0)
    later:SetText("稍后")
    if Skin then pcall(Skin.Button, Skin, later, { size = 12 }) end

    panel.accept = accept
    panel.later = later
    confirmDialog = panel
    return panel
end

--- 弹出首次接入确认框；onAccept 在玩家点「应用布局」后跑对齐。「稍后」本次跳过、下次登录再弹。
function Init:ShowWelcomeConfirm(onAccept)
    local dlg = BuildConfirmDialog()
    dlg.accept:SetScript("OnClick", function()
        dlg:Hide()
        ns:DB().init.confirmed = true
        if onAccept then onAccept() end
    end)
    dlg.later:SetScript("OnClick", function()
        dlg:Hide()
        self.lastAlign = "跳过：等待接入确认"
    end)
    dlg:Show()
end

--- 关掉欢迎框（手动 `/mui init run` 走主动确认时调用）。
function Init:DismissConfirm()
    if confirmDialog then confirmDialog:Hide() end
end


--- 把一条种子补丁套到某个系统的 systemInfo 上。只动 anchorInfo 与 settings，
--- 不碰 isInDefaultPosition 等会被引擎读去判脏的字段（AGENTS 污染判例）。
local function PatchSystem(system, seed)
    if type(system) ~= "table" then return false end
    if seed.anchor and type(system.anchorInfo) == "table" then
        local a = system.anchorInfo
        if seed.anchor.point ~= nil then a.point = seed.anchor.point end
        if seed.anchor.relativeTo ~= nil then a.relativeTo = seed.anchor.relativeTo end
        if seed.anchor.relativePoint ~= nil then a.relativePoint = seed.anchor.relativePoint end
        if seed.anchor.offsetX ~= nil then a.offsetX = seed.anchor.offsetX end
        if seed.anchor.offsetY ~= nil then a.offsetY = seed.anchor.offsetY end
    end
    if seed.settings then
        system.settings = system.settings or {}
        for setting, value in pairs(seed.settings) do
            local entry
            for _, e in ipairs(system.settings) do
                if type(e) == "table" and e.setting == setting then entry = e break end
            end
            if entry then
                entry.value = value
            else
                table.insert(system.settings, { setting = setting, value = value })
            end
        end
    end
    return true
end

--- ② 一次性设置：把三系统（聊天框 / 法术计时器 / 失控警报）按种子落进另存布局。
---    底版永远深拷贝预设；老版本生成的同名布局先删掉再整套重建。
---    force=true 时忽略「种子已是最新」标记（`/mui init run` 手动重跑）。
function Init:AlignChatBottom(force)
    local db = ns:DB().init
    local name = self.SETUP.chatLayoutName
    local seed = self.SETUP.layoutSeed

    -- 幂等标记必须和布局实际存在性一起判（11-10 实机）：布局被玩家/编辑模式删掉，
    -- 或换账号后（Account 布局不共享），单看 chatAligned=true 会永久跳过重建，
    -- 表现就是「标记已对齐、lastAlign=未运行、聊天框却回到 145」。
    local existingIndex = FindLayout(name)
    local layoutExists = existingIndex ~= nil
    local upToDate = layoutExists and db.layoutSeed == seed
    if not force and upToDate then
        self.lastAlign = "跳过：布局已是当前种子"
        return false, self.lastAlign
    end
    if db.chatAligned and not layoutExists then
        db.chatAligned = false   -- 布局不在，清标记让本次重建
        db.layoutSeed = 0
    end
    if (_G.InCombatLockdown and _G.InCombatLockdown())
        or (_G.UnitAffectingCombat and _G.UnitAffectingCombat("player")) then
        self.lastAlign = "跳过：战斗中"
        return false, self.lastAlign
    end

    local C, em = _G.C_EditMode, _G.EditModeManagerFrame
    if not (C and em and type(em.SaveLayouts) == "function"
        and type(em.GetActiveLayoutInfo) == "function"
        and type(C.OnLayoutAdded) == "function" and _G.Enum
        and _G.Enum.EditModeSystem and _G.Enum.EditModeLayoutType) then
        self.lastAlign = "跳过：编辑模式 API 未就绪"
        return false, self.lastAlign
    end

    local okCur, cur = pcall(em.GetActiveLayoutInfo, em)
    if not okCur or type(cur) ~= "table" or type(cur.systems) ~= "table" then
        self.lastAlign = "跳过：布局数据未就绪"
        return false, self.lastAlign
    end
    -- 不覆盖玩家自定义：激活的是别的 Account/Character 布局时，不替他改整套布局。
    -- 激活的是我们自己那份旧种子布局除外 —— 下面会删掉重建。
    local activeIsOurs = layoutExists and cur.layoutName == name
    if cur.layoutType ~= _G.Enum.EditModeLayoutType.Preset and not activeIsOurs then
        db.chatAligned = true
        self.lastAlign = "跳过：当前是玩家自定义布局（不覆盖）"
        return false, self.lastAlign
    end

    -- 底版：优先取预设布局，不继承旧 MonetUI 布局里可能残留的偏差；
    -- 预设列表拿不到才退回当前激活布局。
    local base
    if type(em.layoutInfo) == "table" and type(em.layoutInfo.layouts) == "table" then
        for _, layout in ipairs(em.layoutInfo.layouts) do
            if type(layout) == "table" and layout.layoutType == _G.Enum.EditModeLayoutType.Preset then
                base = layout
                break
            end
        end
    end
    if not base then base = cur end

    local newLayout = DeepCopy(base)
    newLayout.layoutIndex = nil       -- 用户布局没有这个字段，插入时按末尾索引分配

    local E = _G.Enum.EditModeSystem
    local seedMap = {}
    local patches = self.SETUP.layoutSeedPatches
    if E then
        if E.TimerBars and patches.TimerBars then seedMap[E.TimerBars] = patches.TimerBars end
        if E.LossOfControl and patches.LossOfControl then seedMap[E.LossOfControl] = patches.LossOfControl end
    end

    local chat
    for _, system in ipairs(newLayout.systems) do
        if type(system) == "table" then
            if system.system == E.ChatFrame then
                chat = system
                if type(chat.anchorInfo) == "table" then
                    -- 只改一条：底边偏移。水平位置、锚点方向沿用预设。
                    chat.anchorInfo.offsetY = self.SETUP.bottom
                end
            elseif seedMap[system.system] then
                PatchSystem(system, seedMap[system.system])
            end
        end
    end
    if not chat or type(chat.anchorInfo) ~= "table" then
        self.lastAlign = "跳过：预设里没有 ChatFrame 的 anchorInfo"
        return false, self.lastAlign
    end

    -- **不要写 systemInfo.isInDefaultPosition**：AGENTS / HANDOFF §3.1 点名它是
    -- 编辑模式会读的脏值，addon 替玩家写会把 secureexecuterange 整条执行带脏
    -- （oldR / outOfRange 机密值报错）。ApplySystemAnchor 用的是 anchorInfo，
    -- 保留预设原值 true 即可，编辑模式里也仍显示「默认位置」。

    -- 低层级持久化：不走 MakeNewLayout —— 它内部依赖 highestLayoutIndexByType 下拉表，
    -- 该表只在进入编辑模式后才建成，headless 登录当拍为 nil 会直接抛「attempt to index」。
    -- 复刻它的安全步骤：清掉旧同名 → 插进 layoutInfo → SaveLayouts → OnLayoutAdded。
    local layouts = em.layoutInfo.layouts
    for i = #layouts, 1, -1 do
        if type(layouts[i]) == "table" and layouts[i].layoutName == name then
            table.remove(layouts, i)
        end
    end
    local newLayoutIndex = #layouts + 1
    newLayout.layoutType = _G.Enum.EditModeLayoutType.Account
    newLayout.layoutName = name
    table.insert(layouts, newLayoutIndex, newLayout)

    local okMake, makeErr = pcall(em.SaveLayouts, em)
    if okMake then
        pcall(C.OnLayoutAdded, newLayoutIndex, true, false)
    end
    if not okMake then
        db.chatAligned = false
        db.layoutSeed = 0
        self.lastAlign = "失败：SaveLayouts " .. tostring(makeErr)
        return false, self.lastAlign
    end

    -- 实机判例（2026-11-10）：PLAYER_LOGIN 阶段暴雪布局系统还没就绪，保存会被丢弃
    -- （激活布局仍是预设、聊天框回 145）。所以必须以 C API 的读回结果为准，不能只看 pcall 成功。
    local okSaved, saved = pcall(C.GetLayouts)
    local persisted = false
    if okSaved and saved and type(saved.layouts) == "table" then
        for _, layout in ipairs(saved.layouts) do
            if type(layout) == "table" and layout.layoutName == name then
                persisted = true
                break
            end
        end
    end
    if not persisted then
        db.chatAligned = false
        db.layoutSeed = 0
        self.lastAlign = "失败：布局未保存（编辑模式尚未就绪）"
        return false, self.lastAlign
    end

    -- OnLayoutAdded 的 activateNewLayout 早期可能没把布局切过来 ⇒ 存下了却没激活。
    -- 显式按内部索引激活一次。
    if type(em.layoutInfo) == "table" and type(em.layoutInfo.layouts) == "table" then
        for index, layout in ipairs(em.layoutInfo.layouts) do
            if type(layout) == "table" and layout.layoutName == name then
                pcall(C.SetActiveLayout, index)
                break
            end
        end
    end

    -- 布局确实存下了才打标记，别再建第二份。
    db.chatAligned = true
    db.layoutSeed = seed
    self.lastAlign = "已另存并激活布局 " .. name

    if _G.C_Timer and _G.C_Timer.After then
        _G.C_Timer.After(0, function()
            local g = self:Geometry()
            if g.chatBottom and g.barBottom and math.abs(g.chatBottom - g.barBottom) <= 2 then
                ns:DevPrint(string.format("启动设置：聊天框底边已与动作条对齐（%.0f / %.0f）。",
                    g.chatBottom, g.barBottom))
            else
                ns:DevPrint(string.format(
                    "启动设置：布局 %s 已激活，但本帧聊天框底边 %.0f / 动作条 %.0f；/reload 后再用 /mui init status 复核。",
                    name, g.chatBottom or -1, g.barBottom or -1))
            end
        end)
    end
    return true, self.lastAlign
end

--- ③ 放行门闸 + 暴雪侧设置。
---    静态基线在文件加载期就已固定，模块不依赖聊天框位置，所以这里先放行
---    StartModules（各模块拿到的第一份几何就是最终值，不需要运行期重贴）。
---    布局这一项必须等暴雪 EditMode 就绪：实机验证 PLAYER_LOGIN 阶段保存
---    会被静默丢弃，进世界之后再调才稳定。
function Init:Run(onReady)
    self:ApplyStatic()
    self:Prepare()
    self.reason = "模块启动任务已排队"
    if ns.Async and type(ns.Async.Run) == "function" then
        local job = ns.Async:Run(function()
            self.reason = "模块初始化中（异详见 Async 日志）"
            if onReady then onReady() end
            self.reason = "模块已放行"
        end, nil, "启动:模块初始化")
        if job then
            self.startJob = job
        elseif onReady then
            local ok, err = pcall(onReady)
            self.reason = ok and "模块已放行" or ("模块启动异常：" .. tostring(err))
        else
            self.reason = "模块已放行"
        end
    elseif onReady then
        local ok, err = pcall(onReady)
        self.reason = ok and "模块已放行" or ("模块启动异常：" .. tostring(err))
    else
        self.reason = "模块已放行"
    end

    self.attempts = 0
    local try
    try = function()
        local db = ns:DB().init
        if db.chatAligned and HasAlignedLayout(self.SETUP.chatLayoutName)
            and db.layoutSeed == self.SETUP.layoutSeed then
            -- 状态要如实说"这一项已经做完"，否则 `/mui init status` 一直显示「上次对齐：未运行」，
            -- 看着像没做（2026-11-26 实机即如此）。
            self.lastAlign = "跳过：布局已是当前种子"
            return
        end
        self.attempts = self.attempts + 1
        if self.attempts > 2 then
            self.lastAlign = self.lastAlign .. "；自动重试已用尽，可手动 /mui init run"
            return
        end
        local ok, why = pcall(self.AlignChatBottom, self, false)
        if not ok then
            self.lastAlign = "异常：" .. tostring(why)
        end
        -- 没真正落种子就继续重试（就绪门 / 保存失败都算未完成），别被旧 chatAligned 标记挡住。
        local after = ns:DB().init
        local done = after.chatAligned == true and after.layoutSeed == self.SETUP.layoutSeed
        if not done and _G.C_Timer and _G.C_Timer.After then
            _G.C_Timer.After(1, try)
        end
    end

    local scheduled = false
    local function schedule()
        if scheduled then return end
        scheduled = true
        local fire = function()
            -- 首次接入：先弹确认框，玩家点「应用布局」再跑对齐；「稍后」本次跳过、下次登录再弹。
            -- 已确认（或老存档已对齐）直接走现有对齐门闸。
            if isConfirmed(ns:DB().init) then
                try()
            else
                self:ShowWelcomeConfirm(try)
            end
        end
        if _G.C_Timer and _G.C_Timer.After then
            _G.C_Timer.After(0.2, fire)   -- 进世界后再让一帧，等布局系统收尾
        else
            fire()
        end
    end

    if ns.EventBus and ns.EventBus.Register then
        pcall(ns.EventBus.Register, ns.EventBus, "PLAYER_ENTERING_WORLD", schedule)
    end
    -- 事件已经错过（读图 / 计时器异常）时的兜底，绝不让设置永远不做。
    if _G.C_Timer and _G.C_Timer.After then
        _G.C_Timer.After(3, schedule)
    else
        schedule()
    end
end

--- `/mui init status` 的输出。
function Init:Status()
    local g = self:Geometry()
    local db = ns:DB().init
    ns:Print(string.format("|cffffd100启动设置|r：基线 %d，放行=%s，已确认=%s，标记=%s，种子=%d/%d",
        self.SETUP.bottom, tostring(self.reason), tostring(isConfirmed(db)),
        tostring(db.chatAligned == true),
        tonumber(db.layoutSeed) or 0, self.SETUP.layoutSeed))
    ns:Print(string.format("  聊天框底边 %s / 动作条底边 %s / 差值 %s",
        tostring(g.chatBottom or "读不到"), tostring(g.barBottom or "读不到"),
        tostring(g.delta or "读不到")))
    ns:Print(string.format("  当前布局 %s（type=%s）；对齐布局 %s 存在=%s；上次对齐：%s",
        tostring(g.layoutName or "读不到"), tostring(g.layoutType or "读不到"),
        tostring(self.SETUP.chatLayoutName), tostring(HasAlignedLayout(self.SETUP.chatLayoutName)),
        tostring(self.lastAlign)))
    ns:Print("  旧 CVar 清理：" .. tostring(self.lastCleanup))
end
