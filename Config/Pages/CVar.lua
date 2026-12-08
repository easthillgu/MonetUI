-- Config/Pages/CVar.lua
-- 「CVar」页：按名字查 / 改一条客户端设置。
--
-- 为什么不是"浏览器"：本客户端快照里**没有** `C_CVar 的 GetCVarList`（tools/api-lookup.js 实测 no match），
-- 拿不到全量名单，所以做不了"列出所有 CVar 再按关键字过滤"。能做的只有按名字读、改，
-- 并把客户端自己的默认值 / 可写标志一起印出来（这些来自 `C_CVar.GetCVarInfo`）。
-- 写入统一走 Utils/CVar.lua 的唯一实现，不在这里自己拼 SetCVar。

local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "cvar", title = "CVar", build = function()
    local ctx = ns.Config.UI
    local T, Widget, Color = ctx.T, ctx.Widget, ctx.Color
    local Group, Hint = ctx.Group, ctx.Hint
    local MakeButton, MakeEdit = ctx.MakeButton, ctx.MakeEdit
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage

    local content, row
    local sec
    sec, content, row = BeginPage("cvar", "CVar")

    local CVar = ns.CVar
    local COL_W = math.floor((T.contentW - 8) / 2)
    local EB_W = T.contentW - T.labelW

    local function Label(text, y)
        local fs = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
        fs:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y - 6)
        fs:SetWidth(T.labelW)
        fs:SetWordWrap(false)
        fs:SetText(text)
        return fs
    end

    -- 结果区：三行固定高度（值 / 默认 / 状态），不随内容增减 —— 面板高度在建页时一次结算。
    local results = {}
    local function ResultLine(index, text)
        local fs = results[index]
        if not fs then return nil end
        fs:SetText(text or "")
        return fs
    end

    Group(content, row, "查询")

    local nameY = row(T.dropH)
    Label("CVar 名", nameY)
    local nameBox = MakeEdit(content, T.padX + T.labelW, nameY, EB_W, T.ctrlH, false)
    nameBox:SetText("")

    local function ReadNow()
        local name = (nameBox:GetText() or ""):match("^%s*(.-)%s*$")
        if name == "" then
            ResultLine(1, "先写一个 CVar 名字，比如 uiScale。")
            ResultLine(2, "")
            ResultLine(3, "")
            return
        end
        local info = CVar.Info(name)
        local value, known = CVar.Current(name)
        local exists = CVar.Exists(name)
        local text = CVar.Text(value)

        ResultLine(1, "值：" .. (known and tostring(text or value) or "读不到"))
        if info then
            local def = CVar.Text(info.default)
            ResultLine(2, "默认：" .. tostring(def or "（无）"))
            local flags = {}
            if ns.Secrets.Bool(info.locked, false) then flags[#flags + 1] = "锁定" end
            if ns.Secrets.Bool(info.secure, false) then flags[#flags + 1] = "受限" end
            if ns.Secrets.Bool(info.readonly, false) then flags[#flags + 1] = "只读" end
            ResultLine(3, "状态：" .. (exists and "存在" or "**不存在**") ..
                (#flags > 0 and ("，客户端标记：" .. table.concat(flags, " / ")) or "，可写"))
        else
            ResultLine(2, "默认：（客户端没有 GetCVarInfo）")
            ResultLine(3, "状态：" .. (exists and "存在" or "**查不到这个名字**"))
        end
    end

    local readY = row(T.rowH + 2)
    MakeButton(content, T.padX, readY, COL_W, "读取", ReadNow)

    local y1 = row(T.subH)
    results[1] = Widget:Font(content, 12, "pixel", "edge", "LEFT")
    results[1]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y1 - 4)
    results[1]:SetWidth(T.contentW)
    results[1]:SetWordWrap(false)

    local y2 = row(T.subH)
    results[2] = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    results[2]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y2 - 4)
    results[2]:SetWidth(T.contentW)
    results[2]:SetWordWrap(false)

    local y3 = row(T.subH)
    results[3] = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    results[3]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y3 - 4)
    results[3]:SetWidth(T.contentW)
    results[3]:SetWordWrap(false)

    Group(content, row, "写入")

    local writeY = row(T.dropH)
    Label("新值", writeY)
    local valueBox = MakeEdit(content, T.padX + T.labelW, writeY, EB_W, T.ctrlH, false)

    local function WriteValue(value, label)
        local name = (nameBox:GetText() or ""):match("^%s*(.-)%s*$")
        if name == "" then ns:Print("先在上面写 CVar 名字。") return end
        -- 统一走唯一实现；不带 verify（客户端会把缩放这类值量化，逐字复验会误报）。
        local ok, err = CVar.Write(name, value, { verify = false })
        if not ok then
            ns:Print("写 " .. name .. " 失败：" .. tostring(err))
        else
            local after = CVar.Current(name)
            ns:Print("已写 " .. name .. " = " .. tostring(CVar.Text(after) or value) ..
                (label and ("（" .. label .. "）") or ""))
        end
        ReadNow()
    end

    local wr = row(T.rowH + 2)
    MakeButton(content, T.padX, wr, COL_W, "写入新值", function()
        WriteValue(valueBox:GetText() or "")
    end)
    MakeButton(content, T.padX + COL_W + 8, wr, COL_W, "恢复客户端默认值", function()
        local name = (nameBox:GetText() or ""):match("^%s*(.-)%s*$")
        local info = name ~= "" and CVar.Info(name) or nil
        local def = info and CVar.Text(info.default)
        if not def then ns:Print("拿不到这个名字的默认值（或名字为空）。") return end
        WriteValue(def, "默认值")
    end)

    Hint(content, row, "写入后立刻回读一次并打印实际值：客户端会量化缩放、枚举这类 CVar，读回来和你写的不完全一致是正常的。")
    Hint(content, row, "本客户端没有 C_CVar 的 GetCVarList，所以这里只能按名字查；常用的：uiScale、cameraDistanceMaxZoomFactor、autoLootDefault、nameplateShowEnemies、ActionButtonUseKeyDown。")

    EndPage()
end })

