-- Config/Pages/Notify.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("notify", {
    ["提示框位置"] = "鼠标提示 位置 tooltip 锚点",
    ["单位提示补一行「目标」（它正在打谁）"] = "鼠标提示 目标 打谁",
    ["按住 Alt 显示 ID（NPC / 物品 / 法术）"] = "alt id 编号 npc 物品 法术",
    ["提示框正文统一成主题文字色（保留品质 / 职业色）"] = "鼠标提示 文字色 主题",
    ["提示显示档位"] = "鼠标提示 战斗 首领 隐藏 显示 档位 tooltip",
    ["偷看修饰键"] = "按住 临时 显示 提示 peek 修饰键",
    ["光标方位"] = "鼠标提示 位置 方位 上下左右 tooltip",
    ["横向偏移"] = "鼠标提示 位置 偏移 光标",
    ["纵向偏移"] = "鼠标提示 位置 偏移 光标",
    ["补全描述（UberTooltips，客户端没有则跳过）"] = "uber 描述 补全 提示",
    ["光标拖尾（快速移动时拖出一条主题色笔迹）"] = "光标 拖尾 笔迹 鼠标",
    ["光标速度星芒（快速甩动时出现十字光）"] = "光标 星芒 十字 光",
    ["收到新邮件时弹一条提示（小地图邮件图标已隐藏）"] = "邮件 提示 新邮件",
    ["背包满时弹一条提示（腾出空间后可再次提示）"] = "背包 满 提示 空间",
    ["进入 / 离开战斗时提醒"] = "战斗 进入 离开 提醒",
    ["停留时长"] = "停留 时长 横幅 显示时间",
    ["装备耐久过低时弹一条提示（修好 / 换装后才会再提醒）"] = "耐久 装备 修理 提示",
    ["提醒阈值"] = "耐久 阈值 提醒",
    ["便利工具"] = "shift 拖动 面板 移动 位置 升级 提示 团队 技能 图标 商人 已有 配方 坐骑 角标",
    ["动效"] = "animation 呼吸 闪光 淡入 淡出 减弱 低配 ticker",
    ["边框与血条的呼吸 / 战斗闪光"] = "呼吸 闪光 战斗 pulse 边框 血条",
    ["通知横幅的淡入淡出"] = "横幅 淡入 淡出 fade toast",
})

SimpleConfig:AddPage({ key = "notify", title = "提示与通知", build = function()
    local ctx = ns.Config.UI
    local T, Bind, Widget, Media, Color = ctx.T, ctx.Bind, ctx.Widget, ctx.Media, ctx.Color
    local Group, Hint, HLine = ctx.Group, ctx.Hint, ctx.HLine
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local BeginPage, EndPage, LayoutCursor = ctx.BeginPage, ctx.EndPage, ctx.LayoutCursor
    local RefreshUnitFrames, RefreshActionBars, RefreshActionBarsLayout = ctx.RefreshUnitFrames, ctx.RefreshActionBars, ctx.RefreshActionBarsLayout
    local RefreshGroups, RefreshNameplates = ctx.RefreshGroups, ctx.RefreshNameplates
    local UnitSetting = ctx.UnitSetting
    local MODULE_GROUPS, MODULE_LABEL, ZoneNameOf = ctx.MODULE_GROUPS, ctx.MODULE_LABEL, ctx.ZoneNameOf
    local moduleCheckboxes = ctx.moduleCheckboxes
    local SetRefreshStatus, GetRefreshStatus = ctx.SetRefreshStatus, ctx.GetRefreshStatus
    local SetRefreshZonePreview = ctx.SetRefreshZonePreview
    local content, row, sec
    local notifyPage
    local function NotifyPage()
        if not notifyPage then
            notifyPage, content, row = BeginPage("notify", "提示与通知")
        end
        return notifyPage
    end

    local tooltip = ns:GetModule("Tooltip")
    if tooltip then
        NotifyPage()
        Group(content, row, "鼠标提示")

        -- 通用提示框位置同时应用于物品、技能、角色与信息栏提示。
        local TIP_ANCHOR = {
            { value = "cursor",  text = "跟随鼠标" },
            { value = "minimap", text = "小地图右上角" },
            { value = "fixed",   text = "自由固定（解锁后可拖）" },
            { value = "off",     text = "暴雪默认位置" },
        }
        local SHOW_MODES = {
            { value = "always",          text = "总是显示" },
            { value = "outOfCombat",     text = "战斗中隐藏" },
            { value = "outOfBossCombat", text = "仅首领战中隐藏（默认）" },
            { value = "never",           text = "始终隐藏" },
        }
        local PEEK_MODS = {
            { value = "none",  text = "不启用" },
            { value = "shift", text = "Shift" },
            { value = "ctrl",  text = "Ctrl" },
            { value = "alt",   text = "Alt" },
        }
        local CURSOR_POS = {
            { value = "classic",    text = "经典（右下 + 边缘翻边）" },
            { value = "bottomright", text = "光标右下" },
            { value = "bottomleft",  text = "光标左下" },
            { value = "topright",    text = "光标右上" },
            { value = "topleft",     text = "光标左上" },
            { value = "right",       text = "光标右侧" },
            { value = "left",        text = "光标左侧" },
            { value = "top",         text = "光标上方" },
            { value = "bottom",      text = "光标下方" },
            { value = "center",      text = "光标中心" },
        }
        local function RefreshTooltip() tooltip:Apply() end
        local CursorOnly = function()
            local db = ns:DB()
            local anchor = type(db) == "table" and type(db.tooltip) == "table" and db.tooltip.anchor or nil
            if anchor == nil then return true end  -- 缺省 = cursor
            return anchor == "cursor"
        end

        MakeDropdown(content, row(T.dropH), "提示框位置", TIP_ANCHOR,
            Bind("tooltip.anchor", {
                get = function() return tooltip:ResolveMode(tooltip) end,
                apply = RefreshTooltip,
            }))

        MakeCheckbox(content, "单位提示补一行「目标」（它正在打谁）", row(T.rowH),
            Bind("tooltip.enrich", { apply = RefreshTooltip }))

        MakeCheckbox(content, "按住 Alt 显示 ID（NPC / 物品 / 法术）", row(T.rowH),
            Bind("tooltip.idsByAlt", { apply = RefreshTooltip }))

        -- 只统一通用正文颜色，保留品质、职业与状态色。
        MakeCheckbox(content, "提示框正文统一成主题文字色（保留品质 / 职业色）", row(T.rowH),
            Bind("tooltip.neutralText", { apply = RefreshTooltip }))

        MakeDropdown(content, row(T.dropH), "提示显示档位", SHOW_MODES,
            Bind("tooltip.showMode", { apply = RefreshTooltip }))
        MakeDropdown(content, row(T.dropH), "偷看修饰键", PEEK_MODS,
            Bind("tooltip.peekModifier", { apply = RefreshTooltip }))
        MakeDropdown(content, row(T.dropH), "光标方位", CURSOR_POS,
            Bind("tooltip.cursorPosition", { apply = RefreshTooltip,
                depends = CursorOnly }))
        MakeDropdown(content, row(T.dropH), "横向偏移", {
            { value = 0,  text = "0" }, { value = 8,  text = "8px" },
            { value = 16, text = "16px" }, { value = 24, text = "24px" },
        }, Bind("tooltip.cursorOffsetX", { apply = RefreshTooltip,
            depends = CursorOnly }))
        MakeDropdown(content, row(T.dropH), "纵向偏移", {
            { value = 0,  text = "0" }, { value = 8,  text = "8px" },
            { value = 16, text = "16px" }, { value = 24, text = "24px" },
        }, Bind("tooltip.cursorOffsetY", { apply = RefreshTooltip,
            depends = CursorOnly }))
        MakeCheckbox(content, "补全描述（UberTooltips，客户端没有则跳过）", row(T.rowH),
            Bind("tooltip.uberTooltips", { apply = RefreshTooltip }))

        Hint(content, row, "隐藏走「隐藏父框」：战斗中暴雪重建提示也不会漏出来，按住偷看键可临时看。固定档在 `/mui unlock` 里拖动锚框；边缘翻边见经典档。边框与底色见「界面美化 → 系统 → 鼠标提示边框」。")

    end

    local cursor = ns:GetModule("Cursor")
    if cursor then
        NotifyPage()
        Group(content, row, "光标效果")

        local function RefreshCursor() cursor:Apply() end

        MakeCheckbox(content, "光标拖尾（快速移动时拖出一条主题色笔迹）", row(T.rowH),
            Bind("cursor.trail", { apply = RefreshCursor }))

        MakeCheckbox(content, "光标速度星芒（快速甩动时出现十字光）", row(T.rowH),
            Bind("cursor.glow", { apply = RefreshCursor }))
    end

    local motion = ns:GetModule("Motion")
    if motion then
        NotifyPage()
        Group(content, row, "动效")

        local function RefreshMotion() motion:Apply() end

        MakeCheckbox(content, "边框与血条的呼吸 / 战斗闪光", row(T.rowH),
            Bind("motion.pulse", {
                get = function() return motion:GetSetting("pulse") end,
                apply = RefreshMotion,
            }))

        MakeCheckbox(content, "界面淡入淡出（横幅 / 信息栏 / 聊天 / 悬停）", row(T.rowH),
            Bind("motion.fade", {
                get = function() return motion:GetSetting("fade") end,
                apply = RefreshMotion,
            }))

        Hint(content, row, "关掉呼吸 / 闪光后，动画库的共享 ticker 会自己停（不是「还在跑但看不见」）；关掉淡入淡出后通知横幅、信息栏显隐、按键反馈、经验线、聊天页签 / 输入框与控件悬停都直接落终态，不排过渡。命令：/mui motion status。")
    end

    local toast = ns:GetModule("Toast")
    if toast then
        NotifyPage()
        Group(content, row, "通知横幅")

        MakeCheckbox(content, "收到新邮件时弹一条提示（小地图邮件图标已隐藏）", row(T.rowH),
            Bind("toast.mail"))

        MakeCheckbox(content, "背包满时弹一条提示（腾出空间后可再次提示）", row(T.rowH),
            Bind("toast.bagFull"))

        MakeCheckbox(content, "进入 / 离开战斗时提醒", row(T.rowH),
            Bind("toast.combatAlert"))

        MakeDropdown(content, row(T.dropH), "停留时长", {
            { value = 3, text = "3 秒" },
            { value = 5, text = "5 秒（默认）" },
            { value = 8, text = "8 秒" },
        }, Bind("toast.duration"))

        Hint(content, row, "顶部居中显示，一次一条，其余排队；底边细线表示剩余时间，点击可提前关闭。")
    end

    local durability = ns:GetModule("Durability")
    if durability then
        NotifyPage()
        Group(content, row, "耐久警告")

        local function RefreshDurability() durability:Apply() end

        MakeCheckbox(content, "装备耐久过低时弹一条提示（修好 / 换装后才会再提醒）", row(T.rowH),
            Bind("durability.warn", { apply = RefreshDurability }))

        MakeDropdown(content, row(T.dropH), "提醒阈值", {
            { value = 20, text = "低于 20%" },
            { value = 30, text = "低于 30%" },
            { value = 50, text = "低于 50%" },
        }, Bind("durability.threshold", { apply = RefreshDurability,
            depends = ctx.Requires("durability", "warn") }))

        Hint(content, row, "检查身上 10 个装备部位，取耐久最低的一件。")
    end

    -- 便利工具：三项都靠"顺手用"而不是"配置"，这里只给入口与命令说明。
    if ns:GetModule("LevelUp")
        or ns:GetModule("RaidIcons") or ns:GetModule("KnownItems") then
        NotifyPage()
        Group(content, row, "便利工具")

        Hint(content, row, "升级时弹一条通知，列出这次涨了多少生命 / 法力 / 主属性（走「通知横幅」，横幅关掉就退回聊天框一行）。")

        Hint(content, row, "团队技能图标：复生 / 重生 / 圣疗这类大冷却（嗜血 / 英勇本客户端可能没有）——只显示已学且本客户端认得的那几个。命令：/mui raidicons list、/mui raidicons add <spellID>、/mui raidicons remove <spellID>、/mui raidicons reset。")

        Hint(content, row, "商人处的已有物品：已学配方与已收集坐骑会在物品格右上角打一个角标（玩具与宠物本客户端查不到，不打标）。命令：/mui knownitems diag 看逐个槽的判定。")
    end

    if notifyPage then
        EndPage()
    end
    end })
