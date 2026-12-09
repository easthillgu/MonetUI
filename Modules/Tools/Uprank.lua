-- Modules/Tools/Uprank.lua
-- 自动升阶：学会更高阶法术后，把动作条上同名低阶换成高阶（脱战 + 空光标才写槽）。
-- 机制参考 EllesmereUIForeverEssentials_Uprank.lua（只取机制，不抄代码）：
--   事件只标记 → 下一拍合并检查 → 与「按角色记忆的最高阶」做差 → 只换升了阶的名字。
--   首次扫描全升；之后故意放的低阶不动（记忆已存）。宠物条跟随宠物法术书原生更新，不在此处理。
-- API（1.60 快照已核）：C_SpellBook.GetNumSpellBookSkillLines / GetSpellBookSkillLineInfo /
--   GetSpellBookItemType / IsSpellBookItemPassive / IsSpellBookItemLowRank / GetSpellBookItemInfo /
--   FindSpellBookSlotForSpell / IsSpellKnown；C_Spell.GetSpellName / GetSpellSubtext / PickupSpell。
--   GetActionInfo / PlaceAction / ClearCursor / GetCursorInfo 是运行期老全局（文档快照不收，
--   与 RegisterStateDriver 同类，本仓 DragDrop/Button 已在用），调用点存在性护卫。
-- 纪律：写槽三件（PickupSpell/PlaceAction/ClearCursor）受保护 ⇒ ns:InCombat() 排队 ns:AfterCombat；
--   光标拿着东西时等 CURSOR_CHANGED 清空再写，绝不抢玩家光标。

local ADDON_NAME, ns = ...

local M = { name = "Uprank" }
ns.Uprank = M

local EventBus = ns.EventBus

local MAX_ACTION_SLOT = 180   -- 经典动作槽上限（12 条 × 12 + 额外页；Ellesmere 同值）

local learned = {}            -- spellID -> true（LEARNED_SPELL_IN_SKILL_LINE 标记）
local pending = {}            -- 法术名 -> true（等脱战换槽）
local top = {}                -- 法术名 -> 最高阶 spellID（复用读表）
local counts = {}             -- spellID -> 换了几格（汇报用）
local queued = false          -- 下一拍检查已排
local wantScan = false
local cursorWait = false

local function Queue()
    if queued then return end
    queued = true
    local after = _G.C_Timer and _G.C_Timer.After
    if after then
        after(0, function() M:Check() end)
    else
        queued = false
    end
end

-- ---------------------------------------------------------------- 读法术书

--- 全书最高阶（name -> spellID）。跳过被动 / 低阶 / 非本专精线。读不出返回 false。
local function ReadTop()
    local SB = _G.C_SpellBook
    local bank = _G.Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
    local itemType = _G.Enum and Enum.SpellBookItemType and Enum.SpellBookItemType.Spell
    if not (SB and SB.GetNumSpellBookSkillLines and bank and itemType) then return false end
    wipe(top)
    local ok = pcall(function()
        for line = 1, SB.GetNumSpellBookSkillLines() do
            local li = SB.GetSpellBookSkillLineInfo(line)
            if li and not li.offSpecID then
                for slot = li.itemIndexOffset + 1, li.itemIndexOffset + li.numSpellBookItems do
                    if SB.GetSpellBookItemType(slot, bank) == itemType
                       and not SB.IsSpellBookItemPassive(slot, bank)
                       and not SB.IsSpellBookItemLowRank(slot, bank) then
                        local info = SB.GetSpellBookItemInfo(slot, bank)
                        if info and info.spellID and info.name then
                            top[info.name] = info.spellID
                        end
                    end
                end
            end
        end
    end)
    return ok
end

--- 按角色记忆的最高阶表（db.uprankKnown[guid]）。GUID 未载入返回 nil（这一轮不升阶，
--- 否则每次登录都成"首次扫描"，会把故意放的低阶反复顶掉）。
local function Known()
    local guid = _G.UnitGUID and _G.UnitGUID("player")
    if type(guid) ~= "string" or guid == "" then return nil end
    local db = ns:DB()
    db.uprankKnown = db.uprankKnown or {}
    local mine = db.uprankKnown[guid]
    if not mine then
        mine = {}
        db.uprankKnown[guid] = mine
    end
    return mine
end

--- 新学的法术逐个探：还在书里且是最高阶 ⇒ 只标记这个名字；有一个探不到 ⇒ 整书重读。
local function ProbeLearned(known)
    local SB = _G.C_SpellBook
    local CS = _G.C_Spell
    local bank = _G.Enum and Enum.SpellBookSpellBank and Enum.SpellBookSpellBank.Player
    if not (SB and SB.FindSpellBookSlotForSpell and CS and CS.GetSpellName and bank) then
        return false
    end
    for id in pairs(learned) do
        local okN, name = pcall(CS.GetSpellName, id)
        local okS, slot, slotBank = pcall(SB.FindSpellBookSlotForSpell, id)
        if not (okN and name and okS and slot) then return false end
        if slotBank == bank
           and not SB.IsSpellBookItemPassive(slot, bank)
           and not SB.IsSpellBookItemLowRank(slot, bank)
           and known[name] ~= id then
            known[name] = id
            pending[name] = true
        end
    end
    return true
end

-- ---------------------------------------------------------------- 换槽

local function Report()
    local CS = _G.C_Spell
    for id, count in pairs(counts) do
        local okN, name = pcall(CS and CS.GetSpellName or function() end, id)
        local okR, rank = pcall(CS and CS.GetSpellSubtext or function() end, id)
        local label = (okN and name or "?") .. (okR and rank and rank ~= "" and ("（" .. rank .. "）") or "")
        ns:Print("自动升阶：" .. label .. " 换了 " .. count .. " 个动作槽。")
    end
end

local function UprankPending()
    if not ReadTop() then wipe(pending); return end
    local SB = _G.C_SpellBook
    local CS = _G.C_Spell
    local GetActionInfo, PlaceAction, ClearCursor = _G.GetActionInfo, _G.PlaceAction, _G.ClearCursor
    local PickupSpell = CS and CS.PickupSpell
    if not (SB and SB.IsSpellKnown and CS and CS.GetSpellName and GetActionInfo and PlaceAction and PickupSpell) then
        wipe(pending)
        return
    end
    wipe(counts)
    for action = 1, MAX_ACTION_SLOT do
        local ok, kind, id = pcall(GetActionInfo, action)
        if ok and kind == "spell" and type(id) == "number" then
            local okN, name = pcall(CS.GetSpellName, id)
            local new = okN and name and pending[name] and top[name]
            -- IsSpellKnown(旧 id)：玩家自己会的才换；宠物法术摆在条上的（玩家不会）跳过。
            if new and new ~= id and SB.IsSpellKnown(id) then
                local okP = pcall(PickupSpell, new)
                if okP then
                    pcall(PlaceAction, action)
                    if ClearCursor then pcall(ClearCursor) end
                    counts[new] = (counts[new] or 0) + 1
                end
            end
        end
    end
    wipe(pending)
    Report()
end

local function Flush()
    if not next(pending) then return end
    if ns:InCombat() then
        ns:AfterCombat("uprank", Flush)
        return
    end
    if _G.GetCursorInfo and _G.GetCursorInfo() then
        cursorWait = true   -- CURSOR_CHANGED 清空后再来（Initialize 里常驻一个轻 handler）
        return
    end
    cursorWait = false
    UprankPending()
end

-- ---------------------------------------------------------------- 检查（事件标记 → 下一拍合并）

function M:Check()
    queued = false
    if not ns:IsModuleEnabled("Uprank") then
        wipe(learned); wipe(pending)
        wantScan = false
        return
    end
    local known = Known()
    if next(learned) then
        if known then
            if not ProbeLearned(known) then wantScan = true end
        else
            wantScan = true
        end
        wipe(learned)
    end
    if wantScan and known and ReadTop() then
        for name, id in pairs(top) do
            if known[name] ~= id then
                pending[name] = true
                known[name] = id
            end
        end
    end
    wantScan = false
    Flush()
end

-- ---------------------------------------------------------------- 生命周期

function M:Initialize()
    if not EventBus then return end
    EventBus:Register("LEARNED_SPELL_IN_SKILL_LINE", function(_, spellID)
        if type(spellID) == "number" then
            learned[spellID] = true
            Queue()
        end
    end)
    EventBus:Register("SPELLS_CHANGED", function()
        Queue()
    end)
    -- 登录只发生一次且模块跨帧初始化：走 ns:OnLogin（已派发就当场跑）。此时法术书已就绪，
    -- 直接排一次全量扫描；之后 SPELLS_CHANGED 只做增量。
    if ns.OnLogin then
        ns:OnLogin(function()
            wantScan = true
            Queue()
        end)
    end
    EventBus:Register("CURSOR_CHANGED", function()
        if cursorWait and _G.GetCursorInfo and not _G.GetCursorInfo() then
            cursorWait = false
            Flush()
        end
    end)
end

function M:SetEnabled(value)
    if value then
        wantScan = true
        Queue()
    else
        wipe(learned); wipe(pending)
        wantScan = false
        cursorWait = false
    end
end

-- ---------------------------------------------------------------- 自查（`/mui uprank [scan|reset]`）

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    if sub == "scan" then
        wantScan = true
        Queue()
        ns:Print("自动升阶：已排一次全量扫描（脱战 + 空光标时换槽）。")
        return true
    elseif sub == "reset" then
        local guid = _G.UnitGUID and _G.UnitGUID("player")
        local db = ns:DB()
        if type(guid) == "string" and db.uprankKnown then
            db.uprankKnown[guid] = nil
        end
        ns:Print("自动升阶：本角色记忆已清，下次扫描按首次全升。")
        return true
    elseif sub ~= "" and sub ~= "probe" and sub ~= "diag" then
        return false
    end

    local known = Known()
    local n = 0
    if known then for _ in pairs(known) do n = n + 1 end end
    local p = 0
    for _ in pairs(pending) do p = p + 1 end
    ns:Print("自动升阶：开关=" .. (ns:IsModuleEnabled("Uprank") and "开" or "关")
        .. " | 已记忆法术=" .. n .. " | 待换=" .. p
        .. " | 战斗中=" .. (ns:InCombat() and "是" or "否")
        .. " | 光标占用=" .. ((_G.GetCursorInfo and _G.GetCursorInfo()) and "是" or "否"))
    ns:Print("API：C_SpellBook=" .. (type(_G.C_SpellBook) == "table" and "存在" or "不存在")
        .. " | GetActionInfo=" .. (type(_G.GetActionInfo) == "function" and "存在" or "不存在")
        .. " | PlaceAction=" .. (type(_G.PlaceAction) == "function" and "存在" or "不存在"))
    ns:Print("  ⇒ /mui uprank scan 强制全量扫描；/mui uprank reset 清本角色记忆。")
    return true
end

ns:Register("Uprank", M)