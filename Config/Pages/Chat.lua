-- Config/Pages/Chat.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
-- 2026-12-13：聊天外观 7 行从「界面美化」拆并到这里，别名跟着搬（闸门要求别名与标签同文件）。
SimpleConfig:SetKeywords("chat", {
    ["启用聊天条"] = "聊天 聊天条 频道 开关",
    ["聊天页签悬停才显示"] = "聊天 页签 标签 悬停",
    ["输入框平时状态"] = "输入框 聊天框 状态 透明",
    ["输入框位置（常显 / 渐隐时）"] = "输入框 位置 常显 渐隐",
    ["页签淡入时长"] = "页签 淡入 时长 动画",
    ["页签色·未选中"] = "页签 颜色 未选中",
    ["页签色·选中"] = "页签 颜色 选中",
    ["页签色·未读"] = "页签 颜色 未读 新消息",
    ["启用刷屏过滤"] = "聊天 刷屏 过滤 屏蔽 垃圾 广告 开关",
    ["过滤系统刷屏（进出频道 / 暂离）"] = "聊天 系统 刷屏 进出频道 暂离 离开",
    ["过滤重复发言"] = "聊天 重复 刷屏 复读 相似 近似",
    ["过滤关键词 / 金币广告"] = "聊天 关键词 金币 广告 代练 工作室 屏蔽",
    ["过滤插件播报（大脚 / 爱不易等）"] = "聊天 插件 播报 大脚 爱不易 EUI 屏蔽",
    ["可点击网址"] = "聊天 网址 链接 URL 可点击 增强",
    ["角色职责图标"] = "聊天 角色 职责 图标 坦克 治疗 输出 增强",
    ["Tab / Shift+Tab 切频道"] = "聊天 Tab 切换 频道 增强",
    ["Alt+点击玩家名字邀请"] = "聊天 Alt 邀请 组队 名字 增强",
    ["过滤低品质拾取提示"] = "聊天 拾取 过滤 绿装 白装 灰装 增强",
    ["频道名称缩写"] = "聊天 频道 缩写 简写 频道名 队伍 团队 公会 官员 副本 自定义频道",
})

SimpleConfig:AddPage({ key = "chat", title = "聊天", build = function()
    local ctx = ns.Config.UI
    local T, Bind = ctx.T, ctx.Bind
    local Hint = ctx.Hint
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage
    local content, row, sec
    local skins = ns:GetModule("Skins")
    -- 页签 / 输入框的即时刷新（七个 Bind 共用一个入口）。
    local function RefreshChatTabHover()
        if ns.Skins and ns.Skins.RefreshChatTabHover then ns.Skins:RefreshChatTabHover() end
    end

    sec, content, row = BeginPage("chat", "聊天")

    -- 两段：聊天条本体 / 页签与输入框外观。以前后者挤在「界面美化」里，改一次要跨页找。
    local tabs = ctx.SubTabs(content, row, { { label = "聊天条" }, { label = "页签与输入框" }, { label = "刷屏过滤" }, { label = "聊天增强" } })

    content, row = tabs:Enter(1)

    MakeCheckbox(content, "启用聊天条", row(T.rowH),
        Bind("modules.Chat", {
            get = function() return ns:IsModuleEnabled("Chat") end,
            set = function(value) ns:SetModuleEnabled("Chat", value) end,
        }))

    Hint(content, row, "点频道格只切换客户端输入框的目标；聊天模块启用时 Tab / Shift+Tab 正向或反向轮换可用频道，Enter 发送，Escape 退出输入。")
    Hint(content, row, "「世界」格 = 名字里带「世界」的自定义频道；其余自定义频道按客户端已加入列表匹配。")
    Hint(content, row, "细条宽度自动跟随聊天框；/mui chat status 看状态，/mui chat copy 打开聊天内容复制窗。")

    content, row = tabs:Enter(2)

    if skins then
        -- 聊天页签的悬停显示无需重载。
        MakeCheckbox(content, "聊天页签悬停才显示", row(T.rowH),
            Bind("skins.hoverChatTabs", { apply = RefreshChatTabHover }))

        -- 输入框渐隐行为受 ChatEditFade 插件聊天输入框渐隐函数启发；下一拍生效，不必重载。
        MakeDropdown(content, row(T.dropH), "输入框平时状态", {
            { value = "fade", text = "渐隐（失焦 3 秒后变淡）" },
            { value = "hide", text = "全隐（仅聚焦才出现）" },
            { value = "show", text = "常显" },
        },
            Bind("skins.chatEditBoxMode", { apply = RefreshChatTabHover }))

        -- 仅在渐隐或常显模式下显示位置设置（全隐时框体不可见，位置无从谈起）。
        MakeDropdown(content, row(T.dropH), "输入框位置（常显 / 渐隐时）", {
            { value = "top",    text = "框内顶部（推荐）" },
            { value = "bottom", text = "框底（原生位置）" },
        },
            Bind("skins.chatEditBoxPos", { apply = RefreshChatTabHover,
                depends = function()
                    local db = ns:DB()
                    local skinsDb = db and db.skins
                    return not (skinsDb and skinsDb.chatEditBoxMode == "hide")
                end }))

        -- 聊天页签三态色与淡入时长由主题驱动实时刷新。
        local function HexToRGB(hex)
            return ns.Math:HexToRGB(hex)
        end
        local function TabColorSwatch(hex)
            local r, g, b = HexToRGB(hex)
            if r then return r, g, b end
            return 1, 1, 1
        end
        local TAB_COLOR_ITEMS = {
            { value = "9a9a9a", text = "中性灰" },
            { value = "ffffff", text = "白" },
            { value = "ff6b6b", text = "警示红" },
            { value = "5bd6a0", text = "绿（公会）" },
            { value = "6db3ff", text = "蓝（说 / 密）" },
            { value = "ffd479", text = "金" },
            { value = "c08bff", text = "紫" },
        }
        MakeDropdown(content, row(T.dropH), "页签淡入时长", {
            { value = 0.1,  text = "0.1 秒" },
            { value = 0.18, text = "0.18 秒（默认）" },
            { value = 0.3,  text = "0.3 秒" },
            { value = 0.5,  text = "0.5 秒" },
        }, Bind("skins.tabFade", { apply = RefreshChatTabHover,
            depends = ctx.Requires("skins", "hoverChatTabs") }))

        -- 三色行的色块预览：MakeDropdown 的签名是 (…, getter, setter, swatch)。
        -- 以前写成 `Bind(...), TabColorSwatch` —— Bind 夹在实参中间只回第一个返回值（getter），
        -- 于是 setter 变成了 TabColorSwatch：选色不写库、也没色块（选了永远不生效，零报错）。
        -- 这里先把 get / set 取成局部再按位传，路径仍是字面量（bind-path-gate 照样能审）。
        local function TabColorRow(label, get, set)
            MakeDropdown(content, row(T.dropH), label, TAB_COLOR_ITEMS, get, set, TabColorSwatch)
        end

        TabColorRow("页签色·未选中", Bind("skins.tabColorNormal", { apply = RefreshChatTabHover }))
        TabColorRow("页签色·选中", Bind("skins.tabColorSelected", { apply = RefreshChatTabHover }))
        TabColorRow("页签色·未读", Bind("skins.tabColorFlash", { apply = RefreshChatTabHover }))

        Hint(content, row, "页签三态色与淡入时长立即生效；字体（统一字体）在「界面美化」页。")
    else
        Hint(content, row, "页签与输入框的外观由界面美化模块提供；该模块未启用时这里没有可调的项。")
    end

    content, row = tabs:Enter(3)

    MakeCheckbox(content, "启用刷屏过滤", row(T.rowH), Bind("chat.spamFilter"))
    MakeCheckbox(content, "过滤系统刷屏（进出频道 / 暂离）", row(T.rowH), Bind("chat.filterSystem", {
        depends = function()
            local db = ns:DB()
            return not (db and db.chat and db.chat.spamFilter == false)
        end,
    }))
    MakeCheckbox(content, "过滤重复发言", row(T.rowH), Bind("chat.filterRepeat", {
        depends = function()
            local db = ns:DB()
            return not (db and db.chat and db.chat.spamFilter == false)
        end,
    }))
    MakeCheckbox(content, "过滤关键词 / 金币广告", row(T.rowH), Bind("chat.filterKeywords", {
        depends = function()
            local db = ns:DB()
            return not (db and db.chat and db.chat.spamFilter == false)
        end,
    }))
    MakeCheckbox(content, "过滤插件播报（大脚 / 爱不易等）", row(T.rowH), Bind("chat.filterAddonSpam", {
        depends = function()
            local db = ns:DB()
            return not (db and db.chat and db.chat.spamFilter == false)
        end,
    }))
    Hint(content, row, "过滤器只通过官方消息事件过滤器丢弃消息，不改客户端聊天框的收发逻辑；关闭本模块即全部卸载。")
    Hint(content, row, "自定义屏蔽词：/mui chat spam add 词 · /mui chat spam remove 词 · /mui chat spam list。")
    Hint(content, row, "白名单（命中后跳过关键词与近似判重）：/mui chat spam white add 词 · remove 词 · list。")

    content, row = tabs:Enter(4)

    MakeCheckbox(content, "可点击网址", row(T.rowH), Bind("chat.linkUrl"))
    MakeCheckbox(content, "角色职责图标", row(T.rowH), Bind("chat.roleIcon"))
    MakeCheckbox(content, "Tab / Shift+Tab 切频道", row(T.rowH), Bind("chat.tabSwitch"))
    MakeCheckbox(content, "Alt+点击玩家名字邀请", row(T.rowH), Bind("chat.altInvite"))
    MakeCheckbox(content, "过滤低品质拾取提示", row(T.rowH), Bind("chat.filterLoot"))

    -- 频道缩写不在 Core.lua 的 DEFAULTS 里落键（该文件含本地配色改动、不随本次入库）；
    -- 直接用自定义读写器，默认值由这里和 Chat.lua 共用同一口径。
    local function GetChannelAbbr()
        local db = ns:DB()
        local chat = type(db) == "table" and db.chat
        local v = type(chat) == "table" and chat.channelAbbr
        if v == "off" or v == "letters" or v == "short" then return v end
        return "letters"
    end
    local function SetChannelAbbr(value)
        local db = ns:DB()
        if type(db) ~= "table" then return end
        if type(db.chat) ~= "table" then db.chat = {} end
        db.chat.channelAbbr = value
    end
    MakeDropdown(content, row(T.dropH), "频道名称缩写", {
        { value = "off",     text = "关闭" },
        { value = "letters", text = "首字母（P / R / G / O / I）" },
        { value = "short",   text = "中文单字（队 / 团 / 公 / 官 / 副）" },
    }, GetChannelAbbr, SetChannelAbbr)

    Hint(content, row, "网址：聊天里的 http(s) / www 链接可点，点一下把地址填进输入框（回车可开浏览器或复制）。")
    Hint(content, row, "职责图标：在小队 / 团队 / 说 / 喊 / 密语的行首给队友加坦克 / 治疗 / 输出图标（官方发送者名过滤器）。")
    Hint(content, row, "Alt+邀请：Alt+左键点聊天里的玩家名字 = 邀请入队；战网好友按可协作游戏账号邀请。")
    Hint(content, row, "频道缩写：只缩 [队伍] / [团队] / [公会] / [官员] / [副本] 及自定义频道（显示为编号 [1]），不碰说 / 喊 / 密语；切换后对新消息立即生效。")

    tabs:Done()
    EndPage()
    end })