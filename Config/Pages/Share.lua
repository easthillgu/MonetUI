-- Config/Pages/Share.lua
-- A8 轻量版：配置导出 / 导入页。序列化与解析在 Config/Share.lua，这里只做界面与文案。
--
-- 为什么是一块可选中文本的输入框而不是"复制到剪贴板"：本客户端没有剪贴板 API
-- （也没有 C_Clipboard 一类），玩家能做的只有"选中 + Ctrl+C / Ctrl+V"。
-- 所以导出的正文就摆在多行输入框里，导入也是往多行输入框里粘。

local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:SetKeywords("share", {
    ["导出当前设置"] = "share export 备份 分享 配置 字符串",
    ["导入"] = "import 还原 应用 朋友 配置 字符串 合并",
})

SimpleConfig:AddPage({ key = "share", title = "分享", build = function()
    local ctx = ns.Config.UI
    local T = ctx.T
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage
    local Group, Hint = ctx.Group, ctx.Hint
    local MakeEdit, MakeButton = ctx.MakeEdit, ctx.MakeButton
    local Share = ns.ConfigShare

    -- ctx.BeginPage 返回 (page, 正文 body, 行光标 row)；EndPage 读的是 Build 里同步过来的 sec/row。
    local _, content, row = BeginPage("share", "分享")

    local EXPORT_H = 132
    local IMPORT_H = 96
    local BTN_W    = 132

    Group(content, row, "导出当前设置")
    Hint(content, row, "只含「设置」：模块开关、各模块选项、位置、主题色。诊断账本（兼容性报告 / 启动耗时）不导出。")

    local exportBox = MakeEdit(content, T.padX, row(EXPORT_H), T.contentW, EXPORT_H, true)
    exportBox:SetText(Share and Share:Export() or "")

    MakeButton(content, T.padX, row(T.ctrlH + 6), BTN_W, "重新生成", function()
        if not Share then return end
        local text = Share:Export()
        exportBox:SetText(text)
        local _, newlines = text:gsub("\n", "\n")
        ns:Print(string.format("已重新生成（%d 行）：全选 → Ctrl+C 复制给朋友。", newlines + 1))
    end)

    Hint(content, row, "这串文本是逐行的「路径=值」（首行是版本头），可以放到聊天软件里发出去；行数多时用方向键翻。")

    Group(content, row, "导入（合并）")
    Hint(content, row, "把对方给的整段文本粘进下面，点导入。合并语义：只写文本里出现的项，没提到的不动。导入后 /reload 生效。")

    local importBox = MakeEdit(content, T.padX, row(IMPORT_H), T.contentW, IMPORT_H, true)
    importBox:SetText("")

    MakeButton(content, T.padX, row(T.ctrlH + 6), BTN_W, "导入", function()
        if not Share then return end
        local applied, skipped, err = Share:Import(importBox:GetText() or "")
        if err then
            ns:Print("导入失败：" .. tostring(err))
            return
        end
        ns:Print(string.format("已导入 %d 项，跳过 %d 项（白名单外 / 无法解析）。/reload 后全部生效。", applied, skipped))
    end)

    Hint(content, row, "版本头不匹配（对方是更新或更旧的版本）时，认不出的路径计入「跳过」，不会写坏存档。")

    EndPage()
end })
