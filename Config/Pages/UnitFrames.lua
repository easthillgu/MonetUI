-- Config/Pages/UnitFrames.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
SimpleConfig:SetKeywords("unitFrames", {
    ["隐藏暴雪默认的玩家/目标框架（需重载恢复）"] = "暴雪 原生 玩家框 目标框 隐藏",
    ["血量数字按百分比着色"] = "血量 百分比 颜色 数值",
    ["血条数值平滑过渡"] = "平滑 过渡 动画 血量",
    ["血条刻度线（25 / 50 / 75% 三道细线）"] = "刻度 细线 25 50 75 血条",
    ["宠物框平时透明（悬停 / 选中才显现）"] = "宠物 透明 悬停",
    ["显示暴雪团队标记（目标 / 焦点 / 目标的目标）"] = "团队标记 标记 图标 目标 焦点",
    ["大数字格式"] = "数字 格式 万 亿 缩写",
    ["显示目标框光环（战斗中延后）"] = "目标 光环 buff debuff 增益",
    ["血条风格"] = "血条 风格 反色 透明 职业色 渐变 Andromeda",
    ["血条"] = "血条 材质 填充 纹理",
    ["空槽（损失部分）"] = "空槽 损失 缺口 背景",
    ["颜色"] = "能量 怒气 法力 颜色",
    ["连击点（盗贼 / 德鲁伊）"] = "连击点 盗贼 德鲁伊 星",
    ["施法条样式"] = "施法 进度条 Andromeda 融合 生命条 三角 火花 样式",
    ["独立条高度"] = "施法 独立 高度 进度条 粗细",
    ["显示施法倒计时"] = "施法 倒计时 时间 秒数 剩余",
    ["尺寸"] = "尺寸 大框架 一般框架 框架大小 宽度 条高",
})

SimpleConfig:AddPage({ key = "unitFrames", title = "单位框架", build = function()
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
    sec, content, row = BeginPage("unitFrames", "单位框架")

    MakeCheckbox(content, "隐藏暴雪默认的玩家/目标框架（需重载恢复）", row(T.rowH),
        Bind("unitFrames.hideBlizzard", { apply = function(value)
            if value then
                local unitFrames = ns:GetModule("UnitFrames")
                if unitFrames and unitFrames.SuppressBlizzard then
                    unitFrames:SuppressBlizzard(true)
                end
            else
                ns:Print("取消隐藏需要 /reload 才能恢复暴雪框架。")
            end
        end }))

    -- 尺寸档位：宽度与条高一起换（SIZE_PRESETS），位置不动。条高牵着文字行与光环几何，建框时算死 → 重载生效。
    Group(content, row, "框架尺寸（重载生效）")
    MakeDropdown(content, row(T.dropH), "尺寸", {
        { value = "large",  text = "大框架（170 宽 / 血 6 / 能 2）" },
        { value = "normal", text = "一般框架（160 宽 / 血 4 / 能 1）" },
    }, Bind("unitFrames.frameSize", { apply = function()
        ns:Notify("框架尺寸已保存，/reload 后生效。")
    end }))
    Hint(content, row, "小框（目标的目标 / 宠物 / 焦点）跟着缩窄；只改宽度与条高，位置仍按你拖的。")

    -- 血条配色风格（对齐 Andromeda HealthColorStyle 五档 + Monet 默认）：一键覆盖下方逐组
    -- fillColor / lostColor，不改玩家存档；选回「Monet 默认」立刻恢复逐组设置。
    Group(content, row, "血条配色风格")
    local STYLE_ITEMS = {
        { value = "monet",                text = "Monet 默认（反相 + 暗织纹）" },
        { value = "opaque-dark",          text = "不透明：深色" },
        { value = "opaque-class",         text = "不透明：职业 / 阵营色" },
        { value = "opaque-gradient",      text = "不透明：血量渐变" },
        { value = "transparent-class",    text = "反色透明：损失血量职业色" },
        { value = "transparent-gradient", text = "反色透明：损失血量渐变" },
    }
    MakeDropdown(content, row(T.dropH), "风格", STYLE_ITEMS,
        Bind("unitFrames.healthStyle", { apply = function()
            -- 统一引擎：单位框（玩家 / 目标 / 焦点 / 宠物）与小队 / 团队框共用同一套算法，
            -- 改风格必须两处一起重涂，否则场上还是旧配色。
            RefreshUnitFrames()
            RefreshGroups()
        end }))
    Hint(content, row, "依次对应 Andromeda 1–5 档；「反色透明」把当前血量压成 45% 半透明暗色，损失部分按职业 / 阵营色或血量渐变着色。默认档 = 小队 / 团队框那套反相色逻辑，风格对单位框、小队 / 团队框同时生效；非默认档覆盖下方逐组配色。和 Andromeda 一致：血条颜色只由风格档 + 单位类型决定，低血量不再整条转红（目标框与队伍框因此完全同一套）。")

    -- 相关单位共用一组血条与空槽配色，预览使用模块实际上色函数。
    -- 默认一律「反相填充 + 暗织纹空槽」—— 与小队 / 团队框同一套（2026-12-27 作者口径）。
    local COLOR_GROUPS = {
        { label = "玩家 / 宠物 / 目标的目标", units = { "player", "pet", "targettarget" },
          fill = "inverse", lost = "weave" },
        { label = "目标 / 焦点", units = { "target", "focus" },
          fill = "inverse", lost = "weave" },
    }

    local FILL_ITEMS = {
        { value = "inverse",   text = "反相（主题阶梯）" },
        { value = "highlight", text = "高亮色（Monet）" },
        { value = "class",     text = "职业 / 阵营色" },
        { value = "health",    text = "生命绿" },
        { value = "dark",      text = "深色（反相）" },
    }
    local LOST_ITEMS = {
        { value = "weave",   text = "暗织纹（主题阶梯）" },
        { value = "danger",  text = "高亮红" },
        { value = "black",   text = "黑色（背景）" },
        { value = "light",   text = "浅灰（反相）" },
        { value = "theme25", text = "主题色 25%" },
    }
    local POWER_ITEMS = {
        { value = "class", text = "按职业" },
        { value = "type",  text = "按能量类型" },
        { value = "theme", text = "统一主题色" },
    }

    -- 配色预览与单位框架使用同一套颜色计算。
    local unitFrames = ns:GetModule("UnitFrames")
    local function Preview(kind, unit)
        return function(value)
            if unitFrames and type(unitFrames.PreviewColor) == "function" then
                return unitFrames:PreviewColor(kind, value, unit)
            end
        end
    end

    for _, group in ipairs(COLOR_GROUPS) do
        Group(content, row, group.label)
        local unit = group.units[1]
        -- Lua 多返回值只在最后参数位置展开，因此显式接收读写函数。
        local getFill, setFill = UnitSetting(group.units, "fillColor", group.fill)
        local getLost, setLost = UnitSetting(group.units, "lostColor", group.lost)
        MakeDropdown(content, row(T.dropH), "血条", FILL_ITEMS, getFill, setFill, Preview("fill", unit))
        MakeDropdown(content, row(T.dropH), "空槽（损失部分）", LOST_ITEMS, getLost, setLost, Preview("lost", unit))
    end

    Group(content, row, "能量条")
    MakeDropdown(content, row(T.dropH), "颜色", POWER_ITEMS,
        Bind("unitFrames.powerColor", { apply = RefreshUnitFrames }),
        function(value)
            if value == "theme" then return Color:GetResource() end
            if value == "class" then
                local classFile = UnitClassBase("player")
                if type(classFile) == "string" and not ns.Secrets.IsSecret(classFile) then
                    local cr, cg, cb = Color:ClassColor(classFile)
                    if cr then return cr, cg, cb end
                end
            end
            -- 按能量类型预览当前角色的资源色。
            local _, token = UnitPowerType("player")
            local map = { MANA = { 0.20, 0.50, 0.90 }, RAGE = { 0.85, 0.20, 0.20 },
                          ENERGY = { 0.90, 0.85, 0.25 }, FOCUS = { 0.85, 0.45, 0.15 } }
            local c = map[token or ""]
            if c then return c[1], c[2], c[3] end
            return Color:GetResource()
        end)

    -- 关闭时显示 0，否则数值为职业标记高度。
    local CLASS_ITEMS = {
        { value = 0, text = "关闭" },
        { value = 2, text = "2 px" },
        { value = 3, text = "3 px" },
        { value = 4, text = "4 px" },
        { value = 5, text = "5 px" },
    }

    MakeDropdown(content, row(T.dropH), "连击点（盗贼 / 德鲁伊）", CLASS_ITEMS,
        Bind("unitFrames.classPowerHeight", {
            get = function()
                local db = ns:DB().unitFrames
                if db.classPower == false then return 0 end
                return db.classPowerHeight
            end,
            set = function(value)
                local db = ns:DB().unitFrames
                db.classPower = value > 0
                if value > 0 then db.classPowerHeight = value end
            end,
            apply = RefreshUnitFrames,
        }))

    Group(content, row, "施法条")
    MakeDropdown(content, row(T.dropH), "施法条样式", {
        { value = "compact", text = "融合生命条（默认）" },
        { value = "bar",     text = "独立进度条" },
        { value = "spark",   text = "极简三角（旧版）" },
    }, Bind("unitFrames.castStyle", { apply = RefreshUnitFrames }))

    MakeDropdown(content, row(T.dropH), "独立条高度", {
        { value = 12, text = "12 px" },
        { value = 14, text = "14 px" },
        { value = 16, text = "16 px" },
        { value = 18, text = "18 px" },
    }, Bind("unitFrames.castHeight", { apply = RefreshUnitFrames }))

    MakeCheckbox(content, "显示施法倒计时", row(T.rowH),
        Bind("unitFrames.castShowTime", { apply = RefreshUnitFrames }))
    Hint(content, row, "融合生命条：进度半透明叠在血条上（可断蓝 / 不可断灰加盾徽），配法术图标与前沿亮线；独立条高度与倒计时只对独立进度条生效。")

    Group(content, row, "显示与行为")

    MakeCheckbox(content, "血量数字按百分比着色", row(T.rowH),
        Bind("unitFrames.textColorByPercent", { apply = RefreshUnitFrames }))

    MakeCheckbox(content, "血条数值平滑过渡", row(T.rowH),
        Bind("unitFrames.smoothBars", { apply = RefreshUnitFrames }))

    MakeCheckbox(content, "血条刻度线（25 / 50 / 75% 三道细线）", row(T.rowH),
        Bind("unitFrames.healthTicks", { apply = function()
            RefreshUnitFrames()
            RefreshGroups()
        end }))
    Hint(content, row, "只画在高度 ≥10px 的血条上：小队 / 团队框默认就有；玩家 / 目标框默认 4px 血条不画；姓名板不画。")

    MakeCheckbox(content, "宠物框平时透明（悬停 / 选中才显现）", row(T.rowH),
        Bind("unitFrames.petHover", { apply = RefreshUnitFrames }))

    MakeCheckbox(content, "显示暴雪团队标记（目标 / 焦点 / 目标的目标）", row(T.rowH),
        Bind("unitFrames.showRaidIcon", { apply = RefreshUnitFrames }))

    local NUMBER_ITEMS = {
        { value = "auto", text = "自动 (K / M / B)" },
        { value = "cn",   text = "中文 (万 / 亿)" },
    }
    MakeDropdown(content, row(T.dropH), "大数字格式", NUMBER_ITEMS,
        Bind("numberFormat", { apply = RefreshUnitFrames }))

    MakeCheckbox(content, "显示目标框光环（战斗中延后）", row(T.rowH),
        Bind("unitFrames.showTargetAuras", { apply = RefreshUnitFrames }))

        EndPage()
    end })