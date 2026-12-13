-- Config/Pages/Minimap.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("minimap", {
    ["悬停小地图时显示区域名"] = "小地图 区域名 地名 悬停",
    ["世界地图显示未探索区域"] = "世界地图 揭示 战争迷雾 未探索 reveal",
    ["战区时区域名染成危险色"] = "战区 危险 区域名 颜色",
    ["滚轮缩放（方形地图四角也够得到）"] = "滚轮 缩放 放大 缩小",
    ["右键小地图打开微型菜单"] = "右键 微型菜单 小菜单 快捷",
    ["完整微型菜单（含日历与原生按钮）"] = "微型菜单 完整 日历 原生",
    ["追踪（左下）"] = "追踪 按钮 左下",
    ["难度徽章（左上）"] = "难度 徽章 左上",
    ["插件收纳（右上）"] = "插件 收纳 图标 右上",
    ["寻找组队状态（右下）"] = "排队 寻找组队 组队 副本 lfg 徽章 右下",
    ["右边缘间距"] = "间距 边缘 距离",
})

SimpleConfig:AddPage({ key = "minimap", title = "小地图", build = function()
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
    local minimap = ns:GetModule("Minimap")
    local worldMap = ns:GetModule("Map")
    if minimap then
        sec, content, row = BeginPage("minimap", "小地图")

        -- Minimap:GetSettings() 就是 db.minimap，Bind 的默认读写等价；改动后走模块 Apply。
        local function RefreshMinimap()
            if minimap.Apply then minimap:Apply() end
        end

        Group(content, row, "地图交互")

        if worldMap then
            MakeCheckbox(content, "世界地图显示未探索区域", row(T.rowH),
                Bind("map.reveal", { apply = function() if worldMap.Apply then worldMap:Apply() end end }))
            Hint(content, row, "仅隐藏本地世界地图的探索遮罩，不修改角色探索状态或成就。")
        end

        MakeCheckbox(content, "悬停小地图时显示区域名", row(T.rowH),
            Bind("minimap.zoneText", { apply = RefreshMinimap }))

        MakeCheckbox(content, "战区时区域名染成危险色", row(T.rowH),
            Bind("minimap.zonePvPColor", { apply = RefreshMinimap,
                depends = ctx.Requires("minimap", "zoneText") }))

        MakeCheckbox(content, "滚轮缩放（方形地图四角也够得到）", row(T.rowH),
            Bind("minimap.scrollZoom", { apply = RefreshMinimap }))

        MakeCheckbox(content, "右键小地图打开微型菜单", row(T.rowH),
            Bind("minimap.microMenu", { apply = RefreshMinimap }))

        MakeCheckbox(content, "完整微型菜单（含日历与原生按钮）", row(T.rowH),
            Bind("minimap.microMenuSecure", { apply = RefreshMinimap,
                depends = ctx.Requires("minimap", "microMenu") }))

        Hint(content, row, "关闭完整菜单后仅保留背包、地图、设置，日历入口也会消失；无需重载。")

        -- 小地图使用统一的正方画布与矩形遮罩。
        -- 地图内三个按钮共用矩形图标布局。
        Group(content, row, "地图内的按钮")

        MakeCheckbox(content, "追踪（左下）", row(T.rowH),
            Bind("minimap.mapTracking", { apply = RefreshMinimap }))

        MakeCheckbox(content, "难度徽章（左上）", row(T.rowH),
            Bind("minimap.mapDifficulty", { apply = RefreshMinimap }))

        MakeCheckbox(content, "插件收纳（右上）", row(T.rowH),
            Bind("minimap.mapCompartment", { apply = RefreshMinimap }))

        -- 排队 / 寻找组队状态（右下，动态字符徽章）：Buttons.lua 早就在读 mapQueueStatus，
        -- 但面板一直没给它入口（TODO 2.0a 验收项就卡在这里）。
        MakeCheckbox(content, "寻找组队状态（右下）", row(T.rowH),
            Bind("minimap.mapQueueStatus", { apply = RefreshMinimap }))

        Hint(content, row, "追踪与插件收纳沿用暴雪按钮；难度为 MonetUI 自建徽章，仅在有难度信息时显示。")
        Hint(content, row, "左键标记 · 中键追踪菜单 · 右键微型菜单 · 滚轮缩放")

        -- 所有小地图按钮共用底部基线，此处只调整右边缘间距。
        MakeDropdown(content, row(T.dropH), "右边缘间距", {
            { value = 0,  text = "0（贴边）" },
            { value = 16, text = "16" },
            { value = 33, text = "33（默认）" },
            { value = 50, text = "50" },
            { value = 66, text = "66" },
        }, Bind("minimap.gap", { apply = RefreshMinimap }))

        -- 勾选隐藏暴雪集群按钮，取消勾选恢复原样。
        Group(content, row, "暴雪集群按钮（勾选＝藏起来）")

        for _, entry in ipairs(minimap:ButtonList()) do
            -- 追踪与插件收纳由地图内按钮分组管理。
            if not entry.skipKey then
                -- entry.key 是运行期 enumeration 出来的暴雪按钮键（hide* 那一族）；
                -- 路径不在 DEFAULTS 时 Bind 会一次性 warn 并让控件变成只读的空值。
                MakeCheckbox(content, entry.label, row(T.rowH),
                    Bind("minimap." .. entry.key, { apply = RefreshMinimap }))
            end
        end

        row(T.gapS)                -- 行尾留白：纯前进，不取位置
        EndPage()
    end
    end })
