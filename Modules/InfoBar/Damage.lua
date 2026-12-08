-- Modules/InfoBar/Damage.lua
-- 信息条「DPS」格：常显**自己**的每秒伤害，左键在旁边展开/收起一个小面板，列出本次战斗里**所有参战者**
-- （队伍 / 团队 / 自己）的 DPS —— 就是暴雪内置伤害统计的那份数据。
--
-- 数据来源只有一个：`C_DamageMeter.GetCombatSessionFromType(Current, Dps)` 的 `combatSources` 数组
-- （暴雪自己的 `DamageMeterSessionWindow:BuildDataProvider` 读的就是它；引擎已经按总量排好序）。
-- 本客户端 12.x 起插件拿不到 CLEU，自己统计不可行；这套 API 在战斗中返回**机密值**，所以：
--   · 数值一律 `SetFormattedText("%.0f", v)`（C 侧格式化，Lua 不做除法、不做万位缩写、不比大小）；
--   · 排序不自己排（`<` 比机密数字会被拦）—— 直接用引擎给的顺序；
--   · 名字先用 `Secrets.CanRead` 判，读不了就 `pcall(SetText, 名字)` 直接交给客户端（它会自己判断），
--     再不行就留空 —— 名字丢一行，比整块报错强。
-- 面板是我们**自己的框**（UIParent 的子框、锚在格子上）：不用安全模板、不碰暴雪窗口的 Show/Hide，
-- 所以不需要玩家先在编辑模式里打开统计窗，也不写任何 CVar。

local ADDON_NAME, ns = ...

local M       = ns.InfoBar
local Widget  = ns.Widget
local Secrets = ns.Secrets

local KEY   = "dps"
-- 数字轨样本：条上那一格最多到这里（再长就被裁，宁可裁也不让信息条左右抖）。
local SAMPLE = "DPS 999.9K"

local MAX_ROWS = 5      -- 展开面板最多列几行（再多条上也读不过来）
local ROW_H    = 14
local PANEL_W  = 172
local PANEL_PAD = 6

--- 枚举取值：Enum 缺失时退回文档里的数字（Dps = 1 / Current = 1），不写死成"读不到就不显示"。
local function DpsType()
    local e = Enum and Enum.DamageMeterType
    if e and e.Dps ~= nil then return e.Dps end
    return 1
end

local function CurrentSession()
    local e = Enum and Enum.DamageMeterSessionType
    if e and e.Current ~= nil then return e.Current end
    return 1
end

--- 本场战斗会话。第二个返回值区分"调用被拒"和"确实没数据"：被拒时保留上一拍读数，别让格子一闪一闪。
local function Session()
    local api = C_DamageMeter
    if type(api) ~= "table" or type(api.GetCombatSessionFromType) ~= "function" then return nil, false end
    local ok, session = pcall(api.GetCombatSessionFromType, CurrentSession(), DpsType())
    if not ok then return nil, false end
    if type(session) ~= "table" then return nil, true end
    return session, true
end

--- 万位缩写只走暴雪自带的 `AbbreviateLargeNumbers`（纯数字入参）；没有就退回整数。
local function Abbrev(n)
    local abbreviate = _G.AbbreviateLargeNumbers
    if type(abbreviate) == "function" then
        local ok, text = pcall(abbreviate, n)
        if ok and type(text) == "string" then return text end
    end
    return tostring(math.floor(n))
end

--- `tonumber` 本身**就是**一次数值转换：对机密值调用会被客户端拦成
--- `attempt to perform numeric conversion on a secret number value`（2026-12-08 实机，正好是这里），
--- 而且 `Secrets.CanRead`（canaccessvalue）对这种值照样答 true —— 查询式门不可信（AGENTS 有判例）。
--- 所以只有一条路：**把它包在 pcall 里试**，成功才算可读。
local function PlainNumber(value)
    if value == nil then return nil end
    local ok, n = pcall(tonumber, value)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

--- 把一个"可能是机密数字"的值写进 FontString。
--- 可读：正常缩写；机密：交给 C 侧 `SetFormattedText`（不做任何 Lua 算术）。
--- 返回值：true = 写下去了。
local function WriteNumber(fs, value, fmt)
    if not fs or value == nil then return false end
    local n = PlainNumber(value)
    if n then
        fs:SetText(Abbrev(n))
        return true
    end
    if type(fs.SetFormattedText) ~= "function" then return false end
    return (pcall(fs.SetFormattedText, fs, fmt or "%.0f", value))
end

--- 从会话里找自己那一条。
---
--- **关键结构差异（1.60.1 · 71309 实测，2026-12-08）**：
--- `GetCombatSessionSourceFromType` 返回的是 `DamageMeterCombatSessionSource` = `{ combatSpells, maxAmount,
--- totalAmount }` —— **没有** `name`、没有 `amountPerSecond`、没有 `isLocalPlayer`；而 `combatSources` 数组里
--- 每条是 `DamageMeterCombatSource`（`name` / `amountPerSecond` / `totalAmount` / `isLocalPlayer` 都有）。
--- 所以单源那条只能当"自己在场次里有数据"的存在性判据（拿它的 `totalAmount` 兜底显示），
--- **显示用的名字和 DPS 必须回到数组里取**。
---
--- 数组里定位自己：非受限时按 `isLocalPlayer` 扫一遍（权威，顺手把下标记下来）；
--- 战斗里那个布尔是机密、不能拿来分支，所以**沿用上一次拿到的下标**（同场战斗里引擎的顺序是固定的，
--- 开怪前那一拍刚扫过）。会话重置 / 重登时清缓存。
local selfIndex, selfName, lastSessionRef

local function ClearSelfCache()
    selfIndex, selfName, lastSessionRef = nil, nil, nil
end
M.ResetSelfCache = ClearSelfCache

local function SingleSource(guid)
    local api = C_DamageMeter
    if type(api) ~= "table" or type(api.GetCombatSessionSourceFromType) ~= "function" then return nil end
    if not guid then return nil end
    local ok, source = pcall(api.GetCombatSessionSourceFromType, CurrentSession(), DpsType(), guid)
    if ok and type(source) == "table" then return source end
    return nil
end

--- 返回：自己那条（数组条目，带 name/amountPerSecond）或 nil；第二个返回值是"是否来自数组"。
local function SelfEntry(session)
    local sources = session and session.combatSources
    if type(sources) ~= "table" then return nil, false end

    if not ns:IsRestricted() then
        for i = 1, #sources do
            local entry = sources[i]
            if type(entry) == "table" and Secrets.Bool(entry.isLocalPlayer, false) then
                selfIndex = i
                local n = entry.name
                if type(n) == "string" then selfName = n end
                return entry, true
            end
        end
        -- 非受限但没扫到（自己不在本场数据里 / 布尔读不到）：别拿旧下标乱指人。
        selfIndex = nil
        return nil, false
    end

    local cached = selfIndex and sources[selfIndex]
    if type(cached) == "table" then return cached, true end
    return nil, false
end

-- ---------------------------------------------------------------- 条上那一格

local function Update(block)
    local session, answered = Session()
    if not answered then
        return                       -- 调用被拒：保留上一拍读数，不清空
    end
    if not session then
        M:SetText(block, "")
        return
    end

    local source, fromArray = SelfEntry(session)
    local aps
    local label = "DPS"
    if fromArray and source then
        aps = source.amountPerSecond
        if aps == nil then
            aps, label = source.sessionTotalAmount, "伤害"
        end
        if aps == nil then
            aps, label = source.totalAmount, "伤害"
        end
    else
        -- 数组里认不出自己（战斗里还没有下标缓存）：只能拿单源结构的会话总量兜底，
        -- 那上面没有 amountPerSecond，所以标签必须换成「伤害」而不是冒充 DPS。
        local single = SingleSource(UnitGUID("player"))
        aps, label = single and single.totalAmount, "伤害"
    end

    if aps == nil then
        M:SetText(block, "")
        return
    end

    local n = PlainNumber(aps)
    if n then
        M:SetText(block, label .. " " .. Abbrev(n))
        return
    end

    -- 机密（战斗中）：先落可见状态（M:SetText 的差异写入要比较字符串，机密值一进比较就是拦），
    -- 再由 C 侧格式化把数字写进去。长度轨由 trackSample 顶着。
    M:SetText(block, label)
    local fs = block.text
    if fs and type(fs.SetFormattedText) == "function" then
        pcall(fs.SetFormattedText, fs, label .. " %.0f", aps)
    end
end

-- ---------------------------------------------------------------- 展开的"队伍 DPS"面板

local panel, rowName, rowValue, emptyText

local function AnchorPanel(block)
    if not panel or not block.frame then return end
    panel:ClearAllPoints()
    local top = M:GetSetting("anchorTop")
    if top then
        -- 条在屏幕顶：面板挂到格子下面
        panel:SetPoint("TOPLEFT", block.frame, "BOTTOMLEFT", 0, -2)
    else
        panel:SetPoint("BOTTOMLEFT", block.frame, "TOPLEFT", 0, 2)
    end
end

local function CreatePanel(block)
    if panel then return panel end

    panel = CreateFrame("Frame", "MonetUIDpsList", _G.UIParent, "BackdropTemplate")
    panel:SetSize(PANEL_W, MAX_ROWS * ROW_H + PANEL_PAD * 2)
    panel:SetFrameStrata("BACKGROUND")
    -- 压在信息条之上（条是 BACKGROUND 1 层）；同档时创建晚的在上，这里再显式抬一层更稳。
    panel:SetFrameLevel(20)
    Widget:Theme(panel, { thickness = 1, bgAlpha = 0.92, borderAlpha = 1 })
    panel:EnableMouse(false)
    panel:Hide()

    rowName, rowValue = {}, {}
    for i = 1, MAX_ROWS do
        local name = Widget:Font(panel, 10, "pixel", "border", "LEFT")
        name:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, -(PANEL_PAD + (i - 1) * ROW_H))
        name:SetWidth(PANEL_W - PANEL_PAD * 2 - 64)
        name:SetJustifyH("LEFT")
        name:SetWordWrap(false)
        rowName[i] = name

        local value = Widget:Font(panel, 10, "pixel", "border", "RIGHT")
        value:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -PANEL_PAD, -(PANEL_PAD + (i - 1) * ROW_H))
        value:SetWidth(60)
        value:SetJustifyH("RIGHT")
        rowValue[i] = value
    end

    -- 空态：没进过战斗 / 本场没有数据时，点开也得有反馈（否则就是"点了一下什么都没有"）。
    emptyText = Widget:Font(panel, 10, "pixel", "muted", "LEFT")
    emptyText:SetPoint("TOPLEFT", panel, "TOPLEFT", PANEL_PAD, -PANEL_PAD)
    emptyText:SetText("本场暂无伤害数据")
    emptyText:Hide()

    AnchorPanel(block)
    return panel
end

--- 重画面板：按引擎给的顺序取前 MAX_ROWS 条，自己那条用更亮的色。
--- 全行都走"读不到就 pcall 交给客户端"，任何一行的失败只影响这一行。
local function RefreshPanel(block)
    if not panel or not panel:IsShown() then return end

    local session, answered = Session()
    if not answered then return end       -- 调用被拒（战斗里的受限读）：保留上一拍，不把面板刷空

    local sources = session and session.combatSources
    local shown = 0
    if type(sources) == "table" then
        for i = 1, math.min(#sources, MAX_ROWS) do
            local source = sources[i]
            local name, value = rowName[i], rowValue[i]
            if type(source) == "table" and name and value then
                shown = shown + 1

                -- 名字：**不判类型、不比空串**（机密串在战斗里 `~= ""` 也会被拦），一律 pcall 交给客户端写；
                -- 写不进去就留空 —— 丢一行名字，不丢整块。
                local sourceName = source.name
                if sourceName ~= nil then
                    if not pcall(name.SetText, name, sourceName) then name:SetText("") end
                else
                    name:SetText("")
                end

                -- 自己那一条换亮色，队伍其余用中性色。战斗里 `isLocalPlayer` 是机密布尔（判不了），
                -- 用上一条路记下的下标顶替；两条都没有就按"不是自己"处理（只是颜色差）。
                local mine = (selfIndex == i) or Secrets.Bool(source.isLocalPlayer, false)
                Widget:ColorText(name, mine and "edge" or "muted")

                local aps = source.amountPerSecond
                if aps == nil then aps = source.sessionTotalAmount end
                if not WriteNumber(value, aps, "%.0f") then value:SetText("") end
                Widget:ColorText(value, mine and "edge" or "muted")

                name:Show()
                value:Show()
            end
        end
    end

    for i = shown + 1, MAX_ROWS do
        if rowName[i] then rowName[i]:Hide() end
        if rowValue[i] then rowValue[i]:Hide() end
    end

    if emptyText then emptyText:SetShown(shown == 0) end
    panel:SetHeight(math.max(1, shown) * ROW_H + PANEL_PAD * 2)
end

local function TogglePanel(block)
    if panel and panel:IsShown() then
        panel:Hide()
        return
    end
    CreatePanel(block)
    AnchorPanel(block)
    RefreshPanel(block)
    panel:Show()
end

-- ---------------------------------------------------------------- 注册

local function Tooltip()
    local tip = _G.GameTooltip
    if not tip or type(tip.AddLine) ~= "function" then return end
    local cr, cg, cb = ns.Color:GetBorder()
    pcall(tip.AddLine, tip, "左键：展开 / 收起队伍 DPS", cr, cg, cb)
    pcall(tip.AddLine, tip, "数据来自暴雪内置伤害统计（本场战斗会话）。", cr, cg, cb)
end

local dpsBlock = M:RegisterBlock({
    key         = KEY,
    label       = "伤害（DPS）",
    -- 摆在中间那一组（和时钟同组），并且**常显**：不参与悬停淡出（`always` 的唯一判据在 ApplyColors）。
    -- 组内顺序 = 注册顺序，我们比 Blocks.lua 晚加载 ⇒ 注册完再把自己挪到组内最左（见下）。
    position    = "CENTER",
    always      = true,
    trackSample = SAMPLE,
    -- 会话刷新在战斗里每几秒一发，去抖到 0.5s：一条战斗里也就读到需要的那个频率。
    events      = {
        "DAMAGE_METER_CURRENT_SESSION_UPDATED",
        "DAMAGE_METER_COMBAT_SESSION_UPDATED",
        "DAMAGE_METER_RESET",
        "PLAYER_ENTERING_WORLD",
        "PLAYER_REGEN_ENABLED",
    },
    eventDelay  = 0.5,
    update      = Update,
    -- 条上那格显示时才跑：面板开着就顺带重画一遍（秒级，够用；事件路径负责"刚打完一跳"）。
    onUpdate    = function(block)
        if panel and panel:IsShown() then RefreshPanel(block) end
    end,
    tooltip     = Tooltip,
    onClick     = function(block, button)
        if button == "LeftButton" then TogglePanel(block) end
    end,
})

--- 组内排序：`Relayout` 的 CENTER 组按 `blocks` 表的顺序从左到右摆，所以"时间的左侧"= 在表里排到
--- 第一个 CENTER 块之前。只动我们自己的 `M.blocks`（纯 Lua 表，不是暴雪对象），窗口还没建（加载期）。
if dpsBlock then
    local list = M.blocks
    for i = #list, 1, -1 do
        if list[i] == dpsBlock then table.remove(list, i) break end
    end
    local insertAt = #list + 1
    for i = 1, #list do
        if list[i].position == "CENTER" then
            insertAt = i
            break
        end
    end
    table.insert(list, insertAt, dpsBlock)
end

-- ---------------------------------------------------------------- 自查（/mui infobar dps）

-- 会话重置 / 重登：上一场记下的"自己第几条"必须作废，否则战斗里会把别人的数字当成自己的。
if ns.EventBus and type(ns.EventBus.Register) == "function" then
    ns.EventBus:Register("DAMAGE_METER_RESET", ClearSelfCache)
    ns.EventBus:Register("PLAYER_ENTERING_WORLD", ClearSelfCache)
end

--- 只印"能安全打印"的东西：机密值 `tostring` 本身是允许的（AGENTS 表里唯一三样稳定操作之一），
--- 真失败就写 secret —— 但绝不把机密值送进 `format` / `concat`。
local function SafeText(value)
    if value == nil then return "nil" end
    local ok, text = pcall(tostring, value)
    if not ok then return "secret" end
    return text
end

local function CountSources(session)
    local sources = session and session.combatSources
    if type(sources) ~= "table" then return 0 end
    local ok, n = pcall(function() return #sources end)
    return ok and n or 0
end

--- `/mui infobar dps`：这一格"拿到了什么 / 写进去了什么 / 面板开没开"，一次说完。
function M.DpsReport()
    local block = M:GetBlock(KEY)
    ns:Print("DPS 格：开关=" .. tostring(M:BlockEnabled(KEY))
        .. " | 有文字=" .. tostring(block and block.hasText)
        .. " | 缓存文本=" .. SafeText(block and block.lastText))
    if block and block.text then
        local ok, text = pcall(block.text.GetText, block.text)
        ns:Print("  条上实际文字：" .. (ok and SafeText(text) or "读不出来（forbidden）"))
    end
    ns:Print("  展开面板：" .. ((panel and panel:IsShown()) and "已展开" or "收起"))

    local session, answered = Session()
    ns:Print("  会话：answered=" .. tostring(answered)
        .. " | 条数=" .. CountSources(session))

    local source, fromArray = SelfEntry(session)
    ns:Print("  自己：来源=" .. (fromArray and "数组条目" or (source and "单源结构（只有 totalAmount）" or "认不出来"))
        .. " | 下标=" .. SafeText(selfIndex) .. " | 记下的名字=" .. SafeText(selfName))
    ns:Print("  自己：name=" .. SafeText(source and source.name)
        .. " | aps=" .. SafeText(source and source.amountPerSecond)
        .. " | sessionTotal=" .. SafeText(source and source.sessionTotalAmount)
        .. " | total=" .. SafeText(source and source.totalAmount))
    if source and source.amountPerSecond ~= nil then
        ns:Print("  能换算成普通数字：" .. tostring(PlainNumber(source.amountPerSecond) ~= nil))
    end

    local list = session and session.combatSources
    if type(list) == "table" then
        for i = 1, math.min(#list, MAX_ROWS) do
            local entry = list[i]
            if type(entry) == "table" then
                ns:Print("    #" .. i .. " " .. SafeText(entry.name)
                    .. " · aps=" .. SafeText(entry.amountPerSecond)
                    .. " · total=" .. SafeText(entry.totalAmount))
            end
        end
    end
end
