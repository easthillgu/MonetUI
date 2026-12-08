-- Modules/Skins/DamageMeter.lua
-- 暴雪内置伤害统计（Blizzard_DamageMeter：`_G.DamageMeter` + `DamageMeterSessionWindow1..3`）的换肤。
--
-- 只做**外观**：窗口底衬 / 标题行 / 行的填充纹理与文字 / 滚动条 / 图标描边。
-- 数值、排序、职业色、宽度高度全由引擎自己算 —— 那些数据战斗中全部是机密值，我们一下都不碰。
--
-- 三条硬边界（详见 AGENTS「污染（taint）模型」）：
--   ① 行是 ScrollBox 的**复用件**，新建行靠 `ScrollUtil.AddAcquiredFrameCallback` 收，不自己接管池；
--   ② 重涂只钩 `Set*`（SetStyle / SetBackgroundAlpha / SetBarHeight / SetTextScale / SetUseClassColor），
--      **不钩** `Update*` / `Refresh` / `SetupEntry` —— 它们是生产者，钩一次整族产物都记在 MonetUI 名下；
--   ③ 状态条的颜色**一个字都不写**：职业色由引擎每次刷新写入，我们只换填充剖面（`Widget:StatusBar`），
--      所以行条看起来仍是职业色，只是材质变成我们那套。
--
-- 战斗里允许写外观：这些对象都不是受保护框，`SetStatusBarTexture` / `SetAlpha` / `SetFont` 只是普通外观写入；
-- 真正的风险在"钩生产者"，那条已经在上面的 ② 里排除了。填充纹理靠 `Widget:StatusBar` 的滚降复检
-- （0.5s 只在纹理被引擎换掉时才真的写一次），所以战斗中行条也不会掉回暴雪材质。

local ADDON_NAME, ns = ...

local M      = ns.Skins
local Skin   = ns.Skin
local Widget = ns.Widget
local Secrets = ns.Secrets

-- 旁表标记：本客户端把"插件写过字段的对象"判成脏的 ⇒ 一律走 ns:Mark / ns:Marked。
local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end

local KEY = "damagemeter"

local WINDOW_NAMES = {
    "DamageMeterSessionWindow1",
    "DamageMeterSessionWindow2",
    "DamageMeterSessionWindow3",
}

--- 行级：引擎在改样式时会调到的入口，全是我们认识的 `Set*`。
local ENTRY_SETS = { "SetStyle", "SetBackgroundAlpha", "SetBarHeight", "SetTextScale", "SetUseClassColor" }
--- 窗口级：同上（`SetWindowTransparency` 只改整窗 alpha，跟着重涂无害）。
local WINDOW_SETS = { "SetStyle", "SetBackgroundAlpha", "SetWindowTransparency" }

--- 读字体串当前字号（`SetTextScale` 会把它改掉，所以不能写死 12）。读不出来就交给 Skin:Font 的默认值。
local function FontSize(fs)
    if type(fs.GetFont) ~= "function" then return nil end
    local ok, _, size = pcall(fs.GetFont, fs)
    if ok and type(size) == "number" and Secrets.CanRead(size) then return size end
    return nil
end

local function DressFont(fs, colorKey)
    if not fs or type(fs.SetFont) ~= "function" then return end
    Skin:Font(fs, FontSize(fs), "pixel", nil, colorKey)
end

--- 图标描边的前向声明：它在 DressEntry 之后定义（要用到 DressEntry 之外的判例注释），
--- Lua 5.1 的 local 是词法作用域，必须先声明再被引用，否则调用点上是个全局 nil（静态闸门抓不到）。
local IconBorder

--- 一行的外观。可重复调用（幂等）：填充纹理由 Widget:StatusBar 自己比对后决定要不要真写。
local function DressEntry(entry)
    if not entry then return end
    local bar = entry.StatusBar
    if not bar or type(bar) ~= "userdata" and type(bar) ~= "table" then return end

    -- 填充剖面：按条高自动选 monet_barfill_*。颜色不传 ⇒ 职业色保留。
    Widget:StatusBar(bar, { watch = 0.5 })

    -- 行自己的"阴影底 / 描边"两块 atlas 贴图压掉，让窗口底衬透出来（引擎会按 BackgroundAlpha 抬回来，所以用 FadeHold）。
    if bar.Background then Skin:FadeHold(bar.Background) end
    if bar.BackgroundEdge then Skin:FadeHold(bar.BackgroundEdge) end

    -- 名字与数字：只换字体与色槽，字号沿用引擎当前值。
    DressFont(bar.Name, "fg")
    DressFont(bar.Value, "muted")

    -- 图标 1px 描边（只画边、不铺底）：挂在图标子框上，不碰它的贴图。
    IconBorder(entry.Icon)
end
--- 图标 1px 描边：**四张纯色贴图**，不用 BackdropTemplate。
--- 判例（2026-12-08 实机）：行框的宽高在战斗里是机密值，挂在它下面的 `BackdropTemplate` 会在
--- `Blizzard_SharedXML/Backdrop.lua:226 SetupTextureCoordinates` 对 `width` 做算术 —— 那段是以
--- MonetUI 的名义跑的 ⇒ `attempt to perform arithmetic on local 'width' (a secret number value…)`。
--- 纯贴图 + 四边 SetPoint 不读父框尺寸，也不进 Backdrop 的算术。
IconBorder = function(icon)
    if not icon or Marked(icon, "dmIconBorder") then return end
    Mark(icon, "dmIconBorder", true)

    local r, g, b, a = Widget:PaletteColor("border")
    if not r then r, g, b, a = ns.Color:GetBorder() end
    a = a or 1

    local px = (Media and Media.Mult and Media:Mult()) or 1
    local edges = {
        { "TOPLEFT", "TOPRIGHT", nil, px },
        { "BOTTOMLEFT", "BOTTOMRIGHT", nil, px },
        { "TOPLEFT", "BOTTOMLEFT", px, nil },
        { "TOPRIGHT", "BOTTOMRIGHT", px, nil },
    }
    for i = 1, #edges do
        local e = edges[i]
        local tex = icon:CreateTexture(nil, "OVERLAY")
        if tex then
            tex:SetColorTexture(r, g, b, a)
            if e[4] then
                tex:SetPoint(e[1], icon, e[1], 0, 0)
                tex:SetPoint(e[2], icon, e[2], 0, 0)
                tex:SetHeight(px)
            else
                tex:SetPoint(e[1], icon, e[1], 0, 0)
                tex:SetPoint(e[2], icon, e[2], 0, 0)
                tex:SetWidth(px)
            end
            Mark(tex, "art", true)
        end
    end
end

local function RedressEntry(entry)
    if not M:IsEnabled(KEY) then return end
    DressEntry(entry)
end

--- 收一行：挂一次 Set* 后钩 + 立刻涂一遍。池化复用（同一帧换数据再来）只是一次表查询。
local function AdoptEntry(entry)
    if not entry then return end
    if not Marked(entry, "dmHooked") then
        Mark(entry, "dmHooked", true)
        -- 钩子是"改完外观再涂一次"，参数不用（引擎的方法会改字串锚点 / 条高 / 填充），
        -- 所以闭包只捕获 entry：一个行对象只造一个闭包。
        local function after()
            RedressEntry(entry)
        end
        for i = 1, #ENTRY_SETS do
            local method = ENTRY_SETS[i]
            if type(entry[method]) == "function" then
                pcall(hooksecurefunc, entry, method, after)
            end
        end
    end
    RedressEntry(entry)
end

--- 窗口本体：底衬 / 头部美术 / 背景 / 滚动条 / 标题字。已处理过的只重刷底衬（幂等、便宜）。
local function DressWindow(window)
    if not window then return end

    local container = window.MinimizeContainer
    if not Marked(window, "dmWindow") then
        Mark(window, "dmWindow", true)

        -- 头部条与内部背景是窗体自己的美术：压掉，让我们的底衬当背景（引擎换样式时会抬回来吗？
        -- 这两个贴图只由窗口构造时设置一次，不进每帧路径 ⇒ 一次 FadeHold 就够）。
        if window.Header then Skin:FadeHold(window.Header) end
        if container and container.Background then Skin:FadeHold(container.Background) end
        if container and container.ResizeButton then Skin:Fade(container.ResizeButton) end

        -- 滚动条换成我们的细条（只在非受限时剥美术；受限窗口里宁可不换，也不能在受限时拆暴雪控件）。
        if container and container.ScrollBar and not ns:IsRestricted() then
            pcall(Skin.ScrollBar, Skin, container.ScrollBar)
        end

        -- 标题字：计时器 / 会话下拉 / 类型下拉。
        if window.SessionTimer then Skin:TextTier(window.SessionTimer, "caption") end
        if window.SessionDropdown and window.SessionDropdown.SessionName then
            DressFont(window.SessionDropdown.SessionName, "edge")
        end
        if window.DamageMeterTypeDropdown and window.DamageMeterTypeDropdown.TypeName then
            DressFont(window.DamageMeterTypeDropdown.TypeName, "edge")
        end
        if container and container.NotActive then Skin:TextTier(container.NotActive, "caption") end

        -- 窗口"换样式 / 改透明"时把这几样再压一遍（钩不可摘 ⇒ 首行判断是 Ctrl 之外唯一的口子，见 after 里的 IsEnabled）。
        local function after()
            if not M:IsEnabled(KEY) then return end
            DressWindow(window)
        end
        for i = 1, #WINDOW_SETS do
            local method = WINDOW_SETS[i]
            if type(window[method]) == "function" then
                pcall(hooksecurefunc, window, method, after)
            end
        end
    end

    -- 底衬：inset 0（窗口内容本来就贴着边），alpha 0.92 让下面的地图透一点点。
    Skin:Panel(window, { inset = 0, bgAlpha = 0.92, thickness = 1 })
end

--- 把一扇窗的行全部接管：先给 ScrollBox 挂"新行到货"回调，再把已经存在的行扫一遍。
local function AdoptRows(window)
    if Marked(window, "dmRows") then return end
    Mark(window, "dmRows", true)

    local container = window.MinimizeContainer
    local scroll = container and container.ScrollBox
    if scroll and _G.ScrollUtil and type(_G.ScrollUtil.AddAcquiredFrameCallback) == "function" then
        pcall(_G.ScrollUtil.AddAcquiredFrameCallback, scroll, function(_, frame)
            AdoptEntry(frame)
        end)
    end

    -- 单行"自己被滚出视口"时引擎会用它补一行：也归这一套。
    if container and container.LocalPlayerEntry then
        AdoptEntry(container.LocalPlayerEntry)
    end

    if type(window.ForEachEntryFrame) == "function" then
        pcall(window.ForEachEntryFrame, window, function(frame)
            -- ForEachEntryFrame 会把回调的返回值往回传（暴雪自己用它提前跳出）；我们永远返回 nil = 继续。
            AdoptEntry(frame)
            return nil
        end)
    end
end

local function Apply()
    local any = false
    for i = 1, #WINDOW_NAMES do
        local window = Skin:Need(WINDOW_NAMES[i])
        if window and type(window.ForEachEntryFrame) == "function" then
            any = true
            DressWindow(window)
            AdoptRows(window)
        end
    end
    -- 一扇窗都没建：M:Apply 的 ShowWatch / ADDON_LOADED 会在窗口出现时再叫我们，这里什么都不做。
    return any
end

M:Panel(KEY, {
    label   = "伤害统计",
    group   = "系统",
    addons  = { Blizzard_DamageMeter = true },
    frames  = {
        "DamageMeter",
        WINDOW_NAMES,
    },
    apply   = Apply,
})
