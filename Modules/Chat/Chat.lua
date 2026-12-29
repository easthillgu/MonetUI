-- 聊天细条（2026-11-27）：**不再自建输入框**，输入框统一交给客户端自己的 `ChatFrame1EditBox`。
--
-- 为什么这么改（用户原话："输入窗可以并到这个 bar 的输入窗吗，合并起来"）：以前这套是
-- "独立 bar + 自建输入框"，屏上就是**两条输入框**（自建那条在上，客户端那条带「说：」头的在下）。
-- 自建那条只能按我们选中的频道发纯文本，`/mui`、`/invite`、物品链接、回复这类斜杠命令一律落到
-- "不支持这个斜杠命令" —— 所以真正能用的是客户端那条。于是反过来合并：**留客户端的输入框，
-- 我们只剩一条 3px 彩色细条贴在它上沿**，点格子 = 改客户端输入框的 chatType 属性并聚焦。
-- 不碰暴雪的 Lua、不覆写全局、不改受保护对象，只写一个普通框的属性（实测 header 会跟着变）。

local ADDON_NAME, ns = ...

local M = {}
local EventBus, Secrets, Scheduler = ns.EventBus, ns.Secrets, ns.Scheduler
local Color, Media = ns.Color, ns.Media

local HOME = _G.LE_PARTY_CATEGORY_HOME or 1
local INSTANCE = _G.LE_PARTY_CATEGORY_INSTANCE or 2
-- 自定义频道（「综合 / 本地防务 / 大脚世界频道 …」）。
-- 2026-11-27 实测：`Enum.PermanentChatChannelType` 是一张**表**（不是值），拿它当频道类型比较
-- 会把所有自定义频道判掉、这本名单一直是空的（而且零报错）；真正的取值在 `Enum.ChatChannelType.Custom = 1`。
local CUSTOM_CHANNEL = _G.Enum and _G.Enum.ChatChannelType and _G.Enum.ChatChannelType.Custom or 1

--- 聊天模块的存档子表（`MonetUIDB.chat`）。放最前面：下面几段（细条 / 过滤 / 增强 / 样式）都读它。
local function ChatDB()
    local db = ns:DB()
    if type(db) ~= "table" then return {} end
    if type(db.chat) ~= "table" then db.chat = {} end
    return db.chat
end

local EVENTS = {
    "CHANNEL_UI_UPDATE", "CHANNEL_FLAGS_UPDATED", "GROUP_ROSTER_UPDATE",
    "RAID_ROSTER_UPDATE", "PLAYER_GUILD_UPDATE", "PLAYER_ENTERING_WORLD",
    "UPDATE_CHAT_WINDOWS",
}

local frame = nil
local customChannels, watching = {}, false
local active = false
-- 前向声明：`Render()`（在本文件靠前处）也要调它；直接写成后面的 `local function`
-- 会让 Render 里的名字解析成全局 nil（AGENTS「静态闸门抓不到」那条）。
local FollowWidth

--- 模块内增强开关：默认开启，只有显式写成 false 才关。
--- ⚠ 必须放在 `local active` 之后：写在前面的话 `active` 会解析成全局 nil，开关永远读成"关"。
local function ChatOn(key)
    if not active then return false end
    return ChatDB()[key] ~= false
end

local function ReadText(value)
    if type(value) ~= "string" or not Secrets.CanRead(value) then return nil end
    return value
end

local function ReadNumber(value)
    if type(value) ~= "number" then return nil end
    return Secrets.Number(value)
end

local function ReadBool(value, default)
    if type(value) ~= "boolean" or not Secrets.CanRead(value) then return default end
    return Secrets.Bool(value, default)
end

local function InGroup(category)
    local fn = _G.IsInGroup
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, category)
    return ok and ReadBool(value, false) or false
end

local function InRaid(category)
    local fn = _G.IsInRaid
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn, category)
    return ok and ReadBool(value, false) or false
end

local function InGuild()
    local fn = _G.IsInGuild
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn)
    return ok and ReadBool(value, false) or false
end

local function IsOfficer()
    local api = _G.C_GuildInfo
    local fn = api and api.IsGuildOfficer
    if type(fn) ~= "function" then return false end
    local ok, value = pcall(fn)
    return ok and ReadBool(value, false) or false
end

-- 固定频道：细条只用其中 6 个（本 / 官 只在细条外，靠 `/i`、`/o` 直达），
-- 但保留完整名单，`available()` 供细条判断"这个场景能不能用"。
local FIXED = {
    { key = "SAY", label = "说", chatType = "SAY", available = function() return true end },
    { key = "YELL", label = "喊", chatType = "YELL", available = function() return true end },
    { key = "WHISPER", label = "密", chatType = "WHISPER", available = function() return true end },
    { key = "PARTY", label = "队", chatType = "PARTY", available = function()
        return InGroup(HOME) and not InRaid(HOME)
    end },
    { key = "RAID", label = "团", chatType = "RAID", available = function() return InRaid(HOME) end },
    { key = "INSTANCE_CHAT", label = "本", chatType = "INSTANCE_CHAT", available = function()
        return InGroup(INSTANCE)
    end },
    { key = "GUILD", label = "会", chatType = "GUILD", available = InGuild },
    { key = "OFFICER", label = "官", chatType = "OFFICER", available = function()
        return InGuild() and IsOfficer()
    end },
}

local BY_TYPE, BY_KEY = {}, {}
for _, entry in ipairs(FIXED) do
    BY_TYPE[entry.chatType] = entry
    BY_KEY[entry.key] = entry
end

local function ResolveChannel(identifier)
    local api = _G.C_ChatInfo
    local fn = api and api.GetChannelInfoFromIdentifier
    if type(fn) ~= "function" then return nil end
    if type(identifier) == "number" then
        identifier = tostring(identifier)
    elseif type(identifier) ~= "string" then
        return nil
    end
    local ok, info = pcall(fn, identifier)
    if not ok or type(info) ~= "table" then return nil end
    local localID = ReadNumber(info.localID)
    local name = ReadText(info.name)
    local channelType = ReadNumber(info.channelType)
    if not localID or localID <= 0 or not name or name == "" or channelType ~= CUSTOM_CHANNEL then
        return nil
    end
    return { key = "CHANNEL", chatType = "CHANNEL", label = name, name = name, localID = localID }
end

local function CollectCustomChannels()
    local out, seen = {}, {}
    local fn = _G.GetChannelName
    if type(fn) ~= "function" then return out end
    for index = 1, 20 do
        local ok, localID = pcall(fn, index)
        if ok then
            local id = ReadNumber(localID)
            if id and id > 0 and not seen[id] then
                local channel = ResolveChannel(id)
                if channel then
                    seen[id] = true
                    out[#out + 1] = channel
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.localID < b.localID end)
    return out
end

local function SameTarget(a, b)
    if not a or not b then return false end
    if a.chatType ~= b.chatType then return false end
    if a.chatType == "CHANNEL" then return a.name == b.name end
    return true
end

-- ------------------------------------------------------------------ 客户端的输入框（唯一入口）
local function NativeEditBox()
    local eb = _G.ChatFrame1EditBox
    if type(eb) ~= "table" then return nil end
    return eb
end

-- 当前真正在输入的窗口（玩家可能用 ChatFrame4EditBox 而不是 1 号窗）；读不到再回落后台窗。
local function ActiveEditBox()
    local active = _G.ACTIVE_CHAT_EDIT_BOX
    if type(active) == "table" and type(active.GetAttribute) == "function" then return active end
    local last = _G.LAST_ACTIVE_CHAT_EDIT_BOX
    if type(last) == "table" and type(last.GetAttribute) == "function" then return last end
    return NativeEditBox()
end

local function EditBoxAttr(eb, name)
    if not eb or type(eb.GetAttribute) ~= "function" then return nil end
    local ok, value = pcall(eb.GetAttribute, eb, name)
    if not ok or value == nil then return nil end
    return ReadText(value)
end

--- 输入框的频道号（`channelTarget` 属性：可能是数字 localID，也可能是频道名 —— 见 1.60
--- ChatFrameEditBox.lua `GetChannelTarget`）。`channel` 是旧版写错的键（暴雪只认 `channelTarget`）。
local function EditBoxChannelID(eb)
    if not eb or type(eb.GetAttribute) ~= "function" then return nil end
    local ok, value = pcall(eb.GetAttribute, eb, "channelTarget")
    if not ok or value == nil then return nil end
    local okNum, id = pcall(tonumber, value)
    if okNum and type(id) == "number" and id > 0 then return id end
    local name = ReadText(value)
    if not name then return nil end
    local resolve = _G.GetChannelName
    if type(resolve) ~= "function" then return nil end
    local ok2, resolved = pcall(resolve, name)
    if ok2 and type(resolved) == "number" and resolved > 0 then return resolved end
    return nil
end

local function NativeAttr(name)
    return EditBoxAttr(ActiveEditBox(), name)
end

local function NativeChannelID()
    return EditBoxChannelID(ActiveEditBox())
end

--- 客户端输入框此刻的目标；读不到就按「说」。细条高亮照它画，玩家用 Tab 换频道、`/p` 之类也能跟上。
--- 可传 editBox 明确指定读哪一个窗（Tab 切换时传按 Tab 的那个输入框）。
local function NativeTarget(editBox)
    local eb = editBox or ActiveEditBox()
    local chatType = EditBoxAttr(eb, "chatType")
    if not chatType then return BY_KEY.SAY end
    if chatType == "CHANNEL" then
        local id = EditBoxChannelID(eb)
        for _, channel in ipairs(customChannels) do
            if id and channel.localID == id then return channel end
        end
        return BY_KEY.SAY
    end
    return BY_TYPE[chatType] or BY_KEY.SAY
end

-- ------------------------------------------------------------------ 频道细条（贴在输入框上沿）
-- 目标（2026-11-27）：一条**与聊天框同宽、3px 高**的细条，按频道顺序等分成格子，
-- 每格用该频道的颜色 —— 说 / 喊 / 密 / 队 / 团 / 公 / 世界（大脚世界频道）。
-- 3px 高不好点 ⇒ 整条给 6px 命中高度（色块只画最下面 3px，正好压在输入框顶边上）。
-- 三档透明度：当前频道 100%，本场景可用但不是当前 55%，本场景用不上（不在队/团/公会、没这个世界频道）18%。
-- 颜色一律取 `ChatTypeInfo[<chatType>]`（1.60.1 / 71139 实测存在），缺表时用下面的兜底色。
local STRIP_SLOTS = {
    { key = "SAY",     chatType = "SAY",     label = "说" },
    { key = "YELL",    chatType = "YELL",    label = "喊" },
    { key = "WHISPER", chatType = "WHISPER", label = "密" },
    { key = "PARTY",   chatType = "PARTY",   label = "队" },
    { key = "RAID",    chatType = "RAID",    label = "团" },
    { key = "GUILD",   chatType = "GUILD",   label = "公" },
    { key = "WORLD",   chatType = "CHANNEL", label = "世界" },
}
local STRIP_PAINT, STRIP_HIT = 3, 10
-- 细条/输入框的最小宽度：玩家把聊天窗拖得极窄时兜一下，免得输入区没地方。
local MIN_BAR_WIDTH = 260
local STRIP_ALPHA_IDLE, STRIP_ALPHA_OFF = 0.55, 0.18
local STRIP_FALLBACK = {
    SAY = { 1, 1, 1 }, YELL = { 1, 0.25, 0.25 }, WHISPER = { 1, 0.5, 1 },
    PARTY = { 0.66, 0.66, 1 }, RAID = { 1, 0.5, 0 }, GUILD = { 0.25, 1, 0.25 },
    CHANNEL = { 1, 0.75, 0.75 },
}
local strips = {}   -- 每格一个按钮（含 3px 色块），Build 时建一次

local function ChannelRGB(chatType)
    local info = _G.ChatTypeInfo and _G.ChatTypeInfo[chatType]
    if type(info) == "table" then
        local r, g, b = info.r, info.g, info.b
        if type(r) == "number" and type(g) == "number" and type(b) == "number" then
            return r, g, b
        end
    end
    local fallback = STRIP_FALLBACK[chatType] or STRIP_FALLBACK.SAY
    return fallback[1], fallback[2], fallback[3]
end

--- 「世界」格的目标 = 大脚世界频道（名字里带「世界」的自定义频道；不在这个频道里时这格不可点）。
local function WorldChannel()
    for _, channel in ipairs(customChannels) do
        local name = channel.name
        if type(name) == "string"
            and (string.find(name, "世界") or string.find(string.lower(name), "world")) then
            return channel
        end
    end
    return nil
end

local function SlotTarget(slot)
    if slot.key == "WORLD" then return WorldChannel() end
    return BY_KEY[slot.key]
end

local function SlotAvailable(slot, target)
    if not target then return false end
    if slot.key == "WORLD" then return true end
    return target.available()
end

local function Render(editBox)
    if not frame then return end
    local current = NativeTarget(editBox)
    local count = #STRIP_SLOTS
    local segWidth = frame:GetWidth() / count
    for index = 1, count do
        local slot = STRIP_SLOTS[index]
        local seg = strips[index]
        local target = SlotTarget(slot)
        local available = SlotAvailable(slot, target)
        seg.slot = slot
        seg.target = target
        seg.usable = available
        seg:ClearAllPoints()
        seg:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", math.floor((index - 1) * segWidth), 0)
        seg:SetSize(math.max(2, math.floor(segWidth)), STRIP_HIT)
        local r, g, b = ChannelRGB(slot.chatType)
        seg.tex:SetColorTexture(r, g, b, 1)
        if not available then
            seg.tex:SetAlpha(STRIP_ALPHA_OFF)
        elseif SameTarget(current, target) then
            seg.tex:SetAlpha(1)
        else
            seg.tex:SetAlpha(STRIP_ALPHA_IDLE)
        end
        seg:EnableMouse(true)
    end
    -- 不可用的格子也要收鼠标（右键拖动得通），左键点击在 OnClick 里按 usable 挡掉。
    FollowWidth()
end

--- 重画输入框左侧那枚频道抬头（`[说]/[队]…`）。只是显示刷新，pcall 兜住；不碰任何安全状态。
local function RefreshHeader(eb)
    eb = eb or NativeEditBox()
    if not eb then return end
    -- 优先调用输入框自己的 UpdateHeader（每个 ChatFrameN 各一份）；旧全局 ChatEdit_UpdateHeader 只作兜底。
    if type(eb.UpdateHeader) == "function" then
        local ok = pcall(eb.UpdateHeader, eb)
        if ok then return end
    end
    local fn = _G.ChatEdit_UpdateHeader
    if type(fn) == "function" then pcall(fn, eb) end
end

--- 点格子 = 把客户端输入框切到这一格并聚焦（只写属性，不调暴雪的 Lua）。
local function ApplySlot(slot)
    local eb = ActiveEditBox()
    local target = SlotTarget(slot)
    if not eb or not target then return end
    pcall(eb.SetAttribute, eb, "chatType", target.chatType)
    pcall(eb.SetAttribute, eb, "channel", nil) -- 旧版写错的键（暴雪只认 channelTarget），清掉
    if target.chatType == "CHANNEL" then
        -- 1.60 ChatFrameEditBox.lua：`channelTarget` 可以是频道号或频道名，按 localID 写最稳。
        pcall(eb.SetAttribute, eb, "channelTarget", target.localID or target.name)
    else
        pcall(eb.SetAttribute, eb, "channelTarget", nil)
    end
    pcall(eb.Show, eb)
    pcall(eb.SetFocus, eb)
    RefreshHeader(eb)
    if target.chatType == "WHISPER" then
        local ok, text = pcall(eb.GetText, eb)
        if ok and (ReadText(text) or "") == "" then
            pcall(eb.SetText, eb, "/w ")
            pcall(eb.SetCursorPosition, eb, 3)
        end
    end
    Render()
end

local function RefreshChannels()
    if not frame then return end
    customChannels = CollectCustomChannels()
    Render()
end

-- ------------------------------------------------------------------ 不再碰输入框（2026-11-27 定案）
-- 玩家结论："把输入窗移位功能取消掉，只加一个条"。前几版（右键拖动、对齐动作条、抬高 32px 避开页签）
-- 全都作废：本模块**不写客户端输入框的任何几何**（锚点、宽度、显隐一律归客户端），只做那条细条。
-- 客户端自己的布局会把 `ChatFrame1EditBox` 锚回 `ChatFrame1` 上沿（0 偏移），抬高的偏移会被它拨回 ——
-- 我们拦一次它拨一次，屏上就"被拉回"。既然不能禁，那就不碰。
-- 下面这段只为清掉前几版留下的痕迹：存档里的旧位置键删掉，锚点若被抬过就还原成客户端那两条 0 偏移。
local LEGACY_STORE_KEY = "ChatInput"

local function ClientHost()
    local host = _G.ChatFrame1
    if type(host) ~= "table" or type(host.GetTop) ~= "function" then return nil end
    return host
end

--- 清掉前几版留下的位置存档 + 把输入框还给客户端原来的两条锚点（0 偏移）。
local function ReleaseInput()
    local changed = false
    local db = ns:DB()
    local chat = db and db.chat
    local store = chat and chat.positions
    if store and store[LEGACY_STORE_KEY] then
        store[LEGACY_STORE_KEY] = nil
        changed = true
    end
    local eb, host = NativeEditBox(), ClientHost()
    if not eb or not host then return changed end
    local okN, count = pcall(eb.GetNumPoints, eb)
    local okP, point, relative, _, _, y = pcall(eb.GetPoint, eb, 1)
    -- 只有"确实被我们动过"才写：正常就是 2 点、参照 ChatFrame1、偏移 0。
    if okN and count == 2 and okP and point == "BOTTOMLEFT" and relative == host
        and math.abs((tonumber(y) or 0)) < 1 then
        return changed
    end
    pcall(eb.ClearAllPoints, eb)
    pcall(eb.SetPoint, eb, "BOTTOMLEFT", host, "TOPLEFT", 0, 0)
    pcall(eb.SetPoint, eb, "BOTTOMRIGHT", host, "TOPRIGHT", 0, 0)
    return true
end

-- ------------------------------------------------------------------ 刷屏过滤（ChatFrameUtil.AddMessageEventFilter）
-- taint 判例：绝不替换 ChatFrame_AddMessage / AddMessage（污染暴雪全部调用点，战场进出提示会每帧报错），
-- 只注册官方消息事件过滤器（回调返回 true = 丢弃；可以是机密串，读不了就放行）。
-- 也绝不往 chatFrame 对象上写字段（ShestakUI 把 repeatMessages 记在 self 上，这里改成模块旁表）。
local SYSTEM_EVENTS = {
    "CHAT_MSG_CHANNEL_JOIN", "CHAT_MSG_CHANNEL_LEAVE", "CHAT_MSG_CHANNEL_NOTICE",
    "CHAT_MSG_AFK", "CHAT_MSG_DND",
}
local REPEAT_AND_SPAM_EVENTS = { "CHAT_MSG_CHANNEL", "CHAT_MSG_YELL" }
local BUILTIN_SPAM_WORDS = {
    "代练", "代打", "代充", "工作室", "加微信", "微信号", "加vx", "qq群",
    "出售金币", "低价出金", "金币交易", "卖金币", "收金币", "平台交易",
    "包赔", "秒到账", "专业代", "专业带",
}
local SPAM_URL_HINTS = { "http://", "https://", "www.", ".com", ".cn" }
local REPEAT_WINDOW = 60          -- 同一发送者同频道重复同一句的判重窗口（秒）
local repeatSeen = {}             -- "sender\0channel" -> { text, at }
local repeatCount = 0
local ECF_WINDOW = 30             -- 近似判重每个发送者保留的最近行数（对齐 Andromeda ECF 的 30 行）
local ECF_RATIO = 0.1             -- 归一化编辑距离阈值：diff / 长度 <= 0.1 视为同一句刷屏
local ECF_MIN_LEN = 10            -- 太短的句子不做近似比较（"1""哈哈" 之间容易被误判）
local ECF_MAX_LEN = 240           -- 超长文本直接跳近似比较（不值得花 CPU）
local ecfSeen = {}                -- "sender\0channel" -> { {text, at}, ... }
local ecfCount = 0
local filtersBound = false

--- 刷屏过滤总开关 + 分类开关（默认全开：只有显式写成 false 才关）。
local function FilterOn(key)
    if not active then return false end
    local db = ChatDB()
    if db.spamFilter == false then return false end
    return db[key] ~= false
end

local function DropSystemNotice()
    if FilterOn("filterSystem") then return true end
end

local function DropEmptySystem(_, _, text)
    if not FilterOn("filterSystem") then return end
    if type(text) == "string" and Secrets.CanRead(text) and text == "" then return true end
end

local function IsOwnSender(sender)
    local short = sender
    local fn = _G.Ambiguate
    if type(fn) == "function" then
        local ok, value = pcall(fn, sender, "short")
        if ok and type(value) == "string" and Secrets.CanRead(value) then short = value end
    end
    local nameFn = _G.UnitName
    if type(nameFn) == "function" then
        local ok, me = pcall(nameFn, "player")
        if ok and type(me) == "string" and Secrets.CanRead(me) and short == me then return true end
    end
    return false
end

--- 去掉文本里的贴图 / 着色 / 超链接包装，只留"看得见的字"（供判重、近似比较、白名单匹配用）。
--- 刷屏机器人常靠「换个颜色码 / 加点空格符号」躲判重，归一化之后才比得出来。
local function PlainText(text)
    local s = text
    s = string.gsub(s, "|A.-|a", "")
    s = string.gsub(s, "|T.-|t", "")
    s = string.gsub(s, "|H.-|h(.-)|h", "%1")
    s = string.gsub(s, "|c%x%x%x%x%x%x%x%x", "")
    s = string.gsub(s, "|r", "")
    s = string.gsub(s, "|n", " ")
    s = string.gsub(s, "%s+", "")
    s = string.gsub(s, "[%p%c]", "")
    return s
end

-- 编辑距离用的两行缓冲（模块级复用，避免每条消息都新建 O(n*m) 的表）。
local ECF_ROW_A, ECF_ROW_B = {}, {}

--- 带上限的 Levenshtein 距离：超过 limit 或超长就返回 nil（省得把整张矩阵算完）。
local function EditDistanceBounded(a, b, limit)
    local la, lb = #a, #b
    if la == 0 then return lb <= limit and lb or nil end
    if lb == 0 then return la <= limit and la or nil end
    if la > ECF_MAX_LEN or lb > ECF_MAX_LEN then return nil end
    local prev, cur = ECF_ROW_A, ECF_ROW_B
    for j = 0, lb do prev[j] = j end
    for i = 1, la do
        cur[0] = i
        local ca = string.byte(a, i)
        local rowMin = i
        for j = 1, lb do
            local cost = (ca == string.byte(b, j)) and 0 or 1
            local v = prev[j] + 1
            local ins = cur[j - 1] + 1
            if ins < v then v = ins end
            local sub = prev[j - 1] + cost
            if sub < v then v = sub end
            cur[j] = v
            if v < rowMin then rowMin = v end
        end
        if rowMin > limit then return nil end
        for j = 0, lb do prev[j] = cur[j] end
    end
    return prev[lb] <= limit and prev[lb] or nil
end

--- 白名单：文本（原样或归一化后）含其中任意词就当正常发言，跳过关键词 / 近似判重。
local function IsWhitelisted(lowered, plain)
    local white = ChatDB().spamWhite
    if type(white) ~= "table" then return false end
    for i = 1, #white do
        local word = white[i]
        if type(word) == "string" and word ~= "" then
            local lw = string.lower(word)
            if string.contains(lowered, lw)
                or (plain ~= "" and string.contains(plain, lw)) then
                return true
            end
        end
    end
    return false
end

--- CHAT_MSG_CHANNEL / CHAT_MSG_YELL 共用：(chatFrame, event, text, sender, language, channel)
local function PlayerSpamFilter(_, event, text, sender, _, channel)
    if not active then return end
    if type(text) ~= "string" or not Secrets.CanRead(text) then return end
    if type(sender) ~= "string" or not Secrets.CanRead(sender) or sender == "" then return end
    if IsOwnSender(sender) then return end

    local lowered = string.lower(text)
    local plain = PlainText(lowered)
    local whitelisted = IsWhitelisted(lowered, plain)
    local key = sender .. "\0" .. tostring(channel or event)
    local now = (type(_G.GetTime) == "function" and _G.GetTime()) or 0

    if FilterOn("filterRepeat") then
        if repeatCount > 200 then
            repeatSeen = {}
            repeatCount = 0
        end
        if ecfCount > 300 then
            ecfSeen = {}
            ecfCount = 0
        end
        local prev = repeatSeen[key]
        if prev and prev.text == lowered and (now - prev.at) <= REPEAT_WINDOW then
            prev.at = now
            return true
        end
        -- 近似判重（Andromeda ECF 口径）：同发送者、同频道、最近 30 行里跟哪行太像就当重复刷屏。
        if not whitelisted and #plain >= ECF_MIN_LEN then
            local list = ecfSeen[key]
            if not list then
                list = {}
                ecfSeen[key] = list
                ecfCount = ecfCount + 1
            end
            local fresh, kept = {}, 0
            for i = 1, #list do
                if now - list[i].at <= REPEAT_WINDOW then
                    kept = kept + 1
                    fresh[kept] = list[i]
                end
            end
            list = fresh
            ecfSeen[key] = list
            local limit = math.round(ECF_RATIO * #plain)
            local hit = false
            for i = 1, #list do
                local other = list[i].text
                if math.abs(#other - #plain) <= limit then
                    if EditDistanceBounded(plain, other, limit) then
                        hit = true
                        break
                    end
                end
            end
            if hit then
                for j = #list, 1, -1 do
                    if list[j].text == plain then table.remove(list, j) end
                end
                list[#list + 1] = { text = plain, at = now }
                if #list > ECF_WINDOW then table.remove(list, 1) end
                repeatSeen[key] = { text = lowered, at = now }
                return true
            end
            list[#list + 1] = { text = plain, at = now }
            if #list > ECF_WINDOW then table.remove(list, 1) end
        end
        if not prev then repeatCount = repeatCount + 1 end
        repeatSeen[key] = { text = lowered, at = now }
    end

    if FilterOn("filterKeywords") and not whitelisted then
        for i = 1, #BUILTIN_SPAM_WORDS do
            if string.contains(lowered, BUILTIN_SPAM_WORDS[i]) then return true end
        end
        local words = ChatDB().spamWords
        if type(words) == "table" then
            for i = 1, #words do
                local word = words[i]
                if type(word) == "string" and word ~= ""
                    and string.contains(lowered, string.lower(word)) then
                    return true
                end
            end
        end
        for i = 1, #SPAM_URL_HINTS do
            if string.contains(lowered, SPAM_URL_HINTS[i]) then return true end
        end
    end
end

local function AddMessageEventFilter(event, fn)
    local api = _G.ChatFrameUtil
    if type(api) == "table" and type(api.AddMessageEventFilter) == "function" then
        return pcall(api.AddMessageEventFilter, event, fn)
    end
    local legacy = _G.ChatFrame_AddMessageEventFilter
    if type(legacy) == "function" then
        return pcall(legacy, event, fn)
    end
    return false
end

local function RemoveMessageEventFilter(event, fn)
    local api = _G.ChatFrameUtil
    if type(api) == "table" and type(api.RemoveMessageEventFilter) == "function" then
        pcall(api.RemoveMessageEventFilter, event, fn)
        return
    end
    local legacy = _G.ChatFrame_RemoveMessageEventFilter
    if type(legacy) == "function" then
        pcall(legacy, event, fn)
    end
end

local function InstallFilters()
    if filtersBound then return end
    filtersBound = true
    for _, event in ipairs(SYSTEM_EVENTS) do AddMessageEventFilter(event, DropSystemNotice) end
    AddMessageEventFilter("CHAT_MSG_SYSTEM", DropEmptySystem)
    for _, event in ipairs(REPEAT_AND_SPAM_EVENTS) do AddMessageEventFilter(event, PlayerSpamFilter) end
end

local function RemoveFilters()
    if not filtersBound then return end
    filtersBound = false
    for _, event in ipairs(SYSTEM_EVENTS) do RemoveMessageEventFilter(event, DropSystemNotice) end
    RemoveMessageEventFilter("CHAT_MSG_SYSTEM", DropEmptySystem)
    for _, event in ipairs(REPEAT_AND_SPAM_EVENTS) do RemoveMessageEventFilter(event, PlayerSpamFilter) end
    repeatSeen = {}
    repeatCount = 0
end

-- ------------------------------------------------------------------ 聊天增强（对齐 Andromeda / EUI 的可用部分）
-- 2026-12-26 定案：跟 taint 规则冲突的照搬一律换成官方入口或带守卫的 post-hook ——
--   · 过滤      → ChatFrameUtil.AddMessageEventFilter / AddSenderNameFilter（暴雪自己 securecall、自己判机密）
--   · 链接点击  → hooksecurefunc("SetItemRef", …)（EUI 同款；点击后暴雪没有别的后续，taint 不外溢）
--   · Tab 切频道 → hooksecurefunc("ChatEdit_CustomTabPressed", …)（1.60 FrameXML 专门留给插件的空全局）
-- 按 taint / 版本规则**明确不做**的 Andromeda 功能：
--   · 快捷滚动（Ctrl/Shift+滚轮）：1.60 的滚轮是 ChatFrameOverrides 装在匿名闭包里的，全局
--     `FloatingChatFrame_OnMouseScroll` 没绑到聊天框，且 MonetUI 绝不往暴雪框 HookScript → 不做。
--   · 频道名缩写（改 `CHAT_*_GET` 全局）、替换 CHAT_FONT_HEIGHTS / hook FCF_* / hook AddMessage：
--     规范里全是污染源（EUI doctrine 同样警告）。这里走 NDui 式「整条过滤器 + self:AddMessage」，
--     不碰全局模板、不替换 AddMessage；helper 不在或受限值时原样放行。
--   · 密语 sticky 默认值、战斗隐藏聊天窗、自动切换聊天泡泡、关脏话过滤、斜杠命令拼写记忆 → 不做。

local PLAYER_CHAT_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER",
    "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER",
    "CHAT_MSG_WHISPER", "CHAT_MSG_WHISPER_INFORM",
    "CHAT_MSG_BN_WHISPER", "CHAT_MSG_BN_WHISPER_INFORM", "CHAT_MSG_CHANNEL",
}
local ADDON_SPAM_EVENTS = {
    "CHAT_MSG_SAY", "CHAT_MSG_YELL", "CHAT_MSG_WHISPER", "CHAT_MSG_EMOTE",
    "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER", "CHAT_MSG_CHANNEL",
}
local ROLE_EVENTS = {
    CHAT_MSG_SAY = true, CHAT_MSG_YELL = true, CHAT_MSG_WHISPER = true,
    CHAT_MSG_WHISPER_INFORM = true,
    CHAT_MSG_PARTY = true, CHAT_MSG_PARTY_LEADER = true,
    CHAT_MSG_INSTANCE_CHAT = true, CHAT_MSG_INSTANCE_CHAT_LEADER = true,
    CHAT_MSG_RAID = true, CHAT_MSG_RAID_LEADER = true, CHAT_MSG_RAID_WARNING = true,
}

-- ---------------------------- 插件播报屏蔽（Andromeda addonBlockList 原表）
local ADDON_BLOCK_LIST = {
    "任务进度提示", "%[接受任务%]", "%(任务完成%)", "<大脚", "【爱不易】", "EUI[:_]",
    "打断:.+|Hspell", "PS 死亡: .+>", "%*%*.+%*%*", "<iLvl>", string.rep("%-", 20),
    "<小队物品等级:.+>", "<LFG>", "进度:", "属性通报", "汐寒", "wow.+兑换码",
    "wow.+验证码", "【有爱插件】", "：.+>", "|Hspell.+=>", "<EH>",
}

local function AddonSpamFilter(_, _, text, sender)
    if not FilterOn("filterAddonSpam") then return end
    if type(text) ~= "string" or not Secrets.CanRead(text) then return end
    if type(sender) ~= "string" or not Secrets.CanRead(sender) or sender == "" then return end
    if IsOwnSender(sender) then return end
    for i = 1, #ADDON_BLOCK_LIST do
        if string.find(text, ADDON_BLOCK_LIST[i]) then return true end
    end
end

-- ---------------------------- 拾取提示过滤（Andromeda CheckLoot：低于「优秀」且不是自己捡的就丢）
local LOOT_MIN_RARITY = 2 -- 0 粗糙 / 1 普通 / 2 优秀 / 3 精良 / 4 史诗 …

local function LootFilter(_, _, text, looter)
    if not ChatOn("filterLoot") then return end
    if type(text) ~= "string" or not Secrets.CanRead(text) then return end
    if type(looter) ~= "string" or not Secrets.CanRead(looter) then return end
    local itemID = string.match(text, "item:(%d+):")
    if not itemID then return end
    local getInfo = _G.GetItemInfo
    if type(getInfo) ~= "function" and _G.C_Item and type(_G.C_Item.GetItemInfo) == "function" then
        getInfo = _G.C_Item.GetItemInfo
    end
    if type(getInfo) ~= "function" then return end
    local okId, id = pcall(tonumber, itemID)
    if not okId or type(id) ~= "number" then return end
    local ok, _, _, rarity = pcall(getInfo, id)
    local quality = ok and Secrets.Number(rarity) or nil
    if not quality or quality >= LOOT_MIN_RARITY then return end
    if IsOwnSender(looter) then return end
    return true
end

-- ---------------------------- 网址可点击（Andromeda url.lua → EUI 形态：只走事件过滤器 + SetItemRef hook）
local URL_SCHEME_PATTERN = "[Hh][Tt][Tt][Pp][Ss]?://[%w%-%._~:/?#%[%]@!$&'()*+,;=%%]+"
local URL_WWW_PATTERN = "www%.[%w%-%._~:/?#%[%]@!$&'()*+,;=%%]+"
local LINK_RANGE_PATTERN = "|H.-|h.-|h"
local URL_TAILS = {
    ".", ",", ";", ":", "!", "?", "'", "\"", ")", "]", "}", ">",
    "。", "，", "；", "：", "！", "？", "）", "》", "】", "」", "』", "、",
}

--- 找从 `from` 起最早出现的一个网址（`http(s)://…` 或 `www.…`），返回起止下标。
local function MatchUrl(text, from)
    local s1, e1 = string.find(text, URL_SCHEME_PATTERN, from)
    local s2, e2 = string.find(text, URL_WWW_PATTERN, from)
    if s1 and (not s2 or s1 <= s2) then return s1, e1 end
    return s2, e2
end

--- 网址尾部常粘着句号 / 右括号之类（句读），把尾巴剥掉单独还回去。
local function SplitUrlTail(raw)
    local url, tail = raw, ""
    local trimmed = true
    while trimmed and #url > 0 do
        trimmed = false
        for i = 1, #URL_TAILS do
            local p = URL_TAILS[i]
            if #url > #p and string.endswith(url, p) then
                url = string.sub(url, 1, #url - #p)
                tail = p .. tail
                trimmed = true
                break
            end
        end
    end
    return url, tail
end

--- 网址的链接色：取主题 highlight（`Color:GetHighlight()` 返回 r,g,b,a 四值，只用前三个）。
local function UrlColorCode()
    local r, g, b = 0.85, 0.78, 0.45
    if Color and type(Color.GetHighlight) == "function" then
        local ok, cr, cg, cb = pcall(Color.GetHighlight, Color)
        local nr, ng, nb = Secrets.Number(cr), Secrets.Number(cg), Secrets.Number(cb)
        if ok and nr and ng and nb then r, g, b = nr, ng, nb end
    end
    -- 统一走 ns.Math:TextColorCode：1.60 的 GenerateTextColorCode 返回裸十六进制，
    -- 直接拼进链接会显示字面色值（与任务追踪进度同源问题）。
    return ns.Math:TextColorCode(r, g, b)
end

--- 把一行聊天文本里的裸网址包成 `|Hmoneturl:<url>|h<url>|h`；已有超链接（|H…|h）原样跳过。
local function LinkifyUrls(text)
    if string.contains(text, "|Hmoneturl:") then return nil end
    if not string.contains(text, "://") and not string.contains(text, "www.") then return nil end
    local color = UrlColorCode()
    local out, pos, changed = {}, 1, false
    local n = #text
    while pos <= n do
        local ls, le = string.find(text, LINK_RANGE_PATTERN, pos)
        local us, ue = MatchUrl(text, pos)
        if us and (not ls or us < ls) then
            local url, tail = SplitUrlTail(string.sub(text, us, ue))
            -- 至少 8 个字符且带点（"http://a" 这种半截地址不当链接）
            if #url >= 8 and string.contains(url, ".") and not string.contains(url, "|") then
                out[#out + 1] = string.sub(text, pos, us - 1)
                out[#out + 1] = color .. "|Hmoneturl:" .. url .. "|h" .. url .. "|h|r"
                out[#out + 1] = tail
                pos = ue + 1
                changed = true
            else
                out[#out + 1] = string.sub(text, pos, us)
                pos = us + 1
            end
        elseif ls then
            out[#out + 1] = string.sub(text, pos, le)
            pos = le + 1
        else
            out[#out + 1] = string.sub(text, pos)
            pos = n + 1
        end
    end
    if not changed then return nil end
    return table.concat(out)
end

local function UrlLinkFilter(_, _, text, sender, ...)
    if not ChatOn("linkUrl") then return end
    if type(text) ~= "string" or not Secrets.CanRead(text) then return end
    if type(sender) ~= "string" or not Secrets.CanRead(sender) then return end
    local out = LinkifyUrls(text)
    if out then return false, out, sender, ... end -- results[2..] 会整体顶替原参数表，sender 之后必须原样带上
end

--- 点网址：把地址填进客户端输入框（自己再按回车打开 / 复制），不弹 ItemRef 面板。
local function PutUrlInEditBox(url)
    local eb = NativeEditBox()
    if not eb or type(eb.SetText) ~= "function" then return false end
    pcall(eb.Show, eb)
    local ok = pcall(eb.SetText, eb, url)
    if not ok then return false end
    pcall(eb.SetFocus, eb)
    if type(eb.HighlightText) == "function" then pcall(eb.HighlightText, eb) end
    return true
end

-- ---------------------------- 角色职责图标（官方 AddSenderNameFilter，代替 Andromeda 覆盖 GetColoredName）
local ROLE_TEX = { TANK = "monet_role_tank", HEALER = "monet_role_heal", DAMAGER = "monet_role_dps" }

local function RoleIconString(role)
    local key = ROLE_TEX[role]
    if not key or not Media or type(Media.Texture) ~= "function" then return nil end
    local ok, path = pcall(Media.Texture, Media, key)
    if not ok or type(path) ~= "string" or not Secrets.CanRead(path) then return nil end
    return "|T" .. path .. ":14:14:0:0|t "
end

--- ChatFrameUtil.AddSenderNameFilter 回调：(event, decoratedPlayerName, text, sender, ...)
local function SenderNameFilter(event, decoratedName, text, sender)
    if not ChatOn("roleIcon") then return end
    if not ROLE_EVENTS[event] then return end
    if type(decoratedName) ~= "string" or not Secrets.CanRead(decoratedName) then return end
    if type(sender) ~= "string" or not Secrets.CanRead(sender) then return end
    local fn = _G.UnitGroupRolesAssigned
    if type(fn) ~= "function" then return end
    local ok, role = pcall(fn, sender)
    local roleText = ok and ReadText(role) or nil
    if not roleText or roleText == "NONE" then
        -- 跨服名字（"名字-服务器"）先剥服务器再问一次（Andromeda 同款做法）
        local short = string.match(sender, "^(.-)%s*%-")
        if short and short ~= "" and short ~= sender then
            local ok2, role2 = pcall(fn, short)
            roleText = ok2 and ReadText(role2) or nil
        end
    end
    if not roleText or roleText == "NONE" then return end
    local icon = RoleIconString(roleText)
    if not icon then return end
    return icon .. decoratedName
end

-- ---------------------------- Tab / Shift+Tab 循环切频道（hook ChatEdit_CustomTabPressed）
-- 注意：所有读写都必须针对**当前获得焦点的那个 EditBox**（ChatFrameNEditBox 可能不是 1 号窗：
-- 玩家把小队/团队窗拆到 ChatFrame4 时，旧实现固定去读 ChatFrame1EditBox 的属性，会在 PARTY 上原地卡死）。
local TAB_CYCLE_ORDER = { "SAY", "PARTY", "RAID", "INSTANCE_CHAT", "GUILD", "OFFICER", "CHANNEL" }

local function TabTargets()
    local list = {}
    for i = 1, #TAB_CYCLE_ORDER do
        local chatType = TAB_CYCLE_ORDER[i]
        local entry
        if chatType == "SAY" then
            entry = { chatType = "SAY" }
        elseif chatType == "PARTY" then
            if InGroup(HOME) then entry = { chatType = "PARTY" } end
        elseif chatType == "RAID" then
            if InRaid(HOME) then entry = { chatType = "RAID" } end
        elseif chatType == "INSTANCE_CHAT" then
            if InGroup(INSTANCE) then entry = { chatType = "INSTANCE_CHAT" } end
        elseif chatType == "GUILD" then
            if InGuild() then entry = { chatType = "GUILD" } end
        elseif chatType == "OFFICER" then
            if InGuild() and IsOfficer() then entry = { chatType = "OFFICER" } end
        elseif chatType == "CHANNEL" then
            local world = WorldChannel()
            if world then entry = { chatType = "CHANNEL", channelTarget = world.localID } end
        end
        if entry then list[#list + 1] = entry end
    end
    return list
end

local function SwitchChatType(eb, entry)
    pcall(eb.SetAttribute, eb, "chatType", entry.chatType)
    pcall(eb.SetAttribute, eb, "channel", nil)
    if entry.chatType == "CHANNEL" and entry.channelTarget then
        pcall(eb.SetAttribute, eb, "channelTarget", entry.channelTarget)
    else
        pcall(eb.SetAttribute, eb, "channelTarget", nil)
    end
    RefreshHeader(eb)
end

local function OnCustomTabPressed(eb)
    if not ChatOn("tabSwitch") then return end
    if type(eb) ~= "table" then eb = NativeEditBox() end
    if not eb then return end
    local ok, text = pcall(eb.GetText, eb)
    if ok and type(text) == "string" and Secrets.CanRead(text)
        and string.sub(text, 1, 1) == "/" then
        return -- 斜杠命令的补全留给暴雪自己的 SecureTabPressed
    end
    local shift = false
    if type(_G.IsShiftKeyDown) == "function" then
        local okS, value = pcall(_G.IsShiftKeyDown)
        shift = okS and ReadBool(value, false) or false
    end
    local current = EditBoxAttr(eb, "chatType") or "SAY"
    local currentChannel = (current == "CHANNEL") and EditBoxChannelID(eb) or nil
    if shift and (current == "WHISPER" or current == "BN_WHISPER") then
        SwitchChatType(eb, { chatType = "SAY" })
        Render(eb)
        return
    end
    local list = TabTargets()
    local index
    for i = 1, #list do
        local entry = list[i]
        if entry.chatType == current then
            if entry.chatType ~= "CHANNEL" or entry.channelTarget == currentChannel then
                index = i
                break
            end
        end
    end
    local nextIndex
    if not index then
        nextIndex = 1
    elseif shift then
        nextIndex = index - 1
        if nextIndex < 1 then nextIndex = #list end
    else
        nextIndex = index + 1
        if nextIndex > #list then nextIndex = 1 end
    end
    local target = list[nextIndex]
    if not target then return end
    SwitchChatType(eb, target)
    Render(eb)
end

-- ---------------------------- Alt+点击玩家名字邀请（hook SetItemRef post）
local function TryInviteFromLink(link)
    local player = string.match(link, "^player:([^:]+)")
    if player and player ~= "" then
        local api = _G.C_PartyInfo
        if api and type(api.InviteUnit) == "function" then pcall(api.InviteUnit, player) end
        return true
    end
    local _, bnID = string.match(link, "^BNplayer:([^:]*):([^:]+):")
    if not bnID then return false end
    local okId, id = pcall(tonumber, bnID)
    local bn = _G.C_BattleNet
    local getInfo = bn and bn.GetAccountInfoByID
    if not okId or type(id) ~= "number" or type(getInfo) ~= "function" then return true end
    local ok, accountInfo = pcall(getInfo, id)
    if not ok or type(accountInfo) ~= "table" then return true end
    local game = accountInfo.gameAccountInfo
    if type(game) ~= "table" then return true end
    if game.clientProgram ~= _G.BNET_CLIENT_WOW then return true end
    local canCooperate = _G.CanCooperateWithGameAccount
    if type(canCooperate) == "function" then
        local okC, allowed = pcall(canCooperate, accountInfo)
        if not okC or allowed ~= true then return true end
    end
    local gameID = game.gameAccountID
    local inviteFriend = _G.BNInviteFriend
    if gameID and type(inviteFriend) == "function" then pcall(inviteFriend, gameID) end
    return true
end

local function OnSetItemRef(link, _, button)
    if not active then return end
    if type(link) ~= "string" or not Secrets.CanRead(link) then return end
    local url = string.match(link, "^moneturl:(.+)$")
    if url then
        if ChatDB().linkUrl ~= false then
            if PutUrlInEditBox(url) then
                local tip = _G.ItemRefTooltip
                if type(tip) == "table" and type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
            end
        end
        return
    end
    if not ChatOn("altInvite") then return end
    if button ~= nil and button ~= "LeftButton" then return end
    if type(_G.IsAltKeyDown) ~= "function" then return end
    local ok, alt = pcall(_G.IsAltKeyDown)
    if not ok or not ReadBool(alt, false) then return end
    TryInviteFromLink(link)
end

-- ---------------------------- 消息外观：停留时长 / 淡出 / 行数（Andromeda updateTextFading；不去动 SetFading）
local CHAT_STYLE_TIME = 120
local CHAT_STYLE_FADE = 6
local CHAT_STYLE_LINES = 1024
local styleMarked = setmetatable({}, { __mode = "k" })

local function ApplyChatStyle()
    if not active then return end
    local windows = _G.NUM_CHAT_WINDOWS
    if type(windows) ~= "number" then windows = 10 end
    for i = 1, windows do
        local win = _G["ChatFrame" .. i]
        if type(win) == "table" then
            local marked = styleMarked[win]
            -- 行数：MessageFrame 只有 SetMaxLines 没有 Getter ⇒ 每窗只写一次
            if not marked and type(win.SetMaxLines) == "function" then
                pcall(win.SetMaxLines, win, CHAT_STYLE_LINES)
            end
            -- 停留时长：能读就按差值写（暴雪默认 120，本来相等就不写）
            local tv
            if type(win.GetTimeVisible) == "function" then
                local okT, value = pcall(win.GetTimeVisible, win)
                tv = okT and Secrets.Number(value) or nil
            end
            if tv then
                if math.abs(tv - CHAT_STYLE_TIME) > 0.01 then
                    pcall(win.SetTimeVisible, win, CHAT_STYLE_TIME)
                end
            elseif not marked then
                pcall(win.SetTimeVisible, win, CHAT_STYLE_TIME)
            end
            -- 淡出时长：暴雪默认 3 秒，对齐 Andromeda 的 6 秒
            local fd
            if type(win.GetFadeDuration) == "function" then
                local okF, value = pcall(win.GetFadeDuration, win)
                fd = okF and Secrets.Number(value) or nil
            end
            if fd then
                if math.abs(fd - CHAT_STYLE_FADE) > 0.01 then
                    pcall(win.SetFadeDuration, win, CHAT_STYLE_FADE)
                end
            elseif not marked then
                pcall(win.SetFadeDuration, win, CHAT_STYLE_FADE)
            end
            styleMarked[win] = true
        end
    end
end

-- ---------------------------- 复制聊天内容（EUI ShowCopyPopup 的精简版；/mui chat copy）
local copyPopup
local copyText = "" -- 只读文本放模块旁表（不往任何框体上写字段）

local function CleanCopiedLine(text)
    local s = text
    s = string.gsub(s, "|T.-|t", "")
    s = string.gsub(s, "|A.-|a", "")
    s = string.gsub(s, "|K.-|k", "")
    s = string.gsub(s, "|H.-|h(.-)|h", "%1")
    s = string.gsub(s, "|c%x%x%x%x%x%x%x%x", "")
    s = string.gsub(s, "|r", "")
    s = string.gsub(s, "||", "|")
    return s
end

local function CopyTextFromChat(win)
    if type(win) ~= "table" or type(win.GetNumMessages) ~= "function"
        or type(win.GetMessageInfo) ~= "function" then
        return nil
    end
    local okN, count = pcall(win.GetNumMessages, win)
    count = okN and Secrets.Number(count) or nil
    if not count then return nil end
    local lines = {}
    for index = 1, count do
        local ok, text = pcall(win.GetMessageInfo, win, index)
        if ok and type(text) == "string" and Secrets.CanRead(text) then
            lines[#lines + 1] = CleanCopiedLine(text)
        end
    end
    return table.concat(lines, "\n")
end

local function BuildCopyPopup()
    if copyPopup then return copyPopup end
    local Widget = ns.Widget
    if type(Widget) ~= "table" or type(Widget.CreateFrame) ~= "function" then return nil end
    local win = Widget:CreateFrame("MonetUIChatCopy", _G.UIParent, 560, 360)
    if not win then return nil end
    if type(Widget.Theme) == "function" then
        pcall(Widget.Theme, win, { thickness = 1, bgAlpha = 0.94, borderAlpha = 1 })
    end
    win:SetFrameStrata("DIALOG")
    win:SetClampedToScreen(true)
    win:EnableMouse(true)
    win:EnableMouseWheel(true)
    win:SetMovable(true)
    win:RegisterForDrag("LeftButton")
    win:SetScript("OnDragStart", function(self) self:StartMoving() end)
    win:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)

    local title
    if type(Widget.Font) == "function" then
        title = Widget:Font(win, 12, "pixel", "bright", "LEFT")
        if title and ns.Skin then
            pcall(ns.Skin.TextTier, ns.Skin, title, "section")
            pcall(ns.Skin.ColorText, title, "bright")
        end
    end
    if not title then
        title = win:CreateFontString(nil, "OVERLAY")
        if _G.GameFontNormal then pcall(title.SetFontObject, title, _G.GameFontNormal) end
    end
    title:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -8)
    title:SetText("聊天内容（只读 · 拖选后 Ctrl+C）")

    if type(Widget.CloseButton) == "function" then
        local close = Widget:CloseButton(win, 20)
        if close then
            close:SetPoint("TOPRIGHT", win, "TOPRIGHT", 3, 3)
            close:SetScript("OnClick", function() win:Hide() end)
        end
    end

    local textBox = CreateFrame("Frame", nil, win, "ScrollingEditBoxTemplate")
    textBox:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -28)
    textBox:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -12, 12)
    local editBox = textBox:GetEditBox()
    if editBox then
        if type(textBox.SetFontObject) == "function" and _G.ChatFontNormal then
            pcall(textBox.SetFontObject, textBox, _G.ChatFontNormal)
        end
        if type(editBox.SetTextColor) == "function" then pcall(editBox.SetTextColor, editBox, 1, 1, 1) end
        editBox:SetScript("OnEscapePressed", function(self)
            if type(self.ClearFocus) == "function" then pcall(self.ClearFocus, self) end
            win:Hide()
        end)
        -- 只读：任何输入都把文本顶回原样（同 EUI）；Ctrl+C 走暴雪 EditBox 自己的复制
        editBox:SetScript("OnChar", function(self)
            if copyText ~= "" then
                self:SetText(copyText)
                if type(self.HighlightText) == "function" then self:HighlightText() end
            end
        end)
    end
    win.textBox = textBox
    win.editBox = editBox

    win:SetScript("OnMouseWheel", function(_, delta)
        local scrollBox = textBox.GetScrollBox and textBox:GetScrollBox()
        if not scrollBox or type(scrollBox.GetScrollPercentage) ~= "function" then return end
        local ok, pct = pcall(scrollBox.GetScrollPercentage, scrollBox)
        pct = ok and Secrets.Number(pct) or nil
        if not pct then return end
        pct = math.clamp(pct - (delta or 0) * 0.08, 0, 1)
        if type(scrollBox.SetScrollPercentage) == "function" then
            pcall(scrollBox.SetScrollPercentage, scrollBox, pct)
        end
    end)

    copyPopup = win
    return win
end

local function ShowChatCopy()
    local text = CopyTextFromChat(_G.ChatFrame1)
    if not text then
        ns:Print("复制聊天：ChatFrame1 的 GetMessageInfo 不可用，读不到消息。")
        return false
    end
    if text == "" then
        ns:Print("复制聊天：没有可复制的内容。")
        return false
    end
    local win = BuildCopyPopup()
    if not win then
        ns:Print("复制聊天：弹窗建不出来（Widget 未就绪）。")
        return false
    end
    local editBox = win.editBox
    copyText = text
    if win.textBox and type(win.textBox.SetText) == "function" then
        pcall(win.textBox.SetText, win.textBox, text)
    elseif editBox then
        editBox:SetText(text)
    end
    win:Show()
    if editBox then
        pcall(editBox.SetFocus, editBox)
        if type(editBox.HighlightText) == "function" then pcall(editBox.HighlightText, editBox) end
        if type(editBox.SetCursorPosition) == "function" then
            pcall(editBox.SetCursorPosition, editBox, 0)
        end
    end
    return true
end

-- ---------------------------- 频道名称缩写（参考 NDui ChannelRename 的思路）
-- 聊天事件过滤器只能改正文，改不了 CHAT_*_GET 拼出的频道前缀；这里不写暴雪全局、
-- 不替换 AddMessage，只在缩写开启且事件确实带频道前缀时，使用客户端现有 helper
-- 重建这一行并 self:AddMessage，返回 true 抑制默认输出。任何 helper 缺失、机密值、
-- 窗口不接收该消息或异常，一律交回暴雪默认路径（最坏只是不缩写，不会丢消息/报错）。
local CHANNEL_ABBR_EVENTS = {
    "CHAT_MSG_CHANNEL", "CHAT_MSG_GUILD", "CHAT_MSG_OFFICER",
    "CHAT_MSG_PARTY", "CHAT_MSG_PARTY_LEADER", "CHAT_MSG_PARTY_GUIDE",
    "CHAT_MSG_RAID", "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_INSTANCE_CHAT", "CHAT_MSG_INSTANCE_CHAT_LEADER",
}
local CHANNEL_ABBR_LETTERS = {
    PARTY = "P", PARTY_LEADER = "PL", PARTY_GUIDE = "PG",
    RAID = "R", RAID_LEADER = "RL",
    INSTANCE_CHAT = "I", INSTANCE_CHAT_LEADER = "IL",
    GUILD = "G", OFFICER = "O",
}
local CHANNEL_ABBR_SHORT = {
    PARTY = "队", PARTY_LEADER = "队", PARTY_GUIDE = "队",
    RAID = "团", RAID_LEADER = "团",
    INSTANCE_CHAT = "副", INSTANCE_CHAT_LEADER = "副",
    GUILD = "公", OFFICER = "官",
}

local function ChannelAbbrMode()
    local mode = ChatDB().channelAbbr
    if mode == "off" or mode == "letters" or mode == "short" then return mode end
    return "letters"
end

--- 只替换 formatKey 里那个 `|Hchannel:...|h[频道名]|h` 的方括号文字，保留链接目标与颜色。
local function AbbreviateFormatKey(formatKey, abbr)
    local prefix, target, suffix = string.match(formatKey, "^(.-)|Hchannel:([^|]+)|h%[[^%]]*%]|h(.*)$")
    if not target then return formatKey end
    return prefix .. "|Hchannel:" .. target .. "|h[" .. abbr .. "]|h" .. suffix
end

--- 与暴雪/FCF 同样的“这一扇窗是否不该收这条消息”判断；返回 true = 丢弃。
local function ShouldSuppressForFrame(frame, chatType, chatGroup, channelString,
    channelIndex, sender, channelBaseName, zoneChannelID)
    if chatType == "CHANNEL" then
        local cs = ReadText(channelString)
        if not cs or cs == "" then return false end
        local list = frame and frame.channelList or nil
        if type(list) ~= "table" then return false end
        local base = ReadText(channelBaseName)
        local zid = Secrets.Number(zoneChannelID)
        for index, value in pairs(list) do
            local v = ReadText(value)
            if v and #cs > #v then
                local zoneHit = zid and zid > 0 and type(frame.zoneChannelList) == "table"
                    and frame.zoneChannelList[index] == zid
                if zoneHit or (base and string.upper(v) == string.upper(base)) then
                    return false
                end
            end
        end
        return true
    end
    local fn = _G.FCFManager_ShouldSuppressMessage
    if type(fn) ~= "function" then return false end
    local target
    if chatGroup == "CHANNEL" then
        local idx = ReadNumber(channelIndex)
        if idx then target = tostring(idx) end
    elseif chatGroup == "WHISPER" or chatGroup == "BN_WHISPER" then
        if type(sender) == "string" and Secrets.CanRead(sender) then
            target = string.upper(sender)
        end
    end
    local ok, suppress = pcall(fn, frame, chatGroup, target)
    if not ok or Secrets.IsSecret(suppress) then return false end
    return Secrets.Bool(suppress, false) == true
end

local function RenderChannelAbbr(frame, event, text, sender, language, channelString,
    target, flags, zoneChannelID, channelIndex, channelBaseName, languageID, lineID,
    senderGUID, bnSenderID, isMobile, isSubtitle, hideSenderInLetterbox, suppressRaidIcons)
    local mode = ChannelAbbrMode()
    if mode == "off" then return nil end
    local abbrMap = mode == "short" and CHANNEL_ABBR_SHORT or CHANNEL_ABBR_LETTERS
    if not frame then return nil end
    local addMessage = frame.AddMessage
    if type(addMessage) ~= "function" then return nil end
    if type(event) ~= "string" or #event <= 9 then return nil end

    local chatType = string.sub(event, 10)
    local isCustom = chatType == "CHANNEL"
    local abbr = abbrMap[chatType]
    if not isCustom and not abbr then return nil end

    local msg = ReadText(text)
    local who = ReadText(sender)
    if not msg or not who then return nil end

    local cfu = _G.ChatFrameUtil
    if type(cfu) ~= "table"
        or type(cfu.GetChatCategory) ~= "function"
        or type(cfu.GetDecoratedSenderName) ~= "function"
        or type(cfu.GetPFlag) ~= "function"
        or type(cfu.ResolvePrefixedChannelName) ~= "function"
        or type(_G.GetPlayerLink) ~= "function"
        or type(_G.FCFManager_ShouldSuppressMessage) ~= "function"
    then
        return nil
    end

    local chatGroup = cfu.GetChatCategory(chatType)
    if type(chatGroup) ~= "string" or not Secrets.CanRead(chatGroup) then return nil end
    if ShouldSuppressForFrame(frame, chatType, chatGroup, channelString,
        channelIndex, who, channelBaseName, zoneChannelID) then
        return true
    end

    local formatKey = _G["CHAT_" .. chatType .. "_GET"]
    if type(formatKey) ~= "string" or not Secrets.CanRead(formatKey) then return nil end
    if not isCustom then
        formatKey = AbbreviateFormatKey(formatKey, abbr)
    end

    local decorated = cfu.GetDecoratedSenderName(event, msg, who, language, channelString,
        target, flags, zoneChannelID, channelIndex, channelBaseName, languageID, lineID,
        senderGUID, bnSenderID, isMobile)
    if type(decorated) ~= "string" or not Secrets.CanRead(decorated) then return nil end

    local pflag = cfu.GetPFlag(flags, zoneChannelID, channelIndex)
    if pflag == nil then pflag = "" end
    if type(pflag) ~= "string" or not Secrets.CanRead(pflag) then return nil end

    local playerLink = _G.GetPlayerLink(who, "[" .. decorated .. "]", lineID, chatGroup, 0)
    if type(playerLink) ~= "string" or not Secrets.CanRead(playerLink) then return nil end

    local safeMsg = string.gsub(msg, "%%", "%%%%")
    local chatInfo = _G.C_ChatInfo
    if type(chatInfo) == "table" and type(chatInfo.ReplaceIconAndGroupExpressions) == "function" then
        local okRep, replaced = pcall(chatInfo.ReplaceIconAndGroupExpressions, safeMsg, suppressRaidIcons)
        if okRep and type(replaced) == "string" and Secrets.CanRead(replaced) then
            safeMsg = replaced
        end
    end
    local outMsg = string.format(formatKey .. safeMsg, pflag .. playerLink)

    local channelIdx = ReadNumber(channelIndex)
    if isCustom then
        local cs = ReadText(channelString)
        if not cs or cs == "" then return nil end
        local channelName = cfu.ResolvePrefixedChannelName(cs)
        if type(channelName) ~= "string" or not Secrets.CanRead(channelName) then return nil end
        local label = (channelIdx and channelIdx > 0) and tostring(channelIdx) or channelName
        outMsg = "|Hchannel:channel:" .. tostring(channelIdx or 0) .. "|h[" .. label .. "]|h " .. outMsg
    end

    local info = _G.ChatTypeInfo
    if type(info) ~= "table" then return nil end
    local color = (isCustom and channelIdx and channelIdx > 0 and info["CHANNEL" .. channelIdx])
        or info[chatType] or info.SYSTEM
    if type(color) ~= "table" then return nil end

    local okAdd = pcall(addMessage, frame, outMsg, color.r, color.g, color.b, color.id)
    if not okAdd then return nil end
    if type(cfu.FlashTabIfNotShown) == "function" then
        pcall(cfu.FlashTabIfNotShown, frame, color, chatType, chatGroup,
            isCustom and channelIdx and tostring(channelIdx) or target)
    end
    return true
end

local function ChannelAbbrFilter(self, event, text, ...)
    if not active then return end
    local ok, handled = pcall(RenderChannelAbbr, self, event, text, ...)
    if ok then return handled end
end

-- ---------------------------- 安装 / 卸载
local enhanceBound = false
local hooksBound = false
local senderFilterBound = false
local styleId = nil

local function InstallHooks()
    if hooksBound then return end
    hooksBound = true
    if type(_G.SetItemRef) == "function" then
        hooksecurefunc("SetItemRef", OnSetItemRef) -- TAINT-OK: 受控 post-hook（EUI 同款）：只处理 moneturl 链接与 Alt+点击邀请，回调首行守 active、机密链接放行；点击后暴雪无后续逻辑
    end
    if type(_G.ChatEdit_CustomTabPressed) == "function" then
        hooksecurefunc("ChatEdit_CustomTabPressed", OnCustomTabPressed) -- TAINT-OK: 1.60 专门留给插件的空全局钩子（ChatFrameEditBox.lua 注释原文），只写非安全属性并重画抬头
    end
end

local function InstallEnhance()
    if enhanceBound then return end
    enhanceBound = true
    for _, event in ipairs(PLAYER_CHAT_EVENTS) do
        AddMessageEventFilter(event, UrlLinkFilter)
    end
    for _, event in ipairs(ADDON_SPAM_EVENTS) do
        AddMessageEventFilter(event, AddonSpamFilter)
    end
    AddMessageEventFilter("CHAT_MSG_LOOT", LootFilter)
    for _, event in ipairs(CHANNEL_ABBR_EVENTS) do
        AddMessageEventFilter(event, ChannelAbbrFilter)
    end
    local api = _G.ChatFrameUtil
    if not senderFilterBound and type(api) == "table" and type(api.AddSenderNameFilter) == "function" then
        senderFilterBound = pcall(api.AddSenderNameFilter, SenderNameFilter)
    end
end

local function RemoveEnhance()
    if not enhanceBound then return end
    enhanceBound = false
    for _, event in ipairs(PLAYER_CHAT_EVENTS) do
        RemoveMessageEventFilter(event, UrlLinkFilter)
    end
    for _, event in ipairs(ADDON_SPAM_EVENTS) do
        RemoveMessageEventFilter(event, AddonSpamFilter)
    end
    RemoveMessageEventFilter("CHAT_MSG_LOOT", LootFilter)
    for _, event in ipairs(CHANNEL_ABBR_EVENTS) do
        RemoveMessageEventFilter(event, ChannelAbbrFilter)
    end
    local api = _G.ChatFrameUtil
    if senderFilterBound and type(api) == "table" and type(api.RemoveSenderNameFilter) == "function" then
        pcall(api.RemoveSenderNameFilter, SenderNameFilter)
    end
    senderFilterBound = false
end

function M:Refresh()
    if active then RefreshChannels() end
end

-- ------------------------------------------------------------------ 宽度跟随聊天框
-- 报障（2026-11-27）："聊天条比聊天框宽出来一截"。条是独立框（`WIDTH = 520` 写死），
-- 而聊天窗是 430（默认存档的宽度，玩家还能自己拖窄拖宽）—— 两边一旦不一致，条就伸到窗外面。
-- 做法（参照同机 easyChat）：**不写死宽度**，向聊天窗实测宽度看齐，1s 复查一次
-- （玩家拖宽聊天窗、换布局、重载都能跟上），再兜一个最小宽度。
local followId, highlightId
local function ChatWindowWidth()
    local win = _G.ChatFrame1
    if type(win) ~= "table" or type(win.GetWidth) ~= "function" then return nil end
    local ok, w = pcall(win.GetWidth, win)
    if not ok or type(w) ~= "number" then return nil end
    w = Secrets.Number(w)
    if not w or w < 120 then return nil end
    return w
end

FollowWidth = function()
    if not frame then return end
    local w = ChatWindowWidth()
    if not w then return end
    if w < MIN_BAR_WIDTH then w = MIN_BAR_WIDTH end
    if math.abs(frame:GetWidth() - w) >= 1 then frame:SetWidth(w) end
end

local function OnEvent(_, event)
    if not active then return end
    if event == "MONETUI_THEME_CHANGED" then
        Render()
    else
        if event == "UPDATE_CHAT_WINDOWS" then ApplyChatStyle() end
        RefreshChannels()
    end
end

local function RegisterEvents()
    if watching then return end
    watching = true
    for _, event in ipairs(EVENTS) do EventBus:Register(event, OnEvent) end
    EventBus:Register("MONETUI_THEME_CHANGED", OnEvent)
end

local function Build()
    frame = CreateFrame("Frame", "MonetUIChatBar", UIParent)
    frame:SetFrameStrata("MEDIUM")
    frame:SetFrameLevel(30)
    frame:SetHeight(STRIP_HIT)
    frame:SetWidth(MIN_BAR_WIDTH)
    local eb = NativeEditBox() or _G.GeneralDockManager or UIParent
    frame:ClearAllPoints()
    -- 贴住客户端输入框的上沿（高度 6，色块画最下面 3px，正好压在输入框顶边上）。
    frame:SetPoint("BOTTOMLEFT", eb, "TOPLEFT", 0, 0)

    -- 频道细条：每格一颗按钮（6px 命中框），色块只占最下面 3px。
    for index = 1, #STRIP_SLOTS do
        local seg = CreateFrame("Button", nil, frame)
        seg.tex = seg:CreateTexture(nil, "OVERLAY")
        seg.tex:SetPoint("BOTTOMLEFT", seg, "BOTTOMLEFT", 0, 0)
        seg.tex:SetPoint("BOTTOMRIGHT", seg, "BOTTOMRIGHT", 0, 0)
        seg.tex:SetHeight(STRIP_PAINT)
        seg:SetScript("OnClick", function(self)
            if not self.usable then return end
            ApplySlot(self.slot)
        end)
        seg:SetScript("OnEnter", function(self)
            if not self.usable or type(_G.GameTooltip) ~= "table" then return end
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:SetText(self.slot.label, 1, 1, 1)
            if self.target and type(self.target.name) == "string" then
                GameTooltip:AddLine(self.target.name, 0.8, 0.8, 0.8)
            end
            GameTooltip:Show()
        end)
        seg:SetScript("OnLeave", function()
            if type(_G.GameTooltip) == "table" then GameTooltip:Hide() end
        end)
        seg:EnableMouse(true)
        strips[index] = seg
    end
    FollowWidth()
end

function M:Initialize()
    if not frame then Build() end
    active = true
    InstallFilters()
    InstallEnhance()
    InstallHooks()
    RegisterEvents()
    RefreshChannels()
    ReleaseInput()
    ApplyChatStyle()
    if not followId then
        followId = Scheduler:Every(1000, FollowWidth, "聊天:细条宽度")
    end
    if not highlightId then
        -- 玩家用 Tab / `/p` 换频道时，细条的高亮也要跟上（属性是客户端那边改的，我们只能读）。
        highlightId = Scheduler:Every(300, Render, "聊天:细条高亮")
    end
    if not styleId then
        -- 新建聊天窗（临时窗 / 换布局）默认又是 128 行，低频兜底补一遍样式。
        styleId = Scheduler:Every(5000, ApplyChatStyle, "聊天:消息样式")
    end
    frame:Show()
    return true
end

function M:SetEnabled(value)
    active = value and true or false
    if not frame then
        if active then self:Initialize() end
        return
    end
    if active then
        self:Initialize()
    else
        frame:Hide()
        RemoveFilters()
        RemoveEnhance()
        if copyPopup then copyPopup:Hide() end
        if followId then
            Scheduler:Unregister(followId)
            followId = nil
        end
        if highlightId then
            Scheduler:Unregister(highlightId)
            highlightId = nil
        end
        if styleId then
            Scheduler:Unregister(styleId)
            styleId = nil
        end
    end
end

function M:HandleCommand(rest)
    if rest == "release" or rest == "reset" or rest == "lift" then
        -- 前几版的入口保留成"还原"：把输入框交回客户端原样（清旧存档 + 两条 0 偏移锚点）。
        if ReleaseInput() then
            ns:Print("输入框已交回客户端（旧位置存档已清，锚点恢复为 0 偏移）。")
        else
            ns:Print("输入框本来就是客户端原样，没有要还原的东西。")
        end
        return true
    end
    local sub, arg = string.match(rest or "", "^%s*(%S+)%s*(.-)%s*$")
    if sub == "copy" then
        ShowChatCopy()
        return true
    end
    if sub == "spam" then
        local cmd, word = string.match(arg or "", "^(%S+)%s*(.-)$")
        word = word and string.match(word, "^%s*(.-)%s*$") or ""
        local db = ChatDB()
        if type(db.spamWords) ~= "table" then db.spamWords = {} end
        local words = db.spamWords
        if cmd == "white" then
            local wcmd, wword = string.match(word or "", "^(%S+)%s*(.-)$")
            wword = wword and string.match(wword, "^%s*(.-)%s*$") or ""
            if type(db.spamWhite) ~= "table" then db.spamWhite = {} end
            local white = db.spamWhite
            if wcmd == "add" and wword ~= "" then
                local dup = false
                for i = 1, #white do if white[i] == wword then dup = true end end
                if dup then
                    ns:Print("已在白名单：" .. wword)
                else
                    white[#white + 1] = wword
                    ns:Print("已添加免过滤白名单词：" .. wword)
                end
            elseif wcmd == "remove" or wcmd == "del" then
                local removed = false
                for i = #white, 1, -1 do
                    if white[i] == wword then table.remove(white, i); removed = true end
                end
                ns:Print(removed and ("已移除白名单词：" .. wword) or ("白名单里没有：" .. wword))
            elseif wcmd == "list" then
                if #white == 0 then
                    ns:Print("白名单为空（命中白名单的发言跳过关键词与近似判重）。")
                else
                    ns:Print("免过滤白名单：" .. table.concat(white, "、"))
                end
            else
                ns:Print("用法：/mui chat spam white add|remove <词> · /mui chat spam white list")
            end
            return true
        end
        if cmd == "add" and word ~= "" then
            local dup = false
            for i = 1, #words do if words[i] == word then dup = true end end
            if dup then
                ns:Print("已在关键词表：" .. word)
            else
                words[#words + 1] = word
                ns:Print("已添加屏蔽关键词：" .. word)
            end
        elseif cmd == "remove" or cmd == "del" then
            local removed = false
            for i = #words, 1, -1 do
                if words[i] == word then table.remove(words, i); removed = true end
            end
            ns:Print(removed and ("已移除屏蔽关键词：" .. word) or ("关键词表里没有：" .. word))
        elseif cmd == "list" then
            if #words == 0 then
                ns:Print("自定义屏蔽关键词为空（内置词表 " .. #BUILTIN_SPAM_WORDS .. " 条）。")
            else
                ns:Print("自定义屏蔽关键词：" .. table.concat(words, "、"))
            end
        else
            local whiteCount = type(db.spamWhite) == "table" and #db.spamWhite or 0
            ns:Print(("刷屏过滤：总开关=%s · 系统=%s · 重复=%s · 关键词=%s · 插件播报=%s · 拾取=%s · 自定义词=%d · 白名单=%d"):format(
                db.spamFilter == false and "关" or "开",
                db.filterSystem == false and "关" or "开",
                db.filterRepeat == false and "关" or "开",
                db.filterKeywords == false and "关" or "开",
                db.filterAddonSpam == false and "关" or "开",
                db.filterLoot == false and "关" or "开", #words, whiteCount))
            ns:Print("用法：/mui chat spam add|remove <词> · /mui chat spam white add|remove <词> · /mui chat spam list")
        end
        return true
    end
    if rest ~= "status" then return false end
    local api = _G.C_ChatInfo
    local fn = api and api.InChatMessagingLockdown
    local lockdown = "API 缺失"
    if type(fn) == "function" then
        local ok, value = pcall(fn)
        if ok and type(value) == "boolean" and Secrets.CanRead(value) then
            lockdown = Secrets.Bool(value, true) and "是" or "否"
        else
            lockdown = "读不到"
        end
    end
    local current = NativeTarget()
    ns:Print(("聊天细条：启用=%s，客户端输入框当前=%s，宽度=%d，自定义频道=%d，发送锁定=%s"):format(
        active and "是" or "否", current and current.label or "无",
        frame and math.floor(frame:GetWidth()) or -1, #customChannels, lockdown))
    local db = ChatDB()
    local function State(key) return db[key] == false and "关" or "开" end
    ns:Print(("聊天增强：网址链接=%s · 角色图标=%s · Tab切频道=%s · Alt邀请=%s · 拾取过滤=%s"):format(
        State("linkUrl"), State("roleIcon"), State("tabSwitch"), State("altInvite"), State("filterLoot")))
    local abbr = ChannelAbbrMode()
    local abbrText = abbr == "off" and "关" or (abbr == "short" and "中文字" or "首字母")
    ns:Print("频道名称缩写：" .. abbrText)
    local cf = _G.ChatFrame1
    if type(cf) == "table" then
        local fd
        if type(cf.GetFadeDuration) == "function" then
            local okF, value = pcall(cf.GetFadeDuration, cf)
            fd = okF and Secrets.Number(value) or nil
        end
        ns:Print(("消息样式：淡出=%s（目标 %ds）· 停留 %ds · 行数目标 %d"):format(
            fd and (string.format("%.1fs", fd)) or "读不到",
            CHAT_STYLE_FADE, CHAT_STYLE_TIME, CHAT_STYLE_LINES))
    end
    return true
end

ns:Register("Chat", M)
