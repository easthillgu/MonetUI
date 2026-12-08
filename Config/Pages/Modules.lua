-- Config/Pages/Modules.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "modules", title = "模块管理", build = function()
    local ctx = ns.Config.UI
    local T, Bind, Widget, Media, Color = ctx.T, ctx.Bind, ctx.Widget, ctx.Media, ctx.Color
    local Group, Hint, HLine = ctx.Group, ctx.Hint, ctx.HLine
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local MakeEdit = ctx.MakeEdit
    local BeginPage, EndPage, LayoutCursor = ctx.BeginPage, ctx.EndPage, ctx.LayoutCursor
    local RefreshUnitFrames, RefreshActionBars, RefreshActionBarsLayout = ctx.RefreshUnitFrames, ctx.RefreshActionBars, ctx.RefreshActionBarsLayout
    local RefreshGroups, RefreshNameplates = ctx.RefreshGroups, ctx.RefreshNameplates
    local UnitSetting = ctx.UnitSetting
    local MODULE_GROUPS, MODULE_LABEL, ZoneNameOf = ctx.MODULE_GROUPS, ctx.MODULE_LABEL, ctx.ZoneNameOf
    local moduleCheckboxes = ctx.moduleCheckboxes
    local SetRefreshStatus, GetRefreshStatus = ctx.SetRefreshStatus, ctx.GetRefreshStatus
    local SetRefreshZonePreview = ctx.SetRefreshZonePreview
    local content, row, sec
    sec, content, row = BeginPage("modules", "模块管理")

    Hint(content, row, "开关自动保存；部分布局、容器或安全框体变更会在战斗等受限窗口结束后生效。")

    -- 搜索：按模块中文名 / 键名过滤下面的复选框（不隐藏组名，避免版面跳动）。
    -- 命中为空时只留一行「没有匹配」，并把所有行藏掉。
    local rows = {}   -- { name, frame, text }
    local filter = ""

    local searchBox = MakeEdit(content, T.padX, row(T.dropH), T.contentW, T.ctrlH, false)
    local empty = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    empty:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.subH) - 4)
    empty:SetWidth(T.contentW)
    empty:SetText("没有匹配的模块。")
    empty:Hide()

    local function Matches(row_, query)
        if query == "" then return true end
        local label = string.lower(MODULE_LABEL[row_.name] or row_.name)
        local key = string.lower(row_.name)
        return label:find(query, 1, true) ~= nil or key:find(query, 1, true) ~= nil
    end

    local function ApplyFilter()
        local query = filter
        local shown = 0
        for i = 1, #rows do
            local entry = rows[i]
            local match = Matches(entry, query)
            entry.frame:SetShown(match)
            entry.text:SetShown(match)
            if match then shown = shown + 1 end
        end
        empty:SetShown(query ~= "" and shown == 0)
    end

    searchBox:SetScript("OnTextChanged", function(self)
        local text = self:GetText() or ""
        -- 首尾空白不算内容，否则"  "会把一切都过滤掉
        filter = string.lower((text:match("^%s*(.-)%s*$")) or "")
        ApplyFilter()
    end)

    local function moduleGetter(name)
        return function() return ns:IsModuleEnabled(name) end
    end
    local function moduleSetter(name)
        return function(value)
            ns:SetModuleEnabled(name, value)
            local refreshStatus = GetRefreshStatus()
            if refreshStatus then refreshStatus() end
        end
    end

    for _, group in ipairs(MODULE_GROUPS) do
        Group(content, row, group.caption)
        for _, name in ipairs(group.names) do
            local cb, text = MakeCheckbox(content, MODULE_LABEL[name] or name, row(T.rowH),
                moduleGetter(name), moduleSetter(name))
            moduleCheckboxes[name] = cb
            rows[#rows + 1] = { name = name, frame = cb, text = text }
        end
        row(T.gapS)
    end

        EndPage()
    end })