-- Modules/Minimap/Drawer.lua
-- 小地图「LDB 抽屉」：把 LibDBIcon 那批第三方图标收进一个 6 列飞出面板，点一下就触发原插件。
--
-- 为什么不是"搬框"：本仓硬规矩是不 SetParent 别人的框、不替别人排版（Rurutia 那课）。
-- 这里改成"读数据 + 代点"：
--   · 名单来自 `LibStub("LibDBIcon-1.0").objects`（每项带 `dataObject.icon / OnClick /
--     OnTooltipShow`），不是我们自己维护的插件名单；
--   · 点击时按 LDB 契约调 `dataObject.OnClick(button, mouseButton)` —— 这正是 LibDBIcon
--     自己那颗小地图按钮在做的事，我们只是换了个入口；
--   · 小地图上那批图标由 Buttons.lua 的收录逻辑压掉（登记进客户端隔间 + Hide），
--     抽屉是**第二条**入口，不改变收纳行为。不含 LibDBIcon 的插件（直接往
--     `AddonCompartmentFrame:RegisterAddon` 登记的那些）仍走客户端自己的隔间按钮。
--
-- 2026-12-08 实机修正：**本客户端没有 LibDBIcon**（`/mui minimapdrawer probe` → `LibDBIcon=没有`），
-- 第三方图标全是插件自己往 `AddonCompartmentFrame:RegisterAddon(...)` 登记的（TOC 的
-- `## AddonCompartmentFunc` 那条路）。所以名单有第二个来源：隔间注册表
-- `AddonCompartmentFrame.registeredAddons`（条目带 `text / icon / func`）。
-- 那边同样只"读数据 + 代点"，不建代理去点别人的按钮、不搬框：
-- 点击就是调条目自己的 `func(按钮, 鼠标键)` —— 客户端点隔间里的按钮时做的也是这一句。
--
-- 面板每次打开都重建行：图标数量/顺序会随插件加载变化，缓存一份反而会显示过期条目。
--
-- 2026-12-08 第二次实机修正：隔间注册表只有 1 条（无限工坊）。也就是说本机真正"散在小地图边缘"
-- 的第三方图标既不在 LibDBIcon（这台没装/没加载），也没登记隔间 —— 它们是插件自己
-- `CreateFrame` 挂到 `Minimap` 上的。于是补第三路：**扫结构**（`Minimap`/`MinimapCluster` 的子框，
-- 有 OnClick、不是暴雪那几颗、不是我们的），按用户点名的做法处理 ——
-- 「代理按钮 + 压 alpha」：真框一个字节都不搬，只 alpha 0 + `EnableMouse(false)`（原值记在
-- 我们自己的弱键旁表里，关模块时还原），抽屉里点代理行时转调 `真框:Click(鼠标键)`。
--
-- 2026-12-27 实机修正：① 暴雪 `MinimapBackdrop.ExternalEventURLButton` 只有 parentKey、无 name，
-- 名字白名单全判不到，曾被 LabelOf 叫成「MinimapBackdrop 的按钮」误收 ⇒ 改按对象身份排除；
-- ② 同一个插件常同时有隔间条目和自建小地图按钮（QuMiWu「去迷雾」+ QuMiWuMinimapButton、
-- WoWBridge「无限工坊 · 开发组件」+ WoWBridgeMinimapButton）⇒ 用 C_AddOns 目录名/本地化标题
-- 归到同一插件键，按 LDB > 隔间 > 散落只留一列，隔间 text 的颜色码也一并剥离。

local ADDON_NAME, ns = ...

local Widget = ns.Widget
local Secrets = ns.Secrets
local Scheduler = ns.Scheduler
local EventBus = ns.EventBus

local M = { name = "MinimapDrawer" }
ns.MinimapDrawer = M

local COLS      = 6
local CELL      = 24
local GAP       = 4
local PAD       = 8
local HEADER    = 20
local MAX_ROWS  = 8

local button      -- 兜底入口（没有暴雪收纳按钮时才用；有收纳按钮时被透明覆盖层取代）
local overlay     -- 盖在暴雪「插件收纳」按钮上的透明入口（2026-12-08 合并：不再并排多一颗 ▦）
local compartmentMousePrior
local Anchor      -- 前向声明：Layout 在它定义之前就要用（写成全局 nil 会静默掉锚点）
local AnchorTick  -- 同上：2 秒轮询在它定义之前就已经在跑
local panel
local catcher
local rows = {}   -- 复用的行按钮
local entries = {}  -- 本次打开时的数据对象快照

local function DB()
    local root = ns:DB()
    local m = root.minimap
    if type(m) ~= "table" then m = {} root.minimap = m end
    if m.drawer == nil then m.drawer = true end
    if m.drawerScatter == nil then m.drawerScatter = true end
    return m
end

local function On()
    -- 不读 M.active：Core 只在"模块开始跑"之后才置它，而 Sync 在 PLAYER_LOGIN 就可能被调；
    -- 关掉模块时 Core 会走 SetEnabled(false) 把入口收掉，所以这里只看设置与 Minimap 模块。
    if DB().drawer == false then return false end
    local minimap = ns:GetModule("Minimap")
    if minimap and minimap.active == false then return false end
    return true
end

local function LibDBIcon()
    local stub = _G.LibStub
    if type(stub) ~= "table" then return nil end
    local get = stub.GetLibrary
    if type(get) == "function" then
        local ok, lib = pcall(get, stub, "LibDBIcon-1.0", true)
        if ok and type(lib) == "table" then return lib end
    end
    -- 兜底：直接看库注册表（`GetLibrary` 在某些 LibStub 变体上会因 silent 语义返回 nil）。
    local libs = stub.libs
    if type(libs) == "table" and type(libs["LibDBIcon-1.0"]) == "table" then
        return libs["LibDBIcon-1.0"]
    end
    return nil
end

local FALLBACK_ICON = "Interface\\Icons\\INV_Misc_QuestionMark"

--- `Interface\Minimap\` 是暴雪罗盘 / 遮罩 / 边框 / 追踪装饰的专属目录，
--- 插件图标不会住在这里；扫到这种素材基本可断定是暴雪自带子件，不是第三方图标。
--- 1.60 实机采样（2026-12-26）：暴雪小地图按钮模板把圆形底图 / 边框 / WHITE8X8
--- 白块画成**数字 fileID**，`GetTexture()` 不回路径，只靠字符串前缀完全认不出来
--- ⇒ 原先 `FirstTexture` 总把第一张模板底图当插件图标，抽屉里一排白块 / 黑块 / 黄加号。
--- 这些 ID 跨版本会变，所以已知的由 `GetFileIDFromPath` 运行时补齐，另三条是本机实测常驻。
local blizzardFileIDs = nil
local function IsBlizzardFileID(id)
    if type(id) ~= "number" then return false end
    if not blizzardFileIDs then
        blizzardFileIDs = {
            [136467] = true,  -- 圆形底图/遮罩（Lycheepedia / ProfCraftProfit / QuMiWu 等共用）
            [136477] = true,  -- 圆形边框/高亮
            [136106] = true,  -- MinimapBackdrop 子件底图
        }
        if type(_G.GetFileIDFromPath) == "function" then
            local paths = {
                "Interface\\Buttons\\WHITE8X8",
                "Interface\\Minimap\\MiniMap-TrackingBorder",
                "Interface\\Icons\\INV_Misc_QuestionMark",
            }
            for i = 1, #paths do
                local ok, fid = pcall(_G.GetFileIDFromPath, paths[i])
                if ok and type(fid) == "number" then blizzardFileIDs[fid] = true end
            end
        end
    end
    return blizzardFileIDs[id] == true
end

local function IsBlizzardMinimapAsset(asset)
    if type(asset) == "number" then return IsBlizzardFileID(asset) end
    if type(asset) ~= "string" then return false end
    if asset == FALLBACK_ICON then return true end
    return asset:find("^Interface\\Minimap\\") ~= nil
        or asset:find("^Interface\\Glues\\") ~= nil
        or asset:find("^UI%-HUD%-Minimap") ~= nil
end

--- 拿不到素材时不画问号：问号会让"读不到图标"看起来像"插件图标坏了"。
--- 改成主题色半透明方块，配合 `scan` 的「图标=无」一眼能分清是哪一条。
local function SetPlaceholderIcon(texture)
    local r, g, b = 0.55, 0.60, 0.68
    local color = ns.Color
    if type(color) == "table" and type(color.GetEdge) == "function" then
        local ok, cr, cg, cb = pcall(color.GetEdge, color)
        local nr, ng, nb = Secrets.Number(cr), Secrets.Number(cg), Secrets.Number(cb)
        if ok and nr and ng and nb then r, g, b = nr, ng, nb end
    end
    if type(texture.SetColorTexture) == "function" then
        pcall(texture.SetColorTexture, texture, r, g, b, 0.35)
    else
        pcall(texture.SetTexture, texture, nil)
    end
end

--- 客户端隔间注册表。条目字段按客户端实际给的取（`text / icon / func` 是文档口径，
--- 另外几个名字当兜底 —— 同一个字段在不同客户端版本换过名，取到哪个算哪个）。
local function CompartmentFrame()
    local frame = _G.AddonCompartmentFrame
    if type(frame) ~= "table" then return nil end
    return frame
end

--- 素材是哪一档（诊断用：`fileID` / `atlas` / `路径` / `无`）。
local function AssetKind(icon)
    if type(icon) == "number" then return "fileID" end
    if type(icon) == "string" and icon ~= "" then
        if icon:match("^%d+$") then return "fileID（字符串）" end
        if icon:find("[/\\]") or icon:find("%.blp$") or icon:find("%.tga$") then return "路径" end
        return "atlas"
    end
    return "无"
end

--- 把一颗图标的素材画到我们自己的纹理上。三种形态都要吃：
---   · **fileID（数字）**：1.60 里 `SetTexture(fileID)` 是主流写法，`GetTexture()` 就回这个数字；
---   · **atlas 名**：`SetTexture` 认不了，必须 `SetAtlas`，而 `SetAtlas` 收到错名字**不报错只画空**，
---     所以先用 `C_Texture.GetAtlasInfo` 问一句它在不在；
---   · **文件路径**：`SetTexture` 直接吃。
--- 都拿不到才退回问号图标（宁可看见一个问号，也不要一个空框）。
local function SetEntryIcon(texture, icon)
    if type(icon) == "number" then
        local ok = pcall(texture.SetTexture, texture, icon)
        if ok then return end
        SetPlaceholderIcon(texture)
        return
    end
    if type(icon) ~= "string" or icon == "" then
        SetPlaceholderIcon(texture)
        return
    end
    if icon:match("^%d+$") then
        -- 有些插件把 fileID 存成字符串（存档里读回来的就是这种），`SetTexture("134400")` 不吃。
        return SetEntryIcon(texture, tonumber(icon) or icon)
    end
    if icon:find("[/\\]") or icon:find("%.blp$") or icon:find("%.tga$") then
        local ok = pcall(texture.SetTexture, texture, icon)
        if ok then return end
        SetPlaceholderIcon(texture)
        return
    end
    -- 其余一律当 atlas 名：先确认存在（`GetAtlasInfo` 拿不到就说明不是 atlas，别画空框）。
    local api = _G.C_Texture
    local exists = false
    if type(api) == "table" and type(api.GetAtlasInfo) == "function" then
        local okInfo, info = pcall(api.GetAtlasInfo, icon)
        exists = okInfo and info ~= nil
    end
    if exists then
        local ok = pcall(texture.SetAtlas, texture, icon)
        if ok then return end
    end
    local ok = pcall(texture.SetTexture, texture, icon)
    if ok then return end
    SetPlaceholderIcon(texture)
end

-- ------------------------------------------------- 散落按钮（不用 LibDBIcon 的插件）
--
-- 有一批插件（本机的 Questie / Polestar / DungeonMaster / WoWBridge / QuestChainTip / OpenMap …）
-- 自己 `CreateFrame` 一颗按钮挂在小地图上，既不在 `LibDBIcon.objects` 里、也没进隔间注册表，
-- 所以"按库名单收"永远收不到它们。这一路改成**看结构**：扫 `Minimap` / `MinimapCluster`
-- 的子树，凡是"能点、有贴图、尺寸像图标、不是暴雪自己那几颗、也不是我们自己的"就算第三方图标。
-- 处理方式仍是"代理 + 压 alpha"：真框不搬、不 SetParent、不写它的字段（旁表记原值），
-- 只是 alpha 压到 0 + 关掉鼠标命中；点击由抽屉里的代理行转调它自己的点击脚本。
--
-- 2026-12-25 报障「收纳里少了几个插件」，复核出原来那版的四个漏斗：
--   ① 只看 `Minimap` / `MinimapCluster` 的**第一层直接子框**（`Walk` 不递归）——
--      挂在 `MinimapBackdrop`、`MinimapContainer`、或者插件自己的小容器里的图标全漏；
--   ② 必须是 `IsObjectType(frame,"Button")` 且脚本槽就叫 `OnClick` ——
--      自绘成 `Frame` 里写 `OnMouseUp` 的那批（无障碍按钮/贴图式图标）全漏；
--   ③ 只认"父级是小地图那两颗"的结构 —— 挂在 `UIParent` 上、只把锚点指到小地图的图标
--      （不少插件这么写，因为不想被小地图的缩放/遮罩影响）一颗都扫不到；
--   ④ 名字白名单只有 13 条，`QueueStatusButton` / `MicroMenu` 这类会被当成第三方收进来。
-- 现在分成两趟：**近扫**（子树递归，够便宜，进 2 秒纠偏轮询）与**全扫**（`EnumerateFrames`
-- 里按"锚点指向小地图"再捞一遍，贵，只在登录、开面板、`/mui minimapdrawer deep` 时跑）。
--
-- 收不到的判据一律给理由，`/mui minimapdrawer miss` 会逐颗印出来 —— 下次再报"少了插件"，
-- 先看那行理由（没贴图 / 尺寸太大 / 没有点击脚本 / 认成暴雪），不用再猜。

local BLIZZARD_MINIMAP = {
    -- 缩放 / 罗盘 / 底图
    MinimapZoomIn = true, MinimapZoomOut = true, MinimapNorthTag = true,
    Minimap = true, MinimapCluster = true, MinimapContainer = true,
    MinimapBackdrop = true, MinimapBorder = true, MinimapBorderTop = true,
    MinimapCompassTexture = true, MinimapCompassTextureUnderlay = true,
    MinimapButtonFrame = true, MinimapIndicatorFrame = true,
    -- 追踪 / 邮件 / 时钟 / 坐标 / 区域文字
    MiniMapTracking = true, MiniMapTrackingButton = true, MiniMapTrackingFrame = true,
    MiniMapMailFrame = true, MiniMapMailIcon = true,
    GameTimeFrame = true, TimeManagerClockButton = true,
    ZoneTextButton = true, PlayerCoords = true, BorderTop = true,
    -- 难度 / 制造订单 / 着陆页 / 活动链接 / 收纳
    MiniMapInstanceDifficulty = true, GuildInstanceDifficulty = true,
    MiniMapCraftingOrderFrame = true, MinimapInstanceDifficulty = true,
    ExpansionLandingPageMinimapButton = true, AddonCompartmentFrame = true,
    ExternalEventURLButton = true, StaticOverlayTexture = true,
    -- 排队状态 / 微型菜单（这两颗我们自己画，别当第三方收）
    QueueStatusButton = true, QueueStatusFrame = true, MicroMenu = true,
    IndicatorFrame = true,
    -- 1.60 实际框名（framexml-source/Blizzard_Minimap 里核出来的）
    MinimapZoneText = true, MinimapMailFrame = true,
    MiniMapCraftingOrderIcon = true,
}

--- "别收进来"的强判据（**不含**小地图那四棵根）：无名框挂在它们下面就算暴雪自带的子件。
--- 根级不能进来 —— LibDBIcon / Questie 那批就是小地图的直接子框，排掉等于把整个功能废掉。
local BLIZZARD_STRICT = {
    AddonCompartmentFrame = true, GameTimeFrame = true, TimeManagerClockButton = true,
    ExternalEventURLButton = true, StaticOverlayTexture = true,
    MiniMapMailFrame = true, MiniMapMailIcon = true, MinimapMailFrame = true,
    MiniMapCraftingOrderFrame = true, MiniMapCraftingOrderIcon = true,
    MiniMapInstanceDifficulty = true, GuildInstanceDifficulty = true,
    MinimapInstanceDifficulty = true, IndicatorFrame = true,
    ExpansionLandingPageMinimapButton = true, QueueStatusButton = true,
    MinimapZoneText = true, ZoneTextButton = true, PlayerCoords = true,
    MinimapCompassTexture = true, MinimapCompassTextureUnderlay = true,
    MinimapBorder = true, MinimapBorderTop = true, BorderTop = true,
}

--- 小地图那四棵根：插件图标就挂在它们下面，绝不能当"暴雪祖先"把整棵子树排掉。
local MAP_ROOT_NAMES = {
    Minimap = true, MinimapCluster = true, MinimapContainer = true, MinimapBackdrop = true,
}

--- 暴雪控件的命名模式（1.60 小地图子树里还有大量没进白名单的内置件）。
--- 只用于**排除**，不用于收录：插件按钮极少以这些前缀命名。
local BLIZZARD_NAME_PATTERNS = {
    "^Mini[mM]ap", "^GameTime", "^TimeManager", "^AddonCompartment", "^QueueStatus",
    "^ExpansionLanding", "^ExternalEventURL", "^StaticOverlay", "^IndicatorFrame",
    "^GuildInstance", "^ZoneText", "^SubZoneText", "^ObjectiveTracker", "^BNToast",
    "^WorldMap", "^MicroMenu", "^MinimapButtonCollect",
}

local function BlizzardNamePattern(name)
    if type(name) ~= "string" or MAP_ROOT_NAMES[name] then return false end
    for i = 1, #BLIZZARD_NAME_PATTERNS do
        if name:find(BLIZZARD_NAME_PATTERNS[i]) then return true end
    end
    return false
end

--- 往上六层的父框名（暴雪子件很多没有名字，只能看它挂在谁身上；原来只看两层漏掉深层的）。
--- 四棵小地图根不算暴雪祖先，否则挂在 Minimap 下的插件图标会被整棵排掉。
--- 自带 `GetName` 的 pcall（不借 `NameOf`：它就定义在这张表下面，写在这里会变成全局 nil）。
local function BlizzardParent(frame)
    local node = frame
    for _ = 1, 6 do
        if type(node) ~= "table" or type(node.GetParent) ~= "function" then return false end
        local ok, parent = pcall(node.GetParent, node)
        if not ok or type(parent) ~= "table" then return false end
        local okN, name = pcall(parent.GetName, parent)
        if okN and type(name) == "string" and name ~= "" then
            if BLIZZARD_STRICT[name] or BlizzardNamePattern(name) then return true end
        end
        node = parent
    end
    return false
end

local function NameOf(frame)
    if type(frame) ~= "table" or type(frame.GetName) ~= "function" then return nil end
    local ok, name = pcall(frame.GetName, frame)
    if ok and type(name) == "string" and name ~= "" then return name end
    return nil
end

--- 暴雪 XML 用 `parentKey` 而非 `name` 创建的小地图按钮（1.60 实机：
--- `Blizzard_Minimap/Mainline/Minimap.xml` 里 `MinimapBackdrop.ExternalEventURLButton`）。
--- 它 `GetName()` 为 nil，所有名字白名单都判不到，`LabelOf` 会回退成「MinimapBackdrop 的按钮」
--- 并被误收进抽屉。按对象身份直接排除，零误伤第三方图标。
local function IsBlizzardUnnamedChild(frame)
    local backdrop = _G.MinimapBackdrop
    if type(backdrop) ~= "table" then return false end
    return backdrop.ExternalEventURLButton == frame
end

local function IsObjectType(frame, kind)
    if type(frame) ~= "table" or type(frame.IsObjectType) ~= "function" then return false end
    local ok, value = pcall(frame.IsObjectType, frame, kind)
    if not ok then return false end
    return Secrets.Bool(value, false)
end

--- 这颗框上"能点"的脚本槽。`Button` 用 `OnClick`，自绘成 `Frame` 的图标常写 `OnMouseUp`。
--- 不再认单独的 `OnMouseDown`：暴雪的拖拽 / 按下态控件大量只挂这一个槽，误收率极高。
--- 返回槽名，取不到返回 nil。
local function ClickSlot(frame)
    if type(frame) ~= "table" or type(frame.GetScript) ~= "function" then return nil end
    local _, fn
    local ok
    ok, fn = pcall(frame.GetScript, frame, "OnClick")
    if ok and type(fn) == "function" then return "OnClick" end
    ok, fn = pcall(frame.GetScript, frame, "OnMouseUp")
    if ok and type(fn) == "function" then return "OnMouseUp" end
    return nil
end

--- 一张纹理"能画出来"的素材：atlas 名 / 贴图路径 / fileID（数字）。
--- 2026-12-25 实机判例：1.60 的插件图标大量走 `SetTexture(fileID)` 或 `SetAtlas(...)`，
--- 这两种情况下 `GetTexture()` 给的是**空串或 fileID 数字**，老代码按"必须是 string 且带路径"
--- 判 ⇒ 一律退回问号图标。所以这里按 atlas → 数字 → 字符串 的顺序取，拿不到才算没有。
local function TextureAsset(region)
    if type(region) ~= "table" then return nil, nil end
    local okA, atlas = pcall(region.GetAtlas, region)
    if okA and type(atlas) == "string" and atlas ~= "" and Secrets.CanRead(atlas) then
        return atlas, "atlas"
    end
    local okT, tex = pcall(region.GetTexture, region)
    if not okT or not Secrets.CanRead(tex) then return nil, nil end
    if type(tex) == "number" then return tex, "fileID" end
    if type(tex) == "string" and tex ~= "" then
        -- `GetTexture()` 对 atlas 贴图会给 atlas 名（跟路径长得不一样），这里按路径形态区分。
        if tex:find("[/\\]") or tex:find("%.blp$") or tex:find("%.tga$") then return tex, "路径" end
        return tex, "atlas"
    end
    return nil, nil
end

--- 框上第一张能画的纹理。只取素材本身，不持有别人的纹理对象。
--- `GetRegions` 是**多返回值**：`pcall(frame.GetRegions, frame)` 只能接到第一张，`#` 一个 userdata
--- 会抛或给 0 —— 必须先在闭包里收成表（`Widget:ChildrenOf` 是同一个坑的现成解）。
--- 2026-12-26：不再盲目取第一张（可能是高亮 / 边框 / 暴雪罗盘装饰）。
--- 先跳过 `Interface\Minimap\` 暴雪装饰与问号占位，全找完再退回问号（如实反映插件自带占位图）。
local function FirstTexture(frame)
    if type(frame) ~= "table" or type(frame.GetRegions) ~= "function" then return nil end
    local ok, regions = pcall(function() return { frame:GetRegions() } end)
    if not ok or type(regions) ~= "table" then return nil end
    local question = nil
    for i = 1, #regions do
        local region = regions[i]
        if IsObjectType(region, "Texture") then
            -- 1px 发丝线（WHITE8X8 画的方框边）不是图标
            local okW, w = pcall(region.GetWidth, region)
            local okH, h = pcall(region.GetHeight, region)
            w, h = okW and Secrets.Number(w) or nil, okH and Secrets.Number(h) or nil
            local hairline = w and h and w > 0 and h > 0 and (w <= 1.5 or h <= 1.5)
            local asset = not hairline and TextureAsset(region) or nil
            if asset ~= nil and not IsBlizzardMinimapAsset(asset) then
                if asset ~= FALLBACK_ICON then return asset end
                question = question or asset
            end
        end
    end
    return question
end

--- 图标可能画在**子框**的纹理上（外框只是个热区）。往下一层找，不限子框数量。
--- 返回素材与来源（"自身" / "子框"），诊断里要能分清。
local function IconAsset(frame)
    local asset = FirstTexture(frame)
    if asset ~= nil then return asset, "自身" end
    if type(frame) ~= "table" or type(frame.GetChildren) ~= "function" then return nil, nil end
    local ok, kids = pcall(function() return { frame:GetChildren() } end)
    if not ok or type(kids) ~= "table" then return nil, nil end
    local question = nil
    for i = 1, #kids do
        asset = FirstTexture(kids[i])
        if asset ~= nil then
            if asset ~= FALLBACK_ICON then return asset, "子框" end
            question = question or asset
        end
    end
    if question ~= nil then return question, "子框" end
    return nil, nil
end

--- 宽高（机密数字交 `Secrets.Number` 折成 nil —— 这个客户端里尺寸会被标机密）。
local function SizeOf(frame)
    local okW, w = pcall(frame.GetWidth, frame)
    local okH, h = pcall(frame.GetHeight, frame)
    return okW and Secrets.Number(w) or nil, okH and Secrets.Number(h) or nil
end

-- 第三方小地图图标的常见尺寸是 20–36px；6–96 太宽，会把暴雪的装饰条 / 小面板 / 提示框都捞进来。
local ICON_MIN, ICON_MAX = 12, 48

--- 判"这颗像不像第三方小地图图标"。返回 ok, 理由（理由是给 `miss` 诊断用的）。
local function LooksLikeIcon(frame, name, reasonOut)
    local function no(why)
        if reasonOut then reasonOut.why = why end
        return false
    end
    if type(frame) ~= "table" then return no("不是框") end
    if IsBlizzardUnnamedChild(frame) then return no("暴雪自带") end
    if name then
        if BLIZZARD_MINIMAP[name] or BlizzardNamePattern(name) then return no("暴雪自带") end
        if name:find("^LibDBIcon") or name:find("^MonetUI") then return no("我们自己/库") end
    end
    if BlizzardParent(frame) then return no("暴雪自带的子件") end
    if not ClickSlot(frame) then return no("没有点击脚本") end
    local w, h = SizeOf(frame)
    if not w or not h then return no("尺寸读不出") end
    if w < ICON_MIN or h < ICON_MIN then return no(("太小 %dx%d"):format(math.floor(w), math.floor(h))) end
    if w > ICON_MAX or h > ICON_MAX then return no(("太大 %dx%d"):format(math.floor(w), math.floor(h))) end
    local asset = IconAsset(frame)
    if asset == nil then return no("没有贴图") end
    if IsBlizzardMinimapAsset(asset) then return no("暴雪装饰贴图") end
    return true
end

--- 名字取不到时给个能认出来的标签：父框名 + 按钮。
local function LabelOf(frame, name)
    if name then return name end
    local ok, parent = pcall(frame.GetParent, frame)
    if ok and type(parent) == "table" then
        local pname = NameOf(parent)
        if pname then return pname .. " 的按钮" end
    end
    return "插件按钮"
end

--- 替我们点一下别人的图标。`Button` 走 C 侧 `Click`（会跑完整 OnClick + 自身状态机）；
--- 自绘成 `Frame` 的没有 `Click`，按它自己挂的脚本槽直接调 `OnMouseUp(frame, 鼠标键)`。
--- 两条都是"代点"，不搬框、不写别人的字段。
local function InvokeIcon(frame, slot, mouseButton)
    mouseButton = mouseButton or "LeftButton"
    if type(frame.Click) == "function" then
        local ok = pcall(frame.Click, frame, mouseButton)
        if ok then return true end
    end
    if type(frame.GetScript) == "function" then
        local slots = { slot, "OnMouseUp", "OnClick" }
        for i = 1, #slots do
            local name = slots[i]
            if name then
                local ok, fn = pcall(frame.GetScript, frame, name)
                if ok and type(fn) == "function" then
                    local okCall, err = pcall(fn, frame, mouseButton)
                    if okCall then return true end
                    return false, err
                end
            end
        end
    end
    return false, "这颗图标没有可用的点击脚本"
end

--- 小地图那几棵根：近扫从这里下去。
local function MapRoots()
    local t = {}
    local minimap = _G.Minimap
    if minimap then t[#t + 1] = minimap end
    local cluster = _G.MinimapCluster
    if cluster then t[#t + 1] = cluster end
    -- 老的 `MinimapBackdrop` / 容器级按钮：拿得到就一起走（拿不到不影响）。
    local backdrop = _G.MinimapBackdrop
    if backdrop then t[#t + 1] = backdrop end
    local container = cluster and cluster.MinimapContainer
    if container then t[#t + 1] = container end
    return t
end

local SCAN_DEPTH = 4
local SCAN_NODES = 800

--- 近扫：小地图子树里递归找（不靠名字，靠"能点 + 有贴图 + 尺寸像图标"）。
--- 命中一颗就不再往下钻它的子树（避免"外框 + 内按钮"算两条）。
local function ScanTree(roots, out, seen)
    local nodes = 0
    local function walk(node, depth)
        if depth > SCAN_DEPTH or nodes > SCAN_NODES then return end
        local ok, kids = Widget:ChildrenOf(node)
        if not ok or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local frame = kids[i]
            if type(frame) == "table" and not seen[frame] then
                seen[frame] = true
                nodes = nodes + 1
                local name = NameOf(frame)
                if LooksLikeIcon(frame, name) then
                    out[#out + 1] = { frame = frame, label = LabelOf(frame, name),
                        icon = IconAsset(frame), source = select(2, IconAsset(frame)),
                        slot = ClickSlot(frame) }
                else
                    walk(frame, depth + 1)
                end
            end
        end
    end
    for i = 1, #roots do walk(roots[i], 1) end
end

--- 这颗框的锚点是不是指着小地图那几棵根（对象比较，不靠名字）。
--- 2026-12-26：补一条距离门——全界面扫会把"锚到小地图但飘到屏幕另一头"的暴雪 UI 也捞进来，
--- 图标只可能贴在小地图一圈（偏移 ≤ 240px）；偏移是机密值时保守放行，不误杀。
local ANCHOR_RANGE = 240
local function AnchoredToMap(frame, roots)
    if type(frame) ~= "table" or type(frame.GetNumPoints) ~= "function" then return false end
    local okN, count = pcall(frame.GetNumPoints, frame)
    if not okN then return false end
    count = Secrets.Number(count) or 0
    if count <= 0 then return false end
    for i = 1, math.min(count, 4) do
        local ok, _, relTo, _, x, y = pcall(frame.GetPoint, frame, i)
        if ok and type(relTo) == "table" then
            for j = 1, #roots do
                if roots[j] == relTo then
                    local dx, dy = Secrets.Number(x), Secrets.Number(y)
                    if dx == nil or dy == nil or (math.abs(dx) <= ANCHOR_RANGE and math.abs(dy) <= ANCHOR_RANGE) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

--- 全扫：`EnumerateFrames` 里再捞一遍"父级不是小地图、锚点却指着小地图"的图标。
--- 比近扫贵一个数量级（本客户端约 1.5 万个框），所以只在登录 / 开面板 / 手工 `deep` 时跑。
local function ScanAllFrames(roots, out, seen)
    if type(_G.EnumerateFrames) ~= "function" then return end
    local frame = _G.EnumerateFrames()
    local guard = 0
    while frame and guard < 60000 do
        guard = guard + 1
        if type(frame) == "table" and not seen[frame] and Widget:Readable(frame) then
            if AnchoredToMap(frame, roots) then
                local name = NameOf(frame)
                if LooksLikeIcon(frame, name) then
                    seen[frame] = true
                    out[#out + 1] = { frame = frame, label = LabelOf(frame, name),
                        icon = IconAsset(frame), source = select(2, IconAsset(frame)),
                        slot = ClickSlot(frame) }
                end
            end
        end
        frame = _G.EnumerateFrames(frame)
    end
end

--- 扫小地图上的第三方按钮。`visibleOnly` 为真时只收"当前显示着"的（代理列表要这些）；
--- `deep` 为真时补一遍全界面（按锚点判定）。
local function ScanScattered(visibleOnly, deep)
    local out = {}
    local seen = {}
    local roots = MapRoots()
    ScanTree(roots, out, seen)
    if deep then ScanAllFrames(roots, out, seen) end
    if not visibleOnly then return out end
    local shown = {}
    for i = 1, #out do
        local frame = out[i].frame
        local okS, value = pcall(frame.IsShown, frame)
        if okS and Secrets.Bool(value, false) then shown[#shown + 1] = out[i] end
    end
    return shown
end

-- 以框为弱键的旁表：不往别人的框上写字段（本仓硬规矩），也不让这张表拦住它们被回收。
local suppressed = setmetatable({}, { __mode = "k" })

local function Remember(frame)
    local rec = suppressed[frame]
    if rec then return rec end
    rec = { alpha = 1, mouse = true }
    local okA, alpha = pcall(frame.GetAlpha, frame)
    if okA then rec.alpha = alpha end
    local okM, mouse = pcall(frame.IsMouseEnabled, frame)
    if okM then rec.mouse = Secrets.Bool(mouse, true) end
    suppressed[frame] = rec
    return rec
end

local function SuppressScattered(frame)
    -- 最后一道保险：就算收录判据将来放宽，也不许把暴雪自己的 UI 压成透明。
    local name = NameOf(frame)
    if IsBlizzardUnnamedChild(frame) or BlizzardParent(frame) or BlizzardNamePattern(name) then return end
    Remember(frame)
    pcall(frame.SetAlpha, frame, 0)
    if pcall(frame.IsMouseEnabled, frame) then pcall(frame.EnableMouse, frame, false) end
end

local function RestoreScattered()
    for frame, rec in pairs(suppressed) do
        pcall(frame.SetAlpha, frame, rec.alpha)
        if rec.mouse then pcall(frame.EnableMouse, frame, true) end
    end
    suppressed = setmetatable({}, { __mode = "k" })
end

--- 扫小地图上的第三方按钮。`visibleOnly` 为真时只收"当前显示着"的（代理列表要这些）。
--- 诊断用：把"看着像小地图图标"的框全捞出来，连同"收没收 / 为什么没收"。
--- 判据与 `ScanScattered` 同一套（近扫子树 + 全界面按锚点），只多记拒绝理由。
local function ScanReport()
    local rows, seen = {}, {}
    local roots = MapRoots()
    local function consider(frame, fromTree)
        if type(frame) ~= "table" or seen[frame] then return end
        seen[frame] = true
        local name = NameOf(frame)
        local why = {}
        local ok = LooksLikeIcon(frame, name, why)
        local slot = ClickSlot(frame)
        -- 连点击脚本都没有的（纯贴图 / 文字）不进报告，否则全是噪声。
        if not ok and not slot then return end
        rows[#rows + 1] = {
            frame = frame,
            name = name or LabelOf(frame, nil),
            ok = ok,
            why = why.why,
            fromTree = fromTree,
            anchored = AnchoredToMap(frame, roots),
            slot = slot,
        }
    end
    local function walk(node, depth)
        if depth > SCAN_DEPTH + 1 then return end
        local okKids, kids = Widget:ChildrenOf(node)
        if not okKids or type(kids) ~= "table" then return end
        for i = 1, #kids do
            local frame = kids[i]
            if type(frame) == "table" and not seen[frame] then
                consider(frame, true)
                walk(frame, depth + 1)
            end
        end
    end
    for i = 1, #roots do walk(roots[i], 1) end
    if type(_G.EnumerateFrames) == "function" then
        local frame = _G.EnumerateFrames()
        local guard = 0
        while frame and guard < 60000 do
            guard = guard + 1
            if type(frame) == "table" and not seen[frame] and Widget:Readable(frame)
                and AnchoredToMap(frame, roots) then
                consider(frame, false)
            end
            frame = _G.EnumerateFrames(frame)
        end
    end
    return rows
end

local suppressSubId
local deepTick = 0

local function ScatterOn()
    return DB().drawerScatter ~= false
end

local function SuppressTick(deep)
    if not On() then return end
    -- 入口（把自己盖到暴雪收纳按钮上）也要在这里纠一次：那个框可能被换对象/搬位置。
    if AnchorTick then AnchorTick() end
    if not ScatterOn() then return end
    -- 全扫贵一个数量级：登录那次跑一遍，之后每 15 拍（约 30 秒）补一遍。
    deepTick = deepTick + 1
    if deep == nil and deepTick % 15 == 0 then deep = true end
    -- 战斗中不跑全扫（`EnumerateFrames` 一万多个框，宁可等脱战那一拍再补）。
    if deep and type(InCombatLockdown) == "function" and InCombatLockdown() then deep = false end
    local list = ScanScattered(false, deep)
    for i = 1, #list do SuppressScattered(list[i].frame) end
end

local function StartSuppress()
    SuppressTick(true)
    if not suppressSubId then
        -- 插件迟建按钮、或者它自己 Refresh 又把图标亮回来，都靠这条低频轮询纠回（只遍历子框，很便宜）。
        suppressSubId = Scheduler:Every(2000, SuppressTick, "小地图:抽屉散落图标")
    end
end

local function StopSuppress()
    deepTick = 0
    if suppressSubId then
        Scheduler:Unregister(suppressSubId)
        suppressSubId = nil
    end
    RestoreScattered()
end

--- 剥离 WoW 文本控制码（隔间 text / TOC 标题常带 |cff...|r 和 |T...|t，直接当标签会露原始码）。
local function PlainLabel(s)
    if type(s) ~= "string" then return s end
    local out = (s:gsub("|c%x%x%x%x%x%x%x%x", "")
                  :gsub("|T[^|]*|t", "")
                  :gsub("|r", ""))
    return string.trim(out, " \t\r\n\v\f")
end

--- 已加载插件的「目录名 ↔ 本地化标题」索引。同一插件往往同时有隔间条目和自建小地图按钮
--- （如 QuMiWu 的「去迷雾」+ QuMiWuMinimapButton，WoWBridge 的「无限工坊 · 开发组件」+
--- WoWBridgeMinimapButton），靠它归到同一个插件键，只保留一列。
local pluginIndex
local function BuildPluginIndex()
    pluginIndex = {}
    local A = _G.C_AddOns
    if type(A) ~= "table" or type(A.GetNumAddOns) ~= "function" then return end
    for i = 1, A.GetNumAddOns() do
        local okN, name = pcall(A.GetAddOnName, i)
        if okN and type(name) == "string" and name ~= "" then
            local okL, loaded = pcall(A.IsAddOnLoaded, name)
            if okL and loaded then
                local titles = {}
                local okT, title = pcall(A.GetAddOnTitle, name)
                if okT and type(title) == "string" and title ~= "" then
                    titles[#titles + 1] = PlainLabel(title)
                end
                local okM, meta = pcall(A.GetAddOnMetadata, name, "Title")
                if okM and type(meta) == "string" and meta ~= "" then
                    titles[#titles + 1] = PlainLabel(meta)
                end
                pluginIndex[#pluginIndex + 1] = { key = name:lower(), titles = titles }
            end
        end
    end
end

--- 把入口标签归到插件目录名；认不出返回 nil（各自独立一列）。
--- 「包含」取最长命中，避免「无限工坊」把 WoWBridge 的「无限工坊 · 开发组件」抢走。
local function PluginKey(label)
    local s = PlainLabel(label)
    if type(s) ~= "string" or s == "" then return nil end
    local norm = s:lower():gsub("%s+", "")
    if not pluginIndex then BuildPluginIndex() end
    local bestKey, bestLen = nil, 0
    for i = 1, #pluginIndex do
        local p = pluginIndex[i]
        local dirLen = #p.key
        if dirLen >= 4 and string.contains(norm, p.key) and dirLen > bestLen then
            bestKey, bestLen = p.key, dirLen
        end
        for j = 1, #p.titles do
            local nt = p.titles[j]:lower():gsub("%s+", "")
            local len = #nt
            if len >= 2 then
                if string.contains(norm, nt) and len > bestLen then
                    bestKey, bestLen = p.key, len
                elseif #norm >= 4 and string.contains(nt, norm) and #norm > bestLen then
                    bestKey, bestLen = p.key, #norm
                end
            end
        end
    end
    return bestKey
end

local function EntryRank(entry)
    if entry.kind == "ldb" then return 3 end
    if entry.kind == "compartment" then return 2 end
    return 1
end

--- 按插件合并：LDB > 隔间 > 散落（LDB 带 tooltip，隔间是官方入口，散落是自建按钮）。
--- 代表条目缺图标时从同组补一个，免得「去迷雾」这种 icon=nil 的隔间条目变问号。
local function MergeByPlugin(list)
    local groups, order = {}, {}
    for i = 1, #list do
        local e = list[i]
        e.label = PlainLabel(e.label)
        local key = PluginKey(e.label)
        local id = key or ("__row_" .. i)
        local g = groups[id]
        if not g then
            g = {}
            groups[id] = g
            order[#order + 1] = g
        end
        g[#g + 1] = e
    end
    local merged = {}
    for i = 1, #order do
        local g = order[i]
        local best = g[1]
        for j = 2, #g do
            if EntryRank(g[j]) > EntryRank(best) then best = g[j] end
        end
        if best.icon == nil then
            for j = 1, #g do
                if g[j].icon ~= nil then best.icon = g[j].icon; break end
            end
        end
        merged[#merged + 1] = best
    end
    return merged
end

--- 收集条目：LibDBIcon 注册表（有就用）+ 客户端隔间注册表 + 散落在小地图上的第三方按钮。
local function Collect()
    local out = {}
    local seen = {}

    local lib = LibDBIcon()
    if lib and type(lib.objects) == "table" then
        for name, object in pairs(lib.objects) do
            local data = type(object) == "table" and object.dataObject or nil
            if type(data) == "table" and data.icon ~= nil and type(data.OnClick) == "function" then
                local label = type(data.label) == "string" and data.label or name
                local host = type(lib.GetMinimapButton) == "function"
                    and lib:GetMinimapButton(name) or nil
                seen[label] = true
                out[#out + 1] = {
                    label = label,
                    icon = data.icon,
                    host = host,
                    kind = "ldb",
                    tip = type(data.OnTooltipShow) == "function" and data.OnTooltipShow or nil,
                    call = function(btn, mouseButton)
                        return data.OnClick(btn, mouseButton)
                    end,
                }
            end
        end
    end

    local frame = CompartmentFrame()
    local regs = frame and frame.registeredAddons
    if type(regs) == "table" then
        for i = 1, #regs do
            local entry = regs[i]
            if type(entry) == "table" then
                local label = (type(entry.text) == "string" and entry.text)
                    or (type(entry.name) == "string" and entry.name)
                    or nil
                local fn = entry.func or entry.click or entry.OnClick or entry.onClick
                local icon = entry.icon or entry.iconTexture or entry.texture or entry.atlas or entry.iconAtlas
                if label and type(fn) == "function" and not seen[label] then
                    seen[label] = true
                    out[#out + 1] = {
                        label = label,
                        icon = icon,
                        kind = "compartment",
                        -- 隔间条目没有 tooltip 回调，只有那行文字，悬停时我们自己写。
                        tip = nil,
                        call = function(host, mouseButton)
                            return fn(host, mouseButton)
                        end,
                    }
                end
            end
        end
    end

    -- 散落在小地图上的第三方按钮：标签取框名（无名时用父框名），图标取它自己的贴图。
    -- 开面板时走全扫 —— 挂在 UIParent / 插件自有容器上、只用锚点指着小地图的那批才收得到。
    local scatter = ScanScattered(false, true)
    for i = 1, #scatter do
        local item = scatter[i]
        local label = item.label
        local n = 2
        while seen[label] do
            label = item.label .. " #" .. n
            n = n + 1
        end
        seen[label] = true
        out[#out + 1] = {
            label = label,
            icon = item.icon,
            kind = "scatter",
            tip = nil,
            call = function(_, mouseButton)
                -- 真按钮是别人的框：不搬它，只让客户端替我们点一下。
                return InvokeIcon(item.frame, item.slot, mouseButton)
            end,
        }
    end

    local merged = MergeByPlugin(out)
    table.sort(merged, function(a, b) return tostring(a.label) < tostring(b.label) end)
    return merged
end

-- ---------------------------------------------------------------- 界面

local function HideTip()
    local tip = _G.GameTooltip
    if tip then pcall(tip.Hide, tip) end
end

local function ShowTip(owner, entry)
    local tip = _G.GameTooltip
    if not tip then return end
    local ok = false
    if type(entry.tip) == "function" then
        -- LDB 契约：由插件自己往 GameTooltip 里写字
        pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
        ok = pcall(entry.tip, tip)
    end
    if not ok then
        pcall(tip.SetOwner, tip, owner, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, tostring(entry.label))
        pcall(tip.AddLine, tip, "左键触发 · 右键多数插件是打开设置", 0.75, 0.75, 0.75)
    end
    pcall(tip.Show, tip)
end

local function Click(owner, entry, mouseButton)
    if type(entry.call) ~= "function" then return end
    -- LDB 那批插件习惯把"触发用的按钮"当 self 收（有的会读它的位置画菜单），
    -- 所以优先给库自己那颗小地图按钮；隔间条目给我们的代理按钮即可（客户端也是这么传的）。
    local host = entry.host or owner
    local ok, err = pcall(entry.call, host, mouseButton or "LeftButton")
    if not ok then
        ns:Print("触发 " .. tostring(entry.label) .. " 失败：" .. tostring(err))
    end
    M:Hide()
end

local function MakeCatcher()
    if catcher then return catcher end
    catcher = CreateFrame("Frame", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    -- 2026-12-08 实机判例：这里原来是 FULLSCREEN，而面板是 DIALOG —— 客户端的分层是
    -- BACKGROUND < LOW < MEDIUM < HIGH < DIALOG < **FULLSCREEN** < TOOLTIP，
    -- 于是"点面板外关闭"的接住器盖在面板**上面**，点图标只会把抽屉关掉，
    -- 一颗插件都点不开（而且零报错）。两层放进同一 strata、靠 frame level 分先后。
    catcher:SetFrameStrata("DIALOG")
    catcher:SetFrameLevel(1)
    catcher:EnableMouse(true)
    catcher:SetScript("OnMouseDown", function() M:Hide() end)
    catcher:Hide()
    return catcher
end

local function MakeRow(parent, index)
    local btn = CreateFrame("Button", nil, parent, "BackdropTemplate")
    btn:SetSize(CELL, CELL)
    btn:RegisterForClicks("AnyUp")   -- 左键开面板、右键调试窗这类条目都要接得到
    Widget:Theme(btn, { thickness = 1, bgAlpha = 0.28, borderAlpha = 0.9 })
    btn.icon = btn:CreateTexture(nil, "ARTWORK")
    btn.icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 2, -2)
    btn.icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
    btn.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    btn:SetScript("OnEnter", function(self)
        if self.entry then ShowTip(self, self.entry) end
    end)
    btn:SetScript("OnLeave", HideTip)
    btn:SetScript("OnClick", function(self, mouseButton)
        if self.entry then Click(self, self.entry, mouseButton) end
    end)
    rows[index] = btn
    return btn
end

local function EnsurePanel()
    if panel then return panel end
    panel = CreateFrame("Frame", "MonetUIMinimapDrawer", UIParent, "BackdropTemplate")
    Widget:Theme(panel, { thickness = 1, bgAlpha = 0.96, borderAlpha = 1 })
    panel:SetFrameStrata("DIALOG")
    panel:SetFrameLevel(50)   -- 高出接住器（level 1），否则点击全被"点外面关闭"吞掉
    panel:EnableMouse(true)
    panel:SetClampedToScreen(true)

    local title = Widget:Font(panel, 11, "pixel", "bright", "LEFT")
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD, -5)
    title:SetText("插件")

    local close = Widget:CloseButton(panel, 14)
    close:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() M:Hide() end)

    panel:Hide()
    return panel
end

--- 按条目数重排 6 列网格（每次打开都做：条目会随插件加载变化）。
local function Layout()
    local count = #entries
    if count > COLS * MAX_ROWS then count = COLS * MAX_ROWS end
    local shownRows = math.max(1, math.ceil(count / COLS))
    local width = PAD * 2 + COLS * CELL + (COLS - 1) * GAP
    local height = HEADER + shownRows * CELL + (shownRows - 1) * GAP + PAD
    panel:SetSize(width, height)

    for i = 1, COLS * MAX_ROWS do
        local row = rows[i]
        local entry = entries[i]
        if entry then
            row = row or MakeRow(panel, i)
            local col = (i - 1) % COLS
            local line = math.floor((i - 1) / COLS)
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", panel, "TOPLEFT", PAD + col * (CELL + GAP),
                -(HEADER + line * (CELL + GAP)))
            row.entry = entry
            SetEntryIcon(row.icon, entry.icon)
            row:Show()
        elseif row then
            row.entry = nil
            row:Hide()
        end
    end

    -- 面板挂在入口左上方：小地图在右上角，飞出方向朝内，不会顶出屏幕。
    local anchor = Anchor()
    panel:ClearAllPoints()
    if anchor then
        panel:SetPoint("BOTTOMRIGHT", anchor, "TOPRIGHT", 0, 6)
    else
        panel:SetPoint("BOTTOMRIGHT", UIParent, "BOTTOMRIGHT", -200, 200)
    end
end

function M:Show()
    if not On() then return end
    local host = EnsurePanel()
    entries = Collect()
    if #entries == 0 then
        ns:Print("抽屉里没有条目：LibDBIcon / 隔间注册表都空，小地图上也没扫到第三方按钮。")
        return
    end
    Layout()
    MakeCatcher():Show()
    host:Show()
end

function M:Hide()
    if panel then panel:Hide() end
    if catcher then catcher:Hide() end
    HideTip()
end

function M:Toggle()
    if panel and panel:IsShown() then
        M:Hide()
    else
        M:Show()
    end
end

-- ---------------------------------------------------------------- 入口按钮

--- 兜底入口：没有暴雪收纳按钮时才画一颗独立的小按钮。
local function MakeButton()
    if button then return button end
    local anchor = _G.Minimap
    if not anchor then return nil end

    button = CreateFrame("Button", "MonetUIMinimapDrawerButton", UIParent, "BackdropTemplate")
    button:SetSize(18, 18)
    Widget:Theme(button, { thickness = 1, bgAlpha = 0.55, borderAlpha = 1 })
    button:SetPoint("TOPLEFT", anchor, "TOPLEFT", -4, 4)
    button:SetFrameStrata("MEDIUM")

    local text = Widget:Font(button, 10, "pixel", "edge", "CENTER")
    text:SetPoint("CENTER", button, "CENTER", 0, 0)
    text:SetText("▦")

    button:SetScript("OnClick", function() M:Toggle() end)
    button:SetScript("OnEnter", function(self)
        local tip = _G.GameTooltip
        if not tip then return end
        pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
        pcall(tip.AddLine, tip, "插件收纳（点开插件图标）")
        pcall(tip.Show, tip)
    end)
    button:SetScript("OnLeave", HideTip)
    return button
end

--- 把暴雪收纳按钮的鼠标收掉（它自己那张列表我们不用了，改由抽屉出图）。
--- 只动 EnableMouse，不碰 alpha/尺寸/badge —— Buttons.lua 那颗徽章还挂在这个框上，得留着。
local function CompartmentMouse(enabled)
    local frame = _G.AddonCompartmentFrame
    if not frame or type(frame.EnableMouse) ~= "function" then return end
    if compartmentMousePrior == nil then
        local ok, mouse = pcall(frame.IsMouseEnabled, frame)
        compartmentMousePrior = ok and Secrets.Bool(mouse, true) or true
    end
    pcall(frame.EnableMouse, frame, enabled)
end

local overlayFor  -- 覆盖层当前跟的是哪个框（框被换成新对象时才重挂）

--- 盖在收纳按钮上的透明入口：位置/尺寸每次同步都跟它对齐（别的模块会搬它）。
local function EnsureOverlay(anchor)
    if not overlay then
        overlay = CreateFrame("Button", "MonetUIMinimapDrawerEntry", UIParent)
        overlay:SetFrameStrata("MEDIUM")
        overlay:SetScript("OnClick", function() M:Toggle() end)
        overlay:SetScript("OnEnter", function(self)
            local tip = _G.GameTooltip
            if not tip then return end
            pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
            pcall(tip.AddLine, tip, "插件收纳")
            pcall(tip.AddLine, tip, "左键展开插件图标（6 列）", 0.75, 0.75, 0.75)
            pcall(tip.Show, tip)
        end)
        overlay:SetScript("OnLeave", HideTip)
    end
    if overlayFor == anchor and overlay:IsShown() then return overlay end
    overlay:ClearAllPoints()
    overlay:SetAllPoints(anchor)
    local ok, level = pcall(anchor.GetFrameLevel, anchor)
    if ok and type(level) == "number" then overlay:SetFrameLevel(level + 5) end
    overlayFor = anchor
    return overlay
end

--- 低频纠偏：收纳按钮被换成新对象、或者它的显隐变了，这里补一次（不动别的状态）。
local CompartmentShown

AnchorTick = function()
    if not On() then return end
    local compartment = _G.AddonCompartmentFrame
    if not compartment or not CompartmentShown() then
        if overlay and overlay:IsShown() then overlay:Hide() end
        if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
        if not button then MakeButton() end
        if button and not button:IsShown() then button:Show() end
        return
    end
    if button and button:IsShown() then button:Hide() end
    EnsureOverlay(compartment)
    if not overlay:IsShown() then overlay:Show() end
    CompartmentMouse(false)
end

Anchor = function()
    local compartment = _G.AddonCompartmentFrame
    if overlay and overlay:IsShown() and compartment then return overlay end
    if button and button:IsShown() then return button end
    if compartment then return compartment end
    return button
end

--- 收纳按钮现在显示着没有（Minimap 模块可以把它整颗关掉，那时覆盖层也不能留在原地吃点击）。
CompartmentShown = function()
    local frame = _G.AddonCompartmentFrame
    if not frame then return false end
    local ok, shown = pcall(frame.IsShown, frame)
    if not ok then return false end
    return Secrets.Bool(shown, false)
end

local function Sync()
    local want = On()
    local compartment = _G.AddonCompartmentFrame
    if want then
        if compartment and CompartmentShown() then
            -- 合并模式：入口就是收纳那颗按钮本身，不再并排多一颗 ▦。
            if button and button:IsShown() then button:Hide() end
            EnsureOverlay(compartment):Show()
            CompartmentMouse(false)
        else
            if overlay then overlay:Hide() end
            if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
            if not button then MakeButton() end
            if button and not button:IsShown() then button:Show() end
        end
        StartSuppress()
    else
        M:Hide()
        StopSuppress()
        if overlay then overlay:Hide() end
        if compartment and compartmentMousePrior ~= nil then CompartmentMouse(compartmentMousePrior) end
        if button and button:IsShown() then button:Hide() end
    end
end

function M:Initialize()
    Sync()
    if not EventBus then return end
    -- 登录只派发一次而模块跨帧初始化：直接订阅 PLAYER_LOGIN 会永久错过（init-login-gate）。
    if ns.OnLogin then ns:OnLogin(Sync) end
    -- 插件隔间 / 小地图按钮集通常在别的插件初始化完之后才齐：进世界再补一次入口。
    EventBus:Register("PLAYER_ENTERING_WORLD", Sync)
    EventBus:Register("MONETUI_MODULE_STATE_CHANGED", function(_, name)
        if name == "Minimap" then Sync() end
    end)
end

function M:SetEnabled(value)
    if not value then M:Hide() end
    Sync()
end

-- ---------------------------------------------------------------- 自查（`/mui drawer`）

function M:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^%s*(%S*)") or "")
    -- `click <序号>`：不开面板直接触发第 n 条（查"点了没反应"用，成功/失败都会印）。
    if sub == "click" then
        local index = tonumber(((rest or ""):match("^%s*%S+%s+(%d+)")) or "")
        if not index then
            ns:Print("用法：/mui minimapdrawer click <序号>（序号见 probe 的列表）")
            return true
        end
        local list = Collect()
        local entry = list[index]
        if not entry then
            ns:Print(("没有第 %d 条（当前共 %d 条）"):format(index, #list))
            return true
        end
        local ok, err = pcall(entry.call, entry.host or panel, "LeftButton")
        ns:Print(("触发 #%d %s：%s"):format(index, tostring(entry.label), ok and "已调用" or tostring(err)))
        return true
    end
    -- `deep`：立刻跑一遍全扫 + 压制（不用重登就能把挂在 UIParent 上的图标收进来）。
    if sub == "deep" then
        deepTick = 14   -- 让下一拍也顺带全扫
        local list = ScanScattered(false, true)
        for i = 1, #list do SuppressScattered(list[i].frame) end
        ns:Print(("全扫完成：小地图周围共 %d 颗第三方图标，已全部压掉。"):format(#list))
        return true
    end
    -- `miss`：诊断"为什么那颗插件没被收进来"。两档分开印：
    --   · 疑似漏收 = 按**名字**判掉的那几条（暴雪 / 我们自己）—— 名字判据才会错；
    --   · 已排除   = 按尺寸 / 贴图 / 子件判掉的（判据明确，只是想让你看见它被看见了）。
    if sub == "miss" then
        local rows = ScanReport()
        local okCount, suspect, excluded, shownExcluded = 0, 0, 0, 0
        local function nameBased(why)
            return why == "暴雪自带" or why == "我们自己/库" or why == "暴雪自带的子件"
        end
        for i = 1, #rows do
            local r = rows[i]
            if r.ok then
                okCount = okCount + 1
            elseif nameBased(r.why) then
                suspect = suspect + 1
                ns:Print(("  ✗ %s · 按名字判掉了（%s）· 来源=%s · 槽=%s —— 如果它其实是你的插件图标，报这一行"):format(
                    tostring(r.name), tostring(r.why),
                    r.fromTree and "小地图子树" or "全界面", tostring(r.slot)))
            else
                excluded = excluded + 1
                if shownExcluded < 20 then
                    shownExcluded = shownExcluded + 1
                    ns:Print(("  · %s · 已排除：%s · 来源=%s"):format(
                        tostring(r.name), tostring(r.why),
                        r.fromTree and "小地图子树" or "全界面"))
                end
            end
        end
        ns:Print(("诊断：小地图周围共 %d 颗像图标的框 —— 收进来 %d 颗，按名字判掉 %d 颗，按尺寸/贴图排除 %d 颗。"):format(
            #rows, okCount, suspect, excluded))
        if suspect == 0 then
            ns:Print("  没有疑似漏收：按名字判掉的 0 颗。")
        end
        return true
    end
    if sub ~= "" and sub ~= "probe" and sub ~= "diag" and sub ~= "scan" then return false end
    local lib = LibDBIcon()
    local count = 0
    if lib and type(lib.objects) == "table" then
        for _ in pairs(lib.objects) do count = count + 1 end
    end
    local frame = CompartmentFrame()
    local regs = frame and frame.registeredAddons
    local regCount = type(regs) == "table" and #regs or 0
    local scatter = ScanScattered(false, true)
    local entryState
    if overlay and overlay:IsShown() then
        entryState = "收纳按钮上（合并）"
    elseif button and button:IsShown() then
        entryState = "独立 ▦（兜底）"
    else
        entryState = "未建/隐藏"
    end
    ns:Print("抽屉：开关=" .. tostring(DB().drawer)
        .. " | 生效=" .. tostring(On())
        .. " | 入口=" .. entryState
        .. " | 收纳按钮鼠标=" .. tostring(_G.AddonCompartmentFrame and compartmentMousePrior)
        .. " | 面板=" .. (panel and (panel:IsShown() and "打开" or "已建") or "未建"))
    ns:Print("LibDBIcon=" .. (lib and "有" or "**没有**")
        .. " | objects=" .. count
        .. " | 隔间=" .. (frame and "有" or "没有")
        .. " | 隔间条目=" .. regCount
        .. " | 散落按钮=" .. #scatter
        .. " | 可用条目=" .. #Collect())
    -- 隔间注册表的结构每版客户端都可能改字段名，这里把前几条的真实字段印出来，
    -- 省掉"猜字段 → 再要一次输出"的两个来回。
    if regCount > 0 then
        for i = 1, math.min(regCount, 5) do
            local e = regs[i]
            if type(e) == "table" then
                local keys = {}
                for k in pairs(e) do keys[#keys + 1] = tostring(k) end
                table.sort(keys)
                ns:Print(("  #%d text=%s · icon=%s · func=%s · registerForAnyClick=%s · 字段=[%s]"):format(
                    i, tostring(e.text), tostring(e.icon), type(e.func),
                    tostring(e.registerForAnyClick), table.concat(keys, ",")))
            else
                ns:Print(("  #%d 不是表：%s"):format(i, type(e)))
            end
        end
    end
    -- `scan`：把扫到的散落按钮逐颗印出来（判据：我们是否会把它压掉 + 它现在的可见性）。
    if sub == "scan" then
        if #scatter == 0 then
            ns:Print("  散落按钮：一颗都没扫到（小地图子树 + 全界面锚点都没找到能点的图标）。")
        end
        for i = 1, #scatter do
            local item = scatter[i]
            local f = item.frame
            local okS, shown = pcall(f.IsShown, f)
            local width, height = SizeOf(f)
            local okA, alpha = pcall(f.GetAlpha, f)
            ns:Print(("  %d. %s · 显示=%s · 尺寸=%sx%s · alpha=%s · 图标=%s · 槽=%s · 已压=%s"):format(
                i, item.label,
                okS and tostring(Secrets.Bool(shown, false)) or "读不出",
                width and tostring(math.round(width)) or "?",
                height and tostring(math.round(height)) or "?",
                okA and tostring(alpha) or "?",
                item.icon and ("有（" .. AssetKind(item.icon) .. "）·" .. tostring(item.source or "自身")) or "无",
                tostring(item.slot),
                tostring(suppressed[f] ~= nil)))
        end
    end
    return true
end

ns:Register("MinimapDrawer", M)
