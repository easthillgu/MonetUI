-- Config/Pages/Nameplates.lua
-- 姓名板配置页：显示单位 / 外观与颜色 / 尺寸与位置 / 点击与区域 四个子页签。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("nameplates", {
    ["显示敌方姓名板"] = "姓名板 血条 敌人 敌对 显示",
    ["显示友方玩家姓名板"] = "友方 队友 玩家 姓名板",
    ["显示友方 NPC 姓名板"] = "友方 npc 姓名板",
    ["显示低等级（minus）敌人"] = "低等级 minus 小怪 杂兵",
    ["显示图腾"] = "图腾 萨满",
    ["过滤小动物"] = "小动物 过滤 兔子 鹿 critter",
    ["过滤死亡单位"] = "死亡 尸体 过滤",
    ["友方玩家纯名模式（只显示名字）"] = "友方 纯名 nameonly 队友 干净",
    ["显示名称"] = "名字 姓名",
    ["显示等级 / 级别标签"] = "等级 精英 首领 稀有 标签 level",
    ["名字颜色模式"] = "名字 颜色 职业色 白字 血量色",
    ["显示血量百分比"] = "百分比 血量 数值",
    ["百分比位置"] = "百分比 内嵌 外置 位置",
    ["显示施法条"] = "施法条 读条 打断",
    ["显示减益光环（仅自己施放）"] = "减益 debuff 光环 图标",
    ["职业 / 阵营着色"] = "职业色 阵营 颜色",
    ["仇恨描边"] = "仇恨 威胁 描边 边框",
    ["显示仇恨百分比（血条左侧）"] = "仇恨 威胁 百分比 数字",
    ["坦克模式（拉住绿 / 被抢黄 / 丢失红）"] = "坦克 模式 威胁 颜色",
    ["当前目标高亮（金边 + 左右三角）"] = "当前目标 金色 高亮 箭头 三角",
    ["目标左右指示三角"] = "目标 三角 箭头 指示",
    ["当前目标放大倍率"] = "目标 放大 缩放 尺寸",
    ["数值平滑过渡"] = "平滑 过渡 血条",
    ["姓名板宽度"] = "宽度 宽",
    ["姓名板高度"] = "高度 高",
    ["施法条高度"] = "施法条 高度",
    ["名字字号"] = "字号 字体 名字 大小",
    ["血条纵向位置偏移"] = "位置 上下 偏移 血条 高度",
    ["多牌堆叠贴合血条尺寸"] = "堆叠 间距 重叠 stacking",
    ["名称截断长度"] = "名称 长度 截断",
    ["最大显示距离"] = "距离 视野 范围",
    ["自定义姓名板点击范围"] = "点击范围 点击框 热区 命中框",
    ["点击范围包含内容"] = "点击范围 血条 名字 施法条",
    ["点击框宽度比例"] = "点击 宽度 比例 外扩 收窄",
    ["点击框外扩留白"] = "点击 留白 外扩 边距",
    ["友方姓名板点击穿透（防误点队友）"] = "点击穿透 友方 队友 误点",
    ["限制姓名板在屏幕内（上下留白边距）"] = "屏幕内 边缘 边距 显示区域 钳制",
    ["非当前目标牌最低不透明度"] = "透明度 alpha 远处 非目标 淡化",
    ["多牌纵向间距"] = "纵向 间距 重叠 overlap 堆叠",
})

SimpleConfig:AddPage({ key = "nameplates", title = "姓名板", build = function()
    local ctx = ns.Config.UI
    local T, Bind = ctx.T, ctx.Bind
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage
    local RefreshNameplates = ctx.RefreshNameplates

    local content, row, sec = BeginPage("nameplates", "姓名板")

    local tabs = ctx.SubTabs(content, row, {
        { label = "显示单位" }, { label = "外观与颜色" }, { label = "尺寸与位置" }, { label = "点击与区域" },
    })

    -- 1. 显示单位
    content, row = tabs:Enter(1)
    MakeCheckbox(content, "显示敌方姓名板", row(T.rowH),
        Bind("nameplates.showEnemy", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示友方玩家姓名板", row(T.rowH),
        Bind("nameplates.showFriendly", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示友方 NPC 姓名板", row(T.rowH),
        Bind("nameplates.showNPC", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示低等级（minus）敌人", row(T.rowH),
        Bind("nameplates.showMinor", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示图腾", row(T.rowH),
        Bind("nameplates.showTotems", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示自己的姓名板", row(T.rowH),
        Bind("nameplates.showSelf", { apply = RefreshNameplates }))
    MakeCheckbox(content, "过滤小动物", row(T.rowH),
        Bind("nameplates.hideCritters", { apply = RefreshNameplates }))
    MakeCheckbox(content, "过滤死亡单位", row(T.rowH),
        Bind("nameplates.hideDead", { apply = RefreshNameplates }))
    MakeCheckbox(content, "友方玩家纯名模式（只显示名字）", row(T.rowH),
        Bind("nameplates.friendlyNameOnly", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showFriendly") }))

    -- 2. 外观与颜色
    content, row = tabs:Enter(2)
    MakeCheckbox(content, "显示名称", row(T.rowH),
        Bind("nameplates.showName", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示等级 / 级别标签", row(T.rowH),
        Bind("nameplates.showLevel", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示血量百分比", row(T.rowH),
        Bind("nameplates.showPercent", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "百分比位置",
        {
            { value = "outside", text = "血条右外侧（清爽不遮条）" },
            { value = "inside",  text = "血条内右侧" },
        },
        Bind("nameplates.percentPosition", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showPercent") }))
    MakeDropdown(content, row(T.dropH), "名字颜色模式",
        {
            { value = "reaction", text = "职业 / 阵营反应色（默认）" },
            { value = "white",    text = "纯白高对比" },
            { value = "health",   text = "按血量绿黄红变化" },
        },
        Bind("nameplates.nameColorMode", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示吸收盾", row(T.rowH),
        Bind("nameplates.showAbsorbs", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示暴雪团队标记", row(T.rowH),
        Bind("nameplates.showRaidIcon", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示施法条", row(T.rowH),
        Bind("nameplates.showCast", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示减益光环（仅自己施放）", row(T.rowH),
        Bind("nameplates.showAuras", { apply = RefreshNameplates }))
    MakeCheckbox(content, "职业 / 阵营着色", row(T.rowH),
        Bind("nameplates.classColor", { apply = RefreshNameplates }))
    MakeCheckbox(content, "仇恨描边", row(T.rowH),
        Bind("nameplates.showThreat", { apply = RefreshNameplates }))
    MakeCheckbox(content, "显示仇恨百分比（血条左侧）", row(T.rowH),
        Bind("nameplates.showThreatText", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showThreat") }))
    MakeCheckbox(content, "坦克模式（拉住绿 / 被抢黄 / 丢失红）", row(T.rowH),
        Bind("nameplates.tankMode", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showThreat") }))
    MakeCheckbox(content, "当前目标高亮（金边 + 左右三角）", row(T.rowH),
        Bind("nameplates.highlightTarget", { apply = RefreshNameplates }))
    MakeCheckbox(content, "目标左右指示三角", row(T.rowH),
        Bind("nameplates.showTargetIndicator", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "highlightTarget") }))
    MakeDropdown(content, row(T.dropH), "当前目标放大倍率",
        {
            { value = 1,   text = "不放大（100%）" },
            { value = 1.1, text = "1.1 倍（默认）" },
            { value = 1.2, text = "1.2 倍" },
        },
        Bind("nameplates.targetScale", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "highlightTarget") }))
    MakeCheckbox(content, "数值平滑过渡", row(T.rowH),
        Bind("nameplates.smooth", { apply = RefreshNameplates }))

    -- 3. 尺寸与位置
    content, row = tabs:Enter(3)
    local NP_WIDTH = {}
    for _, w in ipairs({ 90, 100, 110, 120, 130, 140, 160 }) do
        NP_WIDTH[#NP_WIDTH + 1] = { value = w, text = w .. " px" }
    end
    local NP_HEIGHT = {}
    for _, h in ipairs({ 8, 10, 12, 14, 16 }) do
        NP_HEIGHT[#NP_HEIGHT + 1] = { value = h, text = h .. " px" }
    end
    local NP_CAST = {}
    for _, h in ipairs({ 11, 12, 13, 14, 16 }) do
        NP_CAST[#NP_CAST + 1] = { value = h, text = h .. " px" }
    end
    local NP_FONT = {}
    for _, s in ipairs({ 9, 10, 11, 12 }) do
        NP_FONT[#NP_FONT + 1] = { value = s, text = s .. " px" }
    end
    local NP_OFFSET = {
        { value = -10, text = "-10 px（下移）" },
        { value = -5,  text = "-5 px（略下移）" },
        { value = 0,   text = "0（默认位置）" },
        { value = 5,   text = "+5 px（略上移）" },
        { value = 10,  text = "+10 px（上移）" },
        { value = 15,  text = "+15 px（抬高）" },
    }
    local NP_LENGTH = {}
    for _, n in ipairs({ 8, 12, 16, 20, 24 }) do
        NP_LENGTH[#NP_LENGTH + 1] = { value = n, text = n .. " 字" }
    end
    local NP_DISTANCE = {}
    -- 41 是当前存档里 nameplateMaxDistance 的实值（2027-01-01），必须列进选项，否则下拉对不上默认值。
    for _, d in ipairs({ 20, 30, 40, 41, 50, 60, 80, 100 }) do
        NP_DISTANCE[#NP_DISTANCE + 1] = { value = d, text = d .. " 码" }
    end

    MakeDropdown(content, row(T.dropH), "姓名板宽度", NP_WIDTH,
        Bind("nameplates.width", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "姓名板高度", NP_HEIGHT,
        Bind("nameplates.height", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "施法条高度", NP_CAST,
        Bind("nameplates.castHeight", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showCast") }))
    MakeDropdown(content, row(T.dropH), "名字字号", NP_FONT,
        Bind("nameplates.nameSize", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "血条纵向位置偏移", NP_OFFSET,
        Bind("nameplates.barOffsetY", { apply = RefreshNameplates }))
    MakeCheckbox(content, "多牌堆叠贴合血条尺寸", row(T.rowH),
        Bind("nameplates.stackingFit", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "名称截断长度", NP_LENGTH,
        Bind("nameplates.nameLength", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "showName") }))
    MakeDropdown(content, row(T.dropH), "最大显示距离", NP_DISTANCE,
        Bind("nameplates.viewDistance", { apply = RefreshNameplates }))

    -- 4. 点击与区域
    content, row = tabs:Enter(4)
    MakeCheckbox(content, "自定义姓名板点击范围", row(T.rowH),
        Bind("nameplates.forcePlateSize", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "点击范围包含内容",
        {
            { value = "bar",  text = "仅血条（精准不抢点）" },
            { value = "name", text = "血条 + 名字（默认）" },
            { value = "full", text = "血条 + 名字 + 施法条" },
        },
        Bind("nameplates.hitboxMode", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "forcePlateSize") }))
    MakeDropdown(content, row(T.dropH), "点击框宽度比例",
        {
            { value = 0.85, text = "85%（更窄）" },
            { value = 1,    text = "100%（同血条宽，默认）" },
            { value = 1.15, text = "115%（略宽）" },
            { value = 1.3,  text = "130%（更宽）" },
        },
        Bind("nameplates.hitboxWidthScale", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "forcePlateSize") }))
    MakeDropdown(content, row(T.dropH), "点击框外扩留白",
        {
            { value = 0, text = "0 px（紧贴）" },
            { value = 2, text = "2 px（默认）" },
            { value = 4, text = "4 px" },
            { value = 6, text = "6 px" },
        },
        Bind("nameplates.hitboxPad", { apply = RefreshNameplates,
            depends = ctx.Requires("nameplates", "forcePlateSize") }))
    MakeCheckbox(content, "友方姓名板点击穿透（防误点队友）", row(T.rowH),
        Bind("nameplates.friendlyClickThrough", { apply = RefreshNameplates }))
    MakeCheckbox(content, "限制姓名板在屏幕内（上下留白边距）", row(T.rowH),
        Bind("nameplates.insideScreen", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "非当前目标牌最低不透明度",
        {
            { value = 0,   text = "客户端默认（不覆写）" },
            { value = 0.6, text = "60%（远处淡化）" },
            { value = 0.8, text = "80%" },
            { value = 1,   text = "100%（全部清晰不透明）" },
        },
        Bind("nameplates.minPlateAlpha", { apply = RefreshNameplates }))
    MakeDropdown(content, row(T.dropH), "多牌纵向间距",
        {
            { value = 0,   text = "客户端默认（不覆写）" },
            { value = 0.8, text = "紧凑 0.8" },
            { value = 1.0, text = "标准 1.0" },
            { value = 1.2, text = "宽松 1.2" },
            { value = 1.4, text = "超宽 1.4" },
        },
        Bind("nameplates.verticalSpacing", { apply = RefreshNameplates }))

    tabs:Done()
    EndPage()
    end })
