-- 聊天模块（Modules/Chat/Chat.lua）行为回归：细条 / 频道目标(channelTarget) / 刷屏过滤 / 增强功能。
-- 2026-12-26 新增：网址链接化、插件播报过滤、拾取过滤、角色职责图标、Tab 切频道、Alt+邀请、
-- 消息样式、只读复制弹窗，以及禁用时的卸载。
--   lua tools/harness/chat-probe.lua [repo-root]

local root = arg[1] or "."

local checks = 0
local function check(name, condition)
    assert(condition, name)
    checks = checks + 1
    print("PASS  " .. name)
end

local function loadModule(env, relative)
    local chunk
    if _VERSION == "Lua 5.1" then
        chunk = assert(loadfile(root .. "/" .. relative))
        setfenv(chunk, env)
    else
        chunk = assert(loadfile(root .. "/" .. relative, "t", env))
    end
    chunk("MonetUI", env.ns)
end

local Frame = {}
Frame.__index = Frame
local newObject

newObject = function(env, state, kind, name, parent)
    local object = setmetatable({
        kind = kind, name = name, parent = parent, shown = true, points = {}, scripts = {},
        focused = false, attributes = {}, text = "",
    }, Frame)
    state.objects[#state.objects + 1] = object
    return object
end

function Frame:SetPoint(...) self.points[#self.points + 1] = { ... } end
function Frame:ClearAllPoints() self.points = {} end
function Frame:SetAllPoints(parent) self.allPoints = parent end
function Frame:SetSize(width, height) self.width, self.height = width, height end
function Frame:SetWidth(width) self.width = width end
function Frame:SetHeight(height) self.height = height end
function Frame:GetWidth() return self.width or 100 end
function Frame:GetHeight() return self.height or 20 end
function Frame:SetShown(value) self.shown = value and true or false end
function Frame:Show() self.shown = true end
function Frame:Hide() self.shown = false end
function Frame:IsShown() return self.shown end
function Frame:IsVisible() return self.shown and (not self.parent or self.parent:IsVisible()) end
function Frame:SetScript(name, fn) self.scripts[name] = fn end
function Frame:GetScript(name) return self.scripts[name] end
function Frame:SetFrameStrata(value) self.strata = value end
function Frame:SetFrameLevel(value) self.level = value end
function Frame:EnableMouse(value) self.mouse = value end
function Frame:EnableMouseWheel(value) self.wheel = value end
function Frame:SetMovable(value) self.movable = value end
function Frame:RegisterForDrag(value) self.drag = value end
function Frame:SetClampedToScreen(value) self.clamped = value end
function Frame:StartMoving() self.moving = true end
function Frame:StopMovingOrSizing() self.moving = false end
function Frame:SetText(text) self.text = text == nil and "" or tostring(text) end
function Frame:GetText() return self.text or "" end
function Frame:SetTextColor(...) self.textColor = { ... } end
function Frame:SetFontObject(font) self.fontObject = font end
function Frame:SetAttribute(key, value) self.attributes[key] = value end
function Frame:GetAttribute(key) return self.attributes[key] end
function Frame:SetFocus() self.focused = true end
function Frame:ClearFocus() self.focused = false end
function Frame:HasFocus() return self.focused and true or false end
function Frame:SetCursorPosition(pos) self.cursor = pos end
function Frame:HighlightText() self.highlighted = true end
function Frame:GetName() return self.name end
function Frame:GetNumPoints() return #self.points end
function Frame:GetPoint(index) local p = self.points[index or 1] or {}; return p[1], p[2], p[3], p[4], p[5], p[6] end
function Frame:SetColorTexture(r, g, b, a) self.color = { r, g, b, a } end
function Frame:SetAlpha(a) self.alpha = a end
function Frame:Click(button) if self.scripts.OnClick then self.scripts.OnClick(self, button) end end
function Frame:CreateFontString()
    local fs = newObject(nil, self.state, "FontString", nil, self)
    return fs
end
function Frame:CreateTexture()
    local tex = newObject(nil, self.state, "Texture", nil, self)
    return tex
end

local function world()
    local env = setmetatable({}, { __index = _G })
    env._G = env
    -- 宿主机 Lua 没有客户端的官方扩展：按 1.60 语义补最小桩。
    env.math = setmetatable({
        round = function(v, d)
            local mult = 10 ^ (d or 0)
            local x = v * mult
            if x >= 0 then return math.floor(x + 0.5) / mult end
            return math.ceil(x - 0.5) / mult
        end,
        clamp = function(v, lo, hi)
            if v < lo then return lo end
            if v > hi then return hi end
            return v
        end,
    }, { __index = _G.math })
    env.string = setmetatable({
        contains = function(hay, needle) return string.find(hay, needle, 1, true) ~= nil end,
        startswith = function(s, p) return #p <= #s and s:sub(1, #p) == p end,
        endswith = function(s, p) return #p <= #s and (#p == 0 or s:sub(-#p) == p) end,
    }, { __index = _G.string })
    local state = {
        objects = {}, prints = {}, listeners = {}, filters = {},
        invites = {}, bnInvites = {}, notifications = {},
        channels = {
            [1] = { localID = 1, name = "综合", channelType = 1 },
            [2] = { localID = 2, name = "Trade", channelType = 3 },
            [4] = { localID = 4, name = "LocalDefense", channelType = 3 },
            [5] = { localID = 5, name = "大脚世界频道", channelType = 1 },
        },
        homeParty = true, homeRaid = false, instanceParty = false,
        guild = true, officer = false, shift = false, alt = false,
        now = 1000,
        chatWidth = 430,
        schedules = {}, scheduleSeq = 0,
        messages = {
            "|cffff8000Bob|r 说：你好",
            "|TInterface\\Icons\\INV_Misc_QuestionMark:0:0|t附魔代工",
        },
        setItemRefCalls = 0,
        tooltipShown = false,
        tooltipHidden = false,
        headerUpdates = 0,
    }
    state.secret = setmetatable({}, { __metatable = "secret" })

    env.UIParent = newObject(env, state, "Frame", "UIParent", nil)
    env.CreateFrame = function(kind, name, parent, template)
        local object = newObject(env, state, kind, name, parent)
        object.state = state
        if template == "ScrollingEditBoxTemplate" then
            local box = object
            box.editBox = newObject(env, state, "EditBox", nil, box)
            box.editBox.state = state
            box.GetEditBox = function(self) return self.editBox end
            box.GetScrollBox = function(self)
                return {
                    GetScrollPercentage = function() return 0.5 end,
                    SetScrollPercentage = function(_, pct) state.scrollPct = pct end,
                }
            end
            box.SetFontObject = function(self, font) self.fontObject = font end
            box.SetText = function(self, text) self.editBox:SetText(text) end
        end
        return object
    end
    env.IsShiftKeyDown = function() return state.shift end
    env.IsAltKeyDown = function() return state.alt end
    env.GetTime = function() return state.now end
    env.LE_PARTY_CATEGORY_HOME = 1
    env.LE_PARTY_CATEGORY_INSTANCE = 2
    env.Enum = { ChatChannelType = { Custom = 1 } }
    env.NUM_CHAT_WINDOWS = 1
    env.BNET_CLIENT_WOW = "WoW"
    env.UnitName = function(unit) if unit == "player" then return "Me" end end
    env.Ambiguate = function(name, kind)
        if type(name) ~= "string" then return name end
        local short = string.match(name, "^([^%-]+)") or name
        if kind == "short" then return short end
        return name
    end
    env.issecretvalue = function(value) return value == state.secret end
    env.canaccessvalue = function(value) return value ~= state.secret end
    env.GetChannelName = function(identifier)
        if type(identifier) == "number" then
            local channel = state.channels[identifier]
            return channel and channel.localID or 0
        end
        if type(identifier) == "string" then
            for _, channel in pairs(state.channels) do
                if channel.name == identifier then return channel.localID, channel.name end
            end
        end
        return 0
    end
    env.C_ChatInfo = {
        GetChannelInfoFromIdentifier = function(identifier)
            if type(identifier) == "number" then identifier = tostring(identifier) end
            return state.channels[tonumber(identifier)]
        end,
        InChatMessagingLockdown = function() return false end,
        ReplaceIconAndGroupExpressions = function(value) return value end,
    }
    -- 频道缩写过滤器依赖的 FrameXML 辅助函数在 ChatFrameUtil 定义处补齐（见下）。
    env.IsInGroup = function(category)
        return category == 1 and state.homeParty or category == 2 and state.instanceParty
    end
    env.IsInRaid = function(category) return category == 1 and state.homeRaid end
    env.IsInGuild = function() return state.guild end
    env.C_GuildInfo = { IsGuildOfficer = function() return state.officer end }
    env.UnitGroupRolesAssigned = function(unit)
        if unit == "Bob-服务器" then return "TANK" end
        if unit == "Cara-服务器" then return "NONE" end
        if unit == "Cara" then return "HEALER" end
        if unit == "Dps" then return "DAMAGER" end
        if unit == "SecretRole" then return state.secret end
        return "NONE"
    end
    env.GetItemInfo = function(id)
        if id == 7073 then return "破烂", nil, 0, 1 end
        if id == 9999 then return "好货", nil, 3, 30 end
        return nil
    end
    env.C_PartyInfo = {
        InviteUnit = function(name) state.invites[#state.invites + 1] = name end,
    }
    env.C_BattleNet = {
        GetAccountInfoByID = function(id)
            if id == 123 then
                return { gameAccountInfo = { clientProgram = "WoW", gameAccountID = 456 } }
            end
            if id == 321 then
                return { gameAccountInfo = { clientProgram = "WoW", gameAccountID = 654 } }
            end
            return nil
        end,
    }
    env.CanCooperateWithGameAccount = function(info)
        return info and info.gameAccountInfo and info.gameAccountInfo.gameAccountID == 456
    end
    env.BNInviteFriend = function(id) state.bnInvites[#state.bnInvites + 1] = id end

    local eb = newObject(env, state, "EditBox", "ChatFrame1EditBox", nil)
    eb.state = state
    eb.ReleaseInput = nil
    eb.UpdateHeader = function(self) state.headerUpdates = state.headerUpdates + 1 end
    function eb:GetNumPoints() return 2 end
    function eb:GetPoint(index)
        if index == 1 or index == nil then return "BOTTOMLEFT", env.ChatFrame1, "TOPLEFT", 0, 0 end
        return "BOTTOMRIGHT", env.ChatFrame1, "TOPRIGHT", 0, 0
    end
    env.ChatFrame1EditBox = eb
    env.ChatEdit_UpdateHeader = function(box) box:UpdateHeader() end

    local chatFrame = {
        textVisible = 120, fadeDuration = 3, maxLines = 128, id = 1, width = 430, top = 500,
    }
    function chatFrame:GetWidth() return state.chatWidth end
    function chatFrame:GetTop() return self.top end
    function chatFrame:GetID() return self.id end
    function chatFrame:SetMaxLines(n) self.maxLines = n end
    function chatFrame:GetTimeVisible() return self.textVisible end
    function chatFrame:SetTimeVisible(v) self.textVisible = v end
    function chatFrame:GetFadeDuration() return self.fadeDuration end
    function chatFrame:SetFadeDuration(v) self.fadeDuration = v end
    function chatFrame:GetNumMessages() return #state.messages end
    function chatFrame:GetMessageInfo(index) return state.messages[index] end
    function chatFrame:AddMessage(text, r, g, b, id)
        state.addedMessages = state.addedMessages or {}
        state.addedMessages[#state.addedMessages + 1] = { text = text, r = r, g = g, b = b, id = id }
    end
    env.ChatFrame1 = chatFrame
    state.chatFrame = chatFrame

    env.ItemRefTooltip = {
        Hide = function() state.tooltipHidden = true; state.tooltipShown = false end,
    }
    env.SetItemRef = function(link, text, button, frame)
        state.setItemRefCalls = state.setItemRefCalls + 1
        if type(link) == "string" and string.match(link, "^moneturl:") then
            state.tooltipShown = true -- 模拟暴雪把 URL 链接丢给 ItemRefTooltip
        end
    end
    env.ChatEdit_CustomTabPressed = function(box) state.tabPressed = box end

    local hooked = {}
    env.hooksecurefunc = function(name, fn)
        local target = env[name]
        assert(type(target) == "function", "hooksecurefunc target missing: " .. tostring(name))
        assert(not hooked[name], "hooksecurefunc called twice for " .. name)
        hooked[name] = true
        env[name] = function(...)
            local result = target(...)
            fn(...)
            return result
        end
    end

    env.ChatFrameUtil = {
        AddMessageEventFilter = function(event, fn)
            local list = state.filters[event] or {}
            state.filters[event] = list
            list[#list + 1] = fn
        end,
        RemoveMessageEventFilter = function(event, fn)
            local list = state.filters[event]
            if not list then return end
            for i = #list, 1, -1 do
                if list[i] == fn then table.remove(list, i) end
            end
        end,
        AddSenderNameFilter = function(fn) state.senderFilter = fn end,
        RemoveSenderNameFilter = function(fn)
            if state.senderFilter == fn then state.senderFilter = nil end
        end,
        GetChatCategory = function(chatType)
            if chatType == "CHANNEL" then return "CHANNEL" end
            if chatType:find("^GUILD") or chatType:find("^OFFICER") then return "GUILD" end
            if chatType:find("^PARTY") then return "PARTY" end
            if chatType:find("^RAID") then return "RAID" end
            if chatType:find("^INSTANCE") then return "INSTANCE_CHAT" end
            return chatType
        end,
        GetDecoratedSenderName = function(_, _, sender) return sender end,
        GetPFlag = function() return "" end,
        ResolvePrefixedChannelName = function(channelString)
            return (channelString or ""):gsub("^%d+%.%s*", "")
        end,
        FlashTabIfNotShown = function() end,
    }
    env.GetPlayerLink = function(_, text) return text end
    env.FCFManager_ShouldSuppressMessage = function() return false end
    env.ChatTypeInfo = {
        PARTY = { r = 1, g = 1, b = 1, id = 1 }, RAID = { r = 1, g = 1, b = 1, id = 2 },
        GUILD = { r = 1, g = 1, b = 1, id = 3 }, OFFICER = { r = 1, g = 1, b = 1, id = 4 },
        INSTANCE_CHAT = { r = 1, g = 1, b = 1, id = 5 }, CHANNEL = { r = 1, g = 1, b = 1, id = 6 },
        CHANNEL1 = { r = 1, g = 1, b = 1, id = 7 }, SYSTEM = { r = 1, g = 1, b = 1, id = 8 },
    }
    env.CHAT_PARTY_GET = "|Hchannel:PARTY|h[队伍]|h %s: "
    env.CHAT_PARTY_LEADER_GET = "|Hchannel:PARTY|h[队伍领袖]|h %s: "
    env.CHAT_PARTY_GUIDE_GET = "|Hchannel:PARTY|h[队伍向导]|h %s: "
    env.CHAT_RAID_GET = "|Hchannel:RAID|h[团队]|h %s: "
    env.CHAT_RAID_LEADER_GET = "|Hchannel:RAID|h[团队领袖]|h %s: "
    env.CHAT_GUILD_GET = "|Hchannel:GUILD|h[公会]|h %s: "
    env.CHAT_OFFICER_GET = "|Hchannel:OFFICER|h[官员]|h %s: "
    env.CHAT_INSTANCE_CHAT_GET = "|Hchannel:INSTANCE|h[副本]|h %s: "
    env.CHAT_INSTANCE_CHAT_LEADER_GET = "|Hchannel:INSTANCE|h[副本领袖]|h %s: "
    env.CHAT_CHANNEL_GET = "%s: "

    local Widget, Skin, Color, EventBus, Media, Scheduler, Math = {}, {}, {}, {}, {}, {}, {}
    function Widget:CreateFrame(name, parent, width, height)
        local object = env.CreateFrame("Frame", name, parent)
        object:SetSize(width, height)
        return object
    end
    function Widget:Theme(frame) frame.themed = true end
    function Widget:Font(parent) return parent:CreateFontString() end
    function Widget:CloseButton(parent, size)
        local button = env.CreateFrame("Button", nil, parent)
        button:SetSize(size, size)
        return button
    end
    function Color:GetHighlight() return 0.9, 0.8, 0.4, 1 end
    function Math:TextColorCode(r, g, b)
        return string.format("|cff%02x%02x%02x",
            math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
    end
    function Media.Texture(self, key) return "Tex/" .. key end
    function EventBus:Register(event, fn, opts)
        state.listeners[event] = state.listeners[event] or {}
        state.listeners[event][#state.listeners[event] + 1] = { fn = fn, opts = opts }
    end
    function Scheduler:Every(ms, fn, name)
        state.scheduleSeq = state.scheduleSeq + 1
        local id = state.scheduleSeq
        state.schedules[id] = { ms = ms, fn = fn, name = name }
        return id
    end
    function Scheduler:Unregister(id) state.schedules[id] = nil end

    local ns
    ns = {
        Widget = Widget, Skin = Skin, Color = Color, EventBus = EventBus, Media = Media,
        Math = Math,
        Scheduler = Scheduler, Secrets = nil,
        DB = function() return state.db end,
        Print = function(a, b)
            local message = b or a
            state.prints[#state.prints + 1] = tostring(message)
        end,
        Register = function(_, name, module) ns[name] = module end,
    }
    state.db = { chat = { positions = {}, spamWords = {}, spamWhite = {} } }
    env.ns = ns
    loadModule(env, "Utils/Secrets.lua")
    ns.Secrets = env.Secrets or ns.Secrets
    loadModule(env, "Modules/Chat/Chat.lua")
    return env, state, ns.Chat
end

local function filterList(state, event)
    return state.filters[event] or {}
end

local function fire(state, event)
    for _, entry in ipairs(state.listeners[event] or {}) do
        entry.fn(event)
    end
end

local env, state, chat = world()
chat:Initialize()

-- ---------- 样式 ----------
check("消息样式：行数 1024 / 淡出 6s / 停留 120s",
    state.chatFrame.maxLines == 1024 and state.chatFrame.fadeDuration == 6
    and state.chatFrame.textVisible == 120)
state.chatFrame.textVisible = 60
local styleJob
for _, job in pairs(state.schedules) do
    if job.name == "聊天:消息样式" then styleJob = job end
end
check("样式兜底调度存在", styleJob ~= nil)
styleJob.fn()
check("样式被暴雪改回后兜底纠正", state.chatFrame.textVisible == 120)

-- ---------- 频道目标：channelTarget 修复 ----------
local bar
for _, object in ipairs(state.objects) do
    if object.name == "MonetUIChatBar" then bar = object end
end
local segs = {}
for _, object in ipairs(state.objects) do
    if object.kind == "Button" and object.parent == bar then segs[#segs + 1] = object end
end
check("细条 7 格都建出来了", #segs == 7)
segs[7]:Click("LeftButton") -- WORLD
local attrs = env.ChatFrame1EditBox.attributes
check("点「世界」格写 chatType=CHANNEL 与 channelTarget=localID（不写 channel）",
    attrs.chatType == "CHANNEL" and attrs.channelTarget == 5 and attrs.channel == nil)
check("点格子后刷新输入框抬头", state.headerUpdates >= 1)
state.prints = {}
chat:HandleCommand("status")
check("status 能读回 channelTarget 对应的世界频道",
    table.concat(state.prints, "\n"):find("大脚世界频道", 1, true) ~= nil)

-- ---------- 网址链接化 ----------
local sayFilters = filterList(state, "CHAT_MSG_SAY")
check("SAY 注册了网址 + 插件播报两条过滤器", #sayFilters == 2)
check("YELL / CHANNEL 过滤器都在", #filterList(state, "CHAT_MSG_CHANNEL") >= 3)
local urlFilter = sayFilters[1]
local a, b, c, d, e = urlFilter(nil, "CHAT_MSG_SAY", "看 http://example.com/a.", "Bob", "通用", "2")
check("网址包成 moneturl 链接并保留尾部句号", a == false
    and b == "看 |cffe6cc66|Hmoneturl:http://example.com/a|hhttp://example.com/a|h|r." and c == "Bob")
check("过滤器改写文本时保留后续参数", d == "通用" and e == "2")
check("已链接文本不重复包裹", urlFilter(nil, "CHAT_MSG_SAY", b, "Bob") == nil)
check("www. 也能识别", (function()
    local ok, text = urlFilter(nil, "CHAT_MSG_SAY", "去 www.wowhead.com 看", "Bob")
    return ok == false and text == "去 |cffe6cc66|Hmoneturl:www.wowhead.com|hwww.wowhead.com|h|r 看"
end)())
check("已有 |H 超链接不动，只包后面的裸网址", (function()
    local ok, text = urlFilter(nil, "CHAT_MSG_SAY", "|Hitem:1|h[物品]|h http://a.cn/x", "Bob")
    return ok == false and text == "|Hitem:1|h[物品]|h |cffe6cc66|Hmoneturl:http://a.cn/x|hhttp://a.cn/x|h|r"
end)())
check("太短的域名不包", urlFilter(nil, "CHAT_MSG_SAY", "http://a", "Bob") == nil)
check("机密文本放行", urlFilter(nil, "CHAT_MSG_SAY", state.secret, "Bob") == nil)
check("机密发送者放行", urlFilter(nil, "CHAT_MSG_SAY", "http://example.com/a", state.secret) == nil)
state.db.chat.linkUrl = false
check("关掉网址链接开关后不再改写",
    urlFilter(nil, "CHAT_MSG_SAY", "http://example.com/a", "Bob") == nil)
state.db.chat.linkUrl = true

-- ---------- 频道名称缩写（整条过滤器接管 + frame:AddMessage） ----------
local abbrGuildFilter = filterList(state, "CHAT_MSG_GUILD")[#filterList(state, "CHAT_MSG_GUILD")]
local abbrChannelFilter = filterList(state, "CHAT_MSG_CHANNEL")[#filterList(state, "CHAT_MSG_CHANNEL")]
local abbrFrame = state.chatFrame
state.addedMessages = {}
state.db.chat.channelAbbr = "letters"
state.addedMessages = {}
check("首字母：公会前缀缩为 G 并接管原消息",
    abbrGuildFilter(abbrFrame, "CHAT_MSG_GUILD", "你好", "Bob", "通用") == true
    and #state.addedMessages == 1
    and state.addedMessages[1].text == "|Hchannel:GUILD|h[G]|h [Bob]: 你好")
state.addedMessages = {}
state.db.chat.channelAbbr = "short"
check("中文单字：官员前缀缩为 官",
    filterList(state, "CHAT_MSG_OFFICER")[#filterList(state, "CHAT_MSG_OFFICER")](
        abbrFrame, "CHAT_MSG_OFFICER", "在吗", "Bob", "通用") == true
    and #state.addedMessages == 1
    and state.addedMessages[1].text == "|Hchannel:OFFICER|h[官]|h [Bob]: 在吗")
state.addedMessages = {}
abbrFrame.channelList = { "General" }
abbrFrame.zoneChannelList = { 0 }
check("自定义频道：前缀显示为频道编号 [1]",
    abbrChannelFilter(abbrFrame, "CHAT_MSG_CHANNEL", "组队吗", "Bob", "通用",
        "1. General", nil, 0, 0, 1, "General", 0, 1) == true
    and #state.addedMessages == 1
    and state.addedMessages[1].text == "|Hchannel:channel:1|h[1]|h [Bob]: 组队吗")
state.addedMessages = {}
check("窗口未订阅的自定义频道：本条被抑制且不重复输出",
    abbrChannelFilter(abbrFrame, "CHAT_MSG_CHANNEL", "组队吗", "Bob", "通用",
        "99. Other", nil, 0, 0, 99, "Other", 0, 2) == true
    and #state.addedMessages == 0)
abbrFrame.channelList = nil
abbrFrame.zoneChannelList = nil
state.db.chat.channelAbbr = "off"
check("缩写关闭时放行给暴雪默认路径",
    abbrGuildFilter(abbrFrame, "CHAT_MSG_GUILD", "你好", "Bob", "通用") == nil)
state.db.chat.channelAbbr = "letters"
check("机密发送者放行不报错",
    abbrGuildFilter(abbrFrame, "CHAT_MSG_GUILD", "你好", state.secret, "通用") == nil)
state.addedMessages = {}

-- ---------- 插件播报屏蔽 ----------
local spamSayFilter = sayFilters[2]
check("大脚 / 爱不易播报被丢", spamSayFilter(nil, "CHAT_MSG_SAY", "<大脚> 任务进度提示", "Someone") == true
    and spamSayFilter(nil, "CHAT_MSG_SAY", "【爱不易】属性通报", "Someone") == true)
check("自己发的插件播报不丢", spamSayFilter(nil, "CHAT_MSG_SAY", "<大脚> 任务进度提示", "Me-服务器") == nil)
check("正常说话不丢", spamSayFilter(nil, "CHAT_MSG_SAY", "你好呀", "Someone") == nil)
check("机密文本不参与插件播报匹配", spamSayFilter(nil, "CHAT_MSG_SAY", state.secret, "Someone") == nil)

-- ---------- 拾取过滤 ----------
local lootFilters = filterList(state, "CHAT_MSG_LOOT")
check("LOOT 注册了拾取过滤器", #lootFilters == 1 and state.filters.CHAT_MSG_LOOT)
local lootFilter = lootFilters[1]
check("低品质且非自己拾取 → 丢", lootFilter(nil, "CHAT_MSG_LOOT",
    "|cff9d9d9d|Hitem:7073:0:0:0|h[破烂]|h|r", "Looter-服务器") == true)
check("高品质拾取不丢", lootFilter(nil, "CHAT_MSG_LOOT",
    "|cff0070dd|Hitem:9999:0:0:0|h[好货]|h|r", "Looter-服务器") == nil)
check("自己拾取的低品质不丢", lootFilter(nil, "CHAT_MSG_LOOT",
    "|cff9d9d9d|Hitem:7073:0:0:0|h[破烂]|h|r", "Me-服务器") == nil)
check("查不到物品不丢", lootFilter(nil, "CHAT_MSG_LOOT",
    "|Hitem:12345:0:0:0|h[未知]|h", "Looter-服务器") == nil)
check("非机密校验：机密 looter 不丢", lootFilter(nil, "CHAT_MSG_LOOT",
    "|Hitem:7073:0:0:0|h[破烂]|h", state.secret) == nil)
state.db.chat.filterLoot = false
check("拾取过滤可关", lootFilter(nil, "CHAT_MSG_LOOT",
    "|cff9d9d9d|Hitem:7073:0:0:0|h[破烂]|h|r", "Looter-服务器") == nil)
state.db.chat.filterLoot = true

-- ---------- 刷屏过滤（重复 / 近似 / 白名单） ----------
local chanFilters = filterList(state, "CHAT_MSG_CHANNEL")
local spamFilter = chanFilters[1]
state.now = 2000
check("首条正常发言放行", spamFilter(nil, "CHAT_MSG_CHANNEL", "低价出售各种装备请联系我", "Spammer", nil, "1") == nil)
state.now = 2005
check("接一句改了一个字的重复话 → 近似判重丢弃",
    spamFilter(nil, "CHAT_MSG_CHANNEL", "低价出售各种装备请联系我啊", "Spammer", nil, "1") == true)
state.now = 2010
check("内容不同的发言放行", spamFilter(nil, "CHAT_MSG_CHANNEL", "今天天气不错啊哈哈哈", "Spammer", nil, "1") == nil)
state.now = 2015
check("完全相同的话也丢", spamFilter(nil, "CHAT_MSG_CHANNEL", "今天天气不错啊哈哈哈", "Spammer", nil, "1") == true)
check("超过窗口的同文放行", (function()
    state.now = 2200
    return spamFilter(nil, "CHAT_MSG_CHANNEL", "今天天气不错啊哈哈哈", "Spammer", nil, "1") == nil
end)())
state.db.chat.spamWhite = { "免过滤词" }
check("白名单命中后跳过关键词过滤",
    spamFilter(nil, "CHAT_MSG_CHANNEL", "免过滤词 代练广告位", "Spammer", nil, "1") == nil)
state.db.chat.spamWords = { "独特屏蔽词" }
check("自定义屏蔽词仍生效",
    spamFilter(nil, "CHAT_MSG_CHANNEL", "这里有个独特屏蔽词", "Other", nil, "2") == true)

-- ---------- 角色职责图标 ----------
check("AddSenderNameFilter 已注册", type(state.senderFilter) == "function")
check("坦克图标前缀", state.senderFilter("CHAT_MSG_PARTY", "Bob", "hi", "Bob-服务器")
    == "|TTex/monet_role_tank:14:14:0:0|t Bob")
check("跨服名字剥服务器后问到治疗", state.senderFilter("CHAT_MSG_PARTY", "Cara", "hi", "Cara-服务器")
    == "|TTex/monet_role_heal:14:14:0:0|t Cara")
check("输出职责图标", state.senderFilter("CHAT_MSG_RAID", "Dps", "hi", "Dps")
    == "|TTex/monet_role_dps:14:14:0:0|t Dps")
check("问不到职责不加图标", state.senderFilter("CHAT_MSG_PARTY", "Dan", "hi", "Dan-服务器") == nil)
check("机密职责返回 nil", state.senderFilter("CHAT_MSG_PARTY", "Secret", "hi", "SecretRole") == nil)
check("机密名字不加图标", state.senderFilter("CHAT_MSG_PARTY", state.secret, "hi", "Bob-服务器") == nil)
check("非发言事件（公会 / 系统）不加图标", state.senderFilter("CHAT_MSG_GUILD", "Bob", "hi", "Bob-服务器") == nil
    and state.senderFilter("CHAT_MSG_SYSTEM", "Bob", "hi", "Bob-服务器") == nil)
state.db.chat.roleIcon = false
check("职责图标可关", state.senderFilter("CHAT_MSG_PARTY", "Bob", "hi", "Bob-服务器") == nil)
state.db.chat.roleIcon = true

-- ---------- Tab 切频道 ----------
local function tabPress()
    env.ChatEdit_CustomTabPressed(env.ChatFrame1EditBox)
end
local eb = env.ChatFrame1EditBox
eb.attributes = { chatType = "SAY" }
eb.text = ""
tabPress()
check("Tab：说 → 队", eb.attributes.chatType == "PARTY")
tabPress()
check("Tab：队 → 会", eb.attributes.chatType == "GUILD")
tabPress()
check("Tab：会 → 世界（channelTarget=5）",
    eb.attributes.chatType == "CHANNEL" and eb.attributes.channelTarget == 5)
tabPress()
check("Tab：世界 → 回到说（清 channelTarget）",
    eb.attributes.chatType == "SAY" and eb.attributes.channelTarget == nil)
state.shift = true
tabPress()
check("Shift+Tab：说 反向绕到世界", eb.attributes.chatType == "CHANNEL"
    and eb.attributes.channelTarget == 5)
eb.attributes = { chatType = "WHISPER" }
eb.text = ""
state.shift = true
tabPress()
check("Shift+Tab：密语直接回说", eb.attributes.chatType == "SAY")
state.shift = false
eb.text = "/inv"
local headerBefore = state.headerUpdates
tabPress()
check("输入以 / 开头时不动频道（交给暴雪补全）",
    eb.attributes.chatType == "SAY" and state.headerUpdates == headerBefore)
eb.text = ""
state.officer = true
state.homeParty = false
tabPress()
check("无队伍时从说直接到公会", eb.attributes.chatType == "GUILD")
state.officer = false
state.homeParty = true
state.db.chat.tabSwitch = false
eb.attributes = { chatType = "SAY" }
tabPress()
check("Tab 切频道可关", eb.attributes.chatType == "SAY")
state.db.chat.tabSwitch = true

-- ---------- SetItemRef：网址 + Alt 邀请 ----------
state.tooltipShown = false
state.tooltipHidden = false
eb.text = ""
eb.focused = false
env.SetItemRef("moneturl:https://example.com/x", "https://example.com/x", "LeftButton", nil)
check("点 moneturl：地址填进输入框并聚焦、收起 ItemRef",
    eb.text == "https://example.com/x" and eb.focused and state.tooltipShown == false
    and state.tooltipHidden == true)
state.alt = false
state.invites = {}
env.SetItemRef("player:Bob:0:0", "Bob", "LeftButton", nil)
check("不按 Alt 不邀请", #state.invites == 0)
state.alt = true
env.SetItemRef("player:Bob:0:0", "Bob", "LeftButton", nil)
check("Alt+左键玩家名字 → 邀请", state.invites[1] == "Bob")
env.SetItemRef("player:Bob:0:0", "Bob", "RightButton", nil)
check("非左键不邀请", #state.invites == 1)
state.invites = {}
env.SetItemRef("player:Me:0:0", "Me", "LeftButton", nil)
check("Alt+点击仍然走 C_PartyInfo（自己由客户端拒绝）", state.invites[1] == "Me")
state.bnInvites = {}
env.SetItemRef("BNplayer:Buddy:123:0:0:0", "Buddy", "LeftButton", nil)
check("Alt+点击可协作战网好友 → BNInviteFriend", state.bnInvites[1] == 456)
env.SetItemRef("BNplayer:Other:321:0:0:0", "Other", "LeftButton", nil)
check("不可协作的战网账号不邀请", #state.bnInvites == 1)
env.SetItemRef(state.secret, "x", "LeftButton", nil)
check("机密链接直接放行不报错", true)
state.alt = false

-- ---------- 复制聊天内容 ----------
state.prints = {}
check("copy 命令返回已处理", chat:HandleCommand("copy") == true)
local copyWin
for _, object in ipairs(state.objects) do
    if object.name == "MonetUIChatCopy" then copyWin = object end
end
check("复制弹窗建出来并显示", copyWin ~= nil and copyWin:IsShown())
local copyBox = copyWin.editBox
check("复制文本去掉颜色码与贴图", type(copyBox.text) == "string"
    and copyBox.text:find("Bob 说：你好", 1, true) ~= nil
    and copyBox.text:find("附魔代工", 1, true) ~= nil
    and copyBox.text:find("|c", 1, true) == nil and copyBox.text:find("|T", 1, true) == nil)
local copiedBefore = copyBox.text
copyBox:SetText("被改掉了")
copyBox:GetScript("OnChar")(copyBox)
check("只读：输入后文本顶回原样", copyBox.text == copiedBefore)
copyBox:GetScript("OnEscapePressed")(copyBox)
check("Escape 关闭弹窗并失焦", not copyWin:IsShown() and not copyBox:HasFocus())

-- ---------- 诊断 ----------
state.prints = {}
chat:HandleCommand("status")
local statusText = table.concat(state.prints, "\n")
check("status 打印增强与样式状态", statusText:find("聊天增强", 1, true) ~= nil
    and statusText:find("消息样式", 1, true) ~= nil and statusText:find("淡出=6.0s", 1, true) ~= nil)
state.prints = {}
chat:HandleCommand("spam white list")
check("白名单列表可查", table.concat(state.prints, "\n"):find("免过滤词", 1, true) ~= nil)

-- ---------- 禁用 / 重新启用 ----------
chat:SetEnabled(false)
local leftover = 0
for _, list in pairs(state.filters) do leftover = leftover + #list end
local schedulesLeft = 0
for _ in pairs(state.schedules) do schedulesLeft = schedulesLeft + 1 end
check("禁用卸载全部消息过滤器", leftover == 0)
check("禁用移除发送者名过滤器", state.senderFilter == nil)
check("禁用停掉全部调度", schedulesLeft == 0)
local before = state.invites and #state.invites or 0
state.alt = true
env.SetItemRef("player:Amy:0:0", "Amy", "LeftButton", nil)
check("禁用后 SetItemRef hook 早退不邀请", (#state.invites or 0) == before)
state.alt = false
chat:SetEnabled(true)
check("重新启用恢复过滤器与图标过滤器", #filterList(state, "CHAT_MSG_SAY") == 2
    and type(state.senderFilter) == "function")
chat:SetEnabled(true)
check("重复启用不重复注册过滤器", #filterList(state, "CHAT_MSG_SAY") == 2)

print(("聊天模块行为回归：%d 通过 / 0 失败"):format(checks))

