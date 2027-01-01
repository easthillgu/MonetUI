-- MonetUI Core.lua
-- Entry point: saved settings, module registry & lifecycle, theme plumbing.
-- Every file shares the private namespace table `ns` (the second value of `...`); the Utils files hang off it, Core adds the module registry and exposes it as the global `MonetUI`.

local ADDON_NAME, ns = ...

local LibStub = _G.LibStub
local LMC = LibStub and LibStub("LibMonetColor-1.0", true)

ns.name = ADDON_NAME
-- PLAYER_LOGIN 只派发一次，而 StartModules 被 Init:Run 切片到后续帧。模块不要直接
-- Register("PLAYER_LOGIN")（一定错过），统一走 ns:OnLogin（见 Core.lua 定义）。
ns.loginDispatched = false
-- 版本一律从 TOC 读：与 WhatsNew 同源，发版时只改 TOC / CHANGELOG / tag。
do
    local CAddOns = _G.C_AddOns
    local ok, tocVersion = false, nil
    if type(CAddOns) == "table" and type(CAddOns.GetAddOnMetadata) == "function" then
        ok, tocVersion = pcall(CAddOns.GetAddOnMetadata, ADDON_NAME, "Version")
    end
    ns.version = (ok and type(tocVersion) == "string" and tocVersion ~= "") and tocVersion or "?"
end

-- 开发版门闸：TOC 的 `## X-Dev-Build: dev` 只在仓库/本地部署为真；release.yml 在 packager
-- 之前跑 tools/strip-dev.js 改成 release 并摘掉 DevTools.lua / Report.lua（.pkgmeta 同步 ignore）。
-- 取不到元数据或字段被改坏一律按发布版处理，避免漏改的打包刷屏。
do
    local CAddOns = _G.C_AddOns
    local ok, flag = false, nil
    if type(CAddOns) == "table" and type(CAddOns.GetAddOnMetadata) == "function" then
        ok, flag = pcall(CAddOns.GetAddOnMetadata, ADDON_NAME, "X-Dev-Build")
    end
    ns.dev = (ok and flag == "dev") and true or false
end

local DEFAULTS = {
    enabled = true,
    -- 2026-12-08：配置档（profile / profiles）整套撤掉，只用一套设置。
    -- 启动前置设置（Init.lua）：一次性把暴雪编辑模式布局另存并激活，让聊天框底边
    -- 与动作条共用 ns.Layout.bottom。true = 已处理过，不再重复新建布局。
    init = {
        chatAligned = false,
        layoutSeed = 0,
        -- 首次接入确认：玩家在欢迎框里点过「应用布局」才置 true；此前不自动对齐布局。
        -- 老存档 chatAligned=true 视为已确认，不再打扰。
        confirmed = false,
    },
    -- 模块默认开关由 Utils/ModuleDefs.lua 在加载期投影进来（唯一来源）；
    -- 不要再在这里手写第二份名单，漏一项就会回到 "nil 当开" 的隐式默认。
    modules = {},
    -- 聊天（Modules/Chat/Chat.lua）：刷屏过滤（总开关 + 分类开关 + 自定义词/白名单）
    -- 与 Andromeda 对齐的聊天增强（网址链接 / 角色图标 / Tab 切频道 / Alt 邀请 / 拾取过滤）。
    chat = {
        positions = {},
        spamFilter = true,
        filterSystem = true,
        filterRepeat = true,
        filterKeywords = true,
        filterAddonSpam = true,
        filterLoot = true,
        spamWords = {},
        spamWhite = {},
        linkUrl = true,
        roleIcon = true,
        tabSwitch = true,
        altInvite = true,
    },
    -- 小地图插件收纳（Modules/Minimap/Buttons.lua）：我们往 `AddonCompartmentFrame` 里
    -- **替插件补登记**的那些名字。`AddButtonToCompartment` 会把 `showInCompartment` 写进
    -- 插件自己的存档，所以这条归属必须由我们落盘记住 —— 否则重载后玩家关掉收纳，
    -- 列表里就留下一条撤不掉的重复项。（必须在这个 DEFAULTS 里，否则下次登录被
    -- MergeDefaults 当成未知键丢掉。）
    minimapCollectAdded = {},
    -- 位置服务（Utils/Mover.lua）：全 addon 共用拖拽 / 吸附 / 锁；locked 全局锁、locks 按组覆盖，
    -- grid 是网格步长（物理像素，0 = 关），snap / snapRange 是框间吸附开关与范围。
    -- 默认锁定：否则左键拖常驻 player 框会误改布局。解锁用 `/mui unlock`，摆完 `/mui lock`。
    -- 老存档靠稀疏落盘补新默认；玩家显式改过的锁保留。
    mover = {
        locked    = true,
        locks     = {},
        grid      = 8,
        snap      = true,
        snapRange = 6,
    },
    theme = {
        useMonetColor  = true,
        -- 配色方案："monet" = 莫奈引擎/随区域；"andromeda" = 本地黑金固定预设（不进版本库）。
        palette        = "monet",
        -- 最小对比控制值：血条「填充↔背景（世界 / 空槽）」的 CR 目标，也是 /mui colors 的判定线。
        -- 默认 1.4，越低越接近引擎原色；文字(4.5) / 边框(3.0) 另有固定可读线，不跟这条滑。
        minContrast    = 1.4,
        -- Which engine slot borders are drawn from (see Color:GetBorderKey); one dropdown re-tints every border in the addon.
        borderKey      = "edge",
        -- Who owns the UI scale: "auto" pins it to the resolution (Utils/Media.lua scalePresets, so
        -- 1 UI unit is a whole number of physical pixels), "game" leaves it to the client's own setting.
        -- 2027-01-01 按当前游戏数据：Config.wtf uiScale=0.63 / useUiScale=1 → 新档默认交给游戏（game）。
        uiScaleMode    = "game",
    },
    -- Big-number formatting for health text: "cn" = 万/亿, "auto" = K/M/B（默认，zhCN 也是）;
    -- 可在 单位框架 → 大数字格式 切回 "cn"。
    numberFormat = "auto",
    -- Categorized bags & bank (Modules/Bags/Bags.lua): every slot is scanned once and claimed by the first matching category (垃圾 / 装备 / 消耗品 / 材料 / 任务 / 收藏 / 其他); each category gets its own framed, movable window tiled from `anchor`.  Reads only this client's C_Container / C_Bank APIs.
    bags = {
        iconSize       = 44,   -- Andromeda Bag.SlotSize
        gap            = 3,    -- Andromeda Bag.Spacing
        columns        = 10,
        showReagentBag = true,
        showBank       = true,
        -- 「剩余空间」标题行右侧显示货币（复用 InfoBar 的自定义监控清单）。
        -- `/mui bags currency on|off` 可关；关掉只收文字，不动布局。
        currencyTitle  = true,
        -- 标题行用「图标 + 短数量」；icons off 切回纯文字排版，名称与完整数量在悬停提示里。
        currencyIcons  = true,
        -- 银行：接管暴雪银行框（alpha 0 + 关鼠标），只留我们的窗。买栏位 / 换银行包需
        -- `/mui bags bank off`（`C_Bank.PurchaseBankTab` 是受限 API，我们不做）。
        -- ⚠ 关掉时必须写显式 false，写 nil 会被默认值顶回来。
        hideBlizzardBank = true,
        anchor         = { frame = "MonetUIQuestTracker", side = "right", x = -18, y = -28 },
        positions      = {},   -- per-category window spots the user dragged to
    },
    -- Cooldown countdown text (Modules/Cooldown): the renderer scales the unit itself (60s -> minutes, 1h -> hours, 24h -> days, via Math:DurationText) and treats the last alertSeconds as "tight".  false for scale hands the numbers back to Blizzard; false for alert keeps one colour and one size.
    cooldown = {
        scale        = true,
        alert        = true,
        alertSeconds = 5,
        tenthsTH     = 10,   -- below 10s show one decimal (Andromeda's TenthTH)
        mmssTH       = 60,   -- at/above 60s show mm:ss       (Andromeda's MmssTH)
    },
    -- 暴雪原生 HUD 的**现状基线**（2026-12-12 从本机实时读出；uiScale 于 2027-01-01 复查 Config.wtf 为 0.63）：
    -- 冷却管理器四个视图 + 伤害统计框的位置与样式设置。这是"初始化用的默认值"，**init 只读不写**——
    -- 不给暴雪 Edit Mode 抢方向盘（它们的坐标存在角色级 cooldownmanager.txt / 设置表里，玩家随时会改）。
    -- 消费方式：`/mui blizzard align` 按 `dx / dy`（相对玩家框左下角的偏移）把它们摆一次，见 Core 里
    -- AlignBlizzardHUD；皮肤 / 锚点代码要跟暴雪现成布局对齐时也读这里，别再各自写死一份猜测值。
    -- 数值语义：anchor / x / y / width / height 是 2026-12-12 的绝对基线（相对 UIParent）；
    -- dx / dy 由该基线换算成"相对玩家框左下角"的偏移，宽度与高度都是 UI 单位（像素 = ×0.63）。
    blizzardLayout = {
        uiScale = 0.63,
        cooldownViewer = {
            -- 全局名：EssentialCooldownViewer / UtilityCooldownViewer / BuffIconCooldownViewer / BuffBarCooldownViewer
            essential = { global = "EssentialCooldownViewer", anchor = "CENTER", x = -29,  y = -220, width = 98,  height = 50, dx = 7,     dy = -59.58 },
            utility   = { global = "UtilityCooldownViewer",   anchor = "BOTTOM", x = -135, y = 402,  width = 56,  height = 30, dx = -78,   dy = -12.58 },
            buffIcon  = { global = "BuffIconCooldownViewer",  anchor = "TOP",    x = -17,  y = -702, width = 122, height = 40, dx = 7,     dy = 43.42  },
            buffBar   = { global = "BuffBarCooldownViewer",   anchor = "CENTER", x = 232,  y = -200, width = 220, height = 63, dx = 207,   dy = -46.08 },
        },
        damageMeter = {
            -- 本体 `DamageMeter`（shown=false，由会话窗显示）；会话窗 DamageMeterSessionWindow1 与本体全对齐。
            global = "DamageMeter",
            anchor = "BOTTOM", x = -862, y = 342, width = 219, height = 120, dx = -886.5, dy = -72.58,
            barHeight = 16, barSpacing = 2,
            backgroundAlpha = 0.5, windowAlpha = 1,     -- transparency 50 / 100
            textScale = 1, textSize = 100,
            numberDisplayType = 1, style = 1,
            padding = { left = -2, right = 2, top = 2, bottom = -2 },
            showBarIcons = true, useClassColor = true,
            windowCount = 1, maxWindows = 3,
            minimized = true, sessionType = 0, damageMeterType = 1,
        },
    },
    -- Unit frames in a slim-bar layout (see docs/mockup). 尺寸走"档位"而不是每个单位写死数字：
    --   frameSize = "large"  → 大框架：主框 170 宽 / 血 6 / 能 2，小框（目标的目标 / 宠物 / 焦点）66 宽
    --   frameSize = "normal" → 一般框架：160 / 4 / 1，小框 60（原来的 Andromeda 数值）
    -- 档位只决定宽度与条高；位置仍是玩家拖出来的（point / relativeTo / x / y）。
    -- **改档位要 /reload**：条高变化牵动文字行与光环几何，建框时一次算死（见 UnitFrames 的 SIZE_PRESETS）。
    -- fillColor/lostColor/powerColor 决定条色（inverse = edge 反相 + lost = 暗织纹；class = 职业色;
    -- black = 缺失段当背景; type = 按 UnitPowerType）; smoothBars 客户端平滑，值被隐藏时仍生效。
    -- classPower 在 player 框下画连击点；threatGlow / hoverGlow 经 Widget:SetBorderState 染色。
    unitFrames = {
        hideBlizzard = true,
        frameSize    = "normal",
        -- 1px Monet border (Andromeda also keeps a ~1px gap between health and power bars, its C.MULT).
        border = 1,
        threatGlow = true,
        hoverGlow  = true,
        textColorByPercent = true,
        smoothBars = true,
        -- 血条刻度线（B1，DESIGN-LANGUAGE.md §10.1）：25/50/75 三道 1px hairline（edge 低 alpha）。
        -- 只画在条高 ≥10px 的血条上 —— 单位框 6px（大框架）仍不画，小队 18 / 团队 24 / 首领 16 画；
        -- 姓名板不接（4px 条，Nameplates 不调 Widget:BarTicks）。开关同时管单位 / 小队 / 团队 / 首领框。
        -- 2027-01-01 按当前存档：默认关。
        healthTicks = false,
        -- 血条配色风格（参考 Andromeda HealthColorStyle）：monet = 沿用下方逐组 fillColor / lostColor；
        -- opaque-dark / opaque-class / opaque-gradient = 不透明三档；
        -- transparent-class / transparent-gradient = 反色透明两档（当前血量半透明暗色，损失部分职业色 / 血量渐变）。
        -- 风格是覆盖计算、不改写逐组存档，切回 monet 立即恢复原有配色。
        healthStyle = "monet",
        powerColor = "class",
        classPower       = true,
        classPowerHeight = 3,
        classPowerGap    = 3,
        -- 玩家 / 目标施法条（Modules/UnitFrames/CastBar.lua）：默认 Andromeda compact 融合生命条，
        -- "bar" = 独立进度条，"spark" = 旧 6×3 极简三角；本地 Core 为 skip-worktree，提交批次须带上本段。
        castStyle    = "compact",
        castHeight   = 14,
        castShowTime = true,
        -- petHover：宠物单位框只在"鼠标悬停"或"宠物被选中（当前目标/焦点）"时 alpha 1，
        -- 其余时间 alpha 0（帧仍是显示状态，靠 visibility 驱动决定有没有宠物，见 UnitFrames）。
        petHover = true,
        -- 目标 / 焦点 / 目标的目标上显示暴雪团队标记。索引直接交给 Texture:SetSpriteSheetCell
        -- （客户端允许机密值传入），不在 Lua 里比较，因此战斗中照样画得出来。
        showRaidIcon = true,
        -- Target auras: reparent Blizzard's own TargetFrame aura list onto our target frame (Andromeda's layout, growing up) and anchor it above.  Only the position is borrowed, never the data -- C_UnitAuras is hidden mid-fight, so this is the same ForeverUI trick the Nameplates module uses.
        showTargetAuras = true,
        targetAuraGap   = 22,
        player = { fillColor = "inverse", lostColor = "weave",
                   point = "CENTER", relativeTo = "UIParent", relativePoint = "CENTER", x = 0,    y = -180 },
        -- 2026-12-27 曾把目标 / 焦点统一成反相；2027-01-01 按当前存档读回：目标 / 焦点 = class（职业 / 阵营色），
        -- 其余单位仍走反相填充 + 暗织纹空槽。颜色规则整体对齐 Andromeda：血条颜色只由「风格档 + 单位类型」决定，低血量不转红。
        target = { fillColor = "class", lostColor = "weave",
                   point = "LEFT",   relativeTo = "player",   relativePoint = "RIGHT",  x = 40,   y = 40 },
        targettarget = { fillColor = "inverse", lostColor = "weave",
                   point = "LEFT",   relativeTo = "target",   relativePoint = "RIGHT",  x = 6,    y = 0 },
        pet    = { fillColor = "inverse", lostColor = "weave",
                   point = "RIGHT",  relativeTo = "player",   relativePoint = "LEFT",   x = -6,   y = 0 },
        focus  = { fillColor = "class", lostColor = "weave",
                   point = "RIGHT",  relativeTo = "player",   relativePoint = "LEFT",   x = -100, y = -40 },
    },
    -- 小队 / 团队框架（Modules/UnitFrames/Groups.lua）：暴雪安全头 + Monet 皮肤，位置交给 Utils/Mover.lua。
    -- party 是"自己 + 小队 1..4"一列；raid 是 8 组 × 5 人，每组一个头、并排成一排（空组留空位）。
    -- hideBlizzard 只在我们真的把头建出来之后才生效：模板缺失时暴雪的框一定留着，不能让人没框可用。
    groupFrames = {
        hideBlizzard = true,
        showIncomingHeals = true,
        showAbsorbs = true,
        -- 位置：只有团队框贴小地图面板左侧，组自右向左、每人向下（DOWN_LEFT）；小队框保持
        -- 屏幕原位。锚 `MonetUIMinimapPanel` 而不是 256×256 画布（后者上下各 33 透明带会顶高）。
        -- 面板未建 / 小地图关掉时落回 fallback；面板左缘 ≈ 430 UI，8 组 × (48+6) = 426 正好放下
        -- （右侧版在 0.5333 缩放下顶出屏幕）。玩家拖过的位置优先；`/mui groupframes minimap` 贴回。
        party = {
            enabled = true,
            width = 110, health = 18, power = 4, spacing = 2,
            showPlayer = true,
            healthText = "percent",
            -- 光环 / 确认 / 标记（Modules/UnitFrames/Groups.lua 的 StyleDebuffs / StyleReadyCheck / StyleRaidMark）：
            -- debuff 一排贴在血条右下、往左排；就绪检查居中用暴雪团队版小号 atlas。
            showDebuffs = true, debuffSize = 12, debuffCount = 3,
            showReadyCheck = true,
            -- 队伍/团队按钮上的单位提示：always / outOfCombat / never（EUI 的三档口径，
            -- 只管我们自己的按钮，不动全局 Tooltip 模块）。战斗里提示遮住队伍格是鼠标错乱的常见来源。
            tooltipMode = "outOfCombat",
            point = "CENTER", relativeTo = "UIParent", relativePoint = "CENTER", x = -330, y = 40,
        },
        raid = {
            enabled = true,
            -- 2027-01-01 按当前存档：宽 60、血量文字百分比。
            width = 60, health = 24, power = 3, spacing = 2, groupGap = 6,
            healthText = "percent",
            -- 窄宽（如 48）只放一颗 10px 图标：两颗就会和"3 个字的名字"在右下那一带抢像素（名字居左、图标贴右下）
            showDebuffs = true, debuffSize = 10, debuffCount = 1,
            showReadyCheck = true,
            tooltipMode = "outOfCombat",
            point = "RIGHT", relativeTo = "MonetUIMinimapPanel", relativePoint = "LEFT", x = -14, y = 0,
            fallback = { point = "CENTER", relativePoint = "CENTER", x = -300, y = 0 },
        },
    },
    -- Blizzard's bottom chrome is re-parented off screen, not destroyed, so the buttons keep working for keybinds.
    -- ownBars: MonetUI draws its own 1..8 bars on LibActionButton-1.0 (Modules/ActionBars) and parks Blizzard's bars; with it off only hideBlizzard can still hide them.  First-run layout lives in BAR_DEFS, positions holds a per-bar override.
    actionBars = {
        ownBars      = true,
        hideBlizzard = true,
        hideBagBar   = true,
        barCount     = 3,
        -- 2027-01-01 按当前存档：按钮 32（Andromeda 默认 34）；显示数量 / 宏名关。
        buttonSize   = 32,
        spacing      = 3,    -- Andromeda Bar1-3 ButtonMargin
        showHotkey   = true,
        showCount    = false,
        showMacro    = false,
        -- petHover / stanceHover：收养来的两条（宠物动作条、姿态条）平时半透明 alpha 0.3，
        -- 鼠标移上去变 1（帧仍是"显示"状态，所以鼠标进得来，也不会和状态驱动的显隐打架）。
        -- 见 Modules/ActionBars 的 SetupHoverOnly。
        petHover     = true,
        stanceHover  = true,
        positions    = {},
    },
    -- Nameplates (姓名板, Modules/Nameplates) sit on Blizzard's own plate bases: the base owns targeting/clicks, the module draws a Monet slim bar on it and hides Blizzard's UnitFrame child.  Which units get a plate at all is a CVar, so the show* switches are pushed into nameplateShowFriends/Enemies/... on Apply and put back when the module is off; hideCritters/hideDead filter on top of that.
    -- width/height are the health box, nameSize the name/level row, castHeight the cast bar; forcePlateSize matches Blizzard's clickable hitbox to the drawn box so a click lands on the plate you actually see.
    nameplates = {
        showFriendly = false,   -- friendly players (Blizzard default: off)
        showEnemy    = true,    -- hostile players and npcs
        showNPC      = false,   -- friendly npcs (guard / quest givers)
        showMinor    = true,    -- "minus" mobs (the client's enemy-minus CVar)
        showTotems   = true,
        showSelf     = false,
        hideCritters = true,
        hideDead     = true,    -- 默认过滤死亡单位，可视距离 41 码（2027-01-01 读取角色 config-cache: nameplateMaxDistance=41）
        viewDistance = 41,      -- nameplateMaxDistance

        width        = 120,
        height       = 12,
        -- 10：暴雪自己的名牌名是 9.6；10 是 SnapSize 的紧凑档，比 12 再收一档。
        nameSize     = 10,
        showName     = true,
        showLevel    = true,
        showPercent  = true,
        -- 姓名板右侧显示暴雪团队标记（机密索引直接交给 SetSpriteSheetCell，战斗中不失效）。
        showRaidIcon = true,
        nameLength   = 16,

        showCast     = true,
        castHeight   = 11,

        -- 姓名板减益光环行：引擎 AuraContainer 绑 nameplateN，我们只出容器 + 按钮样式，
        -- 图标/时长由引擎端到端绘制。不占独立版面键，走 Setting() 的 DEFAULTS 兜底。
        showAuras    = true,

        -- 吸收盾覆盖层：与单位框同源机制，机密值只交给引擎写条。
        showAbsorbs     = true,
        showThreat      = true,
        -- 坦克模式：仇恨色反转成"你稳拉住=绿 / 正在被抢=黄 / 没拉住=红"。
        -- 只在有真实仇恨数据时上色（脱战 nil 不当作"没拉住"）；2027-01-01 按当前存档：默认开。
        tankMode        = true,
        highlightTarget = true,
        classColor      = true,
        smooth          = true,
        forcePlateSize  = true,
        -- 点击范围（EUI 同源：SetNamePlateSize 外框 + SetNamePlateHitTestInsets 非负内缩对齐血条）：
        -- hitboxMode: "bar" 仅血条 / "name" 血条+名字 / "full" 血条+名字+施法条；widthScale 按血条宽比例外扩/收窄。
        hitboxMode           = "name",
        hitboxWidthScale     = 1,
        hitboxPad            = 2,
        friendlyClickThrough = false,
        -- 显示区域 / 多牌间距 / 远处最低不透明度：仅非 secure CVar 写入，关闭或卸载模块时还原。
        -- verticalSpacing / minPlateAlpha 为 0 表示「客户端默认」，不覆写该 CVar。
        insideScreen         = true,
        verticalSpacing      = 0,
        minPlateAlpha        = 0,
        barOffsetY           = 0,
        stackingFit          = true,
        -- 颜色与可读性：名字默认职业/阵营反应色（不再跟着血条变绿黄红盖掉职业色）；
        -- 目标缩放走几何宽高（不用 SetScale，避免像素字体发虚与点击框错位）。
        nameColorMode        = "reaction",
        percentPosition      = "outside",
        showThreatText       = false,
        showTargetIndicator  = true,
        targetScale          = 1.1,
        friendlyNameOnly     = true,
    },
    -- Blizzard panel beautification (Modules/Skins): each window is a switch under `panels`.  `font` is an optional global override: "off" (Blizzard faces) or "pixel" (dual-track per Media's funnel: Nowar + AA above 14px, PingFangPixel hard-edged at or below).
    skins = {
        font   = "pixel",
        panels = {},
        -- 聊天页签悬停才显示；关掉回到常显。输入框嵌入框内顶部不受此开关影响。
        hoverChatTabs = true,
        -- 聊天输入框位置：`top` 骑聊天框顶沿，`bottom` 回原生框底。仅对 show / fade 有效。
        chatEditBoxPos = "top",
        -- 输入框平时状态：
        --   "hide" = 完全折叠，仅聚焦（Enter/点击）才出现；
        --   "fade" = 平时渐隐到 0.25（失焦 3 秒后开始、0.35 秒淡出），聚焦回 1.0；
        --   "show" = 常显，不淡不藏。
        -- 三档由「输入框平时状态」下拉切换，PollWatch 下一拍即生效，不必 /reload。
        chatEditBoxMode = "fade",
        -- 已废弃：仅作老 DB 兼容占位，新代码一律读 `chatEditBoxMode`。
        chatEditBoxAutoHide = true,
        -- 聊天页签三态色 + 独立淡入时长（hex，不含 #）：未选中 / 选中 / 未读闪烁；SimpleConfig 可改。
        tabColorNormal   = "9a9a9a",
        tabColorSelected = "ffffff",
        tabColorFlash    = "ff6b6b",
        -- 页签悬停淡入淡出时长（秒）；0.18 贴近 Chattynator，支持 0.1/0.3/0.5。
        tabFade         = 0.18,
    },
    -- 小地图：方形地图 + 主题面板 + 顶部区域名条；暴雪集群按钮逐项接管。
    -- hide* 是「把暴雪那个按钮藏起来」，默认全藏；false 就把暴雪原样放回来，模块自己负责显示与还原。
    minimap = {
        zoneText     = true,   -- 自建区域名（悬停小地图时显示在地图内部中间靠上）
        zonePvPColor = true,   -- 战区 / 冲突区域时区域名染成危险色
        scrollZoom   = true,   -- 方形地图上滚轮缩放（四角也够得到）
        border       = 1,      -- 面板边框粗细（固定 1 物理像素，旧存档里的值不再生效）
        gap          = 33,     -- 面板**右边缘**离屏幕右边的距离（底边由 Utils/Layout.lua 统一对齐第一动作条）
        zoom         = -1,     -- 记住的缩放级别（-1 = 没记过，第一次滚轮后才有值）
        -- 地图形状只有一套：256×256 画布 + 遮罩裁掉上下各 33，露出 256×190 可见带；画面不重绘，
        -- 不拉伸。老存档的 shape 键由 schema 5 清掉（见 Migrate）。
        -- 地图内的四个独立按钮（前三颗是 3:4 徽章贴图，第四颗是动态字符徽章）
        mapTracking    = true, -- 追踪（左下）
        mapDifficulty  = true, -- 难度（左上）
        mapCompartment = true, -- 插件收纳（右上）
        mapQueueStatus = true, -- 排队/寻找组队状态（右下）；与 LFG 窗肖像位共用 Skin:GlyphBadge
        microMenu      = true, -- 右键小地图弹出微型游戏菜单
        microMenuSecure = true, -- 全量安全载体（14 行：4 个自有动作 + 10 行代点原生微按钮）；
                                 -- 传承（IsEnabled=false）与游戏菜单（不吃脚本化点击）不建行；关掉回 4 行纯 C_* 菜单。
        hideZoneText    = true,
        hideCoords      = true,
        hideClock       = true,
        hideMail        = true,
        hideTracking    = true,
        hideZoom        = true,
        hideDifficulty  = true,
        hideCrafting    = true,
        hideLanding     = true,
        hideCompartment = true,
        hidePromo       = true,
        hideCompass     = true,
        hideBorderTop   = true,
        hideMicroMenu   = true,
    },
    -- 世界地图增强 (Modules/Map)：percent = 窗口缩放百分比（50–150，步进 5，100 = 原生），
    -- questBlob = 任务目标区域描边 / 填充强化（不改色 —— 客户端没有颜色 API，见 Map.lua 头注），
    -- hover = 鼠标所指区域的名字 / 等级范围 / 探索状态提示条。
    map = {
        percent   = 100,
        questBlob = true,
        hover     = true,
        reveal    = true,   -- 2027-01-01 按当前存档：默认揭示未探索区域
    },
    -- Info bar (信息栏, Modules/InfoBar): 屏幕边缘一条全宽数据带。anchorTop 贴顶（避开底部动作条），
    -- height 带高（14 容 12px 字），mouseover 悬停才显（系统块 position="CENTER" + always=true 常亮），
    -- combatPulse 战斗呼吸红 / 有待处理邀请黄，xp 在底细线画经验条（悬停 ▲ 读数），满级交给关注声望。
    infobar = {
        anchorTop   = true,
        height      = 14,
        mouseover   = true,
        combatPulse = true,
        xp          = true,
        xpFaction   = true,
        -- 货币块：backpack=沿用背包显示标记 / custom=自勾 currencyID / all=货币页全部已发现；
        -- currencyMax 最多显示几项（多出折 "+N"，提示框列全），currencyShowZero 管 0 值占不占格。
        -- 金币是 Snapshot 基线条目（GetMoney，伪 ID 0），三种模式都带；其余默认不追踪。
        currencyMode     = "backpack",
        currencyWatch    = {},
        currencyMax      = 3,
        currencyShowZero = false,
        blocks = {
            gold       = true,
            durability = true,
            currency   = true,
            system     = true,
            spec       = true,
            friends    = true,
            guild      = true,   -- 在线/总数（没公会时自动整块留空）
            quest      = true,
            stats      = true,
            -- 小工具三块（Utility.lua）：炉石冷却 / 专业等级 / 副本锁定剩余（2027-01-01 按当前存档：默认都开；
            -- 本客户端副本锁只有"当前实例的锁定剩余"一个数，没有副本列表）。
            hearth     = true,
            prof       = true,
            lockout    = true,
        },
    },
    -- 鼠标提示 (Modules/Tooltip)：位置是全局行为，和美化分开开关。三种摆法：
    --   cursor  = 所有提示框（物品 / 技能 / 角色 / 光环……）跟着鼠标走（默认，跟手且贴边自动翻）；
    --   minimap = 提示框右下角对齐小地图面板右上角（贴在地图上沿、右边缘齐平）；
    --   off     = 退回暴雪的默认容器（编辑模式下可移动）。
    tooltip = {
        anchor   = "cursor",  -- 位置：cursor=跟随鼠标 / minimap=贴小地图右上角 / fixed=自由固定（可拖）/ off=暴雪默认
        enrich   = true,      -- 单位提示追加「目标: 谁」一行
        idsByAlt = true,      -- 按住 Alt 显示 ID（NPC / 物品 / 法术）
        neutralText = true,   -- 正文归一：通用说明文字（白 / 灰 / 纯黄）染成主题 neutral，品质与职业色不碰
        -- 战斗中禁用全部提示（旧键，保留兼容）：新档位见 showMode。
        hideInCombat = true,
        -- 显示档位（参考 EUI）：always 全开 / outOfCombat 战斗中隐藏 / outOfBossCombat 首领战中隐藏 / never 全隐藏。
        -- 抑制走「隐藏父框 park」（SetParent 到常隐 host）而不是 Hide / alpha：幂等、不怕 FadeOut 顶回、
        -- 战斗中暴雪重建不读 secret。老存档没有 showMode 时按 hideInCombat 迁移。
        -- 2027-01-01 按当前存档：默认 outOfBossCombat（仅首领战隐藏）。
        showMode     = "outOfBossCombat",
        -- 偷看修饰键：按住时临时解除 always 之外的抑制（shift / ctrl / alt / none）。
        peekModifier = "none",
        -- 光标方位：classic = 本仓现行（右下 + 边缘翻边）；其余 9 档对齐 EUI 的 POINT_FOR_POS。
        cursorPosition = "classic",
        cursorOffsetX  = 0,   -- 物理像素，沿所选方位的横向偏移
        cursorOffsetY  = 0,
        -- 补全描述（UberTooltips）：1.60 用 C_CVar.SetCVar 探测，客户端没有就只记诊断不强写。
        uberTooltips = true,
    },
    -- 光标拖尾 / 速度星芒 (Modules/Cursor)：纯装饰，拖尾跟主题边框色，星芒用高光色。
    cursor = {
        trail = true,
        glow  = true,
    },
    -- 通知横幅 (Modules/Tools/Toast.lua)：只做本项目真的缺的几件事 —— 新邮件（小地图邮件图标被藏掉了）、
    -- 背包满、主色变色。duration = 每条停留秒数。
    toast = {
        mail    = true,
        bagFull = true,
        duration = 5,         -- 每条停留秒数（2027-01-01 按当前存档：5）
        combatAlert = true,   -- 进入 / 离开战斗提醒（原 CombatText 的 alert）
        themeColor  = true,   -- 主色真的变了就弹一条（新色值 + 区域 / 原因）
    },
    -- 装备耐久警告 (Modules/Durability)：跌破 threshold 时弹一条通知，修好/换装后才再次提醒。
    durability = {
        warn      = true,
        threshold = 30,
    },
    -- 动效类别门 (Modules/Tools/Motion.lua)：关掉时零对象（A6）。
    --   pulse = 边框 / 血条底的呼吸与战斗闪光（写 LibMonetColor-Anim 的 style，ticker 自己停）
    --   fade  = 通知横幅的淡入淡出（关掉时调用点直接落到终态）
    motion = {
        pulse = true,
        fade  = true,
    },
    -- 团队技能图标 (Modules/Tools/RaidIcons.lua)：spells = nil 表示用内置候选表；改过后就存整张表。
    raidIcons = {
        spells = false,       -- 占位：nil/false 都用内置候选（StripDefaults 只清 nil 的键）
    },
}
-- 投影模块默认开关：Utils/ModuleDefs.lua 先于本文件加载，是 key/label/group/default 的唯一来源。
-- 只写默认值，不在这里二次推导分组或中文名（那是配置面板的事）。
for _, def in ipairs(ns.MODULES or {}) do
    DEFAULTS.modules[def.key] = def.default
end
ns.DEFAULTS = DEFAULTS

local modules = {}
local moduleOrder = {}
local started = false

local function MergeDefaults(dst, src)
    for key, value in pairs(src) do
        if type(value) == "table" then
            if type(dst[key]) ~= "table" then dst[key] = {} end
            MergeDefaults(dst[key], value)
        elseif dst[key] == nil then
            dst[key] = value
        end
    end
    return dst
end

--- 稀疏落盘：落盘前把等于 DEFAULTS 默认值的键就地删掉，只留玩家改过的 + 位置/账本/schema。
--- 只在 PLAYER_LOGOUT 跑一次；运行期 ns:DB() 仍是 MergeDefaults 补满的全量，读取点不用改。
--- 空表默认（bags.positions / mover.locks）下钻剥不到键，玩家写进去的内容自然保留。
local function StripDefaults(dst, src)
    if type(dst) ~= "table" then return end
    for key, defVal in pairs(src) do
        if type(defVal) == "table" then
            if type(dst[key]) == "table" then
                StripDefaults(dst[key], defVal)
                if next(dst[key]) == nil then dst[key] = nil end
            end
        else
            if dst[key] == defVal then dst[key] = nil end
        end
    end
end

--- Database schema.  Bumping this re-applies the settings that changed their meaning in the shipped defaults (see Migrate).
local SCHEMA = 11

--- One-off adjustments to a database written by an older MonetUI: MergeDefaults only fills in *missing* keys, so a value whose number changed has to be pushed explicitly.  Stored positions are the player's and are never touched here.
--- One entry per schema version, keyed by the version it migrates *to*; the loop below runs exactly the entries newer than the stored schema, in version order.  Adding a setting whose meaning changed = append MIGRATIONS[SCHEMA + 1] and bump SCHEMA -- never a new if-block inside a previous entry.
local MIGRATIONS = {}

-- v2: health bars halved to Andromeda's real thickness, plus the fillColor / lostColor colour rules.
MIGRATIONS[2] = function(db)
    for unit, defaults in pairs(DEFAULTS.unitFrames) do
        if type(defaults) == "table" then
            local stored = db.unitFrames[unit]
            if type(stored) == "table" then
                stored.health    = defaults.health
                stored.power     = defaults.power
                stored.fillColor = defaults.fillColor
                stored.lostColor = defaults.lostColor
            end
        end
    end
end

-- v3: 血条改回 Andromeda 配置尺寸（health 4, power 1）—— 织纹底需要厚度；只推尺寸，不动玩家拖的位置。
MIGRATIONS[3] = function(db)
    for unit, defaults in pairs(DEFAULTS.unitFrames) do
        if type(defaults) == "table" then
            local stored = db.unitFrames[unit]
            if type(stored) == "table" then
                stored.health = defaults.health
                stored.power  = defaults.power
            end
        end
    end
end

-- v4/v5: 地图形状只剩一套（非正方形 SetSize 会被拉伸），"shape" 作废并从老存档删掉。
MIGRATIONS[5] = function(db)
    if type(db.minimap) == "table" then
        db.minimap.shape = nil
    end
end

-- v6: 战斗数字默认回暴雪（机密值拿不到明文），三类自有从"开"强制翻成"关"；
--     "combat"（压暴雪进出战斗小字）键由 alert 接管，作废删除。
MIGRATIONS[6] = function(db)
    if type(db.combatText) == "table" then
        db.combatText.damage = false
        db.combatText.heal   = false
        db.combatText.avoid  = false
        db.combatText.combat = nil
    end
end

-- v7: 撤销"战斗数字显示区域偏移"：该功能写 CombatText.textLocations，而暴雪在机密比较里
--     读 textLocations.startY（CombatText.lua:364），会污染机密值 —— 键删掉。
MIGRATIONS[7] = function(db)
    if type(db.combatText) == "table" then
        db.combatText.area = nil
    end
end

-- v8: 姓名板名字 12 → 10（暴雪自己的名牌名 9.6）；只降仍是旧默认 12 的库，玩家改过的不动。
MIGRATIONS[8] = function(db)
    if type(db.nameplates) == "table" and db.nameplates.nameSize == 12 then
        db.nameplates.nameSize = 10
    end
end

-- v9: player / targettarget 的「反相血条 + 暗织纹空槽」从代码硬顶改成可选样式
-- （fillColor = "inverse"、lostColor = "weave"）；仍写着旧默认值的档改新样式，玩家真选过的不动。
MIGRATIONS[9] = function(db)
    local legacy = {
        player       = { fillColor = "highlight", lostColor = "black" },
        pet          = { fillColor = "highlight", lostColor = "black" },
        targettarget = { fillColor = "class",     lostColor = "danger" },
    }
    for unit, old in pairs(legacy) do
        local stored = type(db.unitFrames) == "table" and db.unitFrames[unit]
        if type(stored) == "table" then
            if stored.fillColor == old.fillColor then stored.fillColor = "inverse" end
            if stored.lostColor == old.lostColor then stored.lostColor = "weave" end
        end
    end
end

-- v10: 单位框尺寸改成档位（unitFrames.frameSize："large" / "normal"），每单位不再存 width/health/power。
-- 老库里这三个键被 MergeDefaults 补成了旧默认值（v2/v3 还显式推过 health/power），留着就会永远压住档位
-- → 全部剥掉，让 SIZE_PRESETS 说话；玩家真在别处改过宽度的极少数档也一并归位（页面上没有这三个数的入口）。
MIGRATIONS[10] = function(db)
    if type(db.unitFrames) ~= "table" then return end
    for _, unit in ipairs({ "player", "target", "targettarget", "pet", "focus" }) do
        local stored = db.unitFrames[unit]
        if type(stored) == "table" then
            stored.width  = nil
            stored.health = nil
            stored.power  = nil
        end
    end
    if db.unitFrames.frameSize == nil then db.unitFrames.frameSize = "large" end
end

-- v11: 动作条按钮与背包格对齐 Andromeda 默认（动作条 28→34、缝 2→3；背包 34→44、缝 4→3）。
-- 只推仍是旧默认的库；动作条那档额外把 32 一起归位（旧尺寸偏小时最常被手调的一档）。
MIGRATIONS[11] = function(db)
    if type(db.actionBars) == "table" then
        local size = db.actionBars.buttonSize
        if size == 28 or size == 32 then db.actionBars.buttonSize = 34 end
        if db.actionBars.spacing == 2 then db.actionBars.spacing = 3 end
    end
    if type(db.bags) == "table" then
        if db.bags.iconSize == 34 then db.bags.iconSize = 44 end
        if db.bags.gap == 4 then db.bags.gap = 3 end
    end
end

--- 下次登录从原版本重试，而不是带着半迁移的库继续跑。
--- 全新库（schema 为 nil）直接写 SCHEMA：MergeDefaults 已填满当前默认，逐版本步骤对它全是 no-op。
function ns:Migrate(db, from, to)
    db = db or self:DB()
    from = from or db.schema
    to = to or SCHEMA

    if from == nil then
        db.schema = to
        return true
    end
    if from >= to then return true end

    for v = from + 1, to do
        local step = MIGRATIONS[v]
        if step then
            local ok, err = pcall(step, db)
            if not ok then
                self:Print("数据库迁移 v" .. tostring(v) .. " 失败：" .. tostring(err))
                return false
            end
        end
    end

    db.schema = to
    return true
end

local function Migrate(db)
    return ns:Migrate(db)
end

local function LoadDatabase()
    local db = ns:DB()
    MergeDefaults(db, DEFAULTS)
    Migrate(db)
    if ns.Init and type(ns.Init.Prepare) == "function" then
        ns.Init:Prepare()
    end
    return db
end

function ns:Print(message)
    print("|cff88aaff[MonetUI]|r " .. tostring(message))
end

--- 玩家**必须看见**的一句（配置面板的写入结果靠它）。
--- 本客户端 `print` 只落工坊日志、不进聊天框（2026-12-09 · 1.60.1 / 71346 实测：同一拍
--- `print(...)` 之后用 `ChatFrame1:GetMessageInfo` 读不到，`DEFAULT_CHAT_FRAME:AddMessage` 读得到），
--- 所以玩家可见的反馈走聊天框，同时留一份到日志。`/mui` 命令的输出仍走 `ns:Print`。
function ns:Notify(message)
    local line = "|cff88aaff[MonetUI]|r " .. tostring(message)
    local cf = _G.DEFAULT_CHAT_FRAME or _G.ChatFrame1
    if cf and type(cf.AddMessage) == "function" then
        pcall(cf.AddMessage, cf, line)
    else
        print(line)
    end
end

--- 开发期自检提示：发布版静默（账本 / 返回值照旧，只是不往聊天框刷）。
--- 只给"启动时自动打出来的诊断信息"用；玩家主动敲命令的输出仍走 ns:Print。
function ns:DevPrint(message)
    if self.dev then self:Print(message) end
end

--- The saved variable table, always a table.
--- 已退役的设置键：模块删了，老存档里还躺着 —— 登录后第一次取 db 时就清掉，别让死数据常驻。
-- 只列**确定没有任何代码再读**的顶层键。`mover` / `share` 这类"不在 DEFAULTS 里的活键"绝不能写进来。
-- 想加一条：先确认全仓 grep 不到读取点，再写进这张表，并在提交信息里写理由。
local RETIRED_KEYS = { shifter = true, bossFrames = true }

local purgedRetired = false
local function PurgeRetired(db)
    if purgedRetired or type(db) ~= "table" then return end
    purgedRetired = true
    for key in pairs(RETIRED_KEYS) do
        if db[key] ~= nil then
            db[key] = nil
        end
    end
end

function ns:DB()
    if type(_G.MonetUIDB) ~= "table" then
        _G.MonetUIDB = {}
    end
    PurgeRetired(_G.MonetUIDB)
    return _G.MonetUIDB
end

--- 读一个模块设置：玩家存档值优先，取不到回落到 Core 的 DEFAULTS。
--- `scope` 是 DEFAULTS 下的键（infobar / nameplates / bags …）；有额外迁移规则的模块自己包一层。
--- 存档表一旦存在就缓存引用（设置面板改的是同一张表）；表还没建时每次重查，不缓存 nil。
local settingTables = {}
-- dev 期严格键校验（tools/setting-key-gate.js 的运行时同伴）：ns:Setting 只被三个包装层用
-- 字面键调用（bags / nameplates / infobar），表驱动读取都直接索引 ns:DB()[scope][key]，
-- 不走这里 ⇒ 拼错的键当场 error，而不是静默回落到 DEFAULTS 的 nil。发布版保持 nil 回落。
local STRICT_SETTING_SCOPES = ns.dev and { bags = true, nameplates = true, infobar = true } or nil
function ns:Setting(scope, key)
    if STRICT_SETTING_SCOPES and STRICT_SETTING_SCOPES[scope]
       and type(key) == "string" and DEFAULTS[scope] and DEFAULTS[scope][key] == nil then
        error("MonetUI: no setting named " .. scope .. "." .. key, 2)
    end
    local stored = settingTables[scope]
    if stored == nil then
        stored = self:DB()[scope]
        if type(stored) ~= "table" then
            return (DEFAULTS[scope] or {})[key]
        end
        settingTables[scope] = stored
    end
    local value = stored[key]
    if value ~= nil then return value end
    return (DEFAULTS[scope] or {})[key]
end

--- Walk a dotted path through the global table ("WorldMapFrame.BorderFrame") and return the object, or nil.
-- 每一段都用 pcall 取：中间节点既可能是表也可能是**帧对象（本客户端的框体是带元表的用户数据）**，
-- 对它们取字段要靠 __index；碰上字符串 / 数字 / nil 会抛，吞掉当成"这条路径到不了"。
-- 这是本仓唯一的"按名字找对象"：皮肤层每个调用点都过它（见 `Skin:Need`），
-- 所以名字写错不再是静默跳过，而是 `/mui skins diagnose` 里的一行 ✗。
function ns.ResolveObject(path)
    if type(path) ~= "string" or path == "" then return nil end
    local node = _G
    for segment in string.gmatch(path, "[^%.]+") do
        if node == nil then return nil end
        local ok, value = pcall(function() return node[segment] end)
        if not ok then return nil end
        node = value
    end
    return node
end

function ns:Register(name, module)
    assert(type(name) == "string", "Module name must be a string")
    assert(type(module) == "table", "Module must be a table")

    if not modules[name] then
        moduleOrder[#moduleOrder + 1] = name
    end
    modules[name] = module
    return module
end

function ns:GetModule(name)
    return modules[name]
end

--- 给任意对象挂"我们做过了"的标记，**不写进对象本身**。
--- 本客户端污染判定按对象键算：往暴雪框体写字段，其后的暴雪代码就以我们的名义跑
--- （实机：NamePlate1UnitFrame 上 `__monetAuraHook` 是唯一 issecurevariable=false 的键，
--- 随后 CompactUnitFrame_OnUpdate 报 "maxHealth ... tainted by 'MonetUI'"）。簿记全走弱键旁表。
local marks = setmetatable({}, { __mode = "k" })

function ns:Mark(object, key, value)
    if object == nil then return value end
    local t = marks[object]
    if not t then
        t = {}
        marks[object] = t
    end
    t[key] = value
    return value
end

function ns:Marked(object, key)
    local t = marks[object]
    return t and t[key]
end

--- 每模块一对的弱键旁表（Ellesmere `NewFrameData` 结构）。调用方 `local FFD, GetFFD = ns:NewFrameData()`：
--- FFD 以对象为弱键自动除名；GetFFD(frame) 首次访问建行表，字段按文件天然隔离。
--- **与 ns:Mark 并存**：跨文件共享的键（`art` / `hidden`）走 ns:Mark，模块私有幂等键走这里。
function ns:NewFrameData()
    local FFD = setmetatable({}, { __mode = "k" })
    local EMPTY = {}   -- nil 对象的占位行：读恒为 nil、写不落地，复刻 ns:Mark(nil,…) 的 no-op 语义
    return FFD, function(frame)
        if frame == nil then return EMPTY end
        local d = FFD[frame]
        if not d then d = {}; FFD[frame] = d end
        return d
    end
end

-- ------------------------------------------------------------------ 战斗延迟队列

-- 战斗里对受保护对象（属性 / 换父 / 显隐 / 建容器）的操作会被无声拒绝，统一走 ns:AfterCombat：
--
--   ns:AfterCombat(key, fn)
--     key  模块内唯一，按 key 去重，只保留最新一次排入的动作。
--     fn   无参；脱战后执行，单个失败留队下次再试（每 key 只提示一次）。
--   ns:AfterCombat(key, fn, "regen")
--     必等下一次脱战：给排空函数自己又往队列加东西的场景用，当场跑会重入。
--     fn 返回 false 表示"这次还做不了"，留队重试、不计失败。
--
-- **排空里判战斗一律用 `ns:InCombat()`，不要用 `InCombatLockdown()`**：本客户端先派发
-- PLAYER_REGEN_ENABLED、之后才翻标志，排空当拍裸标志仍是 true，会把"脱战补做"再排回队列
-- （Nameplates 尺寸、Auras 战斗容器、BuffFrame 容器、Mover 受保护框都是这个症状）。

local afterCombatPending = {}   -- key -> fn
local afterCombatOrder   = {}   -- 排队顺序（pairs 无序，这里保插入序）
local afterCombatWarned  = {}   -- key -> true（该 key 的失败提示打过了）

-- ---- 战斗状态的唯一来源：PLAYER_REGEN_* 事件 ----------------------------------
-- 客户端实时答案：受限窗口 ≠ 会拦受保护写入。12-27 实机：Encounter / Map / Chat 三类同时
-- active、InCombatLockdown()=false，`CheckAllowProtectedFunctions(UIParent, true)` 返回 true，
-- 当场建单位框 / 动作条无任何报错。只用六类账本猜"能不能写"会在这种窗口里把初始化
-- 永远排到脱战（而根本不会脱战），表现为 reload 后插件失灵。只在状态事件里问一次，不进 poll。
local protectedAllowed                      -- nil = 还没问过 / API 不可用
local function RefreshProtectedPermission()
    local api = _G.C_RestrictedActions
    local check = api and api.CheckAllowProtectedFunctions
    local obj = _G.UIParent
    if type(check) ~= "function" or not obj then return end
    local ok, allowed = pcall(check, obj, true)
    if ok then protectedAllowed = allowed and true or false end
end

-- **不要**在 PLAYER_REGEN_* 回调里直接读 InCombatLockdown()：客户端先派事件、后翻标志
-- （实机：disabled 里读到 false，enabled 里读到 true）。这里用事件维护状态，Core 在加载期
-- 就注册、早于所有模块，`ns:InCombat()` 拿到的是"派发当拍正确"的值。
local combatState = nil    -- nil = 还没收到过 regen 事件（登录/重载时可能就在战斗中）

--- 现在是否在战斗中。事件派发当拍也正确（见 combatState 注释）；没收到过事件时退回实时标志。
function ns:InCombat()
    if combatState ~= nil then return combatState end
    return ((InCombatLockdown and InCombatLockdown())
        or (UnitAffectingCombat and UnitAffectingCombat("player"))) and true or false
end

ns.EventBus:Register("PLAYER_REGEN_DISABLED", function()
    combatState = true
    RefreshProtectedPermission()
end)
ns.EventBus:Register("PLAYER_REGEN_ENABLED",  function()
    combatState = false
    RefreshProtectedPermission()
end)
-- 登录 / 重载时可能已经在战斗里（事件不会补发）：用实时标志定初值。
ns.EventBus:Register("PLAYER_ENTERING_WORLD", function()
    combatState = ((InCombatLockdown and InCombatLockdown())
        or (UnitAffectingCombat and UnitAffectingCombat("player"))) and true or false
    RefreshProtectedPermission()
end)

local function RunAfterCombat(key, fn)
    local ok, res = pcall(fn)
    if ok and res == false then
        -- fn 自己声明"这次还做不了"（如秘值仍存活）：留队重试，且不算失败 —— 不提示。
        return false
    end
    if ok then
        afterCombatWarned[key] = nil   -- 成跑一次就清提示位，之后再失败重新提示
    elseif not afterCombatWarned[key] then
        afterCombatWarned[key] = true
        ns:Print("AfterCombat '" .. key .. "': " .. tostring(res))
    end
    return ok
end

local function FlushNow()
    -- 动作执行中可能又往队列里加东西：先把整个队列摘走再跑，新排入的落在空表里
    local order, pending = afterCombatOrder, afterCombatPending
    afterCombatOrder, afterCombatPending = {}, {}
    for i = 1, #order do
        local key, fn = order[i], pending[order[i]]
        if fn and not RunAfterCombat(key, fn) then
            afterCombatPending[key] = fn        -- 失败：留队列，下次脱战重试
            afterCombatOrder[#afterCombatOrder + 1] = key
        end
    end
end

local flushTickQueued = false

--- 排空**必须挪一拍**：派发 PLAYER_REGEN_ENABLED 当拍客户端仍锁着（实机 + harness A6 复现：
--- 安全头 SetAttribute / 安全按钮 SetSize 在排空当拍被拒），而 `ns:IsRestricted()` 已答"自由"，
--- 判据拦不住 —— 只有推到标志翻完之后才写得进去。Bags 停车同款做法。
local function FlushAfterCombat()
    if type(C_Timer) ~= "table" or type(C_Timer.After) ~= "function" then
        RefreshProtectedPermission()
        FlushNow()      -- 没有 C_Timer 的客户端：退回原行为（派发当拍做，最多被拒一次）
        return
    end
    if flushTickQueued then return end
    flushTickQueued = true
    C_Timer.After(0, function()
        flushTickQueued = false
        -- 派发 PLAYER_REGEN_ENABLED 当拍客户端仍锁着，那时刷新的 protectedAllowed 可能是假 false。
        -- 缓存只在状态事件里刷（不进 poll），所以这一拍标志翻完后必须重问一次：否则回落到
        -- 六类保守门，Encounter / Chat / Map 这类长期窗口会继续拒绝 ⇒ 队列永不排空
        -- （12-27 实机：战斗中 reload 后小队/团队安全头一直没建出来）。
        RefreshProtectedPermission()
        if not ns:CanRunProtectedWork() then
            -- 再补一拍：Encounter / Chat 有时在脱战那一拍才发解禁事件，check 仍可能答 false。
            -- FlushNow 幂等（先摘空队列再跑），多挂一拍不会重复建框。
            C_Timer.After(0.25, function()
                RefreshProtectedPermission()
                if ns:CanRunProtectedWork() then FlushNow() end
            end)
            return
        end
        FlushNow()
    end)
end

-- **在 Core 加载期就注册**：EventBus 按注册序派发，早点注册才能保证队列由 Core 先摘走。
-- 注：排空本身被推到下一个 tick，所以这条不再保证"模块回调前动作已落地"，最坏多等一拍。
ns.EventBus:Register("PLAYER_REGEN_ENABLED", FlushAfterCombat)
-- 那个新 tick 若发现仍处在会拦受保护写入的限制窗口里，会整队留着；Map-only 不在此列。
-- 换边事件就是其它限制的"下一次"，避免副本内没有下一次脱战时任务永远不执行。
ns.EventBus:Register("MONETUI_RESTRICTION_CHANGED", FlushAfterCombat)

function ns:AfterCombat(key, fn, mode)
    if type(key) ~= "string" or type(fn) ~= "function" then return end

    -- 当场能做的判据从"不在战斗中"放宽成"不在会拦受保护写入的限制里"（Map-only 放行，
    -- 1.60.1 / 71037 副本内实测 CheckAllowProtectedFunctions 全放行）。再加**原生标志**前置：
    -- 脱战当拍 IsRestricted() 已答"自由"但客户端仍锁着，让它排队交给 FlushAfterCombat 的下一拍。
    -- 两处判据必须同源，否则守卫排队、这边同步重跑 = 互顶死循环（实测 962 层爆栈）。
    if mode ~= "regen" and ns:CanRunProtectedWork()
        and not (InCombatLockdown and InCombatLockdown()) then
        RunAfterCombat(key, fn)
        return
    end

    if afterCombatPending[key] == nil then
        afterCombatOrder[#afterCombatOrder + 1] = key
    end
    afterCombatPending[key] = fn
end

-- ---- 受限窗口（addon restriction）：客户端把"什么时候不许插件碰东西"做成 6 类 ------
-- `C_RestrictedActions` 暴露 Combat / Encounter / ChallengeMode / PvPMatch / Map / Chat，并派发
-- `ADDON_RESTRICTION_STATE_CHANGED`。两条文档行为：事件**在生效之前、解除之后**发（Activating
-- 就该当"不自由"），且**派发期间 `IsAddOnRestrictionActive` 恒为 false**（状态按事件载荷自己记）。
-- 没有这套 API 的客户端全部退回战斗标志，行为逐位不变。
local RESTRICTION_ORDER = { "Combat", "Encounter", "ChallengeMode", "PvPMatch", "Map", "Chat" }
local restrictionActive = {}
local restrictionKnown = false

local function RestrictedFn(name)
    local api = _G.C_RestrictedActions
    local fn = api and api[name]
    return type(fn) == "function" and fn or nil
end

local function RestrictionValue(kind, name)
    local e = _G.Enum and _G.Enum[kind]
    return e and tonumber(e[name]) or nil
end

local function AnyRestrictionActive()
    for _ in pairs(restrictionActive) do return true end
    return false
end

--- 当前哪几类限制是活的（诊断用：`/mui restrict`）。
--- 第二个返回值 = 这本账是否已经建立（收到过事件、或 PLAYER_ENTERING_WORLD 种子成功）；
--- false 时账本为空**不代表**一切自由，只代表我们还没听过消息。
function ns:Restrictions()
    return restrictionActive, restrictionKnown
end

--- 现在是否处在任何一类受限窗口里 = 战斗中，或六类里任何一类活着。
--- 用来代替散落各处的 `InCombatLockdown()`：那一只管 Combat 这一类。
function ns:IsRestricted()
    if not restrictionKnown then return ns:InCombat() end
    if ns:InCombat() then return true end
    return AnyRestrictionActive()
end

-- Map 会加密数据但 1.60.1 / 71037 实测不拦受保护写入；其余限制仍保守延迟。
-- 12-27 补充：客户端有 `CheckAllowProtectedFunctions` 时以它的实时答案为准（缓存见
-- RefreshProtectedPermission），六类保守门只作"问不出来"的回落。否则 Encounter / Chat 这类
-- 长期窗口会把只做一次的初始化拖进 AfterCombat 队列，而队列只在脱战/解禁时排空 = 永不恢复。
function ns:CanRunProtectedWork()
    if not restrictionKnown then return not ns:InCombat() end
    if ns:InCombat() then return false end
    if InCombatLockdown and InCombatLockdown() then return false end
    if UnitAffectingCombat and UnitAffectingCombat("player") == true then return false end
    if protectedAllowed == true then return true end
    for i = 1, #RESTRICTION_ORDER do
        local name = RESTRICTION_ORDER[i]
        if name ~= "Map" and restrictionActive[name] then return false end
    end
    return true
end

--- 任一禁限类型激活中（含 Activating 等待态，宁可多守一拍）。六类账本只留这一本，
--- 旗和 `MONETUI_RESTRICTION_CHANGED` 都由 `NotifyRestriction` 统一推。Utils 比 Core 先加载，
--- 所以别人只能订阅事件，不能反过来调 Core 的注册接口。
--- 秘值存活窗口**探针测不全**（实机：player 血量明文、姓名板单位已机密）；真正的守则是
--- "秘值期不从我们的上下文跑暴雪的生产者"，这面旗只做"什么时候该重读"的通用判据。
ns.Restricted = false

local function NotifyRestriction(name, active)
    RefreshProtectedPermission()
    ns.Restricted = AnyRestrictionActive()
    ns.EventBus:Fire("MONETUI_RESTRICTION_CHANGED", name, active)
end

-- 登录 / 重载时限制可能已经是活的（事件不补发），用实时查询定初值。
local function SeedRestrictions()
    local isActive = RestrictedFn("IsAddOnRestrictionActive")
    if not isActive then return end
    restrictionKnown = true
    for i = 1, #RESTRICTION_ORDER do
        local name = RESTRICTION_ORDER[i]
        local t = RestrictionValue("AddOnRestrictionType", name)
        if t then
            local ok, active = pcall(isActive, t)
            restrictionActive[name] = (ok and active) and true or nil
        end
    end
    ns.Restricted = AnyRestrictionActive()
    RefreshProtectedPermission()
end

ns.EventBus:Register("ADDON_RESTRICTION_STATE_CHANGED", function(_, typeValue, stateValue)
    local name
    for i = 1, #RESTRICTION_ORDER do
        if RestrictionValue("AddOnRestrictionType", RESTRICTION_ORDER[i]) == typeValue then
            name = RESTRICTION_ORDER[i]
            break
        end
    end
    if not name then return end
    restrictionKnown = true
    local inactiveValue = RestrictionValue("AddOnRestrictionState", "Inactive") or 0
    local active = (stateValue ~= nil) and (stateValue ~= inactiveValue)
    restrictionActive[name] = active and true or nil
    -- 非战斗类限制（Map / Chat）结束时也要排一次，否则那些窗口里排入的动作要压到下次脱战。
    if not active and not AnyRestrictionActive() and not ns:InCombat() then
        pcall(FlushAfterCombat)
    end
    NotifyRestriction(name, active)
end)

ns.EventBus:Register("PLAYER_ENTERING_WORLD", SeedRestrictions)

function ns:GetModuleOrder()
    return moduleOrder
end

function ns:HasMonetColor()
    return LMC ~= nil
end

--- The state colour layer (LibMonetColor-Anim-1.0): it turns the player's
--- combat / rest / health state into colours and runs the shared pulse
--- ticker.  nil when the layer is not present (older vendored copy).
function ns:GetAnim()
    if not LMC then return nil end
    return LMC.Anim
end

function ns:IsModuleEnabled(name)
    local value = self:DB().modules[name]
    if value == nil then
        -- 缺省值直接读唯一来源（DEFAULTS.modules 也是它投影的）。
        -- 未知名字保留旧语义（当开），不因为清单写漏就把模块悄悄关掉。
        local def = ns.MODULE_BY_KEY and ns.MODULE_BY_KEY[name]
        value = (def and def.default) ~= false
    end
    return value and true or false
end

function ns:InitializeModule(name)
    local module = modules[name]
    if not module or module._initialized then return false end

    if module.Initialize then
        local ok, result = pcall(module.Initialize, module)
        if not ok then
            self:Print("模块 " .. name .. " 初始化失败: " .. tostring(result))
            return false
        end
        if result == false then return false end
    end

    module._initialized = true
    return true
end

--- 登录只发生一次，而模块在 Async 协程里跨数帧初始化：任何在 Initialize 里直接
--- Register("PLAYER_LOGIN") 的模块都会永久错过那一次（没有第二次）。统一走这里：
--- 事件已经派发过就当场跑，否则一次性订阅并自行注销。回调抛错只提示、不影响启动。
function ns:OnLogin(fn)
    if type(fn) ~= "function" then return end
    if self.loginDispatched then
        local ok, err = pcall(fn)
        if not ok then self:Print("登录回调失败: " .. tostring(err)) end
        return
    end
    local once
    once = function()
        if ns.EventBus and type(ns.EventBus.Unregister) == "function" then
            pcall(ns.EventBus.Unregister, ns.EventBus, "PLAYER_LOGIN", once)
        end
        local ok, err = pcall(fn)
        if not ok then ns:Print("登录回调失败: " .. tostring(err)) end
    end
    if ns.EventBus and type(ns.EventBus.Register) == "function" then
        pcall(ns.EventBus.Register, ns.EventBus, "PLAYER_LOGIN", once)
    end
end

--- Enable/disable a module at runtime (used by the config panel).
function ns:SetModuleEnabled(name, value)
    local module = modules[name]
    if not module then return end

    value = value and true or false
    self:DB().modules[name] = value

    if value then
        self:InitializeModule(name)
    end
    if module.SetEnabled then
        local ok, err = pcall(module.SetEnabled, module, value)
        if not ok then
            self:Print("模块 " .. name .. " 切换失败: " .. tostring(err))
        end
    end

    -- 模块开关会藏起别处依赖的具名锚框（QuestTracker 只是 Hide，Minimap 是 panel SetShown(false)），
    -- 关掉方向等不到"帧出生"——给依赖方一个统一重排时机（回调首参是事件名）。
    ns.EventBus:Fire("MONETUI_MODULE_STATE_CHANGED", name, value)
end

-- 启动耗时账本（`/mui init status` 打的那张表）。
-- 计时源走官方 `GetTimePreciseSec()`（`ns.Math:NowMs()` 收口，毫秒）。`GetTime()` 在这台客户端
-- 的粒度量不到单次模块初始化的差值（判例见 Utils/Scheduler.lua，18083 次调用全归零），只当兜底。
-- 都读不到就整段不记 —— 仪表绝不能让启动抛错。
local function BootMs()
    return ns.Math and ns.Math:NowMs() or nil
end

function ns:StartModules()
    if started then return end
    started = true

    if self:DB().enabled == false then
        self:Print("本体已被禁用，输入 |cffffd100/mui enable|r 启用。")
        return
    end

    -- 账本：逐模块耗时 + 本函数总耗时。`ok = false` 的那条就是"初始化没跑起来"的模块。
    local stats = { modules = {}, at = BootMs() }
    self.BootStats = stats

    for _, name in ipairs(moduleOrder) do
        if self:IsModuleEnabled(name) then
            local before = BootMs()
            local ok = self:InitializeModule(name)
            local after = BootMs()
            if before and after then
                stats.modules[#stats.modules + 1] = { name = name, ms = after - before, ok = ok and true or false }
            end
            if self.Async and type(self.Async.Checkpoint) == "function" then
                self.Async.Checkpoint()
            end
        end
    end

    local done = BootMs()
    if stats.at and done then stats.total = done - stats.at end
    stats.mem = collectgarbage and collectgarbage("count") or nil

    local count, off = 0, 0
    for _, name in ipairs(moduleOrder) do
        if modules[name]._initialized then
            count = count + 1
        elseif not self:IsModuleEnabled(name) then
            off = off + 1
        end
    end
    stats.loaded, stats.disabled = count, off
end

--- `/mui init status` 的启动耗时段：总耗时 + 最贵的几个模块。
--- 没有账本（本体被禁用 / 还没跑到这里）或读不到计时源时只说明原因，不猜数字。
function ns:PrintBootStats()
    local stats = self.BootStats
    if not stats then
        self:Print("  启动耗时：本次会话还没跑到模块初始化（本体被禁用或已重载过设置）。")
        return
    end
    if not stats.total then
        self:Print("  启动耗时：本客户端读不到计时源（debugprofilestop / GetTime 都不可用）。")
        return
    end

    self:Print(string.format("  启动耗时：模块初始化 %.1fms（%d 个%s）%s，启动内存 %.0f KB",
        stats.total, stats.loaded or #stats.modules,
        (stats.disabled or 0) > 0 and string.format("，另 %d 个已关闭", stats.disabled) or "",
        stats.boot and string.format("，整段 boot %.1fms", stats.boot) or "",
        stats.mem or 0))

    local ranked = {}
    for i, entry in ipairs(stats.modules) do ranked[i] = entry end
    table.sort(ranked, function(a, b) return a.ms > b.ms end)
    local shown = {}
    for i = 1, math.min(#ranked, 5) do
        local entry = ranked[i]
        if entry.ms >= 0.05 then
            shown[#shown + 1] = string.format("%s %.1fms", entry.name, entry.ms)
        end
    end
    if #shown > 0 then
        self:Print("    最贵：" .. table.concat(shown, " · "))
    end

    local failed = {}
    for _, entry in ipairs(stats.modules) do
        if entry.ok == false then failed[#failed + 1] = entry.name end
    end
    if #failed > 0 then
        self:Print("    初始化失败：" .. table.concat(failed, " / ") .. "（红字原因见加载时的打印）")
    end
end

local function RefreshTheme(reason)
    ns.Color:Refresh()
    ns.EventBus:Fire("MONETUI_THEME_CHANGED", reason)
end
ns.RefreshTheme = RefreshTheme

--- 订阅引擎的"重算完成"通知（OnThemeRefreshed，不是 DeltaE 去抖的 OnThemeColorsChanged），
--- 换图 / 换专精后立即重涂。回调注册形态随库而定，两种都 pcall；失败时保留下面的 zone 兜底。
--- ⚠ 注册键**不能用 LMC 自己**：CallbackHandler 按 events[event][self] 存回调，Anim 层也用
--- `core=LMC` 当 self，同键后到覆盖先到，两个 handler 只活一个（实机：41 条换区域 0 条主题）。
--- 用独有字符串 id 当 self；派发时 handler 收到 (self_id, eventname, entry)，本函数不读参数。
local function ReserveMonetColorCallback()
    if not LMC then return false end

    local handler = function() RefreshTheme("monet") end

    -- CallbackHandler style: the method is embedded on the library itself.
    -- ⚠ 独有字符串 id 当 self，绝不传 LMC —— 会与 Anim 层 subscribeCore 同键互踩。
    if type(LMC.RegisterCallback) == "function" then
        if pcall(LMC.RegisterCallback, "MonetUI-Core", "OnThemeRefreshed", handler) then
            return true
        end
    end

    -- Built-in fallback registry: the method lives on LMC.events and keys on an arbitrary consumer id.
    local events = LMC.events
    if events and type(events.RegisterCallback) == "function" then
        if pcall(events.RegisterCallback, events, ADDON_NAME, handler) then
            return true
        end
    end

    return false
end

--- True when the engine itself will tell us about colour changes.
ns.hasMonetColorCallback = ReserveMonetColorCallback()

local function PrintStatus()
    local source, profile = ns.Color:GetSource()
    ns:Print(string.format("v%s%s | MonetColor: %s | 主题来源: %s%s | 回调: %s",
        ns.version, ns.dev and " |cffffa940[DEV]|r" or "",
        ns:HasMonetColor() and "|cff00ff00已接入|r" or "|cffff6b6b未找到|r",
        source,
        source == "monet" and ("（" .. tostring(profile) .. "）") or "",
        ns.hasMonetColorCallback and "|cff00ff00已订阅|r" or "|cff808080未订阅|r"))

    for _, name in ipairs(moduleOrder) do
        local module = modules[name]
        local state
        if not ns:IsModuleEnabled(name) then
            state = "|cff808080关闭|r"
        elseif module._initialized then
            state = "|cff00ff00开启|r"
        else
            state = "|cffffd100待机|r"
        end
        ns:Print(string.format("  - %-13s %s", name, state))
    end

    local er, eg, eb = ns.Color:GetEdge()
    ns:Print(string.format("边缘色 |cff%s|r (%.2f, %.2f, %.2f)   %s",
        ns.Math:RGBToHex(er, eg, eb), er, eg, eb, ns.Secrets:Describe()))

    -- Zone sampling: which environment colour drives the theme here.
    local mapID, zoneName, envSource, h, s, l = ns.Color:GetZoneInfo()
    if mapID then
        ns:Print(string.format("区域取色 %s | 地图 %d | HSL %.1f / %.2f / %.2f | 来源: %s",
            zoneName or "未知", mapID, h, s, l, envSource or "?"))
    end
end


-- 斜杠命令表：一条命令一条记录，帮助文本从记录生成。声明必须在 PrintHelp / HandleSlash 之前。
local COMMANDS = {}
local COMMAND_ORDER = {}

local function RegisterCommand(names, help, fn)
    local entry = { help = help, fn = fn }
    for i = 1, #names do COMMANDS[names[i]] = entry end
    COMMAND_ORDER[#COMMAND_ORDER + 1] = entry
end

-- 只出现在帮助里、实际由模块 HandleCommand 接管的子命令（无 fn，永远不会被分派到）。
local function RegisterHelp(help)
    COMMAND_ORDER[#COMMAND_ORDER + 1] = { help = help }
end

local function PrintHelp()
    -- 玩家向命令由 COMMAND_ORDER 自动生成；开发版诊断清单由 ns.DevCommands 追加。
    ns:Print("命令：")
    for i = 1, #COMMAND_ORDER do
        local help = COMMAND_ORDER[i].help
        if type(help) == "table" then
            for j = 1, #help do ns:Print(help[j]) end
        elseif help then
            ns:Print(help)
        end
    end
    if ns.DevCommands then ns.DevCommands:PrintHelpTail() end
end

-- The UI scale.  Every size in this addon is authored in UI units, so the scale decides
-- whether those sizes land on whole physical pixels: 1 unit = N whole pixels is the only
-- way a 4-unit bar or a 12-unit font has crisp edges.  The resolution decides N
-- (Utils/Media.lua, scalePresets); uiScale is the only lever MonetUI has —— UIParent 的
-- 有效 scale 在本客户端读回机密（见 Utils/Media.lua Mult）。
--
-- The value we push is remembered: if the player then moves the game's own slider, the CVar
-- no longer matches what we wrote, and MonetUI hands the scale back instead of fighting them.
-- CVar 读写走 Utils/CVar.lua 的唯一实现（以前本文件另抄了一份简版，与 Init.lua 那份行为不同）。
local function ReadCVar(name)
    return (ns.Compat:ReadCVar(name))
end

-- verify=false：uiScale 会被客户端按自己的精度量化，写后逐字复验必然误报「写入未生效」，
-- 把一次成功的写入报成失败。复验只对"写什么读回什么"的枚举/开关类 CVar 有意义。
local function WriteCVar(name, value)
    return (ns.CVar.Write(name, value, { verify = false }))
end

-- Set while we are writing the CVar, so the UI_SCALE_CHANGED the client fires for our own
-- write is not mistaken for the player taking the scale over.
local applyingScale = false

-- 自动缩放下 `uiScale` 由我们按分辨率推预设，所以它是"被托管"的 CVar：玩家在 CVar 页手写这一条，
-- 下次登录会被 ApplyAutoScale 写回去（= 玩家看到的不保存）。登记归属，面板写成功后把控制权交还
-- （`game`，与 ApplyAutoScale 里"你自己改过缩放"那条分支同一套语义），我们的登录写就不再发生。
-- 面板要能写它，必须走 `opts.allowSecure`：本客户端对 uiScale 答 isSecure 却照样写得进去，
-- 实测与理由见 Utils/CVar.lua 的 Write。
if ns.CVar and ns.CVar.RegisterOwner then
    ns.CVar.RegisterOwner("uiScale", {
        owner = "主题",
        note = "界面缩放 = 自动",
        active = function()
            local theme = ns:DB().theme or {}
            return theme.uiScaleMode == "auto"
        end,
        adopt = function()
            local db = ns:DB()
            db.theme = db.theme or {}
            db.theme.uiScaleMode = "game"
            if ns.EventBus and ns.EventBus.Fire then
                ns.EventBus:Fire("MONETUI_SETTING_CHANGED", "theme.uiScaleMode", "game")
            end
            return true
        end,
    })
end

--- Push the pinned scale for the current resolution into the uiScale CVar.
-- @return true when the CVar was changed
local function ApplyAutoScale()
    local db = ns:DB()
    local theme = db.theme or {}
    if theme.uiScaleMode ~= "auto" then return false end

    local height = ns.Media:ScreenHeight()
    local presets = height and ns.Media.scalePresets[height]
    if not presets then
        return false
    end

    local current = tonumber(ReadCVar("uiScale"))
    local applied = tonumber(theme.uiScaleApplied)
    if applied and current and math.abs(current - applied) > 0.0001 then
        -- The player moved the game's own slider: hands off from now on.
        theme.uiScaleMode = "game"
        return false
    end

    -- The CVar only counts when the client's "Use UI Scale" switch is on; with it off the
    -- scale follows the render scale and nothing written here takes effect.
    if ReadCVar("useUIScale") == "0" then
        WriteCVar("useUIScale", "1")
    end

    applyingScale = true
    for _, candidate in ipairs(presets) do
        if not WriteCVar("uiScale", candidate.scale) then break end
        local after = tonumber(ReadCVar("uiScale"))
        if after and math.abs(after - candidate.scale) < 0.0001 then
            theme.uiScaleApplied = candidate.scale
            applyingScale = false
            return true
        end
        -- Clamped away (the client's UI-scale slider stops at 0.65): try the next candidate.
    end
    applyingScale = false
    return false
end


--- 发布版拦截表（不是命令实现）：开发版命令层在 Modules/Tools/DevCommands.lua，发布包不含，
--- 但仍要挡住玩家输入诊断词，否则会顺着「模块名 + HandleCommand」落进玩家向模块。
--- 玩家向命令（配置 / 开关 / 状态 / 主题 / 背包 / 货币 / 团队框 / tweaks / whatsnew / init / reset）保留。
local DEV_COMMANDS = {
    scale = true, blocks = true, restrict = true, colors = true, lost = true,
    compat = true, perf = true, report = true, devtools = true,
}
local DEV_SUBCOMMANDS = {
    skins       = { diagnose=true, diag=true, probe=true, layers=true, templates=true,
                    closes=true, inset=true, arrows=true },
    infobar     = { diagnose=true, diag=true, probe=true },
    minimap     = { diagnose=true, diag=true, probe=true, menu=true, near=true, buttons=true, collect=true },
    nameplates  = { diagnose=true, diag=true, probe=true, siblings=true, cvars=true },
    tooltip     = { diagnose=true, diag=true, probe=true, owners=true, owner=true },
    buffframe   = { probe=true, diag=true, diagnose=true },
    groupframes = { status=true, auras=true, aura=true, ready=true, mouse=true },
}

local function HandleModule(command, rest)
    local wanted = string.lower(command)
    local moduleName
    for key in pairs(modules) do
        if string.lower(key) == wanted then
            moduleName = key
            break
        end
    end

    if not moduleName then
        PrintHelp()
        return
    end

    local module = modules[moduleName]

    if rest == "on" or rest == "1" then
        ns:SetModuleEnabled(moduleName, true)
        ns:Print("模块 " .. moduleName .. " 已开启。")
    elseif rest == "off" or rest == "0" then
        ns:SetModuleEnabled(moduleName, false)
        ns:Print("模块 " .. moduleName .. " 已关闭。")
    else
        -- Modules may expose their own sub-commands (e.g. `/mui skins diagnose`): a handler returns true when it consumed the rest of the line, otherwise fall through to the usage line.
        -- pcall 吞掉的错误必须打出来（否则玩家只看到"用法：on|off"，把"命令里抛错"误读成"命令不认识"）。
        local handled = false
        if type(module.HandleCommand) == "function" then
            local ok, result = pcall(module.HandleCommand, module, rest)
            handled = ok and result and true or false
            if not ok and ns.dev then
                ns:Print(("命令 %s %s 执行出错：%s"):format(moduleName, tostring(rest), tostring(result)))
            end
        end

        if not handled then
            local usage = "用法：/mui " .. moduleName .. " on|off"
            -- 发布版不要把诊断子命令写进提示里（帮助文本同理，见 PrintHelp）。
            if ns.dev and type(module.HandleCommand) == "function" then
                usage = usage .. "  或  /mui " .. moduleName .. " diagnose"
            end
            ns:Print(usage)
        end
    end
end

-- 玩家向命令：一条记录一个入口；帮助行直接写在记录里，PrintHelp 按注册顺序生成。
RegisterCommand({ "", "config", "options" }, "  |cffffd100/mui|r            打开配置面板（/mui config share 直达导出·导入）", function(rest)
    if not (ns.Config and ns.Config.Toggle) then
        ns:Print("配置面板尚未加载。")
        return
    end
    -- C3 惰性建页的自查读数：页数 / 已建正文数 / 首开耗时（面板没建过就先开一次）。
    if type(rest) == "string" and rest:match("^%s*stats%s*$") then
        local s = ns.Config.Stats and ns.Config:Stats()
        if not s or s.pages == 0 then
            ns:Print("配置面板还没建过：先 /mui config 打开一次再读。")
        else
            ns:Print(string.format("配置面板：页 %d · 已建正文 %d · 首开 %.1f ms",
                s.pages, s.built, s.firstBuildMs))
        end
        return
    end
    -- A8 轻量版：直达「分享」页（导出 / 导入）。面板没建过时 Show 会建它。
    if type(rest) == "string" and rest:match("^%s*share%s*$") then
        if not ns.ConfigShare then
            ns:Print("分享模块尚未加载（Config/Share.lua 没进 TOC？）。")
            return
        end
        ns.Config:Show()
        ns.Config:SelectPageByKey("share")
        return
    end
    ns.Config:Toggle()
end)

-- C2 跨页搜索：一个关键字跨 14 页找"那个开关在哪"，点结果直接切页并滚到那一行。
RegisterCommand({ "find", "search" }, "  |cffffd100/mui find|r       跨页查找设置项（可带关键字）", function(rest)
    if not (ns.ConfigSearch and ns.ConfigSearch.Open) then
        ns:Print("配置搜索尚未加载。")
        return
    end
    ns.ConfigSearch:Open(type(rest) == "string" and rest or "")
end)

RegisterCommand({ "status" }, "  |cffffd100/mui status|r     显示模块与主题状态", function()
    PrintStatus()
end)

local function SetLock(wantLocked)
    -- 位置锁默认锁着，防止左键误拖常驻 player 框。命令与配置面板写同一个键（mover.locked）；
    -- 单组覆盖 locks.* 优先级更高，所以报状态要读 IsLocked 的**实际结果**。
    if type(ns.Mover) ~= "table" or type(ns.Mover.SetLocked) ~= "function" then
        ns:Print("位置服务没加载，改不了锁。")
    else
        ns.Mover:SetLocked(nil, wantLocked)
        local locked = ns.Mover:IsLocked("unitframes")
        if locked then
            ns:Print(wantLocked and "框架位置已锁定：左键拖动不再挪动单位框架 / 小队团队框。"
                or "全局锁已关，但单位框架这一组仍被单独锁着。")
        else
            ns:Print("框架位置已解锁：左键拖动框架即可摆位，松手吸附并记住；"
                .. "摆完输入 |cffffd100/mui lock|r 锁回去。战斗中受保护框仍不能拖。")
        end
    end
end
RegisterCommand({ "unlock" }, "  |cffffd100/mui unlock / lock|r  临时解锁 / 锁定框架位置（默认锁着，防止左键误拖；摆完记得锁回去）",
    function() SetLock(false) end)
RegisterCommand({ "lock" }, nil, function() SetLock(true) end)

-- 撤销上一次拖动（P1#3：起手快照 + 原位幽灵）。只退我们自己的框，不碰暴雪对象。
RegisterCommand({ "undo" }, "  |cffffd100/mui undo [框名]|r  撤销上一次拖动（不带名字 = 退回所有还有快照的框）", function(rest)
    if type(ns.Mover) ~= "table" or type(ns.Mover.Undo) ~= "function" then
        ns:Print("位置服务没加载，撤不了。")
        return
    end
    local want = (rest or ""):match("^%s*(%S+)")
    if want == "list" then
        local list = ns.Mover:Undoable()
        if #list == 0 then
            ns:Print("没有可撤销的拖动（快照只保留「上一次拖过」的那些框）。")
        else
            ns:Print("可撤销：" .. table.concat(list, "、"))
        end
        return
    end
    local count = ns.Mover:Undo(want)
    if count == 0 then
        ns:Print(want and string.format("「%s」没有可撤销的拖动。", want) or "没有可撤销的拖动。")
    else
        ns:Print(string.format("已撤回 %d 个框到拖动前的位置。", count))
    end
end)

RegisterCommand({ "init" }, {
    "  |cffffd100/mui init status|r  启动前置设置：基线 / 聊天框与动作条底边 / 布局状态",
    "  |cffffd100/mui init run|r     强制重跑一次聊天框对齐（会另存编辑模式布局）",
}, function(rest)
    if not (ns.Init and ns.Init.Status) then
        ns:Print("启动前置层没加载：检查 MonetUI.toc 里 Init.lua 是否在 Core.lua 之前。")
    elseif string.lower(rest or "") == "run" then
        -- 手动触发等同主动确认：记标记、关掉还开着的欢迎框，再强制重跑对齐。
        local db = ns:DB().init
        db.confirmed = true
        if ns.Init.DismissConfirm then ns.Init:DismissConfirm() end
        db.chatAligned = false
        db.layoutSeed = 0
        local _, why = ns.Init:AlignChatBottom(true)
        ns:Print("启动设置：" .. tostring(why))
    else
        ns.Init:Status()
    end
end)

--- 暴雪原生 HUD 一次性对位（`/mui blizzard align [meter|all]`）。
--- 只写**一次**、绝不常驻锚定：冷却管理器四个视图与伤害统计都是编辑模式系统，登录 / 进出编辑模式 /
--- 改分辨率时管理器会重放自己的锚点；常驻锚定还会把受保护的安全按钮拉进锚定家族（见 DEFAULTS.blizzardLayout）。
--- 做法：按 `dx / dy`（相对玩家框左下角）算出绝对坐标，写成 UIParent 锚点 —— 与编辑模式自己那套写法一致，
--- 不引用玩家框，所以不留任何家族关系；位置也不随玩家框移动，改完玩家框再按一次即可。
local function AlignBlizzardHUD(which)
    if ns:InCombat() or ns:IsRestricted() then
        ns:Print("战斗中 / 受限窗口里不写暴雪布局，脱战后再来。")
        return
    end
    local player = _G.MonetUIPlayerFrame
    if not player then
        ns:Print("玩家框还没建出来（单位框架关着？），没法取基准。")
        return
    end
    local okL, pl = pcall(player.GetLeft, player)
    local okB, pb = pcall(player.GetBottom, player)
    if not (okL and okB and pl and pb) then
        ns:Print("玩家框还没有矩形（刚登录没摆好？），过一拍再试。")
        return
    end

    local layout = ns.DEFAULTS.blizzardLayout
    local done, failed = {}, {}
    local function Move(spec, label)
        local f = spec and spec.global and _G[spec.global]
        if not f or not spec.dx or not spec.dy then
            failed[#failed + 1] = label .. "（不存在）"
            return
        end
        local x, y = pl + spec.dx, pb + spec.dy
        -- ClearAllPoints + SetPoint 都包 pcall：编辑模式可能正握着这个框，写失败要看得见而不是静默。
        local okClear = pcall(f.ClearAllPoints, f)
        local okSet   = pcall(f.SetPoint, f, "BOTTOMLEFT", UIParent, "BOTTOMLEFT", x, y)
        if okClear and okSet then
            done[#done + 1] = string.format("%s → 左 %.0f 底 %.0f", label, x, y)
        else
            failed[#failed + 1] = label
        end
    end

    if which ~= "meter" then
        for _, key in ipairs({ "essential", "utility", "buffIcon", "buffBar" }) do
            local spec = layout.cooldownViewer[key]
            Move(spec, spec.global or key)
        end
    end
    if which == "meter" or which == "all" then
        Move(layout.damageMeter, layout.damageMeter.global or "DamageMeter")
    end

    if #done > 0 then
        ns:Print("暴雪 HUD 已对到玩家框（相对偏移，写一次）：")
        for _, line in ipairs(done) do ns:Print("  " .. line) end
    end
    if #failed > 0 then
        ns:Print("没写成：" .. table.concat(failed, "、") .. "（编辑模式里改过布局的要先退出编辑模式）")
    end
    ns:Print("提示：暴雪在下次登录 / 进出编辑模式 / 改分辨率时会按自己的存档重放位置，位置变了再跑一次本命令。")
end
-- 供实机探针调用（wuxian run：`local _, ns = ...; return ns.AlignBlizzardHUD("")`），命令与探针同一入口。
ns.AlignBlizzardHUD = AlignBlizzardHUD

RegisterCommand({ "blizzard" }, {
    "  |cffffd100/mui blizzard align|r  把冷却管理器四个视图按玩家框位置摆一次（不常驻锚定）",
    "  |cffffd100/mui blizzard align meter|r  同上，另外把伤害统计框也摆一次",
    "  |cffffd100/mui blizzard align all|r    四个冷却视图 + 伤害统计一起摆",
}, function(rest)
    local sub = string.lower(rest or "")
    local which = sub:match("^align%s*(%a*)$")
    if not which then
        ns:Print("用法：/mui blizzard align [meter|all]")
        return
    end
    AlignBlizzardHUD(which)
end)

RegisterCommand({ "theme" }, "  |cffffd100/mui theme|r      重算当前区域配色并重涂（mapID 查表，不采像素）", function()
    RefreshTheme("manual")
    local er, eg, eb = ns.Color:GetEdge()
    ns:Print(string.format("主题已刷新：边缘色 #%s (%.2f, %.2f, %.2f)",
        ns.Math:RGBToHex(er, eg, eb), er, eg, eb))
end)

RegisterCommand({ "enable" }, "  |cffffd100/mui enable|r     启用本体", function()
    ns:DB().enabled = true
    ns:Print("已启用，执行 /reload 后生效。")
end)

RegisterCommand({ "disable" }, "  |cffffd100/mui disable|r    禁用本体（需 /reload）", function()
    ns:DB().enabled = false
    ns:Print("已禁用，执行 /reload 后生效。")
end)

RegisterHelp("  |cffffd100/mui <模块> on|off|r  单独开关模块")
RegisterHelp("  |cffffd100/mui infobar currency|r 货币自定义监控：list 看 ID / add|del <ID> / mode / max / zero / panel（右键货币格也能勾）")
RegisterHelp("  |cffffd100/mui bags sort|r 整理背包（与「剩余空间」标题行的「整理」钮同一入口）")
RegisterHelp("  |cffffd100/mui bags currency on|off|icons on|off|r 「剩余空间」标题行货币显示")
RegisterHelp("  |cffffd100/mui groupframes minimap|r 只把团队框贴回小地图左侧（间隔 14、垂直居中；小队保持原位）")
RegisterHelp("  |cffffd100/mui groupframes defaults|r 恢复默认位置：小队回屏幕原位，团队贴小地图")
RegisterHelp("  |cffffd100/mui groupframes auras|r 团队框的光环 / 确认 / 标记现在显示成什么样（逐人列出）")
RegisterHelp("  |cffffd100/mui groupframes mouse|r 鼠标错乱现场：被藏的暴雪框吃不吃鼠标 + 提示框锚点/owner 账本")
RegisterHelp("  |cffffd100/mui whatsnew|r  重看本版要点；/mui tweaks 看控制台优化")

RegisterCommand({ "reset" }, "  |cffffd100/mui reset|r      恢复默认设置（需 /reload）", function(rest)
    -- 重置必须**就地清空再补默认值**：直接置 nil 会让 ns:DB() 建出空表、没有 modules，
    -- 面板一开 IsModuleEnabled 就抛 index nil。破坏性操作要二次确认。
    if rest ~= "confirm" then
        ns:Print("这会清空所有 MonetUI 设置。确定请执行：/mui reset confirm")
        return
    end
    local db = ns:DB()
    for key in pairs(db) do db[key] = nil end
    MergeDefaults(db, DEFAULTS)
    db.schema = SCHEMA
    settingTables = {}   -- 重置换掉了各 scope 的表，缓存引用作废
    ns:Print("设置已重置为默认值，执行 /reload 后生效。")
end)

RegisterCommand({ "help" }, nil, function() PrintHelp() end)

local function HandleSlash(message)
    local command, rest = string.match(message or "", "^(%S*)%s*(.-)$")
    command = string.lower(command or "")

    -- 开发版命令层（Modules/Tools/DevCommands.lua）只在 dev 包里加载；发布版为 nil。
    if ns.DevCommands and ns.DevCommands:Handle(message) then return end

    -- 发布版：诊断命令整体不可达（帮助里也不列），给一句人话别让输入像被吞掉。
    if not ns.dev then
        local first = string.lower(string.match(rest or "", "^(%S*)") or "")
        local subs = DEV_SUBCOMMANDS[command]
        if DEV_COMMANDS[command] or (subs and subs[first]) then
            ns:Print("这是开发版诊断命令，发布版不提供。输入 |cffffd100/mui|r 查看可用命令。")
            return
        end
    end

    local entry = COMMANDS[command]
    if entry then
        if entry.fn then entry.fn(rest, command) end
        return
    end

    HandleModule(command, rest)
end


SLASH_MONETUI1 = "/monetui"
SLASH_MONETUI2 = "/mui"
SlashCmdList["MONETUI"] = HandleSlash

--- 客户端身份一行（加载横幅用）。GetBuildInfo 的返回值**位次**按版本不同，
--- 所以认数不认位：用主/次版本去对 Interface 号的前四位。
function ns:ClientIdentity()
    local rel, iface, build
    if type(_G.GetBuildInfo) == "function" then
        local vals = { pcall(_G.GetBuildInfo) }
        if vals[1] then
            rel = vals[2]
            -- Interface 号的位置按版本不同（12.1.5 第 4 个才是 120105，第 5 个空串），认数不认位。
            local m1, m2 = string.match(tostring(rel), "^(%d+)%.(%d+)")
            local want = m1 and (tonumber(m1) * 100 + tonumber(m2)) or nil
            for i = 3, #vals do
                local v = tonumber(vals[i])
                if v and v > 1000 then
                    if want and math.floor(v / 100) == want then
                        if not iface then iface = v end
                    elseif not build then
                        build = v
                    end
                end
            end
        end
    end
    iface = iface or _G.INTERFACE_VERSION
    return ("%s · build %s · Interface %s"):format(
        tostring(rel or "?"), tostring(build or "?"), tostring(iface or "?"))
end

-- Boot: EventBus owns the only frame; every listener below is registered on it.
local loginThemeReported = false

ns.EventBus:Register("ADDON_LOADED", function(_, addonName)
    if addonName ~= ADDON_NAME then return end
    LoadDatabase()
end)

-- 稀疏落盘：客户端在 PLAYER_LOGOUT 之后才序列化 MonetUIDB（/reload 与退出都走这里），
-- 所以在落盘前剥掉等于默认值的键，存下来的只有玩家改过的 + 位置/账本/schema。
ns.EventBus:Register("PLAYER_LOGOUT", function()
    if type(_G.MonetUIDB) == "table" then
        StripDefaults(_G.MonetUIDB, DEFAULTS)
    end
end)

ns.EventBus:Register("PLAYER_LOGIN", function()
    ns.loginDispatched = true   -- 后续帧才初始化的模块靠 ns:OnLogin 补跑，不能自己订阅
    LoadDatabase()
    SeedRestrictions()
    -- 主题刷新失败不能让模块永远不启动：抛一次错就会停在 StartModules 之前。
    local okTheme, themeErr = pcall(RefreshTheme, "login")
    if not okTheme and not loginThemeReported then
        loginThemeReported = true
        ns:Print("主题刷新失败（已继续启动模块）：" .. tostring(themeErr))
    end

    -- 状态染色层（LibMonetColor-Anim）通过 provider 取成品色板，避免绕过 Utils/Color.lua
    -- 的亮度阶梯与对比度纠偏（否则换地图时动态边框不跟着变）。provider 每次重绘都会重新调用，
    -- 主题刷新后不必重注册；库是旧副本或读不到色则静默跳过。
    do
        local Anim = ns:GetAnim()
        if Anim and type(Anim.SetBaseColorProvider) == "function" then
            pcall(Anim.SetBaseColorProvider, Anim, function(key)
                if not ns.Color then return nil end
                local theme = ns.Color:GetTheme()
                local c = theme and theme[key]
                if not c or type(c.r) ~= "number" then return nil end
                -- 库原本对 highlight / neutral 补 alpha 1（引擎只给 RGB），
                -- edge / ambient 用各自色自带的 alpha；沿用同一口径，只换 RGB。
                local a = (key == "highlight" or key == "neutral") and 1 or (c.a or 1)
                return c.r, c.g, c.b, a
            end)
        end
    end

    -- 启动前置层（Init.lua）先恢复旧 CVar 账目，再把模块初始化放进 Async 协程；
    -- StartModules 在模块之间让出帧预算，避免登录当拍连续跑完所有重模块。
    local function Boot()
        local bootAt = BootMs()
        -- Before the modules: every size they build is computed from the scale.
        ApplyAutoScale()
        ns:StartModules()
        -- StartModules 只量了模块初始化，这里补上"整段 boot"（含 ApplyAutoScale 与首帧让出）。
        local bootDone = BootMs()
        if ns.BootStats and bootAt and bootDone then ns.BootStats.boot = bootDone - bootAt end

        -- 内存归因的起点：从这里往后涨的量才是"运行期增长"（`/mui perf` 会打这条差值）。
        ns.bootMem = collectgarbage and collectgarbage("count") or nil
    end

    if ns.Init and type(ns.Init.Run) == "function" then
        ns.Init:Run(Boot)
    else
        Boot()
    end
end)

-- 玩家动了游戏自己的 UI 缩放滑条：交还控制权。我们自己的写入也触发这个事件，applyingScale 挡住。
ns.EventBus:Register("UI_SCALE_CHANGED", function()
    if applyingScale then return end
    local theme = ns:DB().theme or {}
    if theme.uiScaleMode ~= "auto" then return end
    local applied = tonumber(theme.uiScaleApplied)
    local current = tonumber(ReadCVar("uiScale"))
    if applied and current and math.abs(current - applied) > 0.0001 then
        theme.uiScaleMode = "game"
        ns:Print("UI 缩放：检测到你自己改过缩放，MonetUI 交还控制权。")
    end
end)

-- 区域切换兜底：引擎回调活跃时换区已经会重算并调 RefreshTheme，这里再注册会双触发；
-- 只在引擎缺失或拒绝回调时挂上（那时仍受引擎的 DeltaE 去抖约束）。
if not ns.hasMonetColorCallback then
    ns.EventBus:Register("ZONE_CHANGED",       function() RefreshTheme("zone") end)
    ns.EventBus:Register("ZONE_CHANGED_INDOORS", function() RefreshTheme("zone") end)
    ns.EventBus:Register("ZONE_CHANGED_NEW_AREA", function() RefreshTheme("zone") end)
    ns.EventBus:Register("PLAYER_ENTERING_WORLD", function(_, isInitialLogin, isReloadingUi)
        if not isInitialLogin and not isReloadingUi then
            RefreshTheme("world")
        end
    end)
end

-- 受限状态（战斗 / PvP）解除后模块要重读文本，由上面的六类账本经
-- `MONETUI_RESTRICTION_CHANGED` 驱动（`NotifyRestriction` 派发）。

_G.MonetUI = ns
