-- Config/Pages/CVar.lua
-- 「CVar」页：从**客户端自己的命令/设置清单**里挑一条，读 / 改 / 恢复默认。
--
-- 名单来源（2026-12-08 改）：`ConsoleGetAllCommands()` —— 客户端把 `/console` 补全用的那份全表
-- 交出来；逐条用 `C_CVar.GetCVarInfo` 探一遍，能读出值/默认值的才是 CVar，`/命令`（斜杠开头）
-- 和其它调试命令一律剔掉。**不要**再回去找 `GetCVarList`：本客户端快照里没有这个函数
-- （tools/api-lookup.js 实测 no match），全表只有 ConsoleGetAllCommands 这一条路。
--
-- 为什么只列前 N 条：全表几千条，一次性建几千个控件会明显卡配置面板（BeginPage 是立即建帧）。
-- 所以固定 40 行，边输入边收窄；命中数写在行尾小字里，避免"以为只有 40 条"。
--
-- 写入统一走 Utils/CVar.lua 的唯一实现（ns.CVar.Write），不在这里自己拼 SetCVar。

local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "cvar", title = "CVar", build = function()
    local ctx = ns.Config.UI
    local T, Widget = ctx.T, ctx.Widget
    local Group, Hint = ctx.Group, ctx.Hint
    local MakeButton, MakeEdit = ctx.MakeButton, ctx.MakeEdit
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage

    local CVar = ns.CVar
    local MAX_ROWS = 40
    local content, row, sec
    sec, content, row = BeginPage("cvar", "CVar")

    local COL_W = math.floor((T.contentW - 8) / 2)

    -- ---------------------------------------------------------------- 名单

    local allNames   -- nil = 还没建（首次进页才扫，省得每次登录都白扫几千次）

    local function BuildNames()
        local out, seen = {}, {}
        local get = _G.ConsoleGetAllCommands
        if type(get) ~= "function" then return out end
        local ok, list = pcall(get)
        if not ok or type(list) ~= "table" then return out end
        for i = 1, #list do
            local item = list[i]
            local name
            if type(item) == "string" then
                name = item
            elseif type(item) == "table" then
                name = item.command or item.name or item[1]
            end
            if type(name) == "string" then
                name = name:match("^%s*(.-)%s*$") or ""
                -- 斜杠开头的是命令，不是 CVar；带空格的（命令 + 参数）也剔掉。
                if name ~= "" and not name:find("^/") and not name:find("%s")
                    and not seen[name] and CVar.Info(name) then
                    seen[name] = true
                    out[#out + 1] = name
                end
            end
        end
        table.sort(out)
        return out
    end

    local function Names()
        if not allNames then allNames = BuildNames() end
        return allNames
    end

    -- ---------------------------------------------------------------- 列表

    local rows = {}
    local shown = {}      -- 本次列出的名字
    local selected        -- 当前选中的名字

    local SELECT_R, SELECT_G, SELECT_B = Widget:PaletteColor("bright")
    local IDLE_R, IDLE_G, IDLE_B = Widget:PaletteColor("neutral")

    local detail = {}     -- 三行：值 / 默认 / 状态
    local valueBox
    local countHint
    local searchBox     -- 前向声明：ApplyFilter / Select 都闭包引用它（声明晚了会变成全局 nil）

    local function DetailLine(index, text)
        local fs = detail[index]
        if fs then fs:SetText(text or "") end
    end

    local function PaintValue(name)
        if not name then
            DetailLine(1, "值：—")
            DetailLine(2, "默认：—")
            DetailLine(3, "状态：未选择")
            return
        end
        local info = CVar.Info(name)
        local value, known = CVar.Current(name)
        DetailLine(1, "值：" .. (known and tostring(CVar.Text(value) or value) or "读不到"))
        if info then
            DetailLine(2, "默认：" .. tostring(CVar.Text(info.default) or "（无）"))
            local flags = {}
            if ns.Secrets.Bool(info.locked, false) then flags[#flags + 1] = "锁定" end
            if ns.Secrets.Bool(info.secure, false) then flags[#flags + 1] = "受限" end
            if ns.Secrets.Bool(info.readonly, false) then flags[#flags + 1] = "只读" end
            DetailLine(3, "状态：" .. (#flags > 0 and table.concat(flags, " / ") or "可写"))
        else
            DetailLine(2, "默认：（客户端没有 GetCVarInfo）")
            DetailLine(3, "状态：查不到这个名字")
        end
    end

    local function Select(name)
        selected = name
        for i = 1, #rows do
            local entry = rows[i]
            local on = entry.name == name
            entry.fs:SetTextColor(on and SELECT_R or IDLE_R, on and SELECT_G or IDLE_G,
                on and SELECT_B or IDLE_B)
        end
        if valueBox then valueBox:SetText(tostring(CVar.Text((CVar.Current(name))) or "")) end
        PaintValue(name)
    end

    local function MakeRow(index, y)
        local btn = Widget:CreateFrame(nil, content, T.contentW, T.listRowH, "BackdropTemplate", "Button")
        Widget:Theme(btn, { thickness = 1, bgAlpha = 0.18, borderAlpha = 0.45 })
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y)
        btn:EnableMouse(true)
        local fs = Widget:Font(btn, 12, "pixel", "neutral", "LEFT")
        fs:SetPoint("LEFT", btn, "LEFT", 6, 0)
        fs:SetWordWrap(false)
        fs:SetWidth(math.floor(T.contentW * 0.55))
        local val = Widget:Font(btn, 12, "pixel", "edge", "RIGHT")
        val:SetPoint("RIGHT", btn, "RIGHT", -6, 0)
        val:SetWordWrap(false)
        val:SetWidth(math.floor(T.contentW * 0.4))
        local entry = { frame = btn, fs = fs, value = val, name = nil }
        btn:SetScript("OnClick", function()
            if entry.name then Select(entry.name) end
        end)
        btn:Hide()
        rows[index] = entry
        return entry
    end

    local function ApplyFilter()
        local query = string.lower((searchBox:GetText() or ""):match("^%s*(.-)%s*$") or "")
        local list = Names()
        shown = {}
        if query == "" then
            for i = 1, math.min(#list, MAX_ROWS) do shown[#shown + 1] = list[i] end
        else
            for i = 1, #list do
                if string.lower(list[i]):find(query, 1, true) then
                    shown[#shown + 1] = list[i]
                    if #shown >= MAX_ROWS then break end
                end
            end
        end
        for i = 1, MAX_ROWS do
            local entry = rows[i]
            local name = shown[i]
            if entry then
                entry.name = name
                if name then
                    entry.fs:SetText(name)
                    local value, known = CVar.Current(name)
                    entry.value:SetText(known and tostring(CVar.Text(value) or "") or "")
                    entry.frame:Show()
                else
                    entry.frame:Hide()
                end
            end
        end
        if countHint then
            if #list == 0 then
                countHint:SetText("客户端没有交出设置清单（ConsoleGetAllCommands 不可用）。")
            else
                countHint:SetText(("清单共 %d 条，此处列出 %d 条%s"):format(
                    #list, #shown, #shown >= MAX_ROWS and "（继续输入收窄）" or ""))
            end
        end
    end

    -- ---------------------------------------------------------------- 界面

    Group(content, row, "选择")

    searchBox = MakeEdit(content, T.padX, row(T.dropH), T.contentW, T.ctrlH, false)
    searchBox:SetText("")

    countHint = Widget:Font(content, 12, "pixel", "edge", "LEFT")
    countHint:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.subH) - 4)
    countHint:SetWidth(T.contentW)
    countHint:SetWordWrap(false)
    countHint:SetText("")

    for i = 1, MAX_ROWS do
        MakeRow(i, row(T.listRowH) - 2)
    end

    Group(content, row, "当前选择")

    local y1 = row(T.subH)
    detail[1] = Widget:Font(content, 12, "pixel", "edge", "LEFT")
    detail[1]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y1 - 4)
    detail[1]:SetWidth(T.contentW)
    detail[1]:SetWordWrap(false)

    local y2 = row(T.subH)
    detail[2] = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    detail[2]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y2 - 4)
    detail[2]:SetWidth(T.contentW)
    detail[2]:SetWordWrap(false)

    local y3 = row(T.subH)
    detail[3] = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    detail[3]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y3 - 4)
    detail[3]:SetWidth(T.contentW)
    detail[3]:SetWordWrap(false)

    local valueY = row(T.dropH)
    local valueLabel = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    valueLabel:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, valueY - 6)
    valueLabel:SetWidth(T.labelW)
    valueLabel:SetWordWrap(false)
    valueLabel:SetText("新值")
    valueBox = MakeEdit(content, T.padX + T.labelW, valueY, T.contentW - T.labelW, T.ctrlH, false)

    local function WriteCurrent(value, why)
        if not selected then ns:Print("先在上面点一条 CVar。") return end
        local ok, err = CVar.Write(selected, value, { verify = false })
        if not ok then
            ns:Print("写 " .. selected .. " 失败：" .. tostring(err))
        else
            local after = CVar.Current(selected)
            ns:Print("已写 " .. selected .. " = " .. tostring(CVar.Text(after) or value)
                .. (why and ("（" .. why .. "）") or ""))
        end
        PaintValue(selected)
        ApplyFilter()   -- 列表右列的值跟着更新
    end

    local btnY = row(T.rowH + 2)
    MakeButton(content, T.padX, btnY, COL_W, "写入新值", function()
        WriteCurrent(valueBox:GetText() or "")
    end)
    MakeButton(content, T.padX + COL_W + 8, btnY, COL_W, "恢复默认值", function()
        if not selected then ns:Print("先在上面点一条 CVar。") return end
        local info = CVar.Info(selected)
        local def = info and CVar.Text(info.default)
        if not def then ns:Print("拿不到 " .. selected .. " 的默认值。") return end
        WriteCurrent(def, "默认值")
    end)

    searchBox:SetScript("OnTextChanged", function() ApplyFilter() end)
    ApplyFilter()
    PaintValue(nil)

    Hint(content, row, "写入后立刻回读并刷新上面的值：客户端会量化缩放、枚举这类 CVar，读回来和你写的不是逐字一致是正常的。")
    Hint(content, row, "清单来自客户端自己的命令全表（ConsoleGetAllCommands）+ 逐条问 GetCVarInfo；斜杠命令与调试命令不在其中。")

    EndPage()
end })
