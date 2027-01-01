-- Config/Search.lua
-- C2 跨页设置搜索：在 14 页里按关键字找"那个开关在哪"。
--
-- 索引不在这里建：行工厂（MakeCheckbox / MakeDropdown / MakeButton）在建页时顺手登记
-- 「页 / 分区 / 标签 / 行 y / 设置路径」，页面文件只给自己的行写别名（SetKeywords）。
-- 本文件只做三件事：分词匹配、排序、结果浮层（点一行 = 切页 + 滚到那一行）。
--
-- 时序：惰性建页（C3）之后索引只含"已经建过的页"，所以 Query 第一步先
-- SimpleConfig:EnsureAllPages() —— 搜索是显式动作，把 14 页一次建满可以接受。
-- 结果浮层挂在配置面板自己身上，不新建页面、不动页签与正文布局。

local ADDON_NAME, ns = ...

local SimpleConfig = ns.Config
local Widget = ns.Widget
local Media = ns.Media

local Search = {}
ns.ConfigSearch = Search

local MAX_RESULTS = 10
local ROW_H = 24

local function Lower(s)
    return type(s) == "string" and s:lower() or ""
end

local function ContainsText(hay, needle)
    return hay ~= "" and string.contains(hay, needle)
end

--- 把输入切成词（中文没有空格，整串就是一个词；英文 / 多词按空格 AND）。
local function Tokens(text)
    local out = {}
    local s = type(text) == "string" and text or ""
    s = string.trim(s, " \t\r\n\v\f")
    for word in s:gmatch("%S+") do
        out[#out + 1] = Lower(word)
    end
    return out
end

--- 查询：返回 { { row = 索引条目, score = 分 } ... }，按「标签命中 > 分区命中 > 别名命中」排。
--- 每个词都必须命中（AND），但可以命中不同的字段。
function Search:Query(text)
    local tokens = Tokens(text)
    if #tokens == 0 then return {} end

    SimpleConfig:EnsureAllPages()
    local rows, keywords = SimpleConfig:SearchIndex()
    local out = {}
    for i = 1, #rows do
        local r = rows[i]
        local label, section = Lower(r.label), Lower(r.section)
        local caption = Lower(r.pageCaption)
        local kw = keywords[r.page]
        local alias = kw and kw[r.label] and Lower(kw[r.label]) or ""

        local score, ok = 0, true
        for t = 1, #tokens do
            local word = tokens[t]
            local hit = 0
            if ContainsText(label, word) then hit = 3
            elseif ContainsText(section, word) then hit = 2
            elseif ContainsText(caption, word) then hit = 2
            elseif ContainsText(alias, word) then hit = 1 end
            if hit == 0 then ok = false break end
            score = score + hit
        end
        if ok then out[#out + 1] = { row = r, score = score } end
    end

    table.sort(out, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        if a.row.pageIndex ~= b.row.pageIndex then return a.row.pageIndex < b.row.pageIndex end
        return (a.row.y or 0) < (b.row.y or 0)
    end)
    return out
end

-- ── 结果浮层 ──────────────────────────────────────────────────────────────────

local hits = {}      -- 当前显示的命中列表（行按钮的 OnClick 读它）
local resultRows = {} -- 复用的行按钮

--- 浮层的底必须是**实色**：Widget:Theme 的 bgAlpha 会再乘一档 SURFACE_FILL（panel ≈0.60），
--- 传 0.98 实际只有 0.588 —— 压在正文上就是"半透明、两行字叠在一起"（2026-12-09 实机）。
--- 所以 Theme 之后单独把底色写实，主题重涂时也补同一笔。
local function SolidBackground(frame, alpha)
    if not frame then return end
    local r, g, b = ns.Color:GetSurface("panel")
    -- Widget:BackdropColor 会先认我们自己的轻量底衬（两张贴图），没接管的框才落回原方法。
    if ns.Widget and type(ns.Widget.BackdropColor) == "function" then
        ns.Widget:BackdropColor(frame, r, g, b, alpha or 0.98)
        return
    end
    if not frame.SetBackdropColor then return end
    frame:SetBackdropColor(r, g, b, alpha or 0.98)
end

local function EnsureUI()
    if Search.frame then return Search.frame end
    SimpleConfig:Build()
    local ctx = ns.Config.UI
    if not ctx then return nil end
    local T = ctx.T
    local parent = SimpleConfig:GetFrame()
    if not parent then return nil end

    local width = T.contentW
    local height = 40 + MAX_RESULTS * ROW_H + 12
    local f = Widget:CreateFrame("MonetUIConfigSearch", parent, width, height)
    Widget:Theme(f, { thickness = 2, bgAlpha = 0.98, borderAlpha = 1 })
    f:SetPoint("CENTER", parent, "CENTER", 0, 16)
    f:SetFrameStrata("DIALOG")
    -- 必须压过正文：正文是 panel 的孙代帧（panel → view → root → body → 控件），
    -- 默认只比 panel 高一级 ⇒ 底衬画在正文文字下面，看起来"浮层是透明的、字叠字"（2026-12-09 实机判例）。
    f:SetFrameLevel(parent:GetFrameLevel() + 20)
    SolidBackground(f, 0.98)
    f:EnableMouse(true)
    f:Hide()
    Search.frame = f

    local hint = Widget:Font(f, 10, "pixel", "neutral", "LEFT")
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", T.padX, -6)
    hint:SetText("跨页查找设置 · 回车跳到第一项 · Esc 关闭")
    Search.hint = hint

    local eb = Widget:CreateFrame(nil, f, width - T.padX * 2, 22, "BackdropTemplate", "EditBox")
    Widget:Theme(eb, { thickness = 1, bgAlpha = 0.92 })
    eb:SetPoint("TOPLEFT", f, "TOPLEFT", T.padX, -22)
    eb:SetAutoFocus(false)
    eb:SetMaxLetters(0)
    eb:SetTextInsets(6, 6, 0, 0)
    -- 走 Widget:SetFont 漏斗：EditBox 同样支持阴影方法，字体 / 描边 / 阴影和其余控件同一口径。
    Widget:SetFont(eb, 12, "pixel")
    local nr, ng, nb = Widget:PaletteColor("neutral")
    if nr then eb:SetTextColor(nr, ng, nb) end
    Search.edit = eb

    local empty = Widget:Font(f, 12, "pixel", "neutral", "LEFT")
    empty:SetPoint("TOPLEFT", f, "TOPLEFT", T.padX, -(40 + 26))
    empty:SetText("没有匹配的设置项")
    empty:Hide()
    Search.empty = empty

    local function Apply()
        for i = 1, MAX_RESULTS do
            local row = resultRows[i]
            local hit = hits[i]
            if hit then
                row.label:SetText(hit.row.label)
                row.trail:SetText(hit.row.pageCaption .. (hit.row.section and (" · " .. hit.row.section) or ""))
                row:Show()
            else
                row:Hide()
            end
        end
        empty:SetShown(#hits == 0 and eb:GetText() ~= "")
        -- 浮层按"显示出来的条数"收高：命中可能几十条，最多只画 MAX_RESULTS 行；
        -- 用 #hits 会让浮层比面板还高一截（2026-12-09 实机：26 条命中 → 680px）。
        f:SetHeight(40 + math.clamp(#hits, 1, MAX_RESULTS) * ROW_H + 16)
    end

    for i = 1, MAX_RESULTS do
        local row = CreateFrame("Button", nil, f)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", T.padX - 4, -(40 + (i - 1) * ROW_H))
        row:SetSize(width - T.padX * 2 + 8, ROW_H)
        Widget:ButtonMaterial(row, { alpha = 0.05, weaveAlpha = 0.07 })

        local hl = row:CreateTexture(nil, "HIGHLIGHT")
        hl:SetAllPoints()
        row:SetScript("OnEnter", function()
            local r, g, b = ns.Color:GetHighlight()
            hl:SetColorTexture(r, g, b, 0.3)
        end)

        local label = Widget:Font(row, 12, "pixel", "neutral", "LEFT")
        label:SetPoint("LEFT", row, "LEFT", 6, 0)
        label:SetWidth(width - T.padX * 2 - 140)
        label:SetWordWrap(false)

        local trail = Widget:Font(row, 10, "pixel", "neutral", "RIGHT")
        trail:SetPoint("RIGHT", row, "RIGHT", -4, 0)
        trail:SetWidth(130)
        trail:SetWordWrap(false)

        row.label, row.trail = label, trail
        row:SetScript("OnClick", function()
            local hit = hits[i]
            if hit then Search:Go(hit.row) end
        end)
        resultRows[i] = row
        row:Hide()
    end

    local function Refresh()
        hits = Search:Query(eb:GetText())
        Apply()
    end
    Search.refresh = Refresh

    eb:SetScript("OnTextChanged", function() Refresh() end)
    eb:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        Search:Close()
    end)
    eb:SetScript("OnEnterPressed", function()
        if hits[1] then Search:Go(hits[1].row) end
    end)

    -- 面板被关掉（Toggle / Esc / 关闭按钮）时浮层跟着收，别留一块没有底的东西。
    parent:HookScript("OnHide", function() f:Hide() end) -- TAINT-OK: parent 是自建设置面板
    return f
end

--- 换主题后补一笔：浮层比配置面板晚建，Theme 只在上色那一刻生效，颜色得跟着主题走。
local function RepaintTheme()
    local f = Search.frame
    if not f then return end
    Widget:Theme(f, { thickness = 2, bgAlpha = 0.98, borderAlpha = 1 })
    SolidBackground(f, 0.98)
    if Search.edit then
        Widget:Theme(Search.edit, { thickness = 1, bgAlpha = 0.92 })
        local r, g, b = Widget:PaletteColor("neutral")
        if r then Search.edit:SetTextColor(r, g, b) end
    end
    if Search.hint then Widget:ColorText(Search.hint, "neutral") end
    if Search.empty then Widget:ColorText(Search.empty, "neutral") end
    for i = 1, #resultRows do
        Widget:ColorText(resultRows[i].label, "neutral")
        Widget:ColorText(resultRows[i].trail, "neutral")
    end
end
if ns.EventBus and ns.EventBus.Register then
    ns.EventBus:Register("MONETUI_THEME_CHANGED", RepaintTheme)
end

--- 点一条结果：先把目标页建出来并切过去，再滚到那一行。顺序不能反（C3 先建后量）。
function Search:Go(row)
    if not row then return end
    SimpleConfig:SelectPageByKey(row.page)
    -- 页内分段：目标行在别的段里时，先把那一段切出来再滚 —— 否则 y 落在隐藏的段上，
    -- 看着像"跳到了页首"。Activate 会同步页面高度，所以顺序必须在 ScrollTo 之前。
    if row.seg and row.seg.Activate then row.seg:Activate(row.segIndex) end
    SimpleConfig:ScrollTo(row.y)
    self:Close()
end

function Search:Open(text)
    local f = EnsureUI()
    if not f then return end
    SimpleConfig:Show()
    f:Show()
    local eb = Search.edit
    eb:SetText(type(text) == "string" and text or "")
    eb:SetFocus()
    if eb:GetText() ~= "" then
        if Search.refresh then Search.refresh() end
    else
        hits = {}
        for i = 1, #resultRows do resultRows[i]:Hide() end
        if Search.empty then Search.empty:Hide() end
    end
end

function Search:Close()
    if Search.frame then Search.frame:Hide() end
    if Search.edit then Search.edit:ClearFocus() end
end

function Search:Toggle()
    if Search.frame and Search.frame:IsShown() then
        self:Close()
    else
        self:Open()
    end
end
