-- Modules/Skins/Forever.lua
-- WoW Forever 专属窗口：复古查找组（LFGParentFrame）、传承进度（LegacySystemFrame）、微菜单（MicroMenu）——零售 UI 没有，普通皮肤包够不到。
-- 帧名取自本客户端的实机皮肤代码（EllesmereUI 的 *Forever 文件），并全部登记进各面板的 frames 名单，可用 `/mui skins diagnose` 复核。

local ADDON_NAME, ns = ...

local M       = ns.Skins
local Skin    = ns.Skin
local Widget  = ns.Widget
local Secrets = ns.Secrets
local Color   = ns.Color
local Mark    = function(o, k, v) return ns:Mark(o, k, v) end
local Marked  = function(o, k) return ns:Marked(o, k) end

--- 战斗中为真。**优先问 Core 的 `ns:InCombat()`**：本客户端先派发 PLAYER_REGEN_*、之后才翻 `InCombatLockdown()`。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

-- 两窗的侧边钮：统一 = 收藏窗侧边钮的美化 → `Skin:SideTabArt`（褪金框四件 + Skin:Tab + 下划线）。
local function SideTab(tab)
    if not tab then return end
    Skin:SideTabArt(tab, 1)
end

local function SideTabs(parentPath, names)
    for i = 1, #names do
        -- 成员访问也走点路径：每个页签都记进账本，写错的名字会在 diagnose 冒出来。
        SideTab(Skin:Need(parentPath .. "." .. names[i]))
    end
end

local LFG_VIEWS = {
    "LFGBrowseFrame", "LFGListingFrame", "LFGWhoListFrame",
    "LFGListingFrameCategoryView", "LFGListingFrameActivityView",
    "LFGListingFrameLockedView",
}
local LFG_BUTTONS = {
    "LFGBrowseFrameSendMessageButton", "LFGBrowseFrameGroupInviteButton",
    "LFGListingFrameBackButton", "LFGListingFramePostButton",
    -- 浏览页的辅助按钮 / 顶栏下拉 / 父框关闭：全部按全局实名登记，写错就在 diagnose 冒 ✗。
    "LFGBrowseFrameRefreshButton", "LFGBrowseFrameOptionsButton",
    "LFGParentFrameCloseButton",
}
local LFG_TOP_TABS = { "LFGParentFrameTab1", "LFGParentFrameTab2", "LFGParentFrameTab3" }
local LFG_DROPDOWNS = { "LFGBrowseFrameCategoryDropdown", "LFGBrowseFrameActivityDropdown" }
local LFG_SIDE_TABS = { "ListingTab", "BrowsingTab", "WhoListingTab" }

-- QueueStatusButton 是排队状态那枚小眼睛的宿主（属 Blizzard_QueueStatusFrame，不归本面板 LoD 门管）。
-- 2026-11-14 起由 `Modules/Minimap/Buttons.lua` 接管（要改父级与锚点）—— 这里**只进账本、不换肤**。
local LFG_QUEUE = { "QueueStatusButton" }

-- 暴雪的角色图标走图集：`LFGBROWSE_GROUPDATA_ATLASES` 是 Browse.lua 的 **local**，行模板又被 ScrollBox 复用，
-- 直接改表会被下一次 SetAtlas 顶回去 ⇒ 只能逐贴图看 atlas 名换图。**不 hooksecurefunc / HookScript 暴雪框**
-- （写过一次 = 这个框之后全记在 MonetUI 名下）：走 `Widget:PollWatch`；换过后 GetAtlas 返回 nil 自然跳过。
local ROLE_ATLASES = {
    ["groupfinder-icon-role-large-tank"] = "monet_role_tank",
    ["groupfinder-icon-role-large-heal"] = "monet_role_heal",
    ["groupfinder-icon-role-large-dps"]  = "monet_role_dps",
    ["groupfinder-icon-role-micro-tank"] = "monet_role_tank",
    ["groupfinder-icon-role-micro-heal"] = "monet_role_heal",
    ["groupfinder-icon-role-micro-dps"]  = "monet_role_dps",
    -- 列表自己那三颗圆形职责钮：glyph 在 85×85 的 `UI-LFG-RoleIcon-*` 图集里，金圈是同族的 `-Background`。
    ["UI-LFG-RoleIcon-Tank"]   = "monet_role_tank",
    ["UI-LFG-RoleIcon-Healer"] = "monet_role_heal",
    ["UI-LFG-RoleIcon-DPS"]    = "monet_role_dps",
    -- `UI-LFG-RoleIcon-Leader` 是「新手友好」钮那颗 84×84；`groupfinder-icon-leader` 是浏览行前的小队长徽记。
    ["UI-LFG-RoleIcon-Leader"] = "monet_role_leader",
    ["groupfinder-icon-leader"] = "monet_role_leader",
}
local ROLE_GLYPH_ATLAS = {
    ["UI-LFG-RoleIcon-Tank"] = true, ["UI-LFG-RoleIcon-Healer"] = true,
    ["UI-LFG-RoleIcon-DPS"] = true, ["UI-LFG-RoleIcon-Leader"] = true,
}

-- 深度上限：LFGParentFrame → LFGBrowseFrame → ScrollBox → row → DataDisplay → Enumerate → IconN 已 6 层。
local LFG_WALK_MAX_DEPTH = 7

--- 游戏返回的 atlas/name 在受限环境可能是**机密串**（type() 照样答 "string"），直接 `atlas:lower()` / 当表键 /
--- `~=` 会抛 `attempt to index a secret string`。调用时取 ns.Secrets：本文件加载期早于 Secrets.lua。
local function ReadableString(value)
    if type(value) ~= "string" then return false end
    local secrets = ns.Secrets
    return secrets ~= nil and type(secrets.CanRead) == "function" and secrets.CanRead(value)
end

local function SwapRoleAtlas(tex)
    if not tex or type(tex.GetAtlas) ~= "function" then return end
    if type(tex.SetTexture) ~= "function" then return end
    local okA, atlas = pcall(tex.GetAtlas, tex)
    if not okA or not ReadableString(atlas) then return end
    local key = ROLE_ATLASES[atlas]
    if not key then return end
    local Media = ns.Media
    if not Media or type(Media.Texture) ~= "function" then return end
    local path = Media:Texture(key)
    if type(path) ~= "string" then return end
    -- SetTexture 会把图集整段清掉，之后 GetAtlas 返回 nil ⇒ 下一次轮询直接跳过（暴雪重新 SetAtlas 才会再换）。
    if pcall(tex.SetTexture, tex, path) then
        if type(tex.SetTexCoord) == "function" then pcall(tex.SetTexCoord, tex, 0, 1, 0, 1) end
        -- **自己压过的那张要复活**：`SetTexture` **不带 alpha**，若褪色遍历先把这张压成 α0，换图后看着"没了"
        -- （11-14 实机回归）。只复活带 `hidden` 标记的（我们自己压的），别的 alpha 不动。
        if Marked(tex, "hidden") then
            Mark(tex, "hidden", nil)
            pcall(tex.SetAlpha, tex, 1)
        end
        -- 换上去的就是我们的图：标 `art` 让 `Skin:Fade` / `Strip` / 美术褪色一律跳过。
        Mark(tex, "art", true)
        if ROLE_GLYPH_ATLAS[atlas] then
            pcall(tex.SetSize, tex, 52, 52)
            local r, g, b = Color:GetBorder()
            pcall(tex.SetVertexColor, tex, r, g, b)
        end
    end
end

local function WalkSwapRole(frame, depth)
    if not frame or depth > LFG_WALK_MAX_DEPTH then return end
    -- 不可见 / 读不出可见性 = forbidden 对象，整棵子树放手。`IsVisible()` 可能回**机密布尔**，一律过 Secrets.Bool。
    local okV, visible = pcall(function() return frame:IsVisible() end)
    if not okV or not Secrets.Bool(visible, false) then return end

    if type(frame.GetRegions) == "function" then
        local okR, regions = pcall(function() return { frame:GetRegions() } end)
        if okR and type(regions) == "table" then
            for i = 1, #regions do SwapRoleAtlas(regions[i]) end
        end
    end
    if type(frame.GetChildren) == "function" then
        local okC, kids = ns.Widget:ChildrenOf(frame)
        if okC and type(kids) == "table" then
            for i = 1, #kids do WalkSwapRole(kids[i], depth + 1) end
        end
    end
end

-- --- 复古组队窗的内部件 -----------------------------------------------------
-- 作者报「只美化到了 close 按钮」：可见的暴雪美术全挂在**孙级匿名子框**里 —— `LFGParentFrame` 自己 regs=0，
-- `LFGListingFrame` 下面 18 个子帧（金属窗框 / 职责条底 / 内容底 / 分类按钮）一张都没被碰过。
-- 根因：`Skin:Strip` 只压宿主自己的 region，`M:SkinButtonsIn` 默认 depth=1。
-- 口径参照 `EllesmereUIBlizzardSkin_GroupFinderForever.lua`：分类行横幅是**内容图，留着**，要剥的是
-- `groupfinder-button-cover*` 金框 + 金属窗框 + 内容底 + 侧页签金圈（轮询 + 自建子框体，不写暴雪字段）。
local LFG_ART = {
    "^groupfinder%-button%-cover",
    "^groupfinder%-background", "^groupfinder%-roles%-background", "^groupfinder%-stat%-stonebg",
    "^common%-insideframe", "^common%-framedivider",
    "^common%-button%-", "^common%-dropdown%-",
    "^ui%-frame%-", "^_ui%-frame%-", "^!ui%-frame%-",
    "^gamepad%-uiframemetal", "^toptilestreaks",
    -- **只收职责钮的"金圈底"，不收 glyph**：`UI-LFG-RoleIcon-Tank` 本身**就是职责图标**（要换成我们的）。
    -- 一把收掉两样会把图标压成 α0，而换图只在可见页跑（`SetTexture` 不带 alpha）⇒ 再也回不来（11-14 回归）。
    "^ui%-lfg%-roleicon%-.*%-background$",
}
local function IsLfgArt(atlas)
    if not ReadableString(atlas) then return false end
    local low = atlas:lower()
    for i = 1, #LFG_ART do
        if low:find(LFG_ART[i]) then return true end
    end
    return false
end

local function Num(obj, method, fallback)
    if not obj or type(obj[method]) ~= "function" then return fallback or 0 end
    local ok, v = pcall(obj[method], obj)
    if ok and type(v) == "number" then return v end
    return fallback or 0
end
local function RegionsOf(obj)
    if not obj or type(obj.GetRegions) ~= "function" then return nil end
    local ok, r = pcall(function() return { obj:GetRegions() } end)
    return (ok and type(r) == "table") and r or nil
end
local function ChildrenOf(obj)
    if not obj or type(obj.GetChildren) ~= "function" then return nil end
    local ok, r = ns.Widget:ChildrenOf(obj)
    return (ok and type(r) == "table") and r or nil
end

--- 我们自己的一块板（`BackdropTemplate` 子框体），按 key 幂等挂在宿主上；关鼠标，绝不吃掉分类行 / 页签的点击。
local function OwnPlate(host, key, opts)
    local plate = Marked(host, key)
    if plate then return plate end
    local ok, f = pcall(CreateFrame, "Frame", nil, host, "BackdropTemplate")
    if not ok or not f then return nil end
    -- **留白**：板往里退，相邻条目之间才有缝（板贴满时整列会连成一整块灰）。只退我们自己的板。
    local pad = (opts and opts.inset) or 4
    pcall(f.SetPoint, f, "TOPLEFT", host, "TOPLEFT", pad, -pad)
    pcall(f.SetPoint, f, "BOTTOMRIGHT", host, "BOTTOMRIGHT", -pad, pad)
    pcall(f.EnableMouse, f, false)
    Widget:Theme(f, opts)
    Mark(host, key, f)
    -- 板**自己也带标记**：公共遍历走到它时直接 `stop`，不必每层都查旁表。
    Mark(f, "ownPlate", true)
    return f
end

--- 分类行：横幅留着，只补 1px 方边 + hover 抬亮。板标成 `controlBg`，`Skin:HoverHighlight` 认得出它。
local function DressLfgRow(btn)
    if not btn or Marked(btn, "lfgRow") then return end
    Mark(btn, "lfgRow", true)
    OwnPlate(btn, "controlBg", { thickness = 1, bgAlpha = 0.16, borderAlpha = 0.75 })
    pcall(Skin.HoverHighlight, Skin, btn)
end

--- 圆形职责钮：glyph 已由 `SwapRoleAtlas` 换成我们的（并标 art），这里补方边 + hover。
local function DressLfgRoleButton(btn)
    if not btn or Marked(btn, "lfgRole") then return end
    Mark(btn, "lfgRole", true)
    OwnPlate(btn, "controlBg", { thickness = 1, bgAlpha = 0.20, borderAlpha = 0.75 })
    pcall(Skin.HoverHighlight, Skin, btn)
end

--- 组队窗整棵子树的补涂（公共遍历 `Skin:WalkFrames`）。`force` = 静态美术那一趟：三个页可能都藏着，
--- 但窗框 / 底板此刻已建好，先压掉，切页时就不会闪原样。`carry` 承担"职责钮子树"分支（那颗装饰子帧匿名）。
local function LfgArtWalk(root, force)
    Skin:WalkFrames(root, { depth = 5, visibleOnly = not force }, function(host, atlases, name, carry)
        -- 我们自己的板（`ownPlate` / `skinPlate`）：整棵跳过，别把自己的 1px 边当暴雪美术压掉。
        if Marked(host, "skinPlate") or Marked(host, "ownPlate") then return "stop" end
        local isRole = carry or (name and name:find("RoleButton", 1, true)) or nil
        local kind = select(2, pcall(host.GetObjectType, host)) or "?"

        -- 逐张 region 处理（`FadeHold` 要贴图对象本身）：atlas 命中名单，或职责钮子树里那两张**无 atlas** 的
        -- 64×64 装饰（只按尺寸收，别处不误伤）。
        for _, reg in ipairs(RegionsOf(host) or {}) do
            local okK, rk = pcall(reg.GetObjectType, reg)
            if okK and rk == "Texture" and not Marked(reg, "art") then
                local okA, atlas = pcall(reg.GetAtlas, reg)
                local hasAtlas = okA and type(atlas) == "string"
                local fade = hasAtlas and IsLfgArt(atlas)
                if not fade and not hasAtlas and isRole and Num(reg, "GetWidth", 0) >= 60 then
                    fade = true
                end
                if fade then Skin:FadeHold(reg) end
            end
        end

        -- 分类行 / 职责钮补板；职责钮里那颗 24×24 复选框**不**走 Skin:CheckButton（实机多出三个小方框）。
        if kind == "Button" and not isRole then
            local w, h = Num(host, "GetWidth", 0), Num(host, "GetHeight", 0)
            if w >= 250 and h >= 24 and h <= 110 then DressLfgRow(host) end
        elseif kind == "Button" and isRole then
            DressLfgRoleButton(host)
        end
        return isRole
    end)
end

-- --- 搜索 / 过滤 / 下拉 / 滚动 -------------------------------------------------
-- `WhoFrameEditBox` 已由 `M:SweepTemplates` 接走（放大镜留着）。`Skin:Dropdown` 只是 `Skin:Button` 的别名，
-- `Strip` 会把 `common-dropdown-a-button`（小箭头）压成 α0 ⇒ 三颗没点名的（含无全局名的 PlayStyleDropdown）
-- 加 WhoList 两颗匿名按钮，一并补 V 形 + 按 atlas 认脸。
local LFG_DROPDOWN_PATHS = {
    "LFGBrowseFrameCategoryDropdown",
    "LFGBrowseFrameActivityDropdown",
    "LFGListingFrameGroupRoleButtonsRoleDropdown",
    "LFGListingFrameActivityViewVoiceChatDropdown",
    "LFGListingFrameActivityView.PlayStyleDropdown",
}
local function ResolveLfgPath(path)
    local node = _G
    for part in path:gmatch("[^%.]+") do
        if type(node) ~= "table" and type(node) ~= "userdata" then return nil end
        local ok, child = pcall(function() return node[part] end)
        if not ok then return nil end
        node = child
        if node == nil then return nil end
    end
    return node
end

--- 下拉换肤走通用漏斗 `Skin:DropdownButtonArt`（法术书 / 世界地图同款）：底板 + 压原生箭头 + 补 V 形。
local function LfgDressDropdown(btn)
    if not btn then return end
    pcall(Skin.DropdownButtonArt, Skin, btn)
end

--- 匿名控件的结构认脸：**只认 atlas**，不猜名字（AGENTS：帧名永不凭记忆）。
local function LfgControlWalk(host, depth)
    if not host or depth > 4 or not Widget:Readable(host) then return end
    if Marked(host, "skinPlate") or Marked(host, "controlBg")
        or Marked(host, "lfgRow") or Marked(host, "lfgRole") or Marked(host, "lfgCtl") then return end
    local kind = select(2, pcall(host.GetObjectType, host)) or "?"
    if kind == "Button" then
        local isDropdown, isSearch = false, false
        for _, r in ipairs(RegionsOf(host) or {}) do
            local okA, a = pcall(r.GetAtlas, r)
            if okA and ReadableString(a) then
                local low = a:lower()
                if low:find("^common%-dropdown%-") then isDropdown = true end
                if low:find("icon%-search", 1, true) then isSearch = true end
            end
        end
        if isDropdown then
            Mark(host, "lfgCtl", true)
            LfgDressDropdown(host)
        elseif isSearch then
            -- 放大镜是功能图标：**不走** `Skin:Button`（Strip 会把放大镜一起压掉），只铺板 + hover。
            Mark(host, "lfgCtl", true)
            pcall(Skin.ControlBg, Skin, host, { thickness = 1, bgAlpha = 0.35 })
            pcall(Skin.HoverHighlight, Skin, host)
        end
        return
    end
    for _, kid in ipairs(ChildrenOf(host) or {}) do
        LfgControlWalk(kid, depth + 1)
    end
end

--- 浏览页两颗小功能钮：原图标被 `Skin:Button` 的 Strip 压掉，补我们自己的（自建 Texture + `art` 标记）。
local LFG_TINY_ICONS = {
    { name = "LFGBrowseFrameRefreshButton", key = "monet_refresh", size = 18 },
    { name = "LFGBrowseFrameOptionsButton", key = "monet_options", size = 12 },
}
local function LfgTinyIcons()
    for i = 1, #LFG_TINY_ICONS do
        local info = LFG_TINY_ICONS[i]
        local btn = rawget(_G, info.name)
        if btn and not Marked(btn, "lfgTiny") then
            -- 先把暴雪原生图标压掉：实测「重新搜索」钮上有一张 tex=851904 a=1 盖在 monet_refresh 之上（Strip 没认出）。
            local okt, regs = pcall(function() return { btn:GetRegions() } end)
            if okt then
                for _, r in ipairs(regs) do
                    if not Marked(r, "art") then pcall(Skin.Fade, Skin, r) end
                end
            end
            local ok, tex = pcall(btn.CreateTexture, btn, nil, "OVERLAY", nil, 7)
            if ok and tex then
                Mark(btn, "lfgTiny", true)
                pcall(tex.SetSize, tex, info.size, info.size)
                pcall(tex.SetPoint, tex, "CENTER")
                pcall(tex.SetTexture, tex, ns.Media:Texture(info.key))
                Mark(tex, "art", true)
                local r, g, b = Color:GetBorder()
                if r then pcall(tex.SetVertexColor, tex, r, g, b) end
            end
        end
    end
end

local function LfgControlsPass(parent)
    for i = 1, #LFG_DROPDOWN_PATHS do
        LfgDressDropdown(ResolveLfgPath(LFG_DROPDOWN_PATHS[i]))
    end
    LfgControlWalk(parent, 0)
    LfgTinyIcons()
    -- ScrollBox / 细把手 / 上下步进钮：三个页都会懒建，每趟补一次（各换肤器自带幂等标记）。
    pcall(M.SkinScrollsIn, M, parent)
end

--- 侧页签：全仓统一口径 = 收藏窗侧边钮的美化（`Skin:SideTabArt`）。图标保持暴雪原样；选中态由暴雪自己切。
local function LfgSideTabPass(parent)
    for i = 1, #LFG_SIDE_TABS do
        local tab = parent[LFG_SIDE_TABS[i]]
        if tab then pcall(Skin.SideTabArt, Skin, tab, 1) end
    end
end

--- 肖像位的「大眼睛」换成动态字符徽章。必须挂在 **LFGParentFrame** 上（不能挂那颗被压成 α0 的肖像，会连坐子帧）。
local function EnsureLfgGlyph(parent)
    if not parent or not Widget:Readable(parent) then return nil end
    local glyph = Marked(parent, "lfgGlyph")
    if glyph then
        local okP, p = pcall(glyph.GetParent, glyph)
        if okP and p == parent then
            -- 每趟都复活一次：面板关过（Rollback 把板藏了并摘出驱动）再开时光看「板还在」会漏掉。
            Skin:GlyphBadgeOn(glyph)
            return glyph
        end
        -- 窗口重建过：旧板从驱动里摘掉，别让两处同时写。
        Skin:GlyphBadgeOff(glyph)
    end
    local f = Skin:GlyphBadge(parent, {
        name = "MonetUILfgGlyph", w = 48, h = 36, size = 15, colorKey = "bright",
    })
    if not f then return nil end
    -- 原肖像 64×64 挂在 TOPLEFT 9,-5；4:3 的板收进这个格子里，四周留白。
    pcall(f.SetPoint, f, "TOPLEFT", parent, "TOPLEFT", 17, -9)
    local okL, level = pcall(parent.GetFrameLevel, parent)
    pcall(f.SetFrameLevel, f, (okL and type(level) == "number" and level or 1) + 3)
    Mark(parent, "lfgGlyph", f)
    return f
end

--- 暴雪的眼睛动画会把贴图 alpha 抬回来；每趟补压一次（FadeHold 幂等）。
local function HoldLfgEye()
    local eye = Skin:Need("LFGParentFramePortrait")
    if not eye then return end
    Skin:FadeHold(eye)
    if eye.EnableMouse then pcall(eye.EnableMouse, eye, false) end
end

-- 稳定引用 —— PollWatch / ShowWatch 按函数身份去重，闭包每次新建 = 每一拍都多挂一条轮询。
local function LfgRepaint()
    -- 面板单独关掉时也要停：否则轮询每 2 秒会把 Rollback 藏起来的徽章又 Show 回来。
    if not M.active or not M:IsEnabled("lfg") then return end
    -- 轮询不在任何面板 Apply 的作用域里，自己套一层 Skin.With，账本才记在 "lfg" 名下。
    Skin.With("lfg", function()
        local parent = Skin:Need("LFGParentFrame")
        if not parent then return end
        -- 轮询里的抛错不在任何 Apply 的 pcall 保护下，而且每 2 秒一次：自己吞，并借 WarnOnce 报名字。
        local ok, err = pcall(function()
            HoldLfgEye()                   -- 眼睛 α0 关鼠标，暴雪抬回来就补压
            EnsureLfgGlyph(parent)         -- 肖像位的动态字符徽章（窗口重建也能补）
            WalkSwapRole(parent, 0)        -- 先换职责图集（并标 art），再褪色
            LfgArtWalk(parent, true)
            LfgSideTabPass(parent)
            LfgControlsPass(parent)
        end)
        if not ok then
            Skin:WarnOnce("lfgRepaint", ("复古组队窗复涂失败: %s"):format(tostring(err)))
        end
    end)
end

--- 分类行的横幅是**内容图**：`Strip` 会把它连同金框一起压掉。按 atlas 只放行 `groupfinder-button-<内容>`
--- （dungeons / questing / …），同族的 `groupfinder-button-cover*`（金框）照压。兜底用：分类行开页才懒建，
--- 只要有一次 Apply 落在开页之后，横幅就没了。
local function LfgKeepBanner(region)
    local okA, atlas = pcall(region.GetAtlas, region)
    if not okA or not ReadableString(atlas) then return false end
    local low = atlas:lower()
    return low:find("^groupfinder%-button%-") ~= nil and low:find("cover", 1, true) == nil
end

local function SkinLFG()
    M:Dress("LFGParentFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 } })

    -- 肖像位那颗 64×64 动画「大眼睛」：压 α0 + 关鼠标（空闲时不能吞点击），换上动态字符徽章。
    HoldLfgEye()
    EnsureLfgGlyph(Skin:Need("LFGParentFrame"))

    -- The three views repaint themselves when swapped in, so each carries its own fill/border art: strip every view, not just the parent.
    M:Controls(LFG_VIEWS, function(view)
        Skin:Strip(view)
        M:SkinButtonsIn(view, { keep = LfgKeepBanner }, 1)
    end)
    M:Dress(LFG_BUTTONS, { as = "button" })
    M:Dress(LFG_TOP_TABS, { as = "tab" })
    M:Dress(LFG_DROPDOWNS, { as = "dropdown" })
    -- 队列眼睛的宿主框：换肤归 `Modules/Minimap/Buttons.lua`（要改父级与锚点），这里只过 Need 进账本。
    -- **不要用 `as = "fade"`**：`DRESSERS.fade` 会调 `Skin:Fade` 把框压成 alpha 0，排队眼睛直接消失。
    for i = 1, #LFG_QUEUE do
        Skin:Need(LFG_QUEUE[i])
    end
    SideTabs("LFGParentFrame", LFG_SIDE_TABS)

    -- 内部件复涂：进面板先扫一次，之后 PollWatch 每 2 秒复检，ShowWatch 让"刚打开窗口"那一拍不必等满 2 秒。
    LfgRepaint()
    local parent = Skin:Need("LFGParentFrame")
    if parent and Widget:Readable(parent) then
        Widget:PollWatch(parent, LfgRepaint, 2)
        Widget:ShowWatch(parent, LfgRepaint)
    end
end

M:Panel("lfg", {
    label = "查找组（复古）",
    group = "窗口",
    apply = SkinLFG,
    -- LoD gate: this pack waits for the vanilla-style group finder addon instead of re-skinning on every addon load.
    addons = { Blizzard_GroupFinder_VanillaStyle = true },
    frames = {
        "LFGParentFrame", "LFGParentFramePortrait",
        -- 自建件：肖像位换上去的动态字符徽章（diagnose 能读到 = 挂上了）。
        "MonetUILfgGlyph",
        "LFGParentFrame.ListingTab", "LFGParentFrame.BrowsingTab", "LFGParentFrame.WhoListingTab",
        LFG_VIEWS, LFG_BUTTONS, LFG_TOP_TABS, LFG_DROPDOWNS, LFG_QUEUE,
    },
})

local LEGACY_SIDE_TABS = { "LegacyRewardTrackTab", "LegacyChallengeTab", "LegacyTreeTab" }
-- 三块页面是 `LegacySystemFrame` 的 **parentKey 子件**，没有全局名 ⇒ 取用路径必须写点路径（裸名 `Need` 拿不到）。
local LEGACY_PAGES     = { "LegacySystemFrame.RewardTrackPage", "LegacySystemFrame.ChallengesPage",
                           "LegacySystemFrame.TreePage" }

-- 模块级稳定引用（PollWatch 按引用去重）：暴雪换页 / 重开窗会把金框 alpha 抬回，跟 LFG 一样 2 秒复涂。
local function LegacySideTabPass()
    SideTabs("LegacySystemFrame", LEGACY_SIDE_TABS)
end

local function SkinLegacySystem()
    M:Dress("LegacySystemFrame", { window = true, inset = true, panel = { bgAlpha = 0.96 } })
    SideTabs("LegacySystemFrame", LEGACY_SIDE_TABS)
    local lsf = Skin:Need("LegacySystemFrame")
    if lsf and Widget:Readable(lsf) then
        Widget:PollWatch(lsf, LegacySideTabPass, 2)
        Widget:ShowWatch(lsf, LegacySideTabPass)
    end

    M:Controls(LEGACY_PAGES, function(page)
        Skin:Strip(page)
        M:SkinButtonsIn(page)
        M:SkinScrollsIn(page)
    end)
end

M:Panel("legacy", {
    label = "传承进度",
    group = "窗口",
    apply = SkinLegacySystem,
    addons = { Blizzard_LegacySystem = true },
    frames = {
        "LegacySystemFrame",
        "LegacySystemFrame.LegacyRewardTrackTab", "LegacySystemFrame.LegacyChallengeTab",
        "LegacySystemFrame.LegacyTreeTab",
        LEGACY_PAGES,
    },
})

-- 1.60 实测：底栏 15 颗（Achievement / Character / Collections / EJ / Guild / Help / Housing / LFD / Legacy /
-- MainMenu / PlayerSpells / Profession / QuestLog / Spellbook / Store / Talent）。`SocialsMicroButton` 与
-- `PVPMicroButton` **不存在**（合并进 `SocialUIFrame`）⇒ 不能进名单。
local MICRO_BUTTONS = {
    "CharacterMicroButton", "ProfessionMicroButton", "PlayerSpellsMicroButton",
    "AchievementMicroButton", "QuestLogMicroButton", "GuildMicroButton",
    "LFDMicroButton", "CollectionsMicroButton", "EJMicroButton",
    "StoreMicroButton", "MainMenuMicroButton", "HelpMicroButton",
    "HousingMicroButton",
    -- Forever 保留、零售改名或折掉的那几颗：
    "SpellbookMicroButton", "TalentMicroButton", "LegacyMicroButton",
}

local function SkinOneMicroButton(name)
    local button = Skin:Need(name)
    if not button then return end
    -- The icon texture stays; only the button's own sprite edges go.
    Skin:FadeButtonArt(button)
end

local function SkinMicroMenuCore()
    for i = 1, #MICRO_BUTTONS do
        SkinOneMicroButton(MICRO_BUTTONS[i])
    end

    -- Forever's MicroMenu keeps a Blizzard container strip; fade it by alpha only -- the container is Edit-Mode-owned and must never be hidden.
    local menu = Skin:Need("MicroMenu")
    if menu then
        if menu.BackgroundArt then Skin:Fade(menu.BackgroundArt) end
        if menu.BorderArt then Skin:Fade(menu.BorderArt) end
    end
end

local microHooked = false

local function SkinMicroMenu()
    -- Micro buttons are secure: never touch them in combat; ns:AfterCombat defers the repaint to combat end.
    if InCombat() then
        ns:AfterCombat("skins-micromenu", function()
            if M.active then Skin.With("micromenu", SkinMicroMenuCore) end
        end)
        return
    end

    SkinMicroMenuCore()

    -- UpdateMicroButtons can fire several times per frame; one debounced repaint absorbs each burst.
    if not microHooked and Skin:Need("UpdateMicroButtons") then
        -- 不 hooksecurefunc("UpdateMicroButtons")（全局函数钩子污染调用链）：改成 1 秒轮询。
        microHooked = true
        local repaint = M:Debounce(function()
            if InCombat() then return end
            -- 轮询回调不在任何面板的作用域里，自己套一层，账本才不会把这些名字记到 "_" 名下。
            Skin.With("micromenu", function()
                for i = 1, #MICRO_BUTTONS do
                    SkinOneMicroButton(MICRO_BUTTONS[i])
                end
            end)
        end)
        if ns.Widget and ns.Widget.PollWatch then
            local driver = Skin:Need("UIParent")
            if driver then ns.Widget:PollWatch(driver, repaint) end
        end
    end
end

M:Panel("micromenu", {
    label = "微菜单按钮",
    group = "窗口",
    apply = SkinMicroMenu,
    -- 每个微按钮都在查找时记了账，所以直接把 MICRO_BUTTONS 摊进声明名单：一处定义，别处不再抄。
    frames = { "MicroMenu", MICRO_BUTTONS },
})
