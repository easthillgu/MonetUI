-- Config/Pages/Groups.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("groups", {
    ["小队框架（自己 + 小队 1-4）"] = "小队 队友 队伍 框架",
    ["团队框架（8 组 × 5 人）"] = "团队 团本 40人 8组 框架",
    ["小队框里显示自己"] = "自己 小队 显示",
    ["隐藏暴雪自带的小队 / 团队框"] = "暴雪 原生 小队框 团队框 隐藏",
    ["小队框宽度"] = "小队 宽度",
    ["团队框宽度"] = "团队 宽度",
    ["小队血量文字"] = "小队 血量 文字 数值",
    ["团队血量文字"] = "团队 血量 文字 数值",
    ["小队提示模式"] = "小队 提示 鼠标 战斗 tooltip",
    ["团队提示模式"] = "团队 提示 鼠标 战斗 tooltip",
    ["小队框显示减益光环"] = "小队 debuff 减益 光环",
    ["团队框显示减益光环"] = "团队 debuff 减益 光环",
    ["小队框显示就绪检查图标"] = "小队 就绪 确认 ready check",
    ["团队框显示就绪检查图标"] = "团队 就绪 确认 ready check",
    ["血条上显示治疗预估（主题色的浅色延伸段）"] = "治疗 预估 吸收 血条",
    ["血条上显示吸收盾（白色叠层）"] = "吸收盾 护盾 白色 血条",
    ["启用首领框架"] = "首领 王 框架 boss",
    ["首领框宽度"] = "首领 宽度",
    ["首领血条高度"] = "首领 血条 高度",
    ["首领血量文字"] = "首领 血量 文字",
    ["首领施法条"] = "首领 施法 读条 打断 cast",
})

SimpleConfig:AddPage({ key = "groups", title = "团队与首领", build = function()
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
    sec, content, row = BeginPage("groups", "团队与首领")

    Group(content, row, "小队与团队")

    MakeCheckbox(content, "小队框架（自己 + 小队 1-4）", row(T.rowH),
        Bind("groupFrames.party.enabled", { apply = RefreshGroups }))

    MakeCheckbox(content, "团队框架（8 组 × 5 人）", row(T.rowH),
        Bind("groupFrames.raid.enabled", { apply = RefreshGroups }))

    MakeCheckbox(content, "小队框里显示自己", row(T.rowH),
        Bind("groupFrames.party.showPlayer", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))

    MakeCheckbox(content, "隐藏暴雪自带的小队 / 团队框", row(T.rowH),
        Bind("groupFrames.hideBlizzard", { apply = RefreshGroups }))

    local PARTY_WIDTHS = {
        { value = 100, text = "100 px" },
        { value = 110, text = "110 px" },
        { value = 120, text = "120 px" },
        { value = 140, text = "140 px" },
    }
    MakeDropdown(content, row(T.dropH), "小队框宽度", PARTY_WIDTHS,
        Bind("groupFrames.party.width", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))

    local RAID_WIDTHS = {
        { value = 48, text = "48 px（默认）" },
        { value = 60, text = "60 px" },
        { value = 72, text = "72 px" },
        { value = 84, text = "84 px" },
        { value = 96, text = "96 px" },
    }
    -- 面板兜底统一读 DEFAULTS（48），所以 48 必须在选项里 —— 否则新号的下拉会落在第一项
    -- （旧版是 60），显示的宽度和模块真正建的框对不上。旧面板写死的 72 是作者自己调过的值，不是设计口径。
    MakeDropdown(content, row(T.dropH), "团队框宽度", RAID_WIDTHS,
        Bind("groupFrames.raid.width", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))

    local HEALTH_TEXT_MODES = {
        { value = "none", text = "不显示" },
        { value = "percent", text = "百分比" },
        { value = "value", text = "当前值" },
    }
    MakeDropdown(content, row(T.dropH), "小队血量文字", HEALTH_TEXT_MODES,
        Bind("groupFrames.party.healthText", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))

    MakeDropdown(content, row(T.dropH), "团队血量文字", HEALTH_TEXT_MODES,
        Bind("groupFrames.raid.healthText", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))

    -- 按钮上的单位提示：EUI `_ResolveTooltipMode` 的三档口径。只管我们自己的队伍/团队按钮，
    -- 不改全局 Tooltip 模块（光标跟随、小地图贴边仍按那里设置走）。
    local TOOLTIP_MODES = {
        { value = "always",       text = "总是显示" },
        { value = "outOfCombat",  text = "脱战显示（默认）" },
        { value = "never",        text = "不显示" },
    }
    MakeDropdown(content, row(T.dropH), "小队提示模式", TOOLTIP_MODES,
        Bind("groupFrames.party.tooltipMode", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))
    MakeDropdown(content, row(T.dropH), "团队提示模式", TOOLTIP_MODES,
        Bind("groupFrames.raid.tooltipMode", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))
    Hint(content, row, "提示模式只作用于队伍/团队按钮：战斗中弹出的队友提示会盖住队伍格，也会和光标提示互相顶。")

    -- 光环 / 确认 / 标记（代码已落地，面板此前没跟上）：
    MakeCheckbox(content, "小队框显示减益光环", row(T.rowH),
        Bind("groupFrames.party.showDebuffs", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))
    MakeCheckbox(content, "团队框显示减益光环", row(T.rowH),
        Bind("groupFrames.raid.showDebuffs", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))

    local PARTY_DEBUFF_SIZE = {
        { value = 10, text = "10 px" }, { value = 12, text = "12 px" },
        { value = 14, text = "14 px" }, { value = 16, text = "16 px" },
    }
    local RAID_DEBUFF_SIZE = {
        { value = 8, text = "8 px" }, { value = 10, text = "10 px" },
        { value = 12, text = "12 px" },
    }
    local PARTY_DEBUFF_COUNT = {
        { value = 1, text = "1 颗" }, { value = 2, text = "2 颗" },
        { value = 3, text = "3 颗（默认）" }, { value = 4, text = "4 颗" },
    }
    local RAID_DEBUFF_COUNT = {
        { value = 1, text = "1 颗（默认）" }, { value = 2, text = "2 颗" },
        { value = 3, text = "3 颗" },
    }
    MakeDropdown(content, row(T.dropH), "小队减益图标大小", PARTY_DEBUFF_SIZE,
        Bind("groupFrames.party.debuffSize", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))
    MakeDropdown(content, row(T.dropH), "小队减益图标数量", PARTY_DEBUFF_COUNT,
        Bind("groupFrames.party.debuffCount", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))
    MakeDropdown(content, row(T.dropH), "团队减益图标大小", RAID_DEBUFF_SIZE,
        Bind("groupFrames.raid.debuffSize", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))
    MakeDropdown(content, row(T.dropH), "团队减益图标数量", RAID_DEBUFF_COUNT,
        Bind("groupFrames.raid.debuffCount", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))

    MakeCheckbox(content, "小队框显示就绪检查图标", row(T.rowH),
        Bind("groupFrames.party.showReadyCheck", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.party", "enabled") }))
    MakeCheckbox(content, "团队框显示就绪检查图标", row(T.rowH),
        Bind("groupFrames.raid.showReadyCheck", { apply = RefreshGroups,
            depends = ctx.Requires("groupFrames.raid", "enabled") }))

    MakeCheckbox(content, "血条上显示治疗预估（主题色的浅色延伸段）", row(T.rowH),
        Bind("groupFrames.showIncomingHeals", { apply = RefreshGroups }))

    MakeCheckbox(content, "血条上显示吸收盾（白色叠层）", row(T.rowH),
        Bind("groupFrames.showAbsorbs", { apply = RefreshGroups }))

    -- 首领框架与小队、团队框架共用页面。
    Group(content, row, "首领框架")

    local function RefreshBossFrames()
        local mod = ns:GetModule("BossFrames")
        if mod and type(mod.Apply) == "function" then mod:Apply() end
    end

    MakeCheckbox(content, "启用首领框架", row(T.rowH),
        Bind("bossFrames.enabled", { apply = RefreshBossFrames }))

    MakeCheckbox(content, "隐藏暴雪自带首领框", row(T.rowH),
        Bind("bossFrames.hideBlizzard", { apply = RefreshBossFrames }))

    local BOSS_WIDTHS = {
        { value = 140, text = "140 px" },
        { value = 160, text = "160 px" },
        { value = 180, text = "180 px" },
        { value = 200, text = "200 px" },
    }
    MakeDropdown(content, row(T.dropH), "首领框宽度", BOSS_WIDTHS,
        Bind("bossFrames.width", { apply = RefreshBossFrames,
            depends = ctx.Requires("bossFrames", "enabled") }))

    local BOSS_HEALTH = {
        { value = 14, text = "14 px" },
        { value = 16, text = "16 px" },
        { value = 20, text = "20 px" },
        { value = 24, text = "24 px" },
    }
    MakeDropdown(content, row(T.dropH), "首领血条高度", BOSS_HEALTH,
        Bind("bossFrames.health", { apply = RefreshBossFrames,
            depends = ctx.Requires("bossFrames", "enabled") }))

    MakeDropdown(content, row(T.dropH), "首领血量文字", HEALTH_TEXT_MODES,
        Bind("bossFrames.healthText", { apply = RefreshBossFrames,
            depends = ctx.Requires("bossFrames", "enabled") }))

    MakeCheckbox(content, "首领施法条", row(T.rowH),
        Bind("bossFrames.showCast", { apply = RefreshBossFrames,
            depends = ctx.Requires("bossFrames", "enabled") }))
    Hint(content, row, "显示在每颗首领框正下方：法术名 + 倒计时；不可打断为中性灰，引导为蓝紫。")

        EndPage()
    end })