-- Modules/InfoBar/Blocks.lua
-- The six data blocks the strip can carry (money, durability, currency, system, friends, stats).
-- 任务 / 专精块已移除（作者指示）；`CurrentSpecIndex` 保留：属性分类仍读它。
-- Every value is read defensively: secret numbers go through Utils/Secrets.lua first, and a missing or unfit call simply leaves its block empty. Money formatting and the durability probe are ours, not copied from any reference addon.

local ADDON_NAME, ns = ...
local M = ns.InfoBar
if not M then return end

local Secrets = ns.Secrets
local Widget  = ns.Widget

local function Tip()
    return _G.GameTooltip
end

--- 格子点击动作的**唯一入口**：动作本体住在 `MicroMenu.lua` 的 `M.actions`（11-07 抽成函数），
--- 信息栏这里只按名字取，**不抄第二份开窗逻辑**（AGENTS：一处判据一份实现）。
---
--- 映射按"数据住在哪 / 面板有没有合法开口"来定，不是随手分配（11-07 晚间按作者指示定稿）：
---   金钱 / 货币 → **我们自己的背包窗**（钱数就显示在背包窗底部，代币的实物也在背包里）；
---   耐久 → **只读**（11-10 作者指示）：取消点击，不弹小菜单、不开角色界面。
---     这格只用来悬停看「总评 / 最低 / 逐件」（数据来自 `Modules/Tools/Durability.lua`，按槽位读身上那套）。
---     `MicroMenu.lua` 的 `character` 动作留给微菜单自己用，不再由信息栏格子触发。
---   延迟/帧率/内存 → **设置**（`Settings.OpenToCategory`，纯 C_*，无暴雪 Lua 链）；
---   好友 → **直开社交窗**（`friends` → `_G.ToggleFriendsFrame()`）：本客户端没有好友/社交的
---     原生微按钮（实机探针 12 颗里没有），也没有纯 C_* 开口（`C_FriendList.ShowFriends()` 实测
---     只刷新数据），所以这格走**作者批准的例外**直调暴雪 Lua 全局 —— 实测证据与撤回办法
---     见 `MicroMenu.lua` 的 `OpenFriends` 头注（taintLog=2 下 open+close 零新增）。
---   任务 / 专精两格已删除（11-07 作者指示），对应动作 `questlog` / `talent` 一并撤掉。
--- 走坞的那几格"永远不能挂安全模板"（信息栏是内容驱动排版的框，AGENTS 硬判据）：
--- 坞不在信息栏的锚定家族里 ⇒ 这条路不会把信息栏标成受保护；菜单锚点上/下半屏分开
--- （`MicroMenuSecure.AnchorAt`），不会被顶出屏幕。
--- 提示行用的文案（动作名 → 一句话）。信息栏的提示层读 `block.onClick.hint`，
--- 一处集中、不用给 7 个注册表各加一个字段。
local CLICK_HINT = {
    bags      = "左键开关背包",
    settings  = "打开设置",
    friends   = "打开好友列表",
    guild     = "打开公会界面",
    dock      = "打开快捷入口（角色 / 任务 / 天赋 …）",
}

local function BlockClick(actionName)
    return setmetatable({ hint = CLICK_HINT[actionName] or actionName }, {
        __call = function(_, block, button)
            if button ~= "LeftButton" then return end
            local minimap = ns:GetModule("Minimap")
            local actions = minimap and minimap.microMenu and minimap.microMenu.actions
            local fn = actions and actions[actionName]
            -- 定向菜单要锚在"被点的那格"旁边 ⇒ 把格子帧递过去；其余动作忽略这个参数。
            -- `block` 是本格的注册表（InfoBar 的 OnClick 第一个实参），没建帧时是 nil，下游会兜底。
            local anchor = (type(block) == "table") and block.frame or nil
            if type(fn) == "function" then pcall(fn, anchor) end
        end,
    })
end

-- `GetMoneyString` is not in this client's API manual, so the formatting is done here rather than assumed.
local function FormatMoney(copper)
    copper = Secrets.Number(copper)
    if not copper then return nil end

    copper = math.floor(copper)
    local gold   = math.floor(copper / 10000)
    local silver = math.floor(copper / 100) % 100
    local small  = copper % 100

    if gold > 0 then
        return string.format("%dg %ds %dc", gold, silver, small)
    elseif silver > 0 then
        return string.format("%ds %dc", silver, small)
    end
    return string.format("%dc", small)
end

local sessionEarned, sessionSpent, lastMoney = 0, 0, nil

local function GoldUpdate(block)
    if type(_G.GetMoney) ~= "function" then M:SetText(block, "") return end

    local now = Secrets.Number(_G.GetMoney())
    if not now then M:SetText(block, "") return end

    if lastMoney then
        local delta = now - lastMoney
        if delta > 0 then
            sessionEarned = sessionEarned + delta
        elseif delta < 0 then
            sessionSpent = sessionSpent - delta
        end
    end
    lastMoney = now

    local currency = M.Currency
    local entry = currency and currency:GoldEntry()
    M:SetText(block, (currency and currency:GoldBarText(entry)) or FormatMoney(now))
end

local function GoldTooltip()
    local tip = Tip()
    if not tip then return end

    pcall(tip.AddLine, tip, "金钱", 0.6, 0.8, 1)
    pcall(tip.AddDoubleLine, tip, "本次会话收入", FormatMoney(sessionEarned) or "-", 1, 1, 1, 1, 1, 1)
    pcall(tip.AddDoubleLine, tip, "本次会话支出", FormatMoney(sessionSpent) or "-", 1, 1, 1, 1, 1, 1)

    local net = sessionEarned - sessionSpent
    local r, g, b = 1, 1, 1
    if net > 0 then r, g, b = 0, 1, 0 elseif net < 0 then r, g, b = 1, 0, 0 end
    pcall(tip.AddDoubleLine, tip, "净额", FormatMoney(math.abs(net)) or "-", r, g, b, 1, 1, 1)
end

M:RegisterBlock({
    key      = "gold",
    label    = "金钱",
    position = "LEFT",
    trackSample = "999,999g 99s 99c",   -- 数字对齐轨（美术 ①）：位数增减不横跳
    events   = { "PLAYER_ENTERING_WORLD", "PLAYER_MONEY" },
    update   = GoldUpdate,
    tooltip  = GoldTooltip,
    onClick  = BlockClick("bags"),   -- 钱数就显示在背包窗底部
})

-- 装备耐久的数据层住在 `Modules/Tools/Durability.lua`（槽位表 / 参数形态探测 / 名字兜底都在那边，
-- 这里不抄第二份 —— AGENTS：一处判据一份实现）：
--   ① `M:Scan()`     —— 按槽位读**身上那套**（需要 `GetInventoryItemDurability`）；
--   ② `M:ScanBags()` —— 兜底：读**背包内物品**（`C_Container.GetContainerItemDurability`，本客户端
--      唯一有的耐久 API）。`GetInventoryItem*` / `Pickup*` 全族在本客户端不存在（HANDOFF 归档 §2.1），
--      所以 ① 在 1.60 上通常拿不到东西，提示里会写明当前用的是哪个数据源。
local function DurabilityData()
    local mod = ns.Durability
    if not mod then return nil end

    if type(mod.Scan) == "function" then
        local ok, data = pcall(mod.Scan, mod)
        if ok and data then return data end
    end
    if type(mod.ScanBags) == "function" then
        local ok, data = pcall(mod.ScanBags, mod)
        if ok then return data end
    end
    return nil
end

--- 提示框的分级配色：<30% 危险红 / <60% 主题主色 / 其余白（与战斗告警用的是同一组功能色）。
local function DurabilityLevelColor(pct)
    local color = ns.Color
    if not pct then return 1, 1, 1 end
    if pct < 30 then
        local r, g, b = color:GetDanger()
        return r, g, b
    elseif pct < 60 then
        local r, g, b = color:GetPrimary()
        return r, g, b
    end
    return 1, 1, 1
end

local function DurabilityUpdate(block)
    local data = DurabilityData()
    -- 缓存在注册表上：tooltip 挂在 OnEnter，早于下一次 update 也要能读到当前值。
    block.durData = data
    M:SetText(block, data and string.format("%.0f%%", data.percent) or "")
end

--- 只读格：悬停给「总评 → 最低那件 → 逐件清单（最该修的排最前）+ 修理说明」；
--- 不注册 onClick ⇒ 信息栏也不再补「点击：」提示行。
local function DurabilityTooltip(block)
    local tip = Tip()
    if not tip then return end

    local data = (type(block) == "table" and block.durData) or DurabilityData()

    pcall(tip.AddLine, tip, "装备耐久", 0.6, 0.8, 1)
    if not data then
        pcall(tip.AddLine, tip, "读不出耐久（没穿带耐久的装备，背包里也没有），或本客户端没有这件 API", 0.8, 0.8, 0.8)
        return
    end

    if data.source == "bags" then
        pcall(tip.AddLine, tip, "数据源：背包内物品（本客户端读不到已装备耐久）", 0.8, 0.8, 0.8)
    end
    pcall(tip.AddLine, tip, string.format("总评 %.0f%%（%d 件取平均）", data.percent, data.count), 1, 1, 1)
    if data.lowest then
        local r, g, b = DurabilityLevelColor(data.lowest)
        pcall(tip.AddDoubleLine, tip, "最低：" .. tostring(data.lowestName or "-"),
            string.format("%.0f%%", data.lowest), 1, 1, 1, r, g, b)
    end
    for i = 1, #data.items do
        local item = data.items[i]
        local r, g, b = DurabilityLevelColor(item.pct)
        pcall(tip.AddDoubleLine, tip, item.name, string.format("%.0f%%", item.pct),
            0.75, 0.75, 0.75, r, g, b)
    end
    pcall(tip.AddLine, tip, "数值越低修理越贵；低于阈值会提醒修理（阈值在设置里可调）。", 0.8, 0.8, 0.8)
end

M:RegisterBlock({
    key      = "durability",
    label    = "耐久",
    position = "LEFT",
    trackSample = "耐久 100%",
    events   = { "UPDATE_INVENTORY_DURABILITY", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_ENTERING_WORLD" },
    -- 战斗中每次掉耐久都发 UPDATE_INVENTORY_DURABILITY，而这个块的 update 是一次
    -- "有耐久的格子"扫描（槽位路径每槽 1–2 次 pcall；背包兜底只查耐久列，不扫空格子）；
    -- 0.25 秒窗口里的连发只算一次（去抖在 InfoBar.lua 的 ScheduleBlockUpdate；
    -- 显示的是一个百分比，慢 0.25 秒看不出来）。
    eventDelay = 0.25,
    update   = DurabilityUpdate,
    tooltip  = DurabilityTooltip,
    -- 只读格：不注册 onClick、不弹角色小菜单。
})

-- 货币块的取值全在 Currency.lua（角色面板「货币」子标签 + 自定义 ID 清单）。三种来源共用
-- 一次 Snapshot()：条身读前 N 项，提示框读全量，右键弹勾选面板。
-- Snapshot 首位是金币基线；信息栏另有独立「金钱」块，条身不重复显示它，金钱块关掉后自动补上。
local function CurrencyUpdate(block)
    local currency = M.Currency
    if not currency then M:SetText(block, "") return end
    -- 条身走便宜快照：custom 档不付货币页全量枚举（14ms 尖峰源，见 C:BarSnapshot 注释）。
    local entries = currency:BarSnapshot()
    if M:BlockEnabled("gold") then
        local rest = {}
        for i = 1, #entries do
            if not entries[i].isGold then rest[#rest + 1] = entries[i] end
        end
        entries = rest
    end
    if #entries == 0 then M:SetText(block, "") return end
    M:SetText(block, currency:BarText(entries))
end

local function CurrencyTooltip()
    local tip = Tip()
    if not tip then return end
    local currency = M.Currency
    if not currency then return end

    local entries, missing, mode = currency:Snapshot()
    pcall(tip.AddLine, tip, "货币监控 · " .. currency:ModeLabel(mode), 0.6, 0.8, 1)
    pcall(tip.AddLine, tip, "默认只追踪金币；其它货币自己添加", 0.8, 0.8, 0.8)
    if #entries == 0 then
        pcall(tip.AddLine, tip, "金币当前读不到。", 0.8, 0.8, 0.8)
    else
        local shown = math.min(#entries, 30)
        for i = 1, shown do
            local entry = entries[i]
            -- 金币的 display 已是 g/s/c，别走 FormatQuantity 的万/亿缩写。
            local value = entry.display or currency:FormatQuantity(entry.quantity)
            if not entry.isGold and entry.maxQuantity and entry.maxQuantity > 0 then
                value = value .. " / " .. currency:FormatQuantity(entry.maxQuantity)
            end
            pcall(tip.AddDoubleLine, tip, entry.name, value, 1, 1, 1, 1, 1, 1)
        end
        if #entries > shown then
            pcall(tip.AddLine, tip, string.format("……另有 %d 项", #entries - shown), 0.8, 0.8, 0.8)
        end
    end
    -- 把没监控的货币连同 ID 列出来，
    -- 玩家不用先去猜 ID，右键勾选或用 add 命令都行。all 模式本来就全显示，不列。
    if mode ~= "all" then
        local suggestions = currency:Suggestions(5)
        if #suggestions > 0 then
            pcall(tip.AddLine, tip, "可添加（右键勾选 / add 命令）：", 0.6, 0.8, 1)
            for i = 1, #suggestions do
                local entry = suggestions[i]
                pcall(tip.AddDoubleLine, tip, entry.name, "ID " .. tostring(entry.id),
                    0.9, 0.9, 0.9, 0.6, 0.8, 1)
            end
        end
    end
    if missing > 0 then
        pcall(tip.AddLine, tip, string.format("%d 项监控 ID 当前读不到", missing), 0.9, 0.6, 0.4)
    end
    pcall(tip.AddLine, tip, "右键：勾选要监控的货币", 0.6, 0.8, 1)
    pcall(tip.AddLine, tip, "/mui infobar currency list 看 ID", 0.6, 0.8, 1)
end

-- 玩家在角色面板里改「背包显示」没有对应的 WoW 事件（暴雪只发 EventRegistry 回调，
-- 不挂它的钩子：AGENTS 污染模型）。慢刷兜底即可 —— 全是轻量 C_* 读取，
-- SetText / UpdateShown 都自带差异写入，值没变一拍就退回。
-- **为什么是 5 秒不是 2 秒**（2026-12-04 账本）：每次慢刷都是一次 Available() 全量枚举
-- （最多 400 行 × 2 pcall C_CurrencyInfo + 每行两张表），平均 1.3ms、撞上 GC 时 39.6ms；
-- 四份账本里「信息条:秒刷」峰值 30~50ms 全是它。这个值只在玩家去角色面板改设置时变，
-- 5 秒延迟感知不到，尖峰频率降 60%。
local CURRENCY_SLOW_REFRESH = 5
local function CurrencyOnUpdate(block, elapsed)
    block.tick = (block.tick or 0) + elapsed
    if block.tick < CURRENCY_SLOW_REFRESH then return end
    block.tick = 0
    M:RefreshBlock("currency")
end

--- 左键开 / 关自己的背包窗（`OpenBags` 不带参数 = 切换），右键归货币选择面板。用可调用表承载 hint：
--- InfoBar 的 OnEnter 只在 `type(onClick)=="table" and onClick.hint` 时补点击提示行。
local function CurrencyClick(openBags)
    return setmetatable({ hint = "左键开关背包 · 右键自定义监控" }, {
        __call = function(_, block, button)
            if button == "RightButton" then
                if M.Currency then pcall(M.Currency.TogglePanel, M.Currency) end
            elseif button == "LeftButton" then
                pcall(openBags, block, button)
            end
        end,
    })
end

M:RegisterBlock({
    key        = "currency",
    label      = "货币",
    position   = "LEFT",
    rightClick = true,   -- 右键开货币勾选面板（BuildBlockFrame 会补注册 RightButtonUp）
    events     = { "CURRENCY_DISPLAY_UPDATE", "CHAT_MSG_CURRENCY", "PLAYER_MONEY", "PLAYER_ENTERING_WORLD" },
    -- 拾取 / 采集 / 专业产出时 CHAT_MSG_CURRENCY 与 CURRENCY_DISPLAY_UPDATE 是成串来的，
    -- 而这个块的 update 每次都要 `C:Snapshot()` —— 那是一次最多 400 行的 C_CurrencyInfo
    -- 全量重枚举（每行 pcall + 两张表）。0.25 秒窗口里的连发只枚举一次；另有 5 秒慢刷兜底
    -- （暴雪改「背包显示」不发事件，见 CurrencyOnUpdate 注释），所以慢半拍不会漏。
    eventDelay = 0.25,
    -- 货币列表变化时作废 Available() 的短缓存；PLAYER_MONEY 只动金币（另走 GetMoney），不必作废。
    onEvent    = function(event)
        if event == "PLAYER_MONEY" then return end
        if M.Currency then pcall(M.Currency.InvalidateAvailable, M.Currency) end
    end,
    update     = CurrencyUpdate,
    tooltip    = CurrencyTooltip,
    onUpdate   = CurrencyOnUpdate,
    onClick    = CurrencyClick(BlockClick("bags")),   -- 代币实物在背包里，钱数也在那扇窗底部
})

local function Latency()
    if type(_G.GetNetStats) ~= "function" then return nil end
    -- The third return is typed `number` in this client's manual (not a table), so it can be used directly -- but it still goes through Secrets.
    local ok, _, _, ms = pcall(_G.GetNetStats)
    if not ok then return nil end
    ms = Secrets.Number(ms)
    return ms and math.floor(ms + 0.5) or nil
end

local function Framerate()
    if type(_G.GetFramerate) ~= "function" then return nil end
    local ok, value = pcall(_G.GetFramerate)
    if not ok then return nil end
    value = Secrets.Number(value)
    return value and math.floor(value + 0.5) or nil
end

-- No "total addon memory" call exists: the total is summed from `GetAddOnMemoryUsage(name)`, and the
-- count/name calls live in `C_AddOns` on this build -- but the bare globals of the same name are also
-- probed, because a `/mui infobar diagnose` report from before showed this chain coming back empty
-- (the strip printed clock/latency/FPS and nothing for memory). Every link is feature-detected and
-- either source is accepted, so a missing half degrades to "one number less", not a blank cell.
local function AddOnEnum()
    local api = _G.C_AddOns
    local numFn  = (api and type(api.GetNumAddOns) == "function") and api.GetNumAddOns or _G.GetNumAddOns
    local nameFn = (api and type(api.GetAddOnName) == "function") and api.GetAddOnName or _G.GetAddOnName
    if type(numFn) ~= "function" or type(nameFn) ~= "function" then return nil end
    return numFn, nameFn
end

--- @return totalKB, addOnCount, topName, topKB
local function MemoryUsage()
    local usageFn = _G.GetAddOnMemoryUsage
    if type(usageFn) ~= "function" then return nil end

    local numFn, nameFn = AddOnEnum()
    if not numFn then return nil end

    local okCount, count = pcall(numFn)
    if not okCount then return nil end
    count = Secrets.Number(count)
    if not count or count < 1 then return nil end

    if type(_G.UpdateAddOnMemoryUsage) == "function" then
        pcall(_G.UpdateAddOnMemoryUsage)
    end

    local total, used, topName, topKB = 0, 0, nil, 0
    for i = 1, count do
        local okName, name = pcall(nameFn, i)
        if okName and type(name) == "string" then
            local okUsage, kb = pcall(usageFn, name)
            if okUsage then
                kb = Secrets.Number(kb)
                if kb and kb > 0 then
                    total = total + kb
                    used  = used + 1
                    if kb > topKB then topName, topKB = name, kb end
                end
            end
        end
    end
    if total <= 0 then return nil end
    return total, used, topName, topKB
end

--- 玩家机器的现实时间（24h HH:MM，定宽）。本客户端没有 os 表，date 是全局；
--- 全局可能缺席，缺席就不显示这一格，不让整条信息栏报错。
local function LocalClock()
    if type(date) ~= "function" then return nil end
    local ok, value = pcall(date, "%H:%M")
    if not ok or type(value) ~= "string" then return nil end
    return value
end

local function SystemUpdate(block)
    local parts = {}

    local function Paint(text, color)
        return "|cFF" .. color .. tostring(text) .. "|r"
    end

    local clock = LocalClock()
    if clock then parts[#parts + 1] = Paint(clock, "8FD8FF") end

    local latency = Latency()
    if latency then
        local color = latency <= 80 and "75E6A5" or (latency <= 180 and "FFD36A" or "FF7C7C")
        parts[#parts + 1] = Paint(string.format("%dms", latency), color)
    end

    local fps = Framerate()
    if fps then
        local color = fps >= 60 and "75E6A5" or (fps >= 30 and "FFD36A" or "FF7C7C")
        parts[#parts + 1] = Paint(string.format("%d FPS", fps), color)
    end

    -- Summing every addon takes a real pass, so it is cached and only redone every fifth tick (see SystemOnUpdate).
    if block.memory then
        parts[#parts + 1] = Paint(string.format("%.1fM", block.memory / 1024), "D4B5FF")
    end

    M:SetText(block, table.concat(parts, " · "))
end

local function SystemOnUpdate(block, elapsed)
    block.tick = (block.tick or 0) + elapsed
    if block.tick < 1 then return end
    block.tick = 0

    -- 内存每 60 秒算一次（5 → 15 → 60）：`UpdateAddOnMemoryUsage()` 让引擎重算全部插件，
    -- 单次 24.5–32.7ms 且随插件内存总量涨 —— 降频治不了尖峰，只能降频率。
    -- 60 秒一次摊薄 0.55ms/s，一分钟掉一帧，肉眼无感；内存本来也不是突变量。
    -- 首次进条就立刻算一遍（memoryTick 初值 = 60 ⇒ 这一拍就够阈值）：玩家关心的是"打开就有数"，
    -- 不是"等一分钟才出现"。
    block.memoryTick = (block.memoryTick or 60) + 1
    if block.memoryTick >= 60 then
        block.memoryTick = 0
        block.memory, block.addonCount, block.topName, block.topKB = MemoryUsage()
    end

    M:RefreshBlock("system")
end

local function SystemTooltip(block)
    local tip = Tip()
    if not tip then return end

    pcall(tip.AddLine, tip, "系统", 0.6, 0.8, 1)
    local clock = LocalClock()
    if clock then pcall(tip.AddDoubleLine, tip, "现实时间", clock, 1, 1, 1, 1, 1, 1) end
    local latency = Latency()
    if latency then pcall(tip.AddDoubleLine, tip, "延迟", latency .. " ms", 1, 1, 1, 1, 1, 1) end
    local fps = Framerate()
    if fps then pcall(tip.AddDoubleLine, tip, "帧率", fps .. " FPS", 1, 1, 1, 1, 1, 1) end
    if block.memory then
        pcall(tip.AddDoubleLine, tip, "插件内存", string.format("%.1f MB", block.memory / 1024), 1, 1, 1, 1, 1, 1)
        if block.addonCount then
            pcall(tip.AddDoubleLine, tip, "已占用插件", tostring(block.addonCount) .. " 个", 1, 1, 1, 1, 1, 1)
        end
        if block.topName and block.topKB then
            pcall(tip.AddDoubleLine, tip, "最大一笔",
                string.format("%s %.1f MB", block.topName, block.topKB / 1024), 1, 1, 1, 1, 1, 1)
        end
    else
        -- 取不到就说出来（以前是整行静默消失，分不清"没插件"和"API 断了"）。
        pcall(tip.AddLine, tip, "插件内存：这一版读不到（/mui infobar diagnose 看哪一环缺）", 1, 0.6, 0.6)
    end
end

M:RegisterBlock({
    key      = "system",
    label    = "现实时间 / 延迟 / 帧率 / 内存",
    position = "CENTER",   -- 11-07 作者指示：放条中间（Relayout 对 CENTER 档整组居中）
    trackSample = "88:88 · 888ms · 88 FPS · 88.8M",
    always   = true,       -- 11-07 作者指示：常显，不吃 mouseover 悬停淡出（判据在 ApplyColors）
    events   = { "PLAYER_ENTERING_WORLD" },
    update   = SystemUpdate,
    tooltip  = SystemTooltip,
    onUpdate = SystemOnUpdate,
    onClick  = BlockClick("settings"),   -- 纯 C_*：`Settings.OpenToCategory`
})

-- 当前专精序号。**专精块已删（11-07），这个函数留下** —— 属性块的 `CurrentSpecRole`（文件下方）
-- 还要靠它定位当前专精，才能把玩家分成坦克 / 法系 / 物理三类。
local function CurrentSpecIndex()
    local api = _G.C_SpecializationInfo
    if not api or type(api.GetSpecialization) ~= "function" then return nil end

    local ok, index = pcall(api.GetSpecialization)
    if not ok then return nil end
    index = Secrets.Number(index)
    if not index or index < 1 then return nil end
    return index
end

--- 好友计数：**以战网好友为准**。`C_FriendList` 的 GetNumFriends/GetNumOnlineFriends 在本服
--- 拿不到名册（社交窗开两秒仍是 0 0、GetFriendInfoByIndex(1)=nil）；`BNGetNumFriends()`
--- 实测可用，返回顺序 **总数, 在线**（与 C_FriendList 相反），同机 Postal/BlackBook 也这么读。
--- 主源用战网，`C_FriendList` 只当战网不可用时的兜底。
local function BNetCounts()
    local fn = _G.BNGetNumFriends
    if type(fn) ~= "function" then return nil end
    local ok, total, online = pcall(fn)
    if not ok then return nil end
    total, online = Secrets.Number(total), Secrets.Number(online)
    if total == nil then return nil end
    if online ~= nil and online > total then total, online = online, total end   -- 顺序若与文档不符，按"大的当总数"
    return { total = total, online = online or 0, bnet = true }
end

local function LocalFriendCounts()
    local api = _G.C_FriendList
    if not api then return nil end
    local total, online
    if type(api.GetNumFriends) == "function" then
        local ok, value = pcall(api.GetNumFriends)
        if ok then total = Secrets.Number(value) end
    end
    if type(api.GetNumOnlineFriends) == "function" then
        local ok, value = pcall(api.GetNumOnlineFriends)
        if ok then online = Secrets.Number(value) end
    end
    if total == nil and online == nil then return nil end
    return { total = total or 0, online = online or 0, bnet = false }
end

local function FriendsUpdate(block)
    local counts = BNetCounts() or LocalFriendCounts()
    if not counts then M:SetText(block, "") return end
    -- 两个都是 0 就整块留空：真没好友与名册没到都长这样，宁可不显，也不拿 0 冒充。
    if counts.total <= 0 and counts.online <= 0 then M:SetText(block, "") return end
    M:SetText(block, string.format("%d / %d", counts.online, counts.total))
end

local function FriendsTooltip()
    local tip = Tip()
    if not tip then return end
    pcall(tip.AddLine, tip, "好友", 0.6, 0.8, 1)
    local counts = BNetCounts()
    if counts then
        pcall(tip.AddLine, tip, string.format("战网好友：%d 人在线 / 共 %d 人", counts.online, counts.total), 1, 1, 1)
    else
        local localCounts = LocalFriendCounts()
        if localCounts then
            pcall(tip.AddLine, tip, string.format("游戏好友：%d 人在线 / 共 %d 人", localCounts.online, localCounts.total), 1, 1, 1)
        end
    end
    -- 名字不列：`待机` 时逐个读好友信息会碰到机密串，而且这格只是"看人数"。
end

M:RegisterBlock({
    key      = "friends",
    label    = "好友",
    position = "RIGHT",
    trackSample = "88 / 888",
    -- 战网好友的动静走 BN_*（总数变化 / 上下线），游戏内好友走 FRIENDLIST_UPDATE。
    events   = {
        "BN_FRIEND_LIST_SIZE_CHANGED", "BN_FRIEND_ACCOUNT_ONLINE", "BN_FRIEND_ACCOUNT_OFFLINE",
        "BN_CONNECTED", "BN_DISCONNECTED", "BN_INFO_CHANGED", "BN_CUSTOM_MESSAGE_LOADED",
        "FRIENDLIST_UPDATE", "PLAYER_ENTERING_WORLD",
    },
    update   = FriendsUpdate,
    tooltip  = FriendsTooltip,
    onClick  = BlockClick("friends"),   -- 直开社交窗（作者批准的例外：ToggleFriendsFrame，实测零 taint）
})

-- =========================================================================
-- 公会：`GetGuildInfo` / `GetNumGuildMembers` / `GetGuildRosterInfo` 在本客户端都还活着。
-- 只显示"在线 / 总数"（公会名太长，14px 条体塞不下），名字与军衔放悬停提示；
-- 点击走 `friends` 动作 = 直开社交窗（公会页签在里面）。
-- 名册**没请求过就是 0**：登录时补一次 GuildRoster()（一局一次，有公会才发），
-- 之后只靠 GUILD_ROSTER_UPDATE / PLAYER_GUILD_UPDATE 刷新，不轮询。
local guildRosterAsked = false

--- 名册没落地时请求一次（`GetNumGuildMembers` 在没名册时恒 0，不是"空公会"）。
local function EnsureGuildRoster()
    if guildRosterAsked then return end
    guildRosterAsked = true
    local fn = _G.GuildRoster
    if type(fn) ~= "function" then return end
    -- 没有公会时请求名册没有意义（也免得每次登录都发一次没用的请求）。
    local gi = _G.GetGuildInfo
    local okG, name = false, nil
    if type(gi) == "function" then okG, name = pcall(gi, "player") end
    if not okG or type(name) ~= "string" or name == "" then return end
    pcall(fn)
end

--- 在线/总数：`GetNumGuildMembers` 的返回序两边客户端不同，**两个返回值都收**，
--- 只回了一个就当作总数（在线数缺席时整块改显" N 人"，不拿 0 去冒充）。
local function GuildCounts()
    local fn = _G.GetNumGuildMembers
    if type(fn) ~= "function" then return nil end
    local ok, a, b = pcall(fn)
    if not ok then return nil end
    a, b = Secrets.Number(a), Secrets.Number(b)
    if a and b then return a, b end     -- 老序：总数, 在线
    if a then return a, nil end
    return nil
end

local function GuildUpdate(block)
    local gi = _G.GetGuildInfo
    local name
    if type(gi) == "function" then
        local ok, value = pcall(gi, "player")
        if ok then name = value end
    end

    local first, second = GuildCounts()
    if (not name or name == "") and (not first or first <= 0) then
        M:SetText(block, "")   -- 没公会（或名册/公会 API 都读不出）⇒ 整块留空，不显示 "0 / 0"
        return
    end

    EnsureGuildRoster()

    -- 两个返回值可能是 (总数, 在线) 也可能是 (在线, 总数)：**取"较大的当总数"**，
    -- 这条判据不依赖返回序，且两种序下都成立（在线永远 ≤ 总数）。
    local total, online
    if second then
        total, online = math.max(first, second), math.min(first, second)
    else
        total = first
    end

    if online then
        M:SetText(block, string.format("%d / %d", online, total))
    elseif total and total > 0 then
        M:SetText(block, string.format("%d 人", total))
    else
        M:SetText(block, "")
    end
end

local function GuildTooltip(block)
    local tip = Tip()
    if not tip then return end

    local gi = _G.GetGuildInfo
    local name, rank
    if type(gi) == "function" then
        local ok, a, b = pcall(gi, "player")
        if ok then name, rank = a, b end
    end
    local okName = type(name) == "string" and name ~= "" and Secrets.CanRead(name)
    pcall(tip.AddLine, tip, (okName and name) or "公会", 0.6, 0.8, 1)
    if type(rank) == "string" and rank ~= "" and Secrets.CanRead(rank) then
        pcall(tip.AddDoubleLine, tip, "我的军衔", rank, 1, 1, 1, 1, 1, 1)
    end
    local first, second = GuildCounts()
    if second then
        local total = math.max(first, second)
        local online = math.min(first, second)
        pcall(tip.AddDoubleLine, tip, "在线 / 总数",
            string.format("%d / %d", online, total), 1, 1, 1, 1, 1, 1)
    elseif first then
        pcall(tip.AddDoubleLine, tip, "成员", tostring(first), 1, 1, 1, 1, 1, 1)
    end
    pcall(tip.AddLine, tip, "左键打开社交窗（公会页）", 0.8, 0.8, 0.8)
end

M:RegisterBlock({
    key      = "guild",
    label    = "公会",
    position = "RIGHT",
    trackSample = "888 / 888",
    events   = { "PLAYER_GUILD_UPDATE", "GUILD_ROSTER_UPDATE", "PLAYER_ENTERING_WORLD" },
    update   = GuildUpdate,
    tooltip  = GuildTooltip,
    onClick  = BlockClick("guild"),     -- 定向代点 GuildMicroButton，不能复用好友动作
})

-- =========================================================================
-- 属性（Stats）
-- =========================================================================
-- 按职业 + 专精把玩家归到三类之一，分别显示对应的四项：
--   法系输出：命中 / 法强 / 暴击 / 穿透（有值才显示）
--   坦克    ：躲闪 / 招架 / 格挡 / 护甲减伤
--   物理输出：命中 / AP / 暴击
-- 每个 API 都 pcall + Secrets.Number，读不到就跳过这一行；分类失败整块空。
-- 属性来源与 StatsPro_Forever 一致（本客户端所有 Unit*/Get* 都带
-- SecretWhenUnitStatsRestricted 标记，脱战能读、战斗/副本可能变 nil）。

-- 坦克 / 法系 / 物理三档的判定 —— **不写职业表**。
--
-- 按 classID 数字排的 SPEC_CATEGORY 是照"1.60 只有九职业"的猜测排的；跨客户端 classID
-- 不共享（1.60 上 `UnitClass` 给 ROGUE = 4，写死会查到德鲁伊那行，狂徒贼显示成坦克），
-- 专精顺序也由客户端说了算。改成读客户端自己的事实，一张表都不需要：
--   1. `GetSpecializationInfo(GetSpecialization())` 第 5 个返回值 `role`
--      = "TANK" / "HEALER" / "DAMAGER" —— 客户端最清楚这个专精是干什么的；
--   2. 非坦克按**主属性**分法系 / 物理：智力最高 = 法系（治疗也归这里，智力 + 法强，
--      符合"坦克 / 法系 / 其余"的三分法），否则 = 物理。
-- role 读不到（受限状态、或客户端没这套数据）就只按主属性判 —— 最坏也是"物理"，
-- 不会再出现"盗贼 = 坦克"这种把人吓一跳的结论。

-- 属性档位枚举：**优先读客户端自己的 LE_UNIT_STAT_* 全局**，读不到才退回下面的硬编码值
-- （退化值与旧表逐位一致，拿不到全局的客户端行为不变）。手写数字表在枚举序不同的客户端上
-- 会整排错位（耐力当智力 → 坦克/法系/物理全档错），口径同 `cd1f6d7`（不靠自造表猜档位）。
local LE_UNIT_STAT_STRENGTH  = _G.LE_UNIT_STAT_STRENGTH or 1
local LE_UNIT_STAT_AGILITY   = _G.LE_UNIT_STAT_AGILITY or 2
local LE_UNIT_STAT_INTELLECT = _G.LE_UNIT_STAT_INTELLECT or 4

-- pcall 一个函数，把第 n 个返回值走 Secrets.Number（读不到 → nil）。
local function ReadNth(fn, n, ...)
    if type(fn) ~= "function" then return nil end
    local pack = { pcall(fn, ...) }
    if not pack[1] then return nil end
    return Secrets.Number(pack[n + 1])
end

-- 同一 API 的前 count 个返回值累加（UnitAttackPower 的 base / posBuff / negBuff）。
local function SumNth(fn, from, count, ...)
    if type(fn) ~= "function" then return nil end
    local pack = { pcall(fn, ...) }
    if not pack[1] then return nil end
    local total = 0
    for i = from, from + count - 1 do
        local v = Secrets.Number(pack[i + 1])
        if not v then return nil end
        total = total + v
    end
    return total
end

-- 命中 = GetCombatRatingBonus(rating) + 对应的 *HitModifier（两个百分比相加）。
-- rating 常量是本客户端的全局数字（CR_HIT_MELEE 等），拿不到就整行跳过。
local function HitRating(ratingName, modifierName)
    local rating = _G[ratingName]
    if type(rating) ~= "number" then return nil end
    local bonus = ReadNth(_G.GetCombatRatingBonus, 1, rating)
    local mod   = ReadNth(_G[modifierName], 1)
    if not bonus or not mod then return nil end
    return bonus + mod
end

local function SpellHit()   return HitRating("CR_HIT_SPELL", "GetSpellHitModifier") end
local function MeleeHit()   return HitRating("CR_HIT_MELEE", "GetHitModifier")      end
local function MeleeCrit()  return ReadNth(_G.GetCritChance, 1)                     end
local function SpellCrit()  return ReadNth(_G.GetSpellCritChance, 1)                end
local function SpellPen()   return ReadNth(_G.GetSpellPenetration, 1)               end
local function Dodge()      return ReadNth(_G.GetDodgeChance, 1)                    end
local function Parry()      return ReadNth(_G.GetParryChance, 1)                    end
local function Block()      return ReadNth(_G.GetBlockChance, 1)                    end

-- UnitAttackPower 返回 (base, posBuff, negBuff)；三者相加与角色面板对齐，客户端允许负 buff（虚弱等 debuff）
-- 时钳到 0，与 StatsPro 的 Nonnegative 一致。
local function MeleeAP()
    local total = SumNth(_G.UnitAttackPower, 1, 3, "player")
    if not total then return nil end
    return math.max(0, total)
end

-- 六系法强取最大值：Holy=2 / Fire=3 / Nature=4 / Frost=5 / Shadow=6 / Arcane=7（StatsPro 同款 school 索引）。
-- 不猜专精对应哪系，直接给"你能打出的最高那一系"；对多系职业（战斗/惩戒圣骑士、平衡德）尤其合适。
local function BestSpellPower()
    local best
    for school = 2, 7 do
        local v = ReadNth(_G.GetSpellBonusDamage, 1, school)
        if v and (not best or v > best) then best = v end
    end
    return best
end

-- 护甲减伤：优先用 C_PaperDollInfo.GetArmorEffectiveness（返回伤害倍率，1 - 倍率 = 减伤）；
-- 客户端没这条 API 时退回经典公式 armor / (armor + 400 + 85 * attackerLevel)，上限 75%。
-- attackerLevel 用 玩家等级 + 3（副本 BOSS 的等级修正）。
local function ArmorMitigation()
    local armor = ReadNth(_G.UnitArmor, 2, "player")
    if not armor then return nil end
    local level = ReadNth(_G.UnitLevel, 1, "player")
    if not level or level < 1 then return nil end
    local attackerLevel = level + 3

    local api = _G.C_PaperDollInfo
    if api and type(api.GetArmorEffectiveness) == "function" then
        local ok, eff = pcall(api.GetArmorEffectiveness, armor, attackerLevel)
        eff = ok and Secrets.Number(eff) or nil
        if eff and eff >= 0 and eff <= 1 then
            local pct = (1 - eff) * 100
            if pct > 75 then pct = 75 end
            return pct
        end
    end

    local pct = armor / (armor + 400 + 85 * attackerLevel) * 100
    if pct > 75 then pct = 75 end
    return pct
end

local ROWS = {
    caster = {
        { label = "命中", value = SpellHit,        format = "%.1f%%" },
        { label = "法强", value = BestSpellPower,  format = "%.0f"   },
        { label = "暴击", value = SpellCrit,       format = "%.1f%%" },
        { label = "穿透", value = SpellPen,        format = "%.0f"   }, -- 属性不存在时 value 返回 nil，自动不显示
    },
    tank = {
        { label = "躲闪", value = Dodge,          format = "%.1f%%" },
        { label = "招架", value = Parry,          format = "%.1f%%" },
        { label = "格挡", value = Block,          format = "%.1f%%" },
        { label = "减伤", value = ArmorMitigation, format = "%.1f%%" },
    },
    physical = {
        { label = "命中", value = MeleeHit,   format = "%.1f%%" },
        { label = "AP",   value = MeleeAP,    format = "%.0f"   },
        { label = "暴击", value = MeleeCrit,  format = "%.1f%%" },
    },
}

local CATEGORY_LABEL = { caster = "法系输出", tank = "坦克", physical = "物理输出" }

--- 当前专精的角色（"TANK" / "HEALER" / "DAMAGER"），读不到返回 nil。
--- 入口取 `C_SpecializationInfo`：12.1.5 实机验过这个命名空间（cd1f6d7 正文），1.60 侧目前只有
--- 离线依据（`docs/api/FUNCTIONS.md` 收录它）—— **待 1.60 复验，上线日随 `/mui compat` 补**；
--- 而 `GetSpecialization` / `GetSpecializationInfo` 那对全局在 1.60 不是全局（api-audit 的
--- `[moved]` 就是它）—— 所以只走 C_*，不要再加全局兜底。
--- 返回序：specId, name, description, icon, **role**, ...（12.1.5 实测序 = 历史证据；1.60 与上一句一并 `/mui compat` 核）。
local function CurrentSpecRole()
    local index = CurrentSpecIndex()
    if not index then return nil end
    local api = _G.C_SpecializationInfo
    if not api or type(api.GetSpecializationInfo) ~= "function" then return nil end
    local ok, _, _, _, _, role = pcall(api.GetSpecializationInfo, index, false, false)
    if not ok or type(role) ~= "string" then return nil end
    return role
end

--- 智力是不是主属性（法系 / 治疗 → true）。三样里任何一样读不到 → nil。
local function IntellectPrimary()
    local int = ReadNth(_G.UnitStat, 1, "player", LE_UNIT_STAT_INTELLECT)
    if not int then return nil end
    local str = ReadNth(_G.UnitStat, 1, "player", LE_UNIT_STAT_STRENGTH)
    local agi = ReadNth(_G.UnitStat, 1, "player", LE_UNIT_STAT_AGILITY)
    if not str or not agi then return nil end
    return int >= str and int >= agi
end

--- 坦克 / 法系 / 物理 三档（口径见文件头上那段注释）。
local function ComputeCategory()
    if CurrentSpecRole() == "TANK" then return "tank" end
    local intel = IntellectPrimary()
    if intel == nil then return nil end
    return intel and "caster" or "physical"
end

-- 分类**只算两次**：角色进入世界时一次、点开面板时再算一次。
-- 别每 2 秒重算 —— 受限状态下 role / 属性都是机密值，重算只会把已经对的结果改错。
local cachedCategory

local function RefreshCategory()
    cachedCategory = ComputeCategory()
    return cachedCategory
end

local function CurrentCategory()
    return cachedCategory
end

-- 职业判定在**角色进入世界**那一刻算一次（玩家定的时机），之后只靠点击触发。
-- 算完就注销：`PLAYER_ENTERING_WORLD` 每次换地图都会发，重算没有意义。
local categoryDriver = CreateFrame("Frame")
categoryDriver:RegisterEvent("PLAYER_ENTERING_WORLD")
categoryDriver:SetScript("OnEvent", function(self)
    self:UnregisterEvent("PLAYER_ENTERING_WORLD")
    RefreshCategory()
end)

-- 下挂窗口：块本体只画"属性"两个字（入口按钮）；点击才建面板、才读 API，关闭即停表。
-- 之所以点开才读：本客户端所有属性 API 都带 SecretWhenUnitStatsRestricted，
-- 常驻轮询在战斗 / 副本里 90% 是拿到 nil 的空转；玩家真要看时才读，节省资源。

local PANEL_WIDTH   = 200
local PANEL_LINE_H  = 18
local PANEL_PAD     = 10
local PANEL_REFRESH = 2   -- 面板开着时每 2 秒重读一遍
local PANEL_ROWS    = 4   -- 最多四行（caster / tank 有 4 行，physical 只有 3 行，最后一行留空）

local statsPanel, statsPanelTitle, statsPanelClose
local statsPanelRows, statsTick = {}, 0

local function HideStatsPanel()
    if statsPanel then statsPanel:Hide() end
end

-- 每次打开 / 每次 tick 都跑：读值 + 写字段。读不到写 "—"（专精判不出则整块空）。
local function FillStatsPanel()
    if not statsPanel then return end

    local category = CurrentCategory()
    if not category then
        statsPanelTitle:SetText("属性")
        for i = 1, PANEL_ROWS do
            local view = statsPanelRows[i]
            if view then
                view.label:SetText("")
                view.value:SetText("")
            end
        end
        return
    end

    statsPanelTitle:SetText("属性 · " .. (CATEGORY_LABEL[category] or ""))
    local spec = ROWS[category]
    for i = 1, PANEL_ROWS do
        local view = statsPanelRows[i]
        local row  = spec[i]
        if view then
            if not row then
                view.label:SetText("")
                view.value:SetText("")
            else
                local v = row.value()
                view.label:SetText(row.label)
                view.value:SetText(v and string.format(row.format, v) or "—")
            end
        end
    end
end

-- 条贴屏幕上沿 → 面板向下挂；贴下沿 → 向上挂。每次 Show 都重锚（编辑模式可能已经搬动过条）。
local function AnchorStatsPanel()
    local block = M:GetBlock("stats")
    if not statsPanel or not block or not block.frame then return end
    statsPanel:ClearAllPoints()
    if M:GetSetting("anchorTop") ~= false then
        statsPanel:SetPoint("TOPLEFT",  block.frame, "BOTTOMLEFT", 0, -2)
    else
        statsPanel:SetPoint("BOTTOMLEFT", block.frame, "TOPLEFT",   0,  2)
    end
end

local function BuildStatsPanel()
    if statsPanel then return statsPanel end
    local block = M:GetBlock("stats")
    if not block or not block.frame then return nil end
    if type(Widget) ~= "table" or type(Widget.Theme) ~= "function" then return nil end

    -- UIParent 子框（不是 block.frame 的子框）：条体是 BACKGROUND 档，面板要压过游戏世界。
    local frame = CreateFrame("Frame", "MonetUIInfoBarStatsPanel", UIParent, "BackdropTemplate")
    frame:SetFrameStrata("DIALOG")
    frame:SetSize(PANEL_WIDTH, PANEL_PAD * 2 + PANEL_LINE_H * (PANEL_ROWS + 1))
    frame:SetClampedToScreen(true)
    frame:EnableMouse(true)
    frame:SetMovable(false)
    if Widget.Theme then
        Widget:Theme(frame, { thickness = 1, bgAlpha = 0.92, borderAlpha = 1 })
    end

    -- 标题
    local title = Widget:Font(frame, 12, "pixel", "bright", "LEFT")
    -- section 档（12）+ bright 覆盖：深底亮字，TextTier 的 edge 会把它压暗，必须补回 bright。
    if ns.Skin then ns.Skin:TextTier(title, "section"); ns.Skin:ColorText(title, "bright") end
    title:SetPoint("TOPLEFT",  frame, "TOPLEFT",  PANEL_PAD, -PANEL_PAD)
    title:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PANEL_PAD * 3, -PANEL_PAD)
    title:SetText("属性")
    statsPanelTitle = title

    -- 关闭按钮走 `Widget:CloseButton`（✕ 材质与边框色统一），别再在调用点补 Skin:CloseButton
    -- （漏一处就会留暴雪红圆钮）。OnClick 覆盖成"只收我们的面板"。
    local close = Widget:CloseButton(frame, 20)
    close:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 3, 3)
    close:SetScript("OnClick", HideStatsPanel)
    statsPanelClose = close

    -- 四行 label / value
    for i = 1, PANEL_ROWS do
        local label = Widget:Font(frame, 12, "pixel", "neutral", "LEFT")
        label:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_PAD, -PANEL_PAD - PANEL_LINE_H * i)
        label:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PANEL_WIDTH / 2, -PANEL_PAD - PANEL_LINE_H * i)

        local value = Widget:Font(frame, 12, "pixel", "bright", "RIGHT")
        value:SetPoint("TOPLEFT", frame, "TOPLEFT", PANEL_WIDTH / 2, -PANEL_PAD - PANEL_LINE_H * i)
        value:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -PANEL_PAD, -PANEL_PAD - PANEL_LINE_H * i)

        statsPanelRows[i] = { label = label, value = value }
    end

    -- 关窗即停表：OnUpdate 只在 Show 期间跑；隐藏后什么都不做。
    -- 只在面板显示期间挂着的每帧回调 ⇒ 不进订阅表（空闲不空转），但记进外部账。
    local statsTickRaw = function(self, elapsed)
        local b = M:GetBlock("stats")
        if not b or not b.frame or not b.frame:IsShown() then self:Hide() return end
        local parent = b.frame:GetParent()
        if parent and not parent:IsShown() then self:Hide() return end
        statsTick = statsTick + elapsed
        if statsTick >= PANEL_REFRESH then
            statsTick = 0
            FillStatsPanel()
        end
    end
    frame:SetScript("OnUpdate", ns.Scheduler and ns.Scheduler:Profile("infobar:stats-panel",
        "InfoBar 属性面板", statsTickRaw) or statsTickRaw)

    -- 条本体在宠物对战 / 关模块时会被 SetShown(false)；面板此时也要跟着收，不然会残留一个 DIALOG 层的框体。
    if block.frame.SetScript then
        local prevOnHide = block.frame:GetScript("OnHide")
        block.frame:SetScript("OnHide", function(self)
            if prevOnHide then prevOnHide(self) end
            HideStatsPanel()
        end)
    end

    statsPanel = frame
    frame:Hide()
    return frame
end

local function ShowStatsPanel()
    if not BuildStatsPanel() then return end
    -- 点开 = 重新触发一次判定（玩家定的时机：进入世界一次 + 点击）。
    RefreshCategory()
    AnchorStatsPanel()
    statsTick = 0
    FillStatsPanel()
    statsPanel:Show()
    statsPanel:SetFrameStrata("DIALOG")
end

local function ToggleStatsPanel()
    if statsPanel and statsPanel:IsShown() then
        HideStatsPanel()
    else
        ShowStatsPanel()
    end
end

local function StatsUpdate(block)
    -- 块本体只是入口按钮：常驻只画"属性"两个字，不做任何属性读取。
    M:SetText(block, "属性")
end

local function StatsTooltip(block)
    local tip = Tip()
    if not tip then return end
    if statsPanel and statsPanel:IsShown() then
        pcall(tip.AddLine, tip, "再次点击收起面板", 0.8, 0.8, 0.8)
    else
        pcall(tip.AddLine, tip, "点击查看属性面板", 0.8, 0.8, 0.8)
    end
end

M:RegisterBlock({
    key      = "stats",
    label    = "属性",
    position = "LEFT",
    -- 面板打开时由 OnUpdate 自己刷；关闭后一条 API 都不问，所以块本体不需要挂事件。
    update   = StatsUpdate,
    tooltip  = StatsTooltip,
    onClick  = function(_, button)
        if button == "LeftButton" then ToggleStatsPanel() end
    end,
})
