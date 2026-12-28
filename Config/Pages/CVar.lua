-- Config/Pages/CVar.lua
-- 「CVar」页：只列**常用玩法相关**的客户端设置，点一条 → 读 / 改 / 恢复默认。
--
-- 为什么是固定名单而不是全表（2026-12-08 用户口径："太多了,只需要常用功能相关的cvar条目"）：
-- 客户端对 /console 交出的是几千条命令/设置的混合全表（`ConsoleGetAllCommands()`），
-- 里面九成是图形调参、开发者开关和斜杠命令，翻起来比手写命令还累。这里只留日常真会动的那些，
-- 按「界面 / 小地图 / 镜头 / 姓名板 / 拾取与施法 / 动作条 / 性能与排错」分组，每条带中文名。
-- 名单里客户端没有的条目会在建页时自动跳过（`C_CVar.GetCVarInfo` 读不出来就算没有），
-- 行尾计数会写明"实际存在 N 条"，不会静默少几行。
--
-- 要加条目：在 COMMON 里补 { name = "cvar名", label = "中文名" } 即可（不必改别的逻辑）。
-- 写入统一走 Utils/CVar.lua 的唯一实现（ns.CVar.Write），不在这里自己拼 SetCVar。

local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

--- 常用条目：分组 + 中文名。顺序即显示顺序（组内也按这里排）。
local COMMON = {
    { group = "界面", items = {
        { name = "uiScale",                     label = "界面缩放" },
        { name = "useUiScale",                  label = "启用界面缩放" },
        { name = "scriptErrors",                label = "显示 Lua 错误" },
    } },
    { group = "小地图", items = {
        { name = "rotateMinimap",               label = "小地图随视角旋转" },
        { name = "minimapZoom",                 label = "小地图缩放" },
        { name = "minimapInsideZoom",           label = "小地图内圈缩放" },
    } },
    { group = "镜头", items = {
        { name = "cameraDistanceMaxZoomFactor", label = "镜头最大距离（倍率）" },
        { name = "cameraDistanceMax",           label = "镜头最大距离" },
        { name = "mouseSpeed",                  label = "鼠标灵敏度" },
        { name = "cameraSmoothStyle",           label = "镜头平滑方式" },
    } },
    { group = "姓名板", items = {
        { name = "nameplateShowEnemies",        label = "显示敌方姓名板" },
        { name = "nameplateShowFriends",        label = "显示友方姓名板" },
        { name = "nameplateMaxDistance",        label = "姓名板最大距离" },
        { name = "nameplateGlobalScale",        label = "姓名板整体大小" },
        { name = "nameplateSelectedScale",      label = "当前目标姓名板大小" },
        { name = "nameplateMotion",             label = "姓名板堆叠方式" },
    } },
    { group = "拾取与施法", items = {
        { name = "autoLootDefault",             label = "自动拾取" },
        { name = "autoSelfCast",                label = "自动自我施法" },
        { name = "autoInteract",                label = "自动交互" },
        { name = "autoPushSpellToActionBar",    label = "新法术自动进动作条" },
    } },
    { group = "动作条", items = {
        { name = "ActionButtonUseKeyDown",      label = "按键按下即触发" },
        { name = "alwaysShowActionBars",        label = "始终显示动作条" },
        { name = "lockActionBars",              label = "锁定动作条" },
    } },
    { group = "性能与排错", items = {
        { name = "maxFPS",                      label = "前台帧率上限" },
        { name = "maxFPSbk",                    label = "后台帧率上限" },
        { name = "ffxDeath",                    label = "死亡黑白效果" },
        { name = "ffxNether",                   label = "灵魂世界效果" },
        { name = "taintLog",                    label = "污染日志级别（0/1/2）" },
    } },
}

--- 托管归属：这些 CVar 由 MonetUI 自己的模块在登录时按**模块设置**再写一遍
--- （控制台优化的开关 / 姓名板的显示单位 / 主题的自动缩放）。玩家在这里手写一条，
--- 本会话正常、下一次登录被模块写回去 —— 表现就是"改了不保存、reload 自动归位"。
--- 模块在 Initialize 里登记（`CVar.RegisterOwner`），本页只负责**标注 + 写入后让模块交权/跟随**。
local function OwnerOf(name)
    local api = ns.CVar
    if type(api) ~= "table" or type(api.Owner) ~= "function" then return nil end
    return api.Owner(name)
end

local function OwnerActive(owner)
    if not owner then return false end
    if type(owner.active) ~= "function" then return true end
    local ok, on = pcall(owner.active)
    return (ok and on) and true or false
end

--- 行尾标注用的短名（面板行宽有限，只放模块名）。
local function OwnerTag(entry)
    if not entry or not entry.owner or not OwnerActive(entry.owner) then return "" end
    return "  ·" .. tostring(entry.owner.owner or "模块")
end

--- 写入结果的反馈必须进**聊天框**：本客户端的 `print` 只落工坊日志，玩家看不到（见 Core 的 ns:Notify）。
local function Say(message)
    if type(ns.Notify) == "function" then ns:Notify(message) else ns:Print(message) end
end

SimpleConfig:AddPage({ key = "cvar", title = "CVar", build = function()
    local ctx = ns.Config.UI
    local T, Widget = ctx.T, ctx.Widget
    local Group, Hint = ctx.Group, ctx.Hint
    local MakeButton, MakeEdit = ctx.MakeButton, ctx.MakeEdit
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage

    local CVar = ns.CVar
    local MAX_ROWS = 48
    local content, row, sec
    sec, content, row = BeginPage("cvar", "CVar")

    local COL_W = math.floor((T.contentW - 8) / 2)

    -- ---------------------------------------------------------------- 名单（建页时按客户端实际存在的条目过滤一次）

    local entries = {}      -- { name, label, value }

    local function PaintValue(entry)
        if not entry then return end
        local value, known = CVar.Current(entry.name)
        if entry.value then
            entry.value:SetText(known and tostring(CVar.Text(value) or "") or "")
        end
    end

    local rows = {}
    local shown = {}
    local selected

    local SELECT_R, SELECT_G, SELECT_B = Widget:PaletteColor("bright")
    local IDLE_R, IDLE_G, IDLE_B = Widget:PaletteColor("neutral")

    local detail = {}       -- 名称 / 值 / 默认 / 状态
    local valueBox
    local countHint
    local searchBox         -- 前向声明：ApplyFilter 闭包引用它（声明晚了会变成全局 nil）

    local function DetailLine(index, text)
        local fs = detail[index]
        if fs then fs:SetText(text or "") end
    end

    local function ShowDetail(name)
        if not name then
            DetailLine(1, "名称：—")
            DetailLine(2, "值：—")
            DetailLine(3, "默认：—")
            DetailLine(4, "状态：未选择")
            return
        end
        DetailLine(1, "名称：" .. name)
        local info = CVar.Info(name)
        local value, known = CVar.Current(name)
        DetailLine(2, "值：" .. (known and tostring(CVar.Text(value) or value) or "读不到"))
        if info then
            DetailLine(3, "默认：" .. tostring(CVar.Text(info.default) or "（无）"))
            local flags = {}
            if ns.Secrets.Bool(info.locked, false) then flags[#flags + 1] = "锁定" end
            if ns.Secrets.Bool(info.readonly, false) then flags[#flags + 1] = "只读" end
            -- isSecure 不再一律当门：账号级的受限条目本页写得进去（见 WriteCurrent / Utils/CVar.lua），
            -- 角色级的写一次就锁死，本页不给写，所以两档要分开说。
            if ns.Secrets.Bool(info.secure, false) then
                flags[#flags + 1] = ns.Secrets.Bool(info.character, false)
                    and "角色级受限（本页不给写）" or "客户端标为受限（本页可写）"
            end
            local owner = OwnerOf(name)
            local tail = (owner and OwnerActive(owner))
                and ("；「" .. tostring(owner.owner) .. "」登录时会覆盖，本页写入后归你")
                or ""
            DetailLine(4, "状态：" .. (#flags > 0 and table.concat(flags, " / ") or "可写") .. tail)
        else
            DetailLine(3, "默认：（客户端没有 GetCVarInfo）")
            DetailLine(4, "状态：查不到这个名字")
        end
    end

    local function Select(entry)
        selected = entry
        for i = 1, #rows do
            local rowEntry = rows[i]
            local on = rowEntry.entry == entry
            rowEntry.fs:SetTextColor(on and SELECT_R or IDLE_R, on and SELECT_G or IDLE_G,
                on and SELECT_B or IDLE_B)
        end
        if valueBox then
            valueBox:SetText(entry and tostring(CVar.Text((CVar.Current(entry.name))) or "") or "")
        end
        ShowDetail(entry and entry.name or nil)
    end

    local function MakeRow(index, y)
        local btn = Widget:CreateFrame(nil, content, T.contentW, T.listRowH, "BackdropTemplate", "Button")
        Widget:Theme(btn, { thickness = 1, bgAlpha = 0.18, borderAlpha = 0.45 })
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y)
        btn:EnableMouse(true)
        local fs = Widget:Font(btn, 12, "pixel", "neutral", "LEFT")
        fs:SetPoint("LEFT", btn, "LEFT", 6, 0)
        fs:SetWordWrap(false)
        fs:SetWidth(T.contentW - 150)
        local val = Widget:Font(btn, 12, "pixel", "edge", "RIGHT")
        val:SetPoint("RIGHT", btn, "RIGHT", -6, 0)
        val:SetWordWrap(false)
        val:SetWidth(130)
        local holder = { frame = btn, fs = fs, value = val, entry = nil }
        btn:SetScript("OnClick", function()
            if holder.entry then Select(holder.entry) end
        end)
        btn:SetScript("OnEnter", function(self)
            local entry = holder.entry
            if not entry then return end
            local tip = _G.GameTooltip
            if not tip then return end
            pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
            pcall(tip.AddLine, tip, entry.name)
            local value, known = CVar.Current(entry.name)
            if known then
                pcall(tip.AddLine, tip, "当前值：" .. tostring(CVar.Text(value) or ""), 0.75, 0.75, 0.75)
            end
            pcall(tip.Show, tip)
        end)
        btn:SetScript("OnLeave", function()
            local tip = _G.GameTooltip
            if tip then pcall(tip.Hide, tip) end
        end)
        btn:Hide()
        rows[index] = holder
        return holder
    end

    -- 建页时扫一次：只留下客户端真认识的名字（读不出值的直接跳过，并记数说明）。
    local builtTotal, skipped = 0, 0
    for _, group in ipairs(COMMON) do
        for _, item in ipairs(group.items) do
            builtTotal = builtTotal + 1
            if CVar.Exists(item.name) then
                entries[#entries + 1] = { name = item.name, label = item.label, group = group.group,
                                          owner = OwnerOf(item.name) }
            else
                skipped = skipped + 1
            end
        end
    end

    -- ---------------------------------------------------------------- 界面

    Group(content, row, "常用设置")

    searchBox = MakeEdit(content, T.padX, row(T.dropH), T.contentW, T.ctrlH, false)
    searchBox:SetText("")

    countHint = Widget:Font(content, 12, "pixel", "edge", "LEFT")
    countHint:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.subH) - 4)
    countHint:SetWidth(T.contentW)
    countHint:SetWordWrap(false)
    countHint:SetText("")

    local rowCount = math.min(#entries, MAX_ROWS)
    for i = 1, math.max(rowCount, 1) do
        MakeRow(i, row(T.listRowH) - 2)
    end

    local function ApplyFilter()
        local query = string.lower((searchBox:GetText() or ""):match("^%s*(.-)%s*$") or "")
        shown = {}
        for i = 1, #entries do
            local entry = entries[i]
            if query == "" then
                shown[#shown + 1] = entry
            else
                local label = string.lower(entry.label or "")
                local name = string.lower(entry.name)
                if string.contains(label, query) or string.contains(name, query) then
                    shown[#shown + 1] = entry
                end
            end
        end
        for i = 1, #rows do
            local holder = rows[i]
            local entry = shown[i]
            holder.entry = entry
            if entry then
                holder.fs:SetText(entry.label .. "  ·  " .. entry.name .. OwnerTag(entry))
                PaintValue(entry)
                holder.frame:Show()
            else
                holder.frame:Hide()
            end
        end
        countHint:SetText(("共 %d 条常用设置（客户端缺 %d 条已跳过）%s"):format(
            #entries, skipped, (#shown > #rows) and "，列表放不下请用搜索收窄" or ""))
    end

    Group(content, row, "当前选择")

    local labels = { "edge", "edge", "neutral", "neutral" }
    for i = 1, 4 do
        local y = row(T.subH)
        detail[i] = Widget:Font(content, 12, "pixel", labels[i], "LEFT")
        detail[i]:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, y - 4)
        detail[i]:SetWidth(T.contentW)
        detail[i]:SetWordWrap(false)
    end

    local valueY = row(T.dropH)
    local valueLabel = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    valueLabel:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, valueY - 6)
    valueLabel:SetWidth(T.labelW)
    valueLabel:SetWordWrap(false)
    valueLabel:SetText("新值")
    valueBox = MakeEdit(content, T.padX + T.labelW, valueY, T.contentW - T.labelW, T.ctrlH, false)

    local function WriteCurrent(value, why)
        if not selected then Say("先在上面点一条设置。") return end
        local name = selected.name
        local owner = selected.owner
        local info = CVar.Info(name)
        -- 受限 + 角色存档的条目（nameplateMaxDistance / nameplateSelectedScale）**不给写**：
        -- 本客户端对它接受一次插件写入之后就锁死到会话结束（实测：写 41→60 成功，
        -- 之后 SetCVar 返回 nil、ConsoleExec 回 false，连写回 41 都不行）。这类让玩家去暴雪设置里改。
        if info and ns.Secrets.Bool(info.secure, false) and ns.Secrets.Bool(info.character, false) then
            Say(("写 %s 失败：这条是角色级受限设置，客户端只让插件改一次之后就会锁住，"
                .. "请在暴雪自己的设置界面改。"):format(name))
            ShowDetail(name)
            return
        end
        local ok, err = CVar.Write(name, value, { verify = false, allowSecure = true })
        local after = CVar.Current(name)
        -- verify=false 只说"调用没抛错"，写没写进去要看回读（受限 / 枚举被客户端改写都会差）。
        local landed = ok and after ~= nil and CVar.Same(after, value)
        if not ok then
            Say("写 " .. name .. " 失败：" .. tostring(err)
                .. (tostring(err) == "客户端禁止写入" and "（客户端锁了这条：请用它自己的设置界面改）" or ""))
        elseif not landed then
            Say("写 " .. name .. " 没生效：回读仍是 " .. tostring(CVar.Text(after) or "（读不到）")
                .. " —— 客户端拒写或把它改写成了别的值。")
        else
            Say("已写 " .. name .. " = " .. tostring(CVar.Text(after) or value)
                .. (why and ("（" .. why .. "）") or ""))
            -- 托管条目：让模块把"自己的设置"改成同一个值，否则下次登录它会写回旧值。
            if owner and OwnerActive(owner) and type(owner.adopt) == "function" then
                local adopted, took = pcall(owner.adopt, CVar.Text(after) or value)
                if adopted and took then
                    Say(("「%s」已让出这条，reload 后不会再被写回去。"):format(tostring(owner.owner)))
                else
                    Say(("「%s」同步失败：reload 后可能写回旧值，请到它自己的页面改。"):format(tostring(owner.owner)))
                end
            end
        end
        ShowDetail(name)
        PaintValue(selected)   -- 列表右列跟着更新
    end

    local btnY = row(T.rowH + 2)
    MakeButton(content, T.padX, btnY, COL_W, "写入新值", function()
        WriteCurrent(valueBox:GetText() or "")
    end)
    MakeButton(content, T.padX + COL_W + 8, btnY, COL_W, "恢复默认值", function()
        if not selected then Say("先在上面点一条设置。") return end
        local info = CVar.Info(selected.name)
        local def = info and CVar.Text(info.default)
        if not def then Say("拿不到 " .. selected.name .. " 的默认值。") return end
        WriteCurrent(def, "默认值")
    end)

    searchBox:SetScript("OnTextChanged", function() ApplyFilter() end)
    ApplyFilter()
    ShowDetail(nil)

    Hint(content, row, "只列常用玩法相关的条目。写入后立刻回读：结果在聊天框（[MonetUI] 开头），"
        .. "没写进去会直说。行尾带「·控制台优化 / ·姓名板 / ·主题」的条目由对应模块在登录时写入，"
        .. "本页写入后它们会把这条让给你（下次登录不再覆盖；那条开关随之关闭）。")

    EndPage()
end })
