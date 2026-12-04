-- Modules/Skins/Social.lua
-- 好友 / 查询、社区、公会与日历。列表行不动，只涂窗口、页签、关闭钮与主滚动条。
-- 所有美化都走 M:Dress：名字先过 Skin:Need 记账（`/mui skins diagnose` 报缺失），顺序"剥原美术 → 挂底衬 → 窗口件 → 深扫"。

local ADDON_NAME, ns = ...

local M    = ns.Skins
local Skin = ns.Skin
local Widget = ns.Widget   -- 置顶那条要用 Widget:PollWatch；本文件以前没有这个 local
                           -- （点号调用即全局 nil，闸门全绿、实机不生效）

-- `ns:Marked` / `ns:Mark` 是**冒号方法**（Core.lua:576）：点调用会把 self 当 object ⇒ 恒返回 nil，输入框背板取不到。
local Marked = function(o, k) return ns:Marked(o, k) end
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Color  = ns.Color
local Media  = ns.Media
local Secrets = ns.Secrets   -- 表头发丝线要按位置取两端，比较之前必须过 CanRead

-- 1.60：编号页签只有 **1 / 3 / 4**；`FriendsFrameTab2/5`、`…AddIgnoreButton`、`…BroadcastButton`、`…ListScrollFrame`
-- 都不存在（列表是 `ScrollBox` + 无名 MinimalScrollBar）⇒ 滚动区交给 `deep`，死名入名单只会让台账永远消不掉。
local FRIENDS_TABS = {
    "FriendsFrameTab1", "FriendsFrameTab3", "FriendsFrameTab4",
}

local FRIENDS_BUTTONS = {
    "FriendsFrameSendMessageButton", "FriendsFrameAddFriendButton",
}

-- 1.60 把好友 / 公会 / 社区 / 黑名单合并进 `SocialUIFrame`，经典 `FriendsFrame` 也还在 ⇒ 哪个被 O 打开取决于玩家设置，两扇都涂。
local SOCIAL_UI_WINDOW = "SocialUIFrame"

--- 前置声明：定义放在 `SkinFriends` **之后** —— `check-frame-list.js` 取字面量首次出现位置判窗口档，提前会报"只在名单里"。
local SocialSideTabPass

--- 好友 / 社交窗的**装饰族**（列表行、职业卡、徽记都不动）：`friends-frame-*BG`、`collections-newglow`、
--- `azsharawards-*`、`_uiframe-tab-center` 系。
local FADE_FRIENDS_ATLAS = {
    "friends%-frame%-%w*bg",
    "collections%-newglow",
    "azsharawards%-",
    "^_?uiframe%-tab%-center",
    "^_?uiframe%-activetab%-center",
}
local FADE_RECRUIT_ATLAS = {
    "recruitafriend_",
}

local function SkinFriends()
    -- 各标签页的列表用 ScrollBox（滚动条是无名 Frame + Thumb），行在切页时才建出来 ⇒ `deep` 一帧一条轮询、
    -- 只在窗口可见时跑，切页也能补上（给每个子 Frame 各挂永久 ShowWatch 会帧多且切页补不上）。
    M:Dress("FriendsFrame", {
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
        rule = true,
        tabs = FRIENDS_TABS,
        buttons = FRIENDS_BUTTONS,
    })
    -- 合并版社交窗口同一套做法。`deepRows = 4`：实机好友列表的行是 `Button <- Frame <- Frame <- Frame <- SocialUIFrame`
    -- 四深，默认的直接子件档扫不到（那 12 件 `friends-card-*` 一直是 α1.00）；深度只给这一扇窗开 —— 递归深度就是轮询成本。
    M:Dress(SOCIAL_UI_WINDOW, {
        portrait = true,
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
        deepRows = 4,
    })
    -- 侧页签（匿名，只能整窗扫）：与角色界面同套（褪金框、选中态换矩形盒子）；每 2 秒复检，暴雪换页会抬回 alpha。
    SocialSideTabPass()
    local social = Skin:Need(SOCIAL_UI_WINDOW)
    if social and Widget and Widget.PollWatch and Widget:Readable(social) then
        Widget:PollWatch(social, SocialSideTabPass, 2)
    end
end

--- 合并版那四颗**侧面**按钮是匿名的（无全局名；直接子件第 20–23 个，各 55×55，带 `common-sidetab` 图集）⇒ 只能整窗扫
--- 且只认这一族贴图。口径同收藏窗侧边钮：金框 / 遮罩褪掉，页签本身上 `Skin:Tab`，深度 3。稳定引用供 PollWatch 去重。
SocialSideTabPass = function()
    if not M.active then return end
    Skin.With("social", function()
        -- 两扇都涂（理由见 SOCIAL_UI_WINDOW），漏一扇就是那一扇还是暴雪原样。
        for _, wname in ipairs({ SOCIAL_UI_WINDOW, "FriendsFrame" }) do
            local w = Skin:Need(wname)
            if w then
                pcall(Skin.SideTabArt, Skin, w, 3)
                pcall(Skin.FadeAtlasBackdrop, Skin, w, FADE_FRIENDS_ATLAS, nil, 0)
            end
        end
    end)
end

-- 1.60 实测：独立"查询"窗口 `WhoFrame` 不存在，三颗按钮名与 `WhoListScrollFrame` 一起是死名
-- （查询已并进好友窗第 4 页），全客户端只剩 `WhoFrameEditBox` 与它的清除钮 ⇒ 只涂这两个，页面由深扫接住。
local WHO_EDIT = "WhoFrameEditBox"
local WHO_BUTTONS = { "WhoFrameEditBoxClearButton" }

local function SkinWho()
    M:Dress(WHO_EDIT, { as = "editbox" })
    M:Dress(WHO_BUTTONS, { as = "button" })
end

-- 好友 / 邀请那一族独立小窗（加好友、战网邀请、好友的好友、拉新奖励）：全走窗口档 + deep，按钮/输入框由 deep 接住。
local ADDFRIEND_WINDOWS = {
    "AddFriendFrame", "BattleNetInviteFrame", "FriendsFriendsFrame",
    "RecruitAFriendRecruitmentFrame", "RecruitAFriendRewardsFrame",
}

--- 招兵买马 / 加好友族的装饰（纸底 / 角标 / 石质分隔 / 圆环）：每趟写 α0；稳定引用供 PollWatch 去重。
local function RecruitArtPass()
    if not M.active then return end
    Skin.With("friends", function()
        for i = 1, #ADDFRIEND_WINDOWS do
            local w = Skin:Need(ADDFRIEND_WINDOWS[i])
            if w then pcall(Skin.FadeAtlasBackdrop, Skin, w, FADE_RECRUIT_ATLAS, nil, 0) end
        end
    end)
end

local function SkinAddFriend()
    M:Dress(ADDFRIEND_WINDOWS, {
        window = true,
        inset = true,
        panel = { bgAlpha = 0.96 },
        deep = true,
    })
    RecruitArtPass()
    for i = 1, #ADDFRIEND_WINDOWS do
        local w = Skin:Need(ADDFRIEND_WINDOWS[i])
        if w and Widget and Widget.PollWatch and Widget:Readable(w) then
            Widget:PollWatch(w, RecruitArtPass, 2)
        end
    end
end

-- `CommunitiesFrameTab1..3` 在 1.60 没有实名（页签是 `TabSystemTemplate` 的运行期子件）⇒ 摘掉点名。

-- 社区 / 公会那一族对话框（新建/加入/设置/公会日志/新闻筛选/公会文本编辑/成员申请/头像选择）：窗口档 + deep。
local COMMUNITIES_DIALOGS = {
    "CommunitiesAddDialog", "CommunitiesCreateDialog", "CommunitiesSettingsDialog",
    "CommunitiesGuildLogFrame", "CommunitiesGuildNewsFiltersFrame",
    "CommunitiesGuildTextEditFrame", "CommunitiesTicketManagerDialog",
    "CommunitiesAvatarPickerDialog",
}

-- ===== 社区 / 公会窗的**内部** =====
-- **为什么"按字段 + 按形状"取**：本客户端 `CommunitiesFrame:GetChildren()` 返回**空表**（`GetNumChildren()` = 51，
-- `GetRegions()` 也 0）⇒ 窗口本体的 `deep` 扫不到任何子件，内部件只能从字段进（`.MemberList` / `.RosterTab` …）。
-- 更往里是 ScrollBox **回收复用**的行与条目、下标随时变 ⇒ 认件看形状（整宽且薄 ≤ 26 = 名册行，整宽且高 40–96 = 条目）。
-- 美术纪律（「铁槌图标被抹掉」判例）：这些控件里还挂着 16×16 职业图标、52×51 公会旗、30×30 功能图标 ⇒ **只压宽贴图**
-- （宽 ≥ 宿主宽 80%），绝不整框 `Skin:Strip(..., { regions = true })`。

--- 读字段（受限框上裸取字段会抛，统一裹住）。
local function Field(host, key)
    if not host then return nil end
    local ok, v = pcall(function() return host[key] end)
    if ok then return v end
    return nil
end

--- `GetChildren` / `GetRegions` 返回**多返回值**，必须用 `{ }` 包成表；捕获函数提到外面，否则轮询里每拍现造闭包。
local function captureKids(host)
    local _, kids = ns.Widget:ChildrenOf(host)
    return kids
end
local function captureRegions(host) return { host:GetRegions() } end
local function ListOf(host, getter)
    if not host or type(host[getter]) ~= "function" then return {} end
    local capture = getter == "GetChildren" and captureKids or captureRegions
    local ok, list = pcall(capture, host)
    if ok and type(list) == "table" then return list end
    return {}
end
local function ChildrenOf(host) return ListOf(host, "GetChildren") end
local function RegionsOf(host) return ListOf(host, "GetRegions") end

local function KindOf(obj)
    if not obj or type(obj.GetObjectType) ~= "function" then return nil end
    local ok, kind = pcall(obj.GetObjectType, obj)
    return ok and kind or nil
end

local function ShapeOf(obj)
    if not obj or type(obj.GetWidth) ~= "function" or type(obj.GetHeight) ~= "function" then return nil end
    local okW, w = pcall(obj.GetWidth, obj)
    local okH, h = pcall(obj.GetHeight, obj)
    if okW and okH and type(w) == "number" and type(h) == "number" then return w, h end
    return nil
end

--- 屏幕左右缘：`GetLeft/GetRight` 已是 UIParent 坐标，不要再乘缩放；要**比较大小** ⇒ 先过 `Secrets.CanRead`
--- （机密数字的 `type()` 仍是 "number"，只判类型会在受限窗口里抛），读不出返回 nil、下一趟再来。
local function EdgeOf(obj)
    if not obj or type(obj.GetLeft) ~= "function" or type(obj.GetRight) ~= "function" then return nil end
    local okL, l = pcall(obj.GetLeft, obj)
    local okR, r = pcall(obj.GetRight, obj)
    if okL and okR and type(l) == "number" and type(r) == "number"
        and Secrets.CanRead(l) and Secrets.CanRead(r) then
        return l, r
    end
    return nil
end

local function IsButton(obj)
    if not obj then return false end
    if KindOf(obj) == "Button" then return true end
    if type(obj.IsObjectType) == "function" then
        local ok, v = pcall(obj.IsObjectType, obj, "Button")
        return (ok and v) and true or false
    end
    return false
end

--- 只压**宽贴图**（宽 ≥ 宿主宽度 ratio，默认 0.8）：这是"压掉窗体装饰、留住 16×16 职业图标 / 公会旗 / 徽记"唯一的分界线。
local function FadeWideArt(host, ratio)
    local w0 = ShapeOf(host)
    -- 宽 0（还没排版）时门槛会塌成 0 ⇒ 连 16×16 职业图标都算"宽贴图"被压掉；这一趟不压，下一趟尺寸落地再来。
    if not w0 or w0 <= 0 then return 0 end
    local floor = w0 * (ratio or 0.8)
    local n = 0
    for _, reg in ipairs(RegionsOf(host)) do
        if KindOf(reg) == "Texture" and not Marked(reg, "art") then
            local w = ShapeOf(reg)
            if w and w >= floor then
                Skin:Fade(reg)
                n = n + 1
            end
        end
    end
    return n
end

--- 我们自己的一块平板（行 / 条目 / 页签的选中圈）：挂宿主下一层（`level - 1`）画在宿主贴图**后面**，不吃点击。
local function NewPlate(host, opts)
    if not host then return nil end
    local ok, plate = pcall(CreateFrame, "Frame", nil, host, "BackdropTemplate")
    if not ok or not plate then return nil end
    pcall(plate.SetAllPoints, plate, host)
    local level = (type(host.GetFrameLevel) == "function" and host:GetFrameLevel() or 1) - 1
    pcall(plate.SetFrameLevel, plate, math.max(0, level))
    pcall(plate.EnableMouse, plate, false)
    opts = opts or {}
    opts.thickness = opts.thickness or 1
    Widget:Theme(plate, opts)
    return plate
end

--- 悬停才出现的平板。**不走 HookScript**（会往暴雪按钮的脚本槽里写我们的函数、把整个按钮标脏），走 `Widget:HoverWatch` 轮询。
local function HoverPlate(host, alpha)
    if not host then return nil end
    local plate = Marked(host, "cfPlate")
    if plate then return plate end
    plate = NewPlate(host, { bgAlpha = alpha or 0.45, bgSurface = "hover", borderAlpha = 0 })
    if not plate then return nil end
    Mark(host, "cfPlate", plate)
    plate:Hide()
    Widget:HoverWatch(host, function() plate:Show() end, function() plate:Hide() end)
    return plate
end

--- 遍历子树里**整宽**的 Button（宽 ≥ 根宽 90%，高在 [minH, maxH]）；深度上限 5（名册行四层：内容 <- 滚动区 <- MemberList）。
local function EachWideButton(root, depth, minH, maxH, fn, floor)
    if not root or depth > 5 then return 0 end
    -- 门槛只按**原始根**算一次并原样传下去：以前每层重算，一进 8px 宽滚动轨门槛就塌成 7.2，把手与步进钮全被当成名册行。
    if not floor then
        local w0 = ShapeOf(root)
        -- 还没排版（宽 0 / 读不出）时门槛塌成 0，等于"整棵子树的钮都算行" ⇒ 这一趟不认件，下一趟尺寸落地再来。
        if not w0 or w0 <= 0 then return 0 end
        floor = w0 * 0.9
    end
    local n = 0
    for _, child in ipairs(ChildrenOf(root)) do
        if IsButton(child) then
            local w, h = ShapeOf(child)
            if w and h and w >= floor and h >= minH and h <= maxH then
                fn(child)
                n = n + 1
            end
        else
            n = n + EachWideButton(child, depth + 1, minH, maxH, fn, floor)
        end
    end
    return n
end

--- ScrollBox 的自绘滚动条：无名 Frame + 8px 把手 + 两个 17×11 步进钮，没有 `ScrollUpButton` 这类字段 ⇒ 按形状认
--- （窄而高 = 把手，矮而窄 = 步进钮）。步进钮只认 atlas（`ScrollArrowButton` 认得出来才动），压掉图不补 V 形就是
--- "箭头不见了"。实测**三段** `8x290 轨 → 8x252 槽 → 8x59 把手 Button`，把手不在轨的直接子件里 ⇒ 深度 3、必须递归。
local function SkinScrollRail(root)
    local function walk(node, d)
        if d > 3 then return end
        for _, kid in ipairs(ChildrenOf(node)) do
            if IsButton(kid) then
                local w, h = ShapeOf(kid)
                if w and h then
                    if w <= 16 and h >= 24 then
                        pcall(Skin.ScrollThumb, Skin, kid)
                    elseif h <= 14 and w <= 24 then
                        pcall(Skin.ScrollArrowButton, Skin, kid)
                    end
                end
            else
                walk(kid, d + 1)
            end
        end
    end
    walk(root, 1)
end

--- 把一个字段（可能是 Frame，也可能**本身就是 Texture**：`TopFiligree`）里的贴图逐张压掉，需要时递归子件。只写
--- Texture regions：`FilligreeOverlay` 是装饰边框（4 个 64×64 角 + 2 条 43×247 竖边），`PortraitOverlay` 是整窗覆盖层。
local function FadeTreeArt(host, depth)
    if not host then return 0 end
    local n = 0
    if KindOf(host) == "Texture" then
        -- `FadeHold` 而不是 `Fade`：这几件是**整窗覆盖层**，暴雪每趟刷新会把 α 抬回来，而 `Fade` 见标记早退、永远纠不回来。
        Skin:FadeHold(host)
        return 1
    end
    depth = depth or 0
    if depth > 3 then return 0 end
    for _, reg in ipairs(RegionsOf(host)) do
        if KindOf(reg) == "Texture" and not Marked(reg, "cfRule") then
            Skin:FadeHold(reg)
            n = n + 1
        end
    end
    for _, kid in ipairs(ChildrenOf(host)) do
        n = n + FadeTreeArt(kid, depth + 1)
    end
    return n
end

-- --- 名册页 -------------------------------------------------------------

--- 名册行（592×20 的 Button）：压掉整宽 ARTWORK 底图与 HIGHLIGHT，悬停换我们的平板；16×16 职业图标与名字由宽度判据保住。
--- 选中行**没有**可靠判据（选中/离线/交替画在同一张 ARTWORK 上、α 全 1），选中信息仍由右侧成员详情接住。
local function SkinRosterRow(row)
    if Marked(row, "cfRow") then return end
    Mark(row, "cfRow", true)
    FadeWideArt(row)
    HoverPlate(row, 0.45)
end

--- 表头：6 个排序按钮的列底（(宽-9)×24 的 BACKGROUND）与高亮都压掉，只留文字，再在按钮下沿拉一条发丝线（靠线不靠色块）。
local function SkinRosterHeader(header)
    -- 线没画出来就不算做完：只认 `cfHeader` 会在读不到位置那拍早退、标记已落，发丝线**永远补不回来** ⇒ 两个标记都要判。
    if Marked(header, "cfHeader") and Marked(header, "cfRule") then return end
    Mark(header, "cfHeader", true)
    -- 表头**自己**那层大图：617×60 列底 + `_UI-Frame-TopTileStreaks` 43 高 + `UI-Frame-Inner*` 3px 内框；不压它分栏线画在羊皮纸带上。
    for _, reg in ipairs(RegionsOf(header)) do
        if KindOf(reg) == "Texture" and not Marked(reg, "cfRule") then
            local w, h = ShapeOf(reg)
            if w and h and (w >= 200 or h >= 100) then Skin:Fade(reg) end
        end
    end
    local cells = {}
    for _, child in ipairs(ChildrenOf(header)) do
        if IsButton(child) then
            local w, h = ShapeOf(child)
            if w and h and h <= 30 and w >= 20 then
                FadeWideArt(child)
                cells[#cells + 1] = child
            end
        end
    end
    if #cells == 0 then return end
    -- **创建序 ≠ 视觉序**（六颗排序钮视觉左起 3,5,2,1,6，`cells[1]` 在 L=843）⇒ 按实际位置取最左/最右，线跟着列宽走。
    local left, right, minL, maxR
    for _, cell in ipairs(cells) do
        local l, r = EdgeOf(cell)
        if l and (not minL or l < minL) then minL, left = l, cell end
        if r and (not maxR or r > maxR) then maxR, right = r, cell end
    end
    if not left or not right then return end
    local tex = header:CreateTexture(nil, "ARTWORK")
    tex:SetTexture(Media.texture["monet_hairline"])
    tex:SetPoint("TOPLEFT", left, "BOTTOMLEFT", 0, -1)
    tex:SetPoint("TOPRIGHT", right, "BOTTOMRIGHT", 0, -1)
    tex:SetHeight(Media:SnapUnit(1))
    local r, g, b = Color:GetEdge()
    tex:SetVertexColor(r, g, b, 0.55)
    Mark(header, "cfRule", tex)
end

--- 表头那一行是 `MemberList` 里**唯一**挂着 ≥3 个矮按钮的 Frame（617×60）。
local function FindHeaderRow(list)
    for _, child in ipairs(ChildrenOf(list)) do
        if KindOf(child) == "Frame" then
            local count = 0
            for _, kid in ipairs(ChildrenOf(child)) do
                if IsButton(kid) then
                    local w, h = ShapeOf(kid)
                    if w and h and h <= 30 and w >= 20 then count = count + 1 end
                end
            end
            if count >= 3 then return child end
        end
    end
    return nil
end

--- 勾选框的勾：暴雪 checked 贴图是 32×32、铺满整格，和 12px 标签并排像色斑 ⇒ 缩到 62% 居中（图仍由 `Skin:CheckButton` 换），幂等。
local function FitCheckMark(check)
    local ok, tex = pcall(function() return check.GetCheckedTexture and check:GetCheckedTexture() end)
    if not ok or not tex then return end
    if Marked(tex, "cfCheckFit") then return end
    Mark(tex, "cfCheckFit", true)
    local w = ShapeOf(check) or 24
    local size = math.max(8, math.floor(w * 0.62))
    pcall(tex.ClearAllPoints, tex)
    pcall(tex.SetPoint, tex, "CENTER", check, "CENTER", 0, 0)
    pcall(tex.SetSize, tex, size, size)
end

local function SkinRoster(frame)
    local list = Field(frame, "MemberList")
    if not list or not Skin:IsScriptObject(list) then return end

    -- ⚠ 结构件（表头 / 勾选框 / 滚动轨 / 行）只在窗口首次显示且停在这一页时才存在，登录那趟 `MemberList` 还空 ⇒ 一次性标记只盖静态美术。
    if not Marked(list, "cfArt") then
        Mark(list, "cfArt", true)
        for _, child in ipairs(ChildrenOf(list)) do
            for _, reg in ipairs(RegionsOf(child)) do
                local w, h = ShapeOf(reg)
                if KindOf(reg) == "Texture" and w and h and w >= 200 and h >= 100 then Skin:Fade(reg) end
            end
        end
    end

    SkinScrollRail(list)

    local header = Marked(list, "cfHeaderRef") or FindHeaderRow(list)
    if header then
        Mark(list, "cfHeaderRef", header)
        SkinRosterHeader(header)
    end
    if not Marked(list, "cfCheck") then
        for _, child in ipairs(ChildrenOf(list)) do
            if KindOf(child) == "CheckButton" and type(child.GetChecked) == "function" then
                Mark(list, "cfCheck", true)
                pcall(Skin.CheckButton, Skin, child)
                FitCheckMark(child)
            end
        end
    end

    EachWideButton(list, 0, 0, 26, SkinRosterRow)
end

-- --- 左栏俱乐部列表 -----------------------------------------------------

--- 俱乐部条目（171×68）：压掉整宽底图三层（normal / pressed / 悬停高亮），公会旗、徽记、加号图标全部留下。选中标志：
--- 暴雪会把 `communities-nav-button-green-pressed` 挂回同一张 region（只动 atlas、α 一直 1）⇒ 压显示、另画左缘竖线。
local function SkinClubEntry(entry)
    if Marked(entry, "cfEntry") then return end
    Mark(entry, "cfEntry", true)
    FadeWideArt(entry)
    HoverPlate(entry, 0.4)

    local sel
    for _, reg in ipairs(RegionsOf(entry)) do
        if KindOf(reg) == "Texture" and type(reg.GetAtlas) == "function" then
            local ok, atlas = pcall(reg.GetAtlas, reg)
            if ok and type(atlas) == "string" and atlas:find("pressed", 1, true) then sel = reg break end
        end
    end
    if sel then Mark(entry, "cfSel", sel) end

    local accent = entry:CreateTexture(nil, "OVERLAY")
    accent:SetTexture(Media.texture.blank)
    accent:SetPoint("TOPLEFT", entry, "TOPLEFT", 0, 0)
    accent:SetPoint("BOTTOMLEFT", entry, "BOTTOMLEFT", 0, 0)
    accent:SetWidth(Media:SnapUnit(3))
    local r, g, b = Color:GetPrimary()
    accent:SetVertexColor(r, g, b, 0.9)
    accent:Hide()
    Mark(entry, "cfAccent", accent)
end

local function TouchClubEntry(entry)
    SkinClubEntry(entry)
    local accent, sel = Marked(entry, "cfAccent"), Marked(entry, "cfSel")
    if not accent or not sel then return end
    local on = false
    local ok, atlas = pcall(sel.GetAtlas, sel)
    if ok and type(atlas) == "string" and atlas ~= "" then on = true end
    accent:SetShown(on)
end

--- 左栏装饰字段：`TopFiligree` / `BottomFiligree` 本身就是 Texture，`FilligreeOverlay` 是 4 个 64×64 角 + 2 条竖边；都不是条目容器。
local CLUB_ART_FIELDS = { "TopFiligree", "BottomFiligree", "FilligreeOverlay", "InsetFrame" }

local function SkinClubList(frame)
    local rail = Field(frame, "CommunitiesList")
    if not rail or not Skin:IsScriptObject(rail) then return end

    if not Marked(rail, "cfArt") then
        Mark(rail, "cfArt", true)
        local hosts = { rail }
        for _, child in ipairs(ChildrenOf(rail)) do hosts[#hosts + 1] = child end
        for _, host in ipairs(hosts) do
            for _, reg in ipairs(RegionsOf(host)) do
                local w, h = ShapeOf(reg)
                if KindOf(reg) == "Texture" and w and h and w >= 100 and h >= 100 then Skin:Fade(reg) end
            end
        end
    end

    -- 花边字段每趟复检（暴雪切页会把这些框重新 `Show` 并抬回 α1；`Skin:Fade` 幂等）。
    for _, key in ipairs(CLUB_ART_FIELDS) do
        FadeTreeArt(Field(rail, key), 1)
    end

    -- 滚动轨与条目同理：只在窗口显示后才建出来，每趟重找（两个 helper 自己带幂等标记）。
    SkinScrollRail(rail)
    EachWideButton(rail, 0, 40, 96, TouchClubEntry)
end

-- --- 右侧图标页签 -------------------------------------------------------

--- 图标页签（32×32）：暴雪底板是 **64×64** BORDER、图标是 30×30 ARTWORK ⇒ 压底板与选中标志、留图标，选中态用 1px 边。
local COMMUNITY_TABS = {
    "RosterTab", "ChatTab", "GuildInfoTab", "GuildBenefitsTab", "GuildPreferredPlaySettingsTab",
}

local function SkinIconTab(tab)
    if not tab or Marked(tab, "cfTab") or not Skin:IsScriptObject(tab) then return end
    Mark(tab, "cfTab", true)

    local icon
    for _, reg in ipairs(RegionsOf(tab)) do
        if KindOf(reg) == "Texture" then
            local w = ShapeOf(reg)
            if w then
                if w >= 48 then
                    Skin:Fade(reg)                      -- 64×64 暴雪页签底板
                elseif w >= 31 and w <= 40 then
                    Skin:Fade(reg)                      -- 32×32 选中标志 / 高光
                elseif w >= 24 and w <= 30 and not icon then
                    local ok, tex = pcall(function() return reg.GetTexture and reg:GetTexture() end)
                    if ok and tex ~= nil then icon = reg end
                end
            end
        end
    end
    if icon then Mark(tab, "cfIcon", icon) end
    local ring = NewPlate(tab, { bgAlpha = 0, borderAlpha = 0 })
    if ring then Mark(tab, "cfRing", ring) end
end

local function SyncIconTabs(frame)
    for _, key in ipairs(COMMUNITY_TABS) do
        local tab = Field(frame, key)
        if tab and Skin:IsScriptObject(tab) then
            SkinIconTab(tab)
            local ring, icon = Marked(tab, "cfRing"), Marked(tab, "cfIcon")
            local checked = false
            if type(tab.GetChecked) == "function" then
                local ok, v = pcall(tab.GetChecked, tab)
                checked = (ok and v) and true or false
            end
            if icon then pcall(icon.SetAlpha, icon, checked and 1 or 0.55) end
            if ring and type(ring.SetBackdropBorderColor) == "function" then
                local r, g, b = Color:GetHighlight()
                pcall(ring.SetBackdropBorderColor, ring, r, g, b, checked and 0.95 or 0)
            end
        end
    end
end

-- --- 动作钮与筛选下拉 ---------------------------------------------------

--- 窗口自带的文字钮与三个筛选下拉。图标钮（`AddToChatButton` / `CommunitiesCalendarButton`）不在这里：
--- 它们的语义全靠那张 30×30 图标，走通用档有把图标压成 α0 的风险。
local COMMUNITY_CONTROLS = {
    "InviteButton", "GuildLogButton",
    "CommunitiesListDropdown", "CommunityMemberListDropdown", "GuildMemberListDropdown",
}

local function SkinCommunityControls(frame)
    for _, key in ipairs(COMMUNITY_CONTROLS) do
        local obj = Field(frame, key)
        if obj and not Marked(obj, "cfControl") and Skin:IsScriptObject(obj) then
            Mark(obj, "cfControl", true)
            pcall(Skin.Button, Skin, obj, { size = 12 })
        end
    end
end

--- 窗口本体的装饰件：`GetRegions()` 返回 **0 张**，但**字段**能拿到整窗那一层 —— `PortraitOverlay`（814×426）挂
--- 4 张 60×60 徽记，`PortraitContainer`（1×1 宿主）挂 62×62 公会徽记，**画出来的都是肖像** ⇒ 按既定口径一起压掉。
--- `TitleContainer` / `CommunitiesControlFrame` 无可见贴图，留着每趟复检；⚠ 都是整窗覆盖层、里面没有功能图标。
local COMMUNITY_WINDOW_ART = { "PortraitOverlay", "PortraitContainer", "TitleContainer", "CommunitiesControlFrame" }

local function SkinWindowArt(frame)
    for _, key in ipairs(COMMUNITY_WINDOW_ART) do
        FadeTreeArt(Field(frame, key), 1)
    end
end

--- 一整趟内部补扫：首次应用与轮询共用**同一个**稳定函数（`PollWatch` 按函数身份去重，现造闭包会每次多挂一条）。
local function CommunitiesBodyPass()
    local frame = _G.CommunitiesFrame
    if not frame or not Skin:IsScriptObject(frame) then return end
    if not Widget:Readable(frame) then return end

    SkinWindowArt(frame)
    SkinRoster(frame)
    SkinClubList(frame)
    SyncIconTabs(frame)
    SkinCommunityControls(frame)

    -- 暴雪切页 / 刷新会把压过的贴图 alpha 抬回来 ⇒ 每趟写回 α0；只对两个内容区递归（窗口本体 `GetChildren()` 为空）。
    local list = Field(frame, "MemberList")
    if list then Skin:ReassertHidden(list, 0) end
    local rail = Field(frame, "CommunitiesList")
    if rail then Skin:ReassertHidden(rail, 0) end
end

local function SkinCommunities()
    -- **窗口本体不开 `deep`**：这一层 `GetChildren()` 返回空表，轮询碰不到真控件；内部件由 `CommunitiesBodyPass` 接管。
    M:Dress("CommunitiesFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 },
    })
    M:Dress(COMMUNITIES_DIALOGS, {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true,
    })

    CommunitiesBodyPass()

    local frame = _G.CommunitiesFrame
    if frame and not Marked(frame, "cfPoll") then
        Mark(frame, "cfPoll", true)
        -- 1 秒一趟：行与条目是 ScrollBox 回收复用的，翻页 / 换公会 / 滚动时才需要补。
        Widget:PollWatch(frame, CommunitiesBodyPass, 1)
    end
end

-- 1.60：公会/好友/社区合并进 `SocialUIFrame`；`GuildFrame`（零售 12.x 的名字）在本客户端**不存在** ⇒ 摘掉，别再挂缺失名单。
local GUILD_FRAMES = { "GuildControlUI", "GuildRegistrarFrame", "GuildInviteFrame" }

local function SkinGuild()
    M:Dress(GUILD_FRAMES, { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })
    -- **名册滚动区不再点名**：`GuildRosterScrollFrame` / `RosterScrollFrame` 两种拼法都是照参考件猜的、实名一个没有
    -- ⇒ 名册是 `ScrollBox` + `MinimalScrollBar`，由上面 `M:Dress(...)` 的 `deep` 接住。
end

local CALENDAR_FRAMES = { "CalendarFrame", "GameCalendarFrame", "GameCalendarFrameSet" }

local function SkinCalendar()
    M:Dress(CALENDAR_FRAMES, { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })
end

-- Chat: 窗口壳、滚动条、切换/频道钮与输入框。聊天区用低浓度平板（浮在世界之上，要能透），不用整窗板；
-- `ChatFrameN` 的 Background 在 BACKDROP_PIECES 里，Strip 已淡掉暴雪蓝。`ChatFrame1..10` 与其 `EditBox` 十个全在，
-- 5..10 只是 `IsShown()=false` ⇒ 先套好皮，玩家启用备用窗口时不露暴雪原样的输入框。
local CHAT_FRAMES = {
    "ChatFrame1", "ChatFrame2", "ChatFrame3", "ChatFrame4", "ChatFrame5",
    "ChatFrame6", "ChatFrame7", "ChatFrame8", "ChatFrame9", "ChatFrame10",
}

-- **实机**：`ChatFrame1..4ScrollFrame` 没有实名（滚动条是运行期 `ScrollBar` 子件）⇒ 不点名，由深扫 / `Skin:ScanScrollArrows` 接。

-- 右下角两枚按钮：`ChatFrameToggleButton` 是 3.x 旧名、本客户端无存在证据；实名的是 `ChatFrameMenuButton`（Camelot 同款）。
local CHAT_BUTTONS = { "ChatFrameMenuButton", "ChatFrameChannelButton" }

-- 页签命名是 **`ChatFrame<N>Tab`**（不是老框架的 `ChatFrameTab<N>`）；1..10 十个全在，备用窗此刻 `IsShown()=false`
-- 但**出生就要涂**，否则用户多开一个窗就露出暴雪原样页签。`fullAlpha = true`：暴雪会把非活动 / 未读页签**整框**淡到
-- 0.2~0.4，我们的贴图与文字跟着消失；抬回 1 后选中态由我们自己的下划线表达（`Skin:UpdateTabState`）。
local CHAT_TABS = {
    "ChatFrame1Tab", "ChatFrame2Tab", "ChatFrame3Tab", "ChatFrame4Tab", "ChatFrame5Tab",
    "ChatFrame6Tab", "ChatFrame7Tab", "ChatFrame8Tab", "ChatFrame9Tab", "ChatFrame10Tab",
}

local CHAT_EDITS = {
    "ChatFrame1EditBox", "ChatFrame2EditBox", "ChatFrame3EditBox", "ChatFrame4EditBox",
    "ChatFrame5EditBox", "ChatFrame6EditBox", "ChatFrame7EditBox", "ChatFrame8EditBox",
    "ChatFrame9EditBox", "ChatFrame10EditBox",
}

-- `ChatChannelManagerPopup` / `EditChannelPopup` 及三颗按钮名在 1.60 不存在（真身是 `ChannelFrame` + `CreateChannelPopup`）⇒ 摘掉。
local CHAT_CHANNEL_POPUPS = { "CreateChannelPopup" }

-- A 档补：频道主窗 + 聊天设置窗（实机 skin-coverage 核对存在）。
local CHAT_EXTRA_WINDOWS = { "ChannelFrame", "ChatConfigFrame" }

--- 聊天框"贴底"已移除。**ChatFrame1 是暴雪 EditMode 的系统帧（system=8）**，从插件对它做 ClearAllPoints / SetPoint /
--- SetClampRectInsets 会把这个帧永久标脏（AGENTS.md 的 "anchor family connection"）；一脏，编辑模式
--- `InvokeOnAnyEditModeSystemAnchorChanged` 用 `secureexecuterange` 遍历 52 个系统帧时整段被执行带脏 ⇒ 实机：
--- `GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted by 'MonetUI'`。位置交给暴雪/玩家。
--- 外观美化（Strip + Panel + 滚动条 + 按钮 + 输入框）保留；需要贴底请在编辑模式里拖（暴雪自己的安全路径）。

-- === CHAT BAND §8.89 BEGIN ===
--- 方案 C：输入框嵌在「框体内顶部」。实机 cf `B32 H256 T288`（lvl5）、eb `T389 B357`（lvl1）、Tab/GDM lvl2/lvl1 ⇒ 直接挪进
--- cf 矩形会被消息文字盖住（lvl1 < lvl5）⇒ 改法：cf 高度减 32、skinBg 上沿上扩 32、eb 底边贴 cf 顶（落在 T256..T288 空带）；
--- 同时把页签容器 `GeneralDockManager` 抬回 CHAT_INPUT_BAND（否则它跟着掉进输入带、被 eb 吃掉点击）。
--- **改尺寸安全、改位置污染**：对 ChatFrame1 调 SetHeight 不扩散污染（taint.log 空），而 SetPoint / SetClampRectInsets
--- 会把帧标脏 ⇒ 只改**高度**，位置和宽度完全交给暴雪/玩家。
local CHAT_INPUT_BAND = 32        -- 必须等于 EditBox 模板的 `<Size y="32"/>`
--- 页签**挪到聊天框底边外侧**：输入框已还给客户端（锚回 `ChatFrame1` 顶边），页签若同区必被输入框压住 ⇒ 钉到背板底边、常显。
local CHAT_TAB_AT_BOTTOM = true   -- 页签落位：true = 框底外侧（常显）；false = 旧的输入带内（悬停淡入）
local CHAT_INPUT_BOOST = 3        -- §8.92 聚焦时 EditBox 抬到 GDM 之上所需的层数（页签 Tab = GDM+1）
local CHAT_TAB_FADE   = 0.18      -- 页签淡入淡出时长（秒），贴近 Chattynator 的 0.15（§8.90 改读配置）
--- 输入框空闲渐隐（`fade` 档）：四个时长沿用参考实现，但**驱动方式全换** —— 它的 `UIFade` 在本客户端是 nil，且
--- `OnEditFocus` 脚本槽**已全被暴雪占用** ⇒ 改私有 OnUpdate 插值帧 + 每 0.2 秒查 `HasFocus`，一个脚本也不占。
local CHAT_EDIT_IDLE_ALPHA  = 0.25   -- 空闲透明度
local CHAT_EDIT_FADE_OUT    = 0.35   -- 淡出时长（秒）
local CHAT_EDIT_FADE_IN     = 0.20   -- 淡入时长（秒）
local CHAT_EDIT_IDLE_DELAY  = 3.0    -- 失焦后多久开始渐隐（秒）
local CHAT_EDIT_POLL_STEP   = 0.2    -- 焦点态判定节流间隔（秒）
--- 三层底板统一口径：三处 RGB 相同、浓度三档（聊天框 0.349 / 页签 0.902 / 输入框 0.902）、边框两档（页签 0.80、其余 1.00）
--- ⇒ 挨在一起读成"页签是实心块、聊天框只剩一圈线"。现统一：底板 CHAT_PLATE_ALPHA、边框 CHAT_EDGE_ALPHA，**改档要一起改**。
local CHAT_PLATE_ALPHA = 0.35     -- 底板浓度（对齐聊天框既有的 0.35）
local CHAT_EDGE_ALPHA  = 0.80     -- 边框浓度（对齐页签既有的 0.80）
local CHAT_PIN_FNS = {}           -- 名字 → 稳定闭包（PollWatch 按引用去重）
local CHAT_HOVER = setmetatable({}, { __mode = "k" })  -- frame → true：任一悬停即显示页签
local KNOWN_EB = {}               -- 已纳入频道色跟踪的输入框基础名（ChatFrameN）
local CHAT_CHANNEL_STATE = {}     -- controlBg → 上次频道色；稳定轮询只在颜色变化时重刷
local INPUT_LAYER = {}            -- §8.92 名字 → { eb = 原始 frameLevel, cb = 原始背板 level }
local chatHideToken = 0
local CHAT_FADE_TARGET           -- 淡入淡出目标 alpha（1 显示 / 0 隐藏）
local CHAT_FADE_FRAME            -- 承载 OnUpdate 插值的私有帧（仅在真客户端创建）
--- 输入框渐隐状态：name → { cur, target, idleSince, pollAt }；`cur` 是我们认定的 alpha（不每帧回读，避免抖）。
local EDIT_FADE = {}
local EDIT_FADE_FRAME            -- 私有 OnUpdate 帧，仅在存在 fade 档时创建

local ChatBand = {}
ChatBand.dynamic = {}    -- 运行期新建的临时聊天窗名（FCF_OpenTemporaryWindow，>10）

local function ReadNum(v)
    local S = ns.Secrets
    if type(v) ~= "number" then return nil end
    if S and S.IsSecret and S.IsSecret(v) then return nil end
    return v
end
ChatBand.ReadNum = ReadNum

--- 目标高度每次从 Minimap 现算 ⇒ 天然幂等，不需要「记住 base」的账本，玩家改高度 / `FCF_DockUpdate` 重排由下一拍纠回。
--- 固定扣掉 `CHAT_INPUT_BAND` ⇒ cf 顶边 = `minimapTop - 32`（实机小地图 T256 ⇒ cf 高 224 ⇒ cf 顶 256）。
function ChatBand:TargetHeight()
    local mm = Skin:Need("Minimap")
    if not mm or type(mm.GetHeight) ~= "function" then return nil end
    local ok, h = pcall(mm.GetHeight, mm)
    if not ok or type(h) ~= "number" or h <= CHAT_INPUT_BAND then return nil end
    return h - CHAT_INPUT_BAND
end

--- 只对**一个** cf 校高度；PollWatch 每窗一拍各管各的，不对 10 个窗重复全扫。
function ChatBand:PinHeight(cf)
    local target = self:TargetHeight()
    if not target or not cf or type(cf.GetHeight) ~= "function" then return false end
    local ok, cur = pcall(cf.GetHeight, cf)
    if ok and type(cur) == "number" and math.abs(cur - target) <= 0.5 then return false end
    pcall(cf.SetHeight, cf, target)
    return true
end

local function MatchChatHeight()
    ChatBand:IterateFrames(function(name)
        local f = Skin:Need(name)
        if f then ChatBand:PinHeight(f) end
    end)
end
ChatBand.MatchChatHeight = MatchChatHeight

--- 压掉 cf 自带的"黑底板 + 16px 黑边框"：`GetRegions()` 有 9 张 Texture（1 张 BACKGROUND 447×233 全黑 + 8 张 BORDER），
--- **vertex alpha 与 GetAlpha 都是 0.25** ⇒ 叠在我们的 skinBg（0.35）之上框体实际压暗 ≈ 0.51，正是"页签块通透、
--- 聊天框发实"的来源。只写 SetAlpha(0)，判据只看 layer + Texture；被暴雪重设由 1 秒轮询纠回。
function ChatBand:FadeNativePlate(cf)
    if not cf or type(cf.GetRegions) ~= "function" then return end
    local okR, regions = pcall(function() return { cf:GetRegions() } end)
    if not okR then return end
    for _, reg in ipairs(regions) do
        if type(reg) == "table" and type(reg.SetAlpha) == "function" then
            local okK, kind = pcall(reg.GetObjectType, reg)
            local okL, layer = pcall(reg.GetDrawLayer, reg)
            if okK and kind == "Texture" and okL
                and (layer == "BACKGROUND" or layer == "BORDER") then
                local okA, a = pcall(reg.GetAlpha, reg)
                if not okA or a ~= 0 then pcall(reg.SetAlpha, reg, 0) end
            end
        end
    end
end

--- 输入框：底边贴 cf 顶边填满 32 空带，**两个锚点都要判**（`FCF_DockUpdate` 可能只改第二点）；绝不碰 cf 的 SetPoint（taint）。
function ChatBand:PinEditBox(name)
    local cf = Skin:Need(name)
    local eb = Skin:Need(name .. "EditBox")
    if not cf or not eb then return false end
    local okA, p1, a1, rp1, x1, y1 = pcall(eb.GetPoint, eb, 1)
    local okB, p2, a2, rp2, x2, y2 = pcall(eb.GetPoint, eb, 2)
    local already = okA and okB
        and p1 == "BOTTOMLEFT" and a1 == cf and rp1 == "TOPLEFT"
        and p2 == "BOTTOMRIGHT" and a2 == cf and rp2 == "TOPRIGHT"
        and math.abs((ReadNum(x1) or 99) - 0) < 0.6
        and math.abs((ReadNum(y1) or 99) - 0) < 0.6
        and math.abs((ReadNum(x2) or 99) - 0) < 0.6
        and math.abs((ReadNum(y2) or 99) - 0) < 0.6
    if not already then
        pcall(eb.ClearAllPoints, eb)
        pcall(eb.SetPoint, eb, "BOTTOMLEFT", cf, "TOPLEFT", 0, 0)
        pcall(eb.SetPoint, eb, "BOTTOMRIGHT", cf, "TOPRIGHT", 0, 0)
    end
    -- 暴雪把非活动窗口的输入框整框淡到 0.35，显示着的抬回不透明；`fade` 档的 alpha 归 `EditFadeStep` 管，拉回 1 会永远渐不隐。
    local okS, shown = pcall(eb.IsShown, eb)
    if okS and shown and self:EditBoxMode() ~= "fade" then
        local okAl, aRaw = pcall(eb.GetAlpha, eb)
        local a = okAl and ReadNum(aRaw) or nil
        if a and a < 0.99 then pcall(eb.SetAlpha, eb, 1) end
    end
    return not already
end

--- 输入框与页签同区的层级切换：聚焦时暴雪把 EditBox 显示出来，与页签同区、原始 level 等于 GDM 会被压住 ⇒ 把 eb 与
--- 它的 controlBg 一起抬到 GDM 之上，失焦原样放回；原始 level 记在旁表，反复聚焦不会越抬越高。**订正**：
--- 「页签（GDM+1）压得住输入框」是错的 —— 那 +1 是 GDM **子树内部**层级；裁决时 GDM 子树整体拿 GDM 的 level（L1）
--- 与直接挂 UIParent 的输入框（L1）比 → **平局**，按建框先后（晚建赢）。故三态：聚焦 GDM+BOOST / 常显 GDM−1 / 隐藏还原。
function ChatBand:SyncInputLayer(name, shownOverride)
    local eb = Skin:Need(name .. "EditBox")
    if not eb or type(eb.SetFrameLevel) ~= "function" then return end

    -- 原始层级在**第一次见到**时就记（不是第一次聚焦）：fade / show 档可能永远不聚焦，没记就无从还原。
    local rec = INPUT_LAYER[name]
    if not rec then
        local okE, el = pcall(eb.GetFrameLevel, eb)
        rec = { eb = (okE and type(el) == "number") and el or nil, cb = nil }
        local cb = Marked(eb, "controlBg")
        if cb and type(cb.GetFrameLevel) == "function" then
            local okC, cl = pcall(cb.GetFrameLevel, cb)
            rec.cb = (okC and type(cl) == "number") and cl or nil
        end
        INPUT_LAYER[name] = rec
    end

    local gdm = Skin:Need("GeneralDockManager")
    local gl = 1
    if gdm then
        local okG, g = pcall(gdm.GetFrameLevel, gdm)
        if okG and type(g) == "number" then gl = g end
    end

    local okF, focused = pcall(eb.HasFocus, eb)
    local okS, shown = pcall(eb.IsShown, eb)
    -- shownOverride：HideEditBox 在 SetShown **之前**调本函数（先抬层再显示，防闪），那一刻 IsShown 还是旧值。
    -- **不能写 `and/or` 短路**：override 为 false 时 `false or ...` 会落回读实际值，"还原"分支被吞成"压档"。
    local isShown
    if shownOverride ~= nil then
        isShown = shownOverride
    else
        isShown = okS and shown == true
    end
    local want
    if okF and focused == true then
        want = gl + CHAT_INPUT_BOOST            -- 聚焦：抬到页签之上（§8.92 原设计）
    elseif isShown then
        want = math.max(0, gl - 1)              -- 常显未聚焦：压到页签子树之下，点击归页签
    else
        want = rec.eb or 1                      -- 隐藏（hide 档空闲）：还原原始层级
    end
    pcall(eb.SetFrameLevel, eb, want)

    local cb = Marked(eb, "controlBg")
    if cb and type(cb.SetFrameLevel) == "function" then
        local cbWant = ((okF and focused == true) or isShown) and math.max(0, want - 1) or rec.cb
        if cbWant then pcall(cb.SetFrameLevel, cb, cbWant) end
    end
    self:SyncEditMouse(name)   -- 聚焦边沿：立刻能吃点击
end

--- 输入框隐藏档：平时 `SetShown(false)`；用户聚焦（Enter / 点聊天框）时暴雪会自动 Show 并聚焦，失焦后下一拍重新隐藏。
function ChatBand:HideEditBox(name)
    -- §8.96：`fade` 档靠 alpha 表达，不用显隐；两条路都写会闪。
    if self:EditBoxMode() == "fade" then
        self:HoldEditBox(name)
        return
    end
    local eb = Skin:Need(name .. "EditBox")
    if not eb then return end
    local okF, focused = pcall(eb.HasFocus, eb)
    local show = okF and focused
    -- 先抬层再显示，否则这一拍 EditBox 会先以原 level 露出来被页签压住闪一下；shownOverride 传目标显隐态。
    self:SyncInputLayer(name, show)
    pcall(eb.SetShown, eb, show)
    -- controlBg 背板（输入框背景色 / 频道色）必须同步显隐，否则 EditBox 藏了、背景色还挂在那（用户反馈过）。
    local okM, cb = pcall(Marked, eb, "controlBg")
    if okM and cb and type(cb.SetShown) == "function" then
        pcall(cb.SetShown, cb, show)
    end
end

--- `fade` 档"保持显示"：输入框**始终 shown**，只靠 alpha 表达空闲/聚焦；必须与 `HideEditBox` 的 SetShown 二值路径互斥。
function ChatBand:HoldEditBox(name)
    local eb = Skin:Need(name .. "EditBox")
    if not eb then return end
    local okS, shown = pcall(eb.IsShown, eb)
    if okS and not shown then pcall(eb.SetShown, eb, true) end

    local st = EDIT_FADE[name]
    if not st then
        local okA, a = pcall(eb.GetAlpha, eb)
        local cur = (okA and type(a) == "number") and a or 1
        st = { cur = cur, from = cur, target = cur, idleSince = nil, pollAt = 0 }
        EDIT_FADE[name] = st
    end
    self:EnsureEditFadeFrame()
end

--- 退出渐隐档（切到 hide / show）时把 alpha 复位成 1 并清状态，否则残留的 0.25 会跟着输入框进到别的档位。
function ChatBand:ReleaseEditFade(name)
    if not EDIT_FADE[name] then return end
    EDIT_FADE[name] = nil
    self:SetEditAlpha(name, 1)
    self:SyncEditMouse(name)
end

--- 输入框鼠标仲裁（三档通用）。一次修复（关时 + AnyHover 开回来）实机不够：悬停是点击的前置，悬停即开等于没关；
--- 把输入框压到 L0、页签 L2 仍被抢 ⇒ **本客户端点击裁决不看 level**，唯一自洽的是建框先后（早建赢）。点击让位只能走
--- "退出仲裁"：**鼠标关掉的框不参与裁决** —— 输入框显示时鼠标在任何页签上恒让位，其余位置聚焦或悬停自身时开。
function ChatBand:SyncEditMouse(name)
    local eb = Skin:Need(name .. "EditBox")
    if not eb or type(eb.EnableMouse) ~= "function" then return end
    local want = false
    local okS, shown = pcall(eb.IsShown, eb)
    if okS and shown == true then
        local overTab = false
        for _, cn in ipairs(CHAT_FRAMES) do
            local t = Skin:Need(cn .. "Tab")
            if t and not overTab then
                local okO, o = pcall(t.IsMouseOver, t)
                if okO and o == true then overTab = true end
            end
        end
        if not overTab then
            for cn in pairs(self.dynamic) do
                local t = Skin:Need(cn .. "Tab")
                if t and not overTab then
                    local okO, o = pcall(t.IsMouseOver, t)
                    if okO and o == true then overTab = true end
                end
            end
        end
        if not overTab then
            local okF, focused = pcall(eb.HasFocus, eb)
            local okO, overEb = pcall(eb.IsMouseOver, eb)
            want = (okF and focused == true) or (okO and overEb == true)
        end
    end
    local okM, was = pcall(eb.IsMouseEnabled, eb)
    if not okM or was ~= want then
        pcall(eb.EnableMouse, eb, want)
    end
end

--- 私有插值帧：一个 OnUpdate 推进所有输入框（每个 eb 各挂一个会散成十几个脚本）；焦点态每 `CHAT_EDIT_POLL_STEP` 秒判一次。
local function EditFadeStep(_, dt)
    local now = 0
    if type(GetTime) == "function" then
        local ok, t = pcall(GetTime)
        if ok and type(t) == "number" then now = t end
    end
    local alive = false
    for name, st in pairs(EDIT_FADE) do
        local eb = Skin:Need(name .. "EditBox")
        local okS, shown = false, false
        if eb then okS, shown = pcall(eb.IsShown, eb) end
        if not (eb and okS and shown) then
            st.pollAt = 0          -- 窗口被藏起来：清掉节流，下次露面立刻重判
        else
            alive = true
            if now >= (st.pollAt or 0) then
                st.pollAt = now + CHAT_EDIT_POLL_STEP
                local okF, focused = pcall(eb.HasFocus, eb)
                focused = okF and focused == true
                if focused then
                    st.idleSince = nil
                    if st.target ~= 1 then st.from = st.cur; st.target = 1 end
                else
                    st.idleSince = st.idleSince or now
                    local want = (now - st.idleSince >= CHAT_EDIT_IDLE_DELAY) and CHAT_EDIT_IDLE_ALPHA or 1
                    if st.target ~= want then st.from = st.cur; st.target = want end
                end
                -- 焦点边沿同拍结算层级 + 鼠标（0.2s 节流够快；SyncInputLayer 末尾自带 SyncEditMouse）。
                ChatBand:SyncInputLayer(name)
            end
            local cur, tgt = st.cur or 1, st.target or 1
            if math.abs(cur - tgt) > 0.004 then
                local dur = (tgt < cur) and CHAT_EDIT_FADE_OUT or CHAT_EDIT_FADE_IN
                local span = math.abs(tgt - (st.from or cur))
                local step = (dur > 0) and ((dt or 0) * math.max(span, 0.05) / dur) or 1
                if tgt > cur then cur = math.min(tgt, cur + step) else cur = math.max(tgt, cur - step) end
                st.cur = cur
                ChatBand:SetEditAlpha(name, cur)
            end
        end
    end
    if not alive then EDIT_FADE_FRAME:Hide() end
end

-- 每帧驱动进 /mui perf 外部账：Profile 壳**不改实参** ⇒ 签名保持 (_, dt)；模块级稳定引用只包一次，摘除侧 Hide 帧即停。
local EditFadeTracked = ns.Scheduler and ns.Scheduler:Profile("social:inputfade", "聊天:输入框渐隐", EditFadeStep)
    or EditFadeStep

function ChatBand:EnsureEditFadeFrame()
    -- 桩环境（回归探针）没有 CreateFrame：不建帧，fade 档退化成"保持 shown、alpha 不动"，断言仍可验。
    if type(CreateFrame) ~= "function" then return end
    if EDIT_FADE_FRAME then
        if not EDIT_FADE_FRAME:IsShown() then EDIT_FADE_FRAME:Show() end
        return
    end
    local f = CreateFrame("Frame")
    f:Hide()
    f:SetScript("OnUpdate", EditFadeTracked) -- Profile 壳：挂上期间每拍记一笔外部账
    EDIT_FADE_FRAME = f
    f:Show()
end

--- 声明式分发（借鉴 Chattynator 的 `skinner[regionType]`）：按区域类型钉合的逻辑收进 `ChatBand.skinners`，`PinLayout`
--- 只做分发。表里仍保留 `if name == "ChatFrame1"` 这些字面结构 —— 回归桩 `chat-band-probe.lua` 按串校验，移走会红。
ChatBand.skinners = {
    frame = function(self, name, cf)
        self:PinHeight(cf)
        self:FadeNativePlate(cf)   -- §8.94 暴雪黑底板/黑边框（α0.25）压 0，框体只剩我们那层 0.35
        local pos = self:EditBoxPos()
        if pos == "top" or pos == "hidden" then
            self:PinEditBox(name)   -- hidden 也先钉到顶部带，避免聚焦时掉到底部
        end
        if pos == "hidden" then
            self:HideEditBox(name)  -- 平时折叠，聚焦弹出（在顶部带）
        end
        -- 三档：fade 保持 shown + alpha 渐隐；其余档（show/hide）必须清掉渐隐状态，否则残留半透明会漂到别的档位。
        if self:EditBoxMode() == "fade" then
            self:HoldEditBox(name)
        else
            self:ReleaseEditFade(name)
        end
        self:SyncInputLayer(name)   -- 1s 轮询兜底：三态层级（聚焦抬 / 常显压 / 隐藏还原）+ 鼠标开关
        -- 页签容器 `GeneralDockManager` 在暴雪源码里锚在 `ChatFrameNBackground:TOPLEFT`（偏移 0），cf 缩高 32 后整条跟着
        -- 下移、掉进输入框带被 eb 吃掉点击 ⇒ 把 GDM 相对它的原宿主框抬 CHAT_INPUT_BAND 回到原位；只针对 ChatFrame1。
        if name == "ChatFrame1" then
            self:PinDock()
        end
        self:ApplyChannelColorByName(name)   -- §8.90 周期重染输入框频道色
    end,
}

function ChatBand:Dispatch(region, name, cf)
    local sk = self.skinners[region]
    if sk then sk(self, name, cf) end
end

function ChatBand:PinLayout(name)
    local cf = Skin:Need(name)
    if not cf then return end
    self:Dispatch("frame", name, cf)
    -- 镀铬（页签容器 + ButtonFrame）是**全局一份**，只在 ChatFrame1 这一拍同步，别 10 个窗各写一遍。
    if name == "ChatFrame1" then self:SyncChrome() end
end

--- 页签相对容器"冒头"量：页签顶 − 容器顶（实测 GDM 258..284 / Tab 258..290 ⇒ 6）。落到底部时用它把页签顶边贴到框底边，
--- 否则多出 6 单位压进消息区。现量不写死，取不到可见页签按 6 兜底；在子框里找可见页签（PinDock 每秒量一次，提到函数外）。
local function OverhangIn(list, gt)
    for _, tab in ipairs(list) do
        local okN, nm = pcall(tab.GetName, tab)
        if okN and type(nm) == "string" and nm:match("Tab%d+$") then
            local okS, shown = pcall(tab.IsShown, tab)
            local okT, tb = pcall(tab.GetTop, tab)
            if okS and shown and okT and type(tb) == "number" then
                return tb - gt
            end
        end
    end
end

local function TabOverhang(gdm)
    if not gdm or type(gdm.GetChildren) ~= "function" then return 6 end
    local okG, gt = pcall(gdm.GetTop, gdm)
    if not okG or type(gt) ~= "number" then return 6 end
    local ok, kids = ns.Widget:ChildrenOf(gdm)
    if not ok then return 6 end
    local found = OverhangIn(kids, gt)
    if found then return found end
    for _, child in ipairs(kids) do
        local okC, gkids = ns.Widget:ChildrenOf(child)
        if okC then
            found = OverhangIn(gkids, gt)
            if found then return found end
        end
    end
    return 6
end

--- 把页签容器钉到**我们自己的聊天背板**（不是暴雪 `ChatFrameNBackground`）：后者比 cf 内缩 3（bg1 顶 259 / cf 顶 256），
--- 锚它页签永远离框沿差一条缝；`skinBg` 与 cf 精确同边，才压得住 1px 线。落位由 `CHAT_TAB_AT_BOTTOM` 决定 ——
--- 底部 = 页签顶边贴框底边（`TOPLEFT→BOTTOMLEFT`，偏移 `-TabOverhang`）；旧档 = 底贴框顶（−1 落座缝）。target 为 nil 时不钉。
function ChatBand:PinDock()
    local target = self:TargetHeight()
    if not target then return false end
    local gdm = Skin:Need("GeneralDockManager")
    if not gdm then return false end
    local okP, p1, r1, rp1, x1, y1 = pcall(gdm.GetPoint, gdm, 1)
    if not okP or not p1 or not r1 then return false end
    -- 相对框换成宿主聊天窗的皮肤背板；拿不到就退回原相对框（宁可行不齐，也别不钉）。
    local host = nil
    local okParent, par = pcall(r1.GetParent, r1)
    if okParent and par then host = par end
    local bg = host and Marked(host, "skinBg") or nil
    local ref = bg or r1
    local ptA, atA, ofsY
    if CHAT_TAB_AT_BOTTOM then
        -- 框底外侧：页签顶边 = 背板底边（多出的 TabOverhang 是页签相对容器的冒头量）
        ptA, atA, ofsY = "TOPLEFT", "BOTTOMLEFT", -TabOverhang(gdm)
    else
        -- 旧档（输入带内）：页签底边贴框顶线，留 1 的落座缝（实测 GDM 底 − 页签底 = 1）
        ptA, atA, ofsY = "BOTTOMLEFT", "TOPLEFT", -1
    end
    local already = p1 == ptA and r1 == ref and rp1 == atA
        and math.abs((ReadNum(x1) or 99) - 0) < 0.6
        and math.abs((ReadNum(y1) or 99) - ofsY) < 0.6
    if not already then
        pcall(gdm.ClearAllPoints, gdm)
        pcall(gdm.SetPoint, gdm, ptA, ref, atA, 0, ofsY)
        -- 第二个点跟着同一个角走（宽度由暴雪/玩家决定，这里只保证左右同边）。
        local ptB = (ptA == "TOPLEFT") and "TOPRIGHT" or "BOTTOMRIGHT"
        local atB = (atA == "BOTTOMLEFT") and "BOTTOMRIGHT" or "TOPRIGHT"
        pcall(gdm.SetPoint, gdm, ptB, ref, atB, 0, ofsY)
    end
    return not already
end

--- 页签悬停显示。**不写 tab 自己的 alpha**：`Skin:UpdateTabState` 的 `fullAlpha` 有 0.5 秒轮询，会把任何 <0.99 的 tab
--- alpha 抬回 1 ⇒ 改父容器 `GeneralDockManager` 的整框 alpha（没人写 GDM:SetAlpha ⇒ 无写手打架，且 alpha=0 仍吃命中）。
--- 暴雪自带的 `…_NOMOUSE_ALPHA`(0.2/0.4) 只是淡化不是隐藏，不复用 `SetTabAlphas`；配置读取集中在 `Opt`（只写 `db.skins.*`）。
function ChatBand:Opt(key)
    local db = (type(ns.DB) == "function") and ns:DB() or nil
    local cfg = db and db.skins
    return cfg and cfg[key]
end

--- 输入框位置：`top` = 嵌框内顶部（默认）；`bottom` = 暴雪原生框底（不钉）；`hidden` = 折叠输入带、EditBox 隐藏。
function ChatBand:EditBoxPos()
    local mode = self:EditBoxMode()
    -- `hide` 档：输入框折在顶部输入带里（这条带已在框沿外侧），聚焦才露出。
    if mode == "hide" then return "hidden" end
    local p = self:Opt("chatEditBoxPos")
    return (p == "bottom") and "bottom" or "top"
end

--- 输入框平时状态三档：`hide` / `fade` / `show`。取代早先的布尔 `chatEditBoxAutoHide`（老 DB 只存布尔 ⇒ true→`hide`、
--- false→`show`，两者都不是"渐隐"，不擅自改玩家语义）。
function ChatBand:EditBoxMode()
    local m = self:Opt("chatEditBoxMode")
    if m == "hide" or m == "fade" or m == "show" then return m end
    -- 走到这里说明新键被清成非法值：退回布尔语义（true = 全隐、false = 常显），不擅自把"常显"改成渐隐。
    if self:Opt("chatEditBoxAutoHide") == false then return "show" end
    return "hide"
end

--- 输入框 alpha 一次写两处：EditBox 本体 + 背板 `controlBg`（独立 frame，父框 alpha 不会顺着走）⇒ 否则剩半截底板。
function ChatBand:SetEditAlpha(name, a)
    local eb = Skin:Need(name .. "EditBox")
    if not eb then return end
    local okA, cur = pcall(eb.GetAlpha, eb)
    if not (okA and type(cur) == "number" and math.abs(cur - a) < 0.004) then
        pcall(eb.SetAlpha, eb, a)
    end
    local okM, cb = pcall(Marked, eb, "controlBg")
    if okM and cb and type(cb.SetAlpha) == "function" then
        local okB, cba = pcall(cb.GetAlpha, cb)
        if not (okB and type(cba) == "number" and math.abs(cba - a) < 0.004) then
            pcall(cb.SetAlpha, cb, a)
        end
    end
end

--- 顶部外扩量（topExtend）：**恒 0** —— 外框不再从框内挖输入带，上沿与 cf 顶边齐平；保留函数是留语义出口（恢复输入带只改这里）。
function ChatBand:InputBand()
    return 0
end

--- 输入框边框跟随当前频道色（Chatter 式）：读 `chatType` / `channelTarget` → `ChatTypeInfo` 给 controlBg 的边框上色，
--- **不解析任何消息文本**；`GetAttribute` 在受限状态可能返回机密值 ⇒ 一律 pcall + 读不出就不染（`SetBorderState` 持久化）。
function ChatBand:ChannelColor(eb)
    if not eb or type(eb.GetAttribute) ~= "function" then return nil end
    local okT, chatType = pcall(eb.GetAttribute, eb, "chatType")
    -- GetAttribute 可能返回机密串：先过 CanRead，再比较 / 当表键；pcall 不能替代值级守卫。
    if not okT or not Secrets.CanRead(chatType) or type(chatType) ~= "string" or chatType == "" then return nil end
    local info
    if chatType == "CHANNEL" then
        local okN, n = pcall(eb.GetAttribute, eb, "channelTarget")
        local key = "CHANNEL1"
        if okN and Secrets.CanRead(n) and (type(n) == "number" or type(n) == "string") then
            key = "CHANNEL" .. tostring(n)
        end
        info = (ChatTypeInfo and ChatTypeInfo[key]) or (ChatTypeInfo and ChatTypeInfo.CHANNEL1)
    else
        info = ChatTypeInfo and ChatTypeInfo[chatType]
    end
    if info and Secrets.CanRead(info.r) and Secrets.CanRead(info.g) and Secrets.CanRead(info.b)
        and type(info.r) == "number" and type(info.g) == "number" and type(info.b) == "number" then
        return info.r, info.g, info.b
    end
    return nil
end

function ChatBand:ApplyChannelColor(eb)
    if not eb then return end
    local cb = Marked(eb, "controlBg")
    if not cb or type(Widget.SetBorderState) ~= "function" then return end
    local r, g, b = self:ChannelColor(eb)
    if not r then return end
    local prior = CHAT_CHANNEL_STATE[cb]
    if prior and prior[1] == r and prior[2] == g and prior[3] == b and prior[4] == CHAT_EDGE_ALPHA then
        return
    end
    Widget:SetBorderState(cb, r, g, b, CHAT_EDGE_ALPHA)
    if not prior then prior = {}; CHAT_CHANNEL_STATE[cb] = prior end
    prior[1], prior[2], prior[3], prior[4] = r, g, b, CHAT_EDGE_ALPHA
end

function ChatBand:ApplyChannelColorByName(name)
    self:ApplyChannelColor(Skin:Need(name .. "EditBox"))
end

--- 把输入框纳入频道色跟踪（SkinChat 初始化与临时窗注册时调用）。
function ChatBand:TrackEditBox(name)
    local eb = Skin:Need(name .. "EditBox")
    if eb then
        KNOWN_EB[name] = true
        self:ApplyChannelColor(eb)
    end
end

--- 页签淡入淡出时长：读配置 `tabFade`，非法 / ≤0 回退常量。
function ChatBand:FadeTime()
    local f = tonumber(self:Opt("tabFade"))
    if type(f) ~= "number" or f <= 0 then f = CHAT_TAB_FADE end
    return f
end

--- 遍历所有聊天窗（静态 1..10 + 运行期临时窗）。回调只收名字；幂等。
function ChatBand:IterateFrames(fn)
    if type(fn) ~= "function" then return end
    for _, name in ipairs(CHAT_FRAMES) do fn(name) end
    for name in pairs(self.dynamic) do fn(name) end
end

--- 给运行期新建的临时聊天窗（FCF_OpenTemporaryWindow，编号 >10）补齐皮肤与钉合；逻辑与 Init 里对 CHAT_FRAMES 一一对应。
function ChatBand:RegisterRuntimeChatFrame(name)
    local cf = Skin:Need(name)
    if not cf then return end
    M:Dress({ name }, { panel = { thickness = 1, bgAlpha = CHAT_PLATE_ALPHA,
                                  borderAlpha = CHAT_EDGE_ALPHA, topExtend = self:InputBand() } })
    M:Dress({ name .. "Tab" }, { as = "tab", control = {
        fullAlpha = true, bgAlpha = CHAT_PLATE_ALPHA, borderAlpha = CHAT_EDGE_ALPHA } })
    M:Dress({ name .. "EditBox" }, { as = "editbox", control = {
        bgAlpha = CHAT_PLATE_ALPHA, borderAlpha = CHAT_EDGE_ALPHA } })
    if type(cf.ScrollToBottomButton) == "table" then
        Skin:ChatScrollAlert(cf.ScrollToBottomButton)
    end
    local fn = CHAT_PIN_FNS[name]
    if not fn then
        fn = function() ChatBand:PinLayout(name) end
        CHAT_PIN_FNS[name] = fn
    end
    Widget:PollWatch(cf, fn, 1)
    Widget:HoverWatch(cf, ChatHoverEnter, ChatHoverLeave)
    local eb = Skin:Need(name .. "EditBox")
    if eb then Widget:HoverWatch(eb, ChatHoverEnter, ChatHoverLeave) end
    self:TrackEditBox(name)
end

--- 无钩子的运行期同步入口：既发现动态临时窗，也复检已认领输入框的频道色。`FCF_OpenTemporaryWindow` 建窗后
--- 不保证发 UPDATE_CHAT_WINDOWS ⇒ UIParent 低频 PollWatch 是兜底，事件只负责提前触发。模块级稳定引用。
local function ChatRuntimePass()
    if not M.active then return end

    -- 暴雪把新建窗追加进 CHAT_FRAMES；基础 1..10 已在 SkinChat 处理，这里只认 >10 的新窗。
    if type(CHAT_FRAMES) == "table" then
        for _, name in ipairs(CHAT_FRAMES) do
            if Secrets.CanRead(name) and type(name) == "string" and not ChatBand.dynamic[name] then
                local index = tonumber(name:match("^ChatFrame(%d+)$"))
                if index and index > 10 then
                    local frame = Skin:Need(name)
                    if frame then
                        ChatBand:RegisterRuntimeChatFrame(name)
                        -- 注册成功才入账；中途失败时下一拍允许重试（Dress / Watch 本身均幂等）。
                        ChatBand.dynamic[name] = true
                    end
                end
            end
        end
    end

    -- ChatEdit_UpdateHeader 不再 hook：按已认领的基础名读取当前属性，隐藏输入框也能同步。
    for name in pairs(KNOWN_EB) do
        ChatBand:ApplyChannelColorByName(name)
    end
end

function ChatBand:HoverEnabled()
    if self:Opt("hoverChatTabs") == false then return false end
    if type(M.IsEnabled) ~= "function" then return false end
    local ok, on = pcall(M.IsEnabled, M, "chat")
    return (ok and on) and true or false
end

--- 单个框写 alpha + 鼠标开关。α0 时必须**同时**关鼠标：暴雪按钮在 alpha 0 下仍吃点击，否则鼠标扫过空白会莫名弹菜单。
local function SetChromeOn(f, a)
    if not f then return end
    local ok, cur = pcall(f.GetAlpha, f)
    if not (ok and type(cur) == "number" and math.abs(cur - a) < 0.01) then
        pcall(f.SetAlpha, f, a)
    end
    if type(f.EnableMouse) == "function" then
        -- 鼠标开关单独判：暴雪在 Show / SetEnabled 里会重开鼠标而 alpha 可能没变 ⇒ "有变化才写"会留下看不见却能点。
        local want = (a or 0) > 0.05
        local okM, was = pcall(f.IsMouseEnabled, f)
        if not okM or was ~= want then
            pcall(f.EnableMouse, f, want)
        end
    end
end

--- 模块级稳定闭包：`IterateFrames` 每帧都要跑一次，现造闭包会每秒分配上百个。
local chromeAlpha = 1
local function ChromeOne(name)
    SetChromeOn(Skin:Need(name .. "ButtonFrame"), chromeAlpha)
end

--- 挂在聊天框外、逻辑属于聊天框的两枚暴雪按钮（`FloatingChatFrame.lua` 的 `ReparentChatFrames` 重挂到 UIParent，
--- 位置跟随 `chatFrame.buttonSide`）：`QuickJoinToastButton`（左上社交按钮，32×32）、`TextToSpeechButtonFrame`。
local CHAT_CHROME_EXTRA = { "QuickJoinToastButton", "TextToSpeechButtonFrame" }

--- 页签容器 + 暴雪原生聊天镀铬（`ChatFrameNButtonFrame`：菜单 / 频道 / 最小化三枚）同链显隐。暴雪按窗口激活态
--- 自己写 1.0（实测 1..4）或 0.2（未激活 5..10），只淡页签会让框左侧那枚喇叭一直亮 ⇒ 现在跟 GDM 写同一个值。
function ChatBand:ApplyChromeAlpha(a)
    chromeAlpha = a
    local gdm = Skin:Need("GeneralDockManager")
    if gdm then
        local ok, cur = pcall(gdm.GetAlpha, gdm)
        if not (ok and type(cur) == "number" and math.abs(cur - a) < 0.01) then
            pcall(gdm.SetAlpha, gdm, a)
        end
    end
    self:IterateFrames(ChromeOne)
    for _, nm in ipairs(CHAT_CHROME_EXTRA) do
        SetChromeOn(Skin:Need(nm), a)
    end
end

--- GDM 已在目标档时也照样同步 ButtonFrame：暴雪在窗口激活 / CHAT_UPDATE 时会把它改回 1.0 或 0.2，只比 GDM 发现不了。
function ChatBand:SetTabsVisible(on)
    local gdm = Skin:Need("GeneralDockManager")
    if not gdm then return false end
    local want = on and 1 or 0
    local ok, cur = pcall(gdm.GetAlpha, gdm)
    local changed = not (ok and type(cur) == "number" and math.abs(cur - want) < 0.01)
    self:ApplyChromeAlpha(want)
    return changed
end

--- 1 秒轮询里的兜底：淡入插值进行中交给 OnUpdate（`CHAT_FADE_TARGET` 非空时不抢写），平时按 GDM 现值纠回。
function ChatBand:SyncChrome()
    if CHAT_FADE_TARGET then return end
    local gdm = Skin:Need("GeneralDockManager")
    if not gdm then return end
    local ok, cur = pcall(gdm.GetAlpha, gdm)
    if ok and type(cur) == "number" then self:ApplyChromeAlpha(cur) end
end

--- 页签渐隐驱动：模块级稳定引用（Profile 记账要求）；状态在 CHAT_FADE_TARGET / CHAT_FADE_FRAME（全局唯一一条曲线），
--- Profile 壳不改实参 ⇒ 签名保持 (self, dt)（self 是承载插值的私有帧）。
local function TabFadeStep(self, dt)
    local tgt = CHAT_FADE_TARGET
    if not tgt then self:Hide(); return end
    local g = Skin:Need("GeneralDockManager")
    if not g then self:Hide(); CHAT_FADE_TARGET = nil; return end
    local ok2, c = pcall(g.GetAlpha, g)
    c = (ok2 and type(c) == "number") and c or tgt
    local step = (dt or 0) / ChatBand:FadeTime()   -- self 是帧，不是 ChatBand；必须显式用表名调
    if tgt > c then c = math.min(tgt, c + step) else c = math.max(tgt, c - step) end
    -- 页签容器 + 按钮框写同一条曲线（§8.95）：只写 GDM 会看到"页签淡掉了、喇叭还亮着"。
    ChatBand:ApplyChromeAlpha(c)
    if math.abs(c - tgt) < 0.01 then
        ChatBand:ApplyChromeAlpha(tgt)
        CHAT_FADE_TARGET = nil
        self:Hide()
    end
end

-- 按需挂/摘的每帧驱动进 /mui perf 外部账；所有页签共用一条 GDM 曲线，一个 key 合成一路。
local TabFadeTracked = ns.Scheduler and ns.Scheduler:Profile("social:tabfade", "聊天:页签渐隐", TabFadeStep)
    or TabFadeStep

--- 页签淡入淡出（借鉴 Chattynator 的 fadeInterpolator）：真帧挂 OnUpdate 线性插值；`SetScript` 不存在的桩环境
--- 直接落到离散目标，行为不变（回归桩走硬切换）。
function ChatBand:FadeTo(show)
    local gdm = Skin:Need("GeneralDockManager")
    if not gdm then return end
    if type(gdm.SetScript) ~= "function" then
        self:SetTabsVisible(show)   -- show 已是布尔（true/false）；桩与真客户端都是标准 Lua，0 都为真，统一用布尔最稳
        return
    end
    local want = show and 1 or 0    -- 布尔 → alpha 数值；两种 Lua 里 0 都是真值，这里只把布尔 on/off 拼成 1/0
    local ok, cur = pcall(gdm.GetAlpha, gdm)
    cur = (ok and type(cur) == "number") and cur or want
    if math.abs(cur - want) < 0.01 then
        -- GDM 已在目标档，但暴雪可能单独把 ButtonFrame 改回 1.0/0.2 ⇒ 顺手同步一次（§8.95）。
        self:ApplyChromeAlpha(want)
        return
    end
    CHAT_FADE_TARGET = want
    if not CHAT_FADE_FRAME then
        CHAT_FADE_FRAME = CreateFrame("Frame")
        CHAT_FADE_FRAME:Hide()
        CHAT_FADE_FRAME:SetScript("OnUpdate", TabFadeTracked)
    end
    CHAT_FADE_FRAME:Show()
end

function ChatBand:AnyHover()
    for _, inside in pairs(CHAT_HOVER) do if inside then return true end end
    return false
end

--- 离开时延迟 2 秒隐藏（借鉴 Chattynator）：输入带顶 T288 到页签条底 B291 有 3px 缝，直接 hide 会闪两帧；
--- token 丢弃过期的隐藏请求，0.18s 淡出让显隐更顺。
function ChatBand:Refresh()
    -- 悬停边沿同拍结算输入框鼠标开关（fade 档：离开聊天区就还给页签/世界）。
    for name in pairs(KNOWN_EB) do
        self:SyncEditMouse(name)
    end
    -- §8.97：页签落到框底外侧之后不再与输入框同区，也就没有"让位/淡隐"的必要 —— 常显。
    if CHAT_TAB_AT_BOTTOM then
        chatHideToken = chatHideToken + 1
        self:FadeTo(true)
        return
    end
    if not self:HoverEnabled() or self:AnyHover() then
        chatHideToken = chatHideToken + 1
        self:FadeTo(true)
        return
    end
    local token = chatHideToken + 1
    chatHideToken = token
    if C_Timer and type(C_Timer.After) == "function" then
        C_Timer.After(2, function()
            if token ~= chatHideToken then return end
            if not ChatBand:HoverEnabled() or ChatBand:AnyHover() then return end
            ChatBand:FadeTo(false)
        end)
    else
        self:FadeTo(false)
    end
end

local function ChatHoverEnter(f)
    CHAT_HOVER[f] = true
    ChatBand:Refresh()
end
local function ChatHoverLeave(f)
    -- 跨缝保护（借鉴 Chattynator 的 OnLeave 二次校验）：离开回调时若光标仍在帧上（子/父边界抖动），不清账、直接刷新。
    local stillOver = false
    if type(f) == "table" and type(f.IsMouseOver) == "function" then
        local ok, over = pcall(f.IsMouseOver, f)
        stillOver = ok and over or false
    end
    if not stillOver then
        CHAT_HOVER[f] = nil
    end
    ChatBand:Refresh()
end
ChatBand.Enter, ChatBand.Leave = ChatHoverEnter, ChatHoverLeave

--- 触发区 = 所有聊天框 + 所有输入框 + 页签条容器；HoverWatch 自带可见性门槛，共用同一对模块级函数 ⇒ 重跑不重复登记。
local function SetupChatTabHover()
    ChatBand:IterateFrames(function(name)
        local cf = Skin:Need(name)
        local eb = Skin:Need(name .. "EditBox")
        if cf then Widget:HoverWatch(cf, ChatHoverEnter, ChatHoverLeave) end
        if eb then Widget:HoverWatch(eb, ChatHoverEnter, ChatHoverLeave) end
    end)
    local gdm = Skin:Need("GeneralDockManager")
    if gdm then Widget:HoverWatch(gdm, ChatHoverEnter, ChatHoverLeave) end
    ChatBand:Refresh()
end
ChatBand.Setup = SetupChatTabHover

--- 配置面板的 setter 走这里：只发事件，不直接调 ChatBand 内部；SimpleConfig 只依赖 `RefreshChatTabHover`。
function M:RefreshChatTabHover()
    if ns.EventBus and type(ns.EventBus.Fire) == "function" then
        ns.EventBus:Fire("MONETUI_CHAT_SKIN_SETTING_CHANGED")
    end
end

-- 编辑模式 / 登录恢复可能在套皮后重排，进世界再校一次（SetHeight 幂等、无污染）。
if ns.EventBus then
    ns.EventBus:Register("PLAYER_ENTERING_WORLD", MatchChatHeight)
    -- 稳定引用：窗口 / 颜色变化时提前同步；真正兜底仍是 SkinChat 里的 PollWatch。
    ns.EventBus:Register("UPDATE_CHAT_WINDOWS", ChatRuntimePass)
    ns.EventBus:Register("UPDATE_FLOATING_CHAT_WINDOWS", ChatRuntimePass)
    ns.EventBus:Register("UPDATE_CHAT_COLOR", ChatRuntimePass)
    -- D：配置变化（悬停开关 / 输入框位置）统一由这条事件刷新页签；输入框位置由 PollWatch 下一拍自动按新值重钉。
    ns.EventBus:Register("MONETUI_CHAT_SKIN_SETTING_CHANGED", function()
        ChatBand:Refresh()
    end)
end


local function SkinChat()
    -- 底板**保持半透**（聊天浮在世界之上，要能透）；浓度与边框取 CHAT_PLATE_ALPHA / CHAT_EDGE_ALPHA，与页签、输入框背板同档。
    M:Dress(CHAT_FRAMES, {
        panel = { thickness = 1, bgAlpha = CHAT_PLATE_ALPHA,
                  borderAlpha = CHAT_EDGE_ALPHA, topExtend = ChatBand:InputBand() },
    })

    MatchChatHeight()

    M:Dress(CHAT_BUTTONS, { as = "button" })
    -- 页签走 Skin:Tab：选中态由现成的 0.5 秒轮询跟随（不 hook `PanelTemplates_*`，全局函数钩会把整条编辑模式链带脏）；
    -- `fullAlpha` 抬平暴雪的整框鬼影；整体显隐由 GDM 的 alpha 管（见 ChatBand）；背板显式与聊天框同档。
    M:Dress(CHAT_TABS, { as = "tab", control = {
        fullAlpha = true, bgAlpha = CHAT_PLATE_ALPHA, borderAlpha = CHAT_EDGE_ALPHA } })
    -- 输入框背板由这里传同一档（dresser 支持 control），不再用 `Skin:EditBox` 里写死的 0.9。
    M:Dress(CHAT_EDITS, { as = "editbox", control = {
        bgAlpha = CHAT_PLATE_ALPHA, borderAlpha = CHAT_EDGE_ALPHA } })
    -- 输入框边框跟频道色：认领这 10 个输入框，运行期由 ChatRuntimePass 复检。这里必须传**基础名**（ChatFrameN）：
    -- 各函数一律在内部拼 `name .. "EditBox"`；`CHAT_EDITS` 只供 M:Dress 与 frames 账本用（那两处要全名）。
    for _, name in ipairs(CHAT_FRAMES) do ChatBand:TrackEditBox(name) end

    -- 聊天窗"滚回底部"那枚箭头：暴雪逐帧重放它的 alpha 动画 ⇒ 压 α0 顶不住，只能换皮。
    for _, name in ipairs(CHAT_FRAMES) do
        local f = Skin:Need(name)
        if f and f.ScrollToBottomButton then
            Skin:ChatScrollAlert(f.ScrollToBottomButton)
        end
    end

    M:Dress(CHAT_CHANNEL_POPUPS, { window = true, inset = true, panel = { bgAlpha = 0.96 } })
    M:Dress(CHAT_EXTRA_WINDOWS, { window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true })

    -- 重钉：每个聊天窗挂**一个模块级稳定闭包**（`Widget:PollWatch` 按引用去重，现造闭包会每触发一次多登记一条）。
    ChatBand:IterateFrames(function(name)
        local f = Skin:Need(name)
        if f then
            local fn = CHAT_PIN_FNS[name]
            if not fn then
                fn = function() ChatBand:PinLayout(name) end
                CHAT_PIN_FNS[name] = fn
            end
            Widget:PollWatch(f, fn, 1)
        end
    end)

    SetupChatTabHover()

    -- UIParent 是动态窗发现与隐藏输入框频道色复检的稳定锚点；PollWatch 按函数引用去重。
    local anchor = Skin:Need("UIParent")
    if anchor and Widget and Widget.PollWatch and Widget:Readable(anchor) then
        Widget:PollWatch(anchor, ChatRuntimePass, 0.25)
    end
    ChatRuntimePass()
end
ChatBand.SkinChat = SkinChat

M:Panel("chat", { label = "聊天", group = "社交", apply = SkinChat,
    frames = {
        CHAT_FRAMES, CHAT_BUTTONS, CHAT_TABS, CHAT_EDITS,
        CHAT_CHANNEL_POPUPS,
        CHAT_EXTRA_WINDOWS, "UIParent",
    } })
-- === CHAT BAND §8.89 END ===

M:Panel("friends", {
    label = "好友 / 查询",
    group = "社交",
    apply = function()
        SkinFriends()
        SkinWho()
        SkinAddFriend()
    end,
    frames = {
        "FriendsFrame", "FriendsFrameCloseButton",
        FRIENDS_TABS, FRIENDS_BUTTONS,
        SOCIAL_UI_WINDOW,
        WHO_EDIT, WHO_BUTTONS,
        ADDFRIEND_WINDOWS,
    },
})

M:Panel("communities", {
    label = "社区",
    group = "社交",
    apply = SkinCommunities,
    frames = { "CommunitiesFrame", "CommunitiesFrameCloseButton", COMMUNITIES_DIALOGS },
})

M:Panel("guild", {
    label = "公会",
    group = "社交",
    apply = SkinGuild,
    frames = {
        GUILD_FRAMES,
    },
})

M:Panel("calendar", {
    label = "日历",
    group = "社交",
    apply = SkinCalendar,
    frames = { CALENDAR_FRAMES },
})

-- 签名请愿（公会/战队登记表）：UIPanels_Game 的 [Family] PetitionFrame 无 game-type 门控。
local PETITION_BUTTONS = {
    "PetitionFrameSignButton", "PetitionFrameRequestButton",
    "PetitionFrameRenameButton", "PetitionFrameCancelButton",
}

local function SkinPetition()
    M:Dress("PetitionFrame", {
        window = true, inset = true, panel = { bgAlpha = 0.96 }, deep = true, buttons = PETITION_BUTTONS,
    })
end

M:Panel("petition", {
    label = "签名请愿",
    group = "社交",
    apply = SkinPetition,
    frames = { "PetitionFrame", "PetitionFrameCloseButton", PETITION_BUTTONS },
})

-- 战袍设计：[Family] TabardFrame 无门控；自定义区的箭头/图标按钮带贴图内容，不做深扫，只收拾确定 / 取消。
local function SkinTabard()
    M:Dress("TabardFrame", {
        window = true,
        inset = true,
        -- 和商人窗同族：MoneyInset + MoneyBg 一对货币承托（枚举确认存在）；纯 lost 底 / 纯剥离，不上签名色边框。
        wells = {
            MoneyInset = { borderAlpha = 0 },
            MoneyBg = { panel = false },
        },
        panel = { bgAlpha = 0.96 },
        buttons = { "TabardFrameAcceptButton", "TabardFrameCancelButton" },
    })
end

M:Panel("tabard", {
    label = "战袍设计",
    group = "社交",
    apply = SkinTabard,
    frames = {
        "TabardFrame", "TabardFrameCloseButton",
        "TabardFrameAcceptButton", "TabardFrameCancelButton",
    },
})
