-- Config/Pages/Skins.lua
-- P3.3 从 SimpleConfig.lua 机械搬出的页面 builder；正文只改了 BeginPage 三行。
local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

-- C2 搜索别名：键必须是下面行工厂的标签原文。
-- 2026-12-13：聊天外观 7 行已拆并到「聊天 → 页签与输入框」，这里的别名同步删掉。
SimpleConfig:SetKeywords("skins", {
    ["统一字体"] = "字体 字形 中文 像素字",
})

SimpleConfig:AddPage({ key = "skins", title = "界面美化", build = function()
    local ctx = ns.Config.UI
    local T, Bind = ctx.T, ctx.Bind
    local Hint = ctx.Hint
    local MakeCheckbox, MakeDropdown = ctx.MakeCheckbox, ctx.MakeDropdown
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage
    local content, row, sec
    local skins = ns:GetModule("Skins")
    if skins then
        sec, content, row = BeginPage("skins", "界面美化")

        -- 面板开关按注册顺序归组（组的名字来自 registry，不在这里另编一份）。
        local groups, seen = {}, {}
        for _, entry in ipairs(skins.registry) do
            if not seen[entry.group] then
                seen[entry.group] = true
                groups[#groups + 1] = entry.group
            end
        end

        -- 页内分段：「字体」单独一段，其余每段一个窗口组。
        -- 60 多个开关以前是一条长列表（四屏），现在每段 1–6 行，一屏看完不用滚。
        local items = { { label = "字体" } }
        for _, group in ipairs(groups) do items[#items + 1] = { label = group } end
        local tabs = ctx.SubTabs(content, row, items)

        content, row = tabs:Enter(1)
        local FONT_ITEMS = {
            { value = "off",   text = "关闭（原生字体）" },
            { value = "pixel", text = "像素字体（推荐）" },
        }
        -- 旧字体值统一规范化为当前支持的选项。
        MakeDropdown(content, row(T.dropH), "统一字体", FONT_ITEMS,
            Bind("skins.font", {
                get = function() return skins:GetFontKey() or "off" end,
                apply = function()
                    if skins.active then
                        skins:ApplyFont()
                        ns:Print("切换字体：重启界面可完全恢复原生字体。")
                    end
                end,
            }))

        Hint(content, row, "替换暴雪共享字体与 MonetUI 文字，不改字号；关闭后需重载才能完全恢复。")
        Hint(content, row, "聊天页签与输入框的外观已移到「聊天 → 页签与输入框」。")

        for i, group in ipairs(groups) do
            content, row = tabs:Enter(i + 1)
            for _, entry in ipairs(skins.registry) do
                if entry.group == group then
                    MakeCheckbox(content, entry.label, row(T.rowH),
                        function() return skins:IsEnabled(entry.key) end,
                        function(value) skins:SetPanelEnabled(entry.key, value) end)
                end
            end
        end

        tabs:Done()
        EndPage()
    end
    end })