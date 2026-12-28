-- Modules/Skins/WorldMap.lua
-- The world map: WorldMapFrame's own chrome (border, title, close, zoom, min/max) and the quest panel inside it (QuestMapFrame).  The map canvas and its pins are left to the game.

local ADDON_NAME, ns = ...

local M    = ns.Skins
local Skin = ns.Skin

-- 实机：世界地图**没有**标题文字、缩放钮，也没有 MaximizeMinimizeFrame ——
-- `WorldMapFrame` 只有 Close / Overflow / Home 三颗按钮，`BorderFrame` 的 3 个 region
-- 全是 Texture（没有 TitleText）。别再给 `WorldMapFrame.TitleText` / `.ZoomInButton` /
-- `.MaximizeMinimizeFrame.*` 写 Dress：本客户端一个都不存在。
-- 注意这句只说 **`WorldMapFrame` 的字段**；`WorldMapFrame.BorderFrame` 上
-- `NineSlice / Bg / PortraitContainer / TitleContainer / TopTileStreaks / InsetBorderTop /
-- CloseButton / MaximizeMinimizeFrame / Tutorial` 九项**全都存在**（只是父层不同）。
-- 别把「WorldMapFrame 没这个字段」读成「1.60 整个地图没有这些控件」。
local MAP_BUTTONS = { "WorldMapFrameHomeButton", "WorldMapFrameOverflowButton" }

--- 「地图 + 任务」合并窗（1.60）右侧任务栏的**内部件**（11-14 作者："美化还需要进一步处理"）。
---
--- 实机结构（QuestMapFrame 330×506）：
---   · **3 颗匿名 55×55 侧页签**（任务 / 事件 / 图例，`common-sidetab*`）；
---   · `QuestScrollFrame` 308×468（列表）：搜索 EditBox + `QuestLogCount` + 任务行
---     （**289×22 Button，底图就是整行的 `common-button-list-collapseExpand`**）+ 细滚动条；
---   · 详情页 `QuestMapDetailsScrollFrame`；图例页 `MapLegendScrollFrame`。
---
--- 只给 QuestMapFrame / 列表 / 详情挂底板不够：行还是暴雪整行底图、侧页签还是金框、
--- `QuestLogCount` 还挂着搜索框那圈边。这里按**同一套语言**补齐（与组队窗 / 角色窗一致）：
---   ① 任务栏 chrome 族 → 每趟写 α0（换页会把 alpha 抬回来）；
---   ② 侧页签 → `Skin:SideTabArt`（金框四件褪掉、页签上 Skin:Tab —— 全仓统一口径）；
---   ③ 任务行 → `Skin:Button`（剥掉整行底图 + 我们的底板 + 悬停抬亮；老行会被列表回收，幂等）；
---   ④ 搜索框 → `Skin:EditBox`（放大镜保留）。
local QUEST_ART = {
    "quest%-log%-frame", "quest%-log%-main%-background", "quest%-log%-gradient",
    "quest%-log%-frame%-devider", "quest%-details%-backgrounds",
    "campaign%-quest%-log%-lorebackground", "quest%-sharing%-quest%-log%-",
    "storyheader%-", "common%-search%-border%-",
}

--- 任务列表头的折叠钮（`CollapseButtonTemplate`，运行期 SetAtlas plus/minus）和任务行的
--- **追踪选择框**（`QuestLogTrackCheckboxTemplate` 是 Frame，不是 CheckButton）：暴雪只在
--- `RefreshTitleButton` 按 tracked 显隐勾号，勾选图标的可见性归暴雪；我们只
--- 压 ticksquare 底图 / 高亮、给勾号染主题 edge、垫一块薄底板，不接管显隐。
local QUEST_CHECK_ART = { "questlog%-icon%-ticksquare" }
local function StyleQuestCheckbox(box)
    if not box or type(box.GetRegions) ~= "function" then return end
    Skin:FadeAtlasBackdrop(box, QUEST_CHECK_ART, 0, 0)
    local mark = box.CheckMark
    if mark and type(mark.SetVertexColor) == "function" then
        local W = ns.Widget
        local r, g, b
        if W and W.PaletteColor then r, g, b = W:PaletteColor("edge") end
        -- `W and W:PaletteColor(...) or nil` 会把 r,g,b 多值截成只有 r ⇒ g/b 为 nil ⇒
        -- SetVertexColor(r,nil,nil,1) 被 pcall 吞掉，勾号永远停在暴雪白 (1,1,1)。
        if r then pcall(mark.SetVertexColor, mark, r, g, b, 1) end
    end
    Skin:ControlBg(box, { thickness = 1, bgAlpha = 0.45 })
end

--- 稳定引用（`Widget:PollWatch` 按函数身份去重）。
local function StyleQuestPane()
    if not M.active then return end
    Skin.With("worldmap", function()
        local qm = Skin:Need("QuestMapFrame")
        if not qm then return end
        Skin:FadeAtlasBackdrop(qm, QUEST_ART, nil, 0)   -- ① chrome 族，每趟写 α0
        -- 公共遍历（`Skin:WalkFrames`）：每帧拿到自己的 atlas 集合与类型，按件分派。
        Skin:WalkFrames(qm, { depth = 4 }, function(frame, atlases)
            local kind = select(2, pcall(frame.GetObjectType, frame))
            -- ② 侧页签：匿名件，按 `common-sidetab` 认脸
            if Skin:AtlasMatch(atlases, { "^common%-sidetab$" }) then
                pcall(Skin.SideTabArt, Skin, frame, 1)
                return "stop"
            end
            if kind == "EditBox" then
                -- ④ 搜索框
                pcall(Skin.EditBox, Skin, frame)
                return "stop"
            end
            if kind == "Button" then
                -- ③ 任务行：底图（NormalTexture）就是整行的 collapseExpand
                local nt = Skin:TexOf(frame, "GetNormalTexture")
                local okA, a = false, nil
                if nt then okA, a = pcall(nt.GetAtlas, nt) end
                if okA and type(a) == "string"
                    and string.contains(a:lower(), "common%-button%-list%-collapseexpand") then
                    pcall(Skin.Button, Skin, frame, { bgAlpha = 0.5, inset = 2 })
                end
            end
        end)
        -- 行池（EventScrollFrame + framePool）：Contents 的子帧换页/滚动都会重建，按字段认脸补扫，
        -- 不能靠上面的静态深扫一次做完。折叠钮走通用原语（plus/minus 语义留着），勾选框单独处理。
        local list = Skin:Need("QuestScrollFrame")
        local contents = list and list.Contents
        if contents and ns.Widget and ns.Widget.ChildrenOf then
            local okC, kids = ns.Widget:ChildrenOf(contents)
            if okC and kids then
                for i = 1, #kids do
                    local row = kids[i]
                    -- Contents 里混着 header / 任务行 / objective / StoryHeader 多种模板，字段访问一律 pcall，
                    -- 任一行的怪字段都不许中断整轮扫描（否则后面的勾选框全漏）。
                    local okD, collapse = pcall(function() return row.CollapseButton end)
                    if okD and collapse then pcall(Skin.DisclosureButton, Skin, collapse, { bgAlpha = 0.55 }) end
                    local okB, checkbox = pcall(function() return row.Checkbox end)
                    if okB and checkbox then pcall(StyleQuestCheckbox, checkbox) end
                end
            end
        end
        -- 详情页两颗互斥选择按钮（目的地 / 路径点）：图标在 .Icon 字段上，Skin:Button 会保住。
        local details = Skin:Need("QuestMapFrame.DetailsFrame")
        if details then
            for _, key in ipairs({ "DestinationMapButton", "WaypointMapButton" }) do
                local btn = details[key]
                if btn then pcall(Skin.Button, Skin, btn, { bgAlpha = 0.6, thickness = 1 }) end
            end
        end
    end)
end

-- 地图上的下拉（追踪筛选等）：1.60 实测 2 颗匿名现代 DropdownButton，LoD + 切页新生。
-- 走通用漏斗按 atlas 认脸补底板 + V 形；与边框纠回同一条 1 秒轮询补扫新生的按钮。
local function StyleMapDropdowns()
    if not M.active then return end
    local wm = Skin:Need("WorldMapFrame")
    if not wm then return end
    Skin.With("worldmap", function()
        Skin:DropdownsIn(wm, { depth = 8 })
    end)
end

local function SkinQuestMap()
    M:Dress("QuestMapFrame", { panel = { bgAlpha = 0.96 } })

    -- 详情面板里全是按钮（奖励、难度、坐标…），要整层扫；任务列表只有滚动条 ——
    -- 列表行本身也是按钮，深扫会把它们全成底板，所以那一步留在调用点上明写。
    local details = Skin:Need("QuestMapFrame.DetailsFrame") or Skin:Need("QuestMapFrameDetailsFrame")
    if details then
        M:Dress(details, { panel = { bgAlpha = 0.96 }, deep = true })
    end

    local list = Skin:Need("QuestScrollFrame")
    if list then
        M:Dress(list, { panel = { bgAlpha = 0.96 } })
        M:SkinScrollsIn(list)
    end
    -- 图例列表：与任务列表同族的具名全局，只有滚动条要收。
    local legend = Skin:Need("MapLegendScrollFrame")
    if legend then M:SkinScrollsIn(legend) end

    -- 任务栏内部件（侧页签 / 任务行 / 搜索框 / chrome 族）：立刻来一趟 + 2 秒复检。
    StyleQuestPane()
    local qm = Skin:Need("QuestMapFrame")
    if qm and ns.Widget and ns.Widget.PollWatch and ns.Widget:Readable(qm) then
        ns.Widget:PollWatch(qm, StyleQuestPane, 2)
    end
end

-- 边框层「压过又回来」的纠回：BorderFrame 自己 3 张 Texture 实测 α1.00，NineSlice 9 张 α0。
-- 旧做法压 α0 会被最大化 / 最小化重设回来，且 Fade 的 hidden 旁表标记还在 ⇒ 早退纠不回。
-- 现按 NDui 做法直接 Hide 这些 region（Hide 不受贴图重设影响），Aurora 延后一帧的口径保留。
-- **绝不整层 Hide BorderFrame**：1035x534 全窗容器，下面挂着 11 个子控件（含关闭钮）。
--- NDui（WorldMapFrame.lua:11）做法：边框 region 直接 Hide()，不是压 alpha。
--- 暴雪最大化 / 最小化会重设贴图内容与 alpha，但不会 Show 回来 —— Hide 从机制上免疫回潮，
--- 无需给每张贴图挂 post-hook。绝不对 BorderFrame 整层或其子控件下手（地图画布 / 关闭钮挂在下面）。
--- 保留轮询只兜换布局 / 换对象；两轮实机验收通过后摘（作者 2026-12-08 口径）。
local function HideBorderRegion(reg)
    if not reg then return end
    local ok, shown = pcall(reg.IsShown, reg)
    if ok and shown then pcall(reg.Hide, reg) end
end

local function RestyleBorderFrame()
    local bf = Skin:Need("WorldMapFrame.BorderFrame")
    if not bf then return end
    local ok, regions = pcall(function() return { bf:GetRegions() } end)
    if ok then
        for _, reg in ipairs(regions) do
            local okT, ty = pcall(reg.GetObjectType, reg)
            if okT and ty == "Texture" then HideBorderRegion(reg) end
        end
    end
    local nine = bf.NineSlice
    if nine then HideBorderRegion(nine) end
    -- 肖像：挂在 `BorderFrame.PortraitContainer` 上（不在 BorderFrame 自己的 region 里），
    -- 最大化 / 最小化换边框布局时暴雪会把它重新铺回来。`FadeHold` 每趟重写 α0，所以放进这趟轮询；
    -- 标记已存在，重复调用不会再挂一条 ShowWatch。
    local wm = _G.WorldMapFrame
    if wm then pcall(Skin.HidePortraits, Skin, wm) end
end

local borderEventsHooked = false
local function RestyleBorderFrameLater()
    -- 事件在 Minimize/Maximize 顶部发，暴雪自己的重锚/重贴还在后面 ⇒ 延后一帧才落得住。
    local after = _G.C_Timer and _G.C_Timer.After
    if after then pcall(after, 0, RestyleBorderFrame) else RestyleBorderFrame() end
end

local function EnsureBorderEvents(wm)
    if borderEventsHooked or not wm then return end
    local ER = _G.EventRegistry
    if not ER or type(ER.RegisterCallback) ~= "function" then return end
    local ok = pcall(function()
        ER:RegisterCallback("WorldMapMinimized", function() RestyleBorderFrameLater() end, wm)
        ER:RegisterCallback("WorldMapMaximized", function() RestyleBorderFrameLater() end, wm)
    end)
    borderEventsHooked = ok
end

local function SkinWorldMap()
    local wm = Skin:Need("WorldMapFrame")
    if not wm then return end

    -- 两条都不走 window 档：地图画布和它的标点是内容，不能连 region 一起剥掉。
    M:Dress("WorldMapFrame", { panel = { bgAlpha = 0.96 } })
    -- **不给 BorderFrame 铺整窗底板**：它是 1035x534 全窗容器，铺 α0.96 会盖住地图画布。
    -- 窗口边框由 WorldMapFrame 的 panel 提供；BorderFrame 自己那 3 张原生 Texture 已由
    -- Skin:Strip 的容器特判压掉，11 个子控件（含关闭钮）原样保留。这里只登记查找。
    Skin:Need("WorldMapFrame.BorderFrame")
    M:Dress(MAP_BUTTONS, { as = "button", control = { thickness = 1 } })

    -- 关闭按钮保留自己的字形：那是我们的图，不是被压平的底板。
    -- `WorldMapFrameCloseButton` 与 `WorldMapFrame.BorderFrame.CloseButton` 是同一对象
    -- （`$parentCloseButton` 模板展开，静态快照 grep 不到）；点路径首选、全局名兜底。
    -- 旧结论"没有这个全局名"是错的：X 看不见是 Strip 把整个容器 Fade 成 α0，连坐吞掉子控件。
    local close = Skin:Need("WorldMapFrame.BorderFrame.CloseButton")
        or Skin:Need("WorldMapFrameCloseButton")
    Skin:CloseButton(close)

    -- 右上角的两颗斜箭头（maximize / minimize）在 BorderFrame 上，不在 WorldMapFrame 上；
    -- 1.60 它们带 `RedButton-Expand*` / `RedButton-Condense*` 签名。
    Skin:MaximizeMinimizeFrame(Skin:Need("WorldMapFrame.BorderFrame.MaximizeMinimizeFrame"))

    -- 肖像在世界地图的 `BorderFrame.PortraitContainer`（1×1 宿主 + 62×62 徽记 + 58×58 遮罩），
    -- 既不是 BorderFrame 自己的 region，地图又没走 window 档 ⇒ 必须在这里显式剥一次。
    -- `HidePortraits` 内部会读 `frame.BorderFrame`，并在窗口每次显示时补一刀。
    Skin:HidePortraits(wm)

    SkinQuestMap()

    -- 边框贴图改 Hide() 后不受贴图重设影响；2s 轮询只兜换布局 / 换对象，EventRegistry 兜最大化事件。
    RestyleBorderFrame()
    if ns.Widget and ns.Widget.PollWatch then ns.Widget:PollWatch(wm, RestyleBorderFrame, 2) end
    EnsureBorderEvents(wm)

    -- 下拉按钮：Apply 一趟 + 显示期轮询兜住切页/重建新生的按钮；箭头自己的 SetAlpha/SetAtlas
    -- post-hook 当场压回，轮询降到 1s 只做新生扫描。菜单打开期间另有 System.lua 的 0.1s 复压兜底。
    StyleMapDropdowns()
    if ns.Widget and ns.Widget.PollWatch then ns.Widget:PollWatch(wm, StyleMapDropdowns, 1) end
end

M:Panel("worldmap", {
    label = "世界地图",
    group = "地图",
    apply = SkinWorldMap,
    frames = {
        "WorldMapFrame", "WorldMapFrame.BorderFrame",
        "WorldMapFrame.BorderFrame.CloseButton", "WorldMapFrameHomeButton", "WorldMapFrameOverflowButton",
        "WorldMapFrame.BorderFrame.MaximizeMinimizeFrame",
        "QuestMapFrame", "QuestMapFrame.DetailsFrame", "QuestScrollFrame", "MapLegendScrollFrame",
    },
})

M:OnEvent("WORLD_MAP_UPDATE", function()
    M:Apply(M.byKey.worldmap)
    -- 地图更新常伴随边框布局重贴；Apply 是同步的，再排一帧收尾。
    RestyleBorderFrameLater()
end)

-- 飞行点地图：本客户端飞行图是核心 FrameXML 的 `TaxiFrame`，不是 `FlightMapFrame`
-- （没有 Blizzard_FlightMap 包、`_G.FlightMapFrame` = nil；`TaxiFrame` / `TaxiRouteMap` /
-- `TaxiButton1..14` 实机都在）。
-- 航线图不是 `TaxiRouteMap` 画的，是客户端渲染进 `TaxiFrame.InsetBg` 这张贴图的
-- （`SetTaxiMap(self.InsetBg)`）⇒ 被通用 window+deep 档当装饰剥掉后整页黑。
-- 两条动作缺一不可：① `strip.keep` 豁免那张贴图；② 剥完显式抬回 α1（本会话已被上一版剥过，
-- Fade 的"隐藏一次"旁表还挂着，光靠豁免不会自己回来）。
--
-- 上面两句只在登录 / Apply 那一趟成立；窗口是事件打开的 —— 暴雪在 `TAXIMAP_OPENED` 里
-- `SetTaxiMap(InsetBg)` 并重设边框布局，之后航线图可能被压回 α0、装饰被抬回 α1。
-- 做法照 RestyleBorderFrame：**每趟都写** + 事件延后一帧 + 显示期轮询。
-- 装饰点名不用 atlas 名单（没有可离线确认的实名），改走 `Skin:ReassertHidden` ——
-- 只重压"我们已压过、带 hidden 标记"的那些，内容贴图与自建美术天然不在内。
local function RestyleTaxiFrame()
    local tf = Skin:Need("TaxiFrame")
    if not tf then return end
    local mapTex = tf.InsetBg
    if mapTex and type(mapTex.SetAlpha) == "function" then
        pcall(mapTex.SetAlpha, mapTex, 1)
    end
    if type(Skin.ReassertHidden) == "function" then Skin:ReassertHidden(tf, 3) end
end

local function RestyleTaxiFrameLater()
    -- 事件在 `TaxiFrame_OnEvent` 顶部发，`SetTaxiMap` / 重锚还在后面 ⇒ 延后一帧才落得住。
    local after = _G.C_Timer and _G.C_Timer.After
    if after then pcall(after, 0, RestyleTaxiFrame) else RestyleTaxiFrame() end
end

local function SkinFlightMap()
    local tf = Skin:Need("TaxiFrame")
    if not tf then return end
    local mapTex = tf.InsetBg
    M:Dress(tf, {
        window = true,
        -- 正文凹槽：本客户端 `TaxiFrame` 只有 `InsetBg` 这张**航线图贴图**，没有 `.Inset` / `TaxiFrameInset`
        -- （`Blizzard_UIPanels_Game/Shared/TaxiFrame.lua` 里 `InsetBg` 是 Texture parentKey），
        -- 所以 `Skin:InsetWell` 在现客户端是 no-op；写上是为了窗口语言统一，将来客户端加回 inset 自动生效。
        inset  = true,
        panel  = { bgAlpha = 0.96 },
        strip  = mapTex and { keep = function(region) return region == mapTex end } or nil,
    })
    RestyleTaxiFrame()
    -- 显示期兜底：PollWatch 只在窗口显示时可读时才回调，藏着的时候一拍都不跑。
    if ns.Widget and ns.Widget.PollWatch then ns.Widget:PollWatch(tf, RestyleTaxiFrame, 1) end
    return true
end

M:Panel("flightmap", {
    label = "飞行点地图",
    group = "地图",
    apply = SkinFlightMap,
    frames = { "TaxiFrame" },
})

M:OnEvent("TAXIMAP_OPENED", function()
    -- 档被玩家关掉时别去碰它的框（`M:Apply` 自己会早退，但后面的纠回是直写的）。
    if not (M.byKey.flightmap and M:IsEnabled("flightmap")) then return end
    M:Apply(M.byKey.flightmap)
    RestyleTaxiFrameLater()
end)
