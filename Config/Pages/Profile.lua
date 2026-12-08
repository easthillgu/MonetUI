-- Config/Pages/Profile.lua
-- 「配置档」页：切档 / 新建 / 复制 / 重命名 / 删除 + 导出导入文本串。
-- 数据层在 Config/Profiles.lua（ns.Profiles）；这一页只负责按钮与两个输入框。
--
-- 布局是**固定高度**的（滚动面板只在建页时结算一次 bodyHeight），所以不在这里做动态列表：
-- 配置档名走输入框 + 按钮，档数写在一行提示里。切档 / 新建 / 重命名 / 导入都会重载界面，
-- 因为 ns:Setting 缓存了各 section 的表引用，不重载等于一半模块还指着旧表。

local ADDON_NAME, ns = ...
local SimpleConfig = ns.Config

SimpleConfig:AddPage({ key = "profile", title = "配置档", build = function()
    local ctx = ns.Config.UI
    local T, Widget, Media, Color = ctx.T, ctx.Widget, ctx.Media, ctx.Color
    local Group, Hint, MakeCheckbox = ctx.Group, ctx.Hint, ctx.MakeCheckbox
    local BeginPage, EndPage = ctx.BeginPage, ctx.EndPage
    local P = ns.Profiles

    local content, row
    local sec
    sec, content, row = BeginPage("profile", "配置档")

    local COL_W = math.floor((T.contentW - 8) / 2)

    local function MakeButton(parent, x, y, width, label, onClick)
        local btn = Widget:CreateFrame(nil, parent, width, T.ctrlH, "BackdropTemplate", "Button")
        Widget:Theme(btn, { thickness = 1, bgAlpha = 0.9 })
        Widget:ButtonMaterial(btn, { alpha = 0, weaveAlpha = 0.25 })
        btn:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
        btn:EnableMouse(true)
        local fs = Widget:Font(btn, 12, "pixel", "edge", "CENTER")
        fs:SetPoint("CENTER", btn, "CENTER", 0, 1)
        fs:SetWordWrap(false)
        fs:SetText(label)
        btn:SetScript("OnClick", onClick)
        btn:SetScript("OnEnter", function() Widget:SetHoverLift(btn, true) end)
        btn:SetScript("OnLeave", function() Widget:SetHoverLift(btn, false) end)
        return btn
    end

    --- 自建输入框：主题底衬 + 像素字 + Esc 取消焦点。
    --- multiline 的多行框不加滚动条（容量够用），全选复制仍走 Ctrl+A / Ctrl+C。
    local function MakeEdit(parent, x, y, width, height, multiline)
        local eb = Widget:CreateFrame(nil, parent, width, height, "BackdropTemplate", "EditBox")
        Widget:Theme(eb, { thickness = 1, bgAlpha = 0.92 })
        eb:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
        eb:SetAutoFocus(false)
        eb:SetMaxLetters(0)
        eb:SetMultiLine(multiline and true or false)
        if multiline then
            eb:SetTextInsets(6, 6, 4, 4)
        else
            eb:SetTextInsets(6, 6, 0, 0)
        end
        eb:SetFont(Media:FontFor("pixel", 12), 12, Media:EffectiveFlags(nil, 12))
        local r, g, b = Widget:PaletteColor("neutral")
        if r then eb:SetTextColor(r, g, b) end
        eb:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
        return eb
    end

    local function ReloadAfter(message)
        ns:Print(message .. "，正在重载界面…")
        if _G.ReloadUI then _G.ReloadUI() end
    end

    -- ---------------------------------------------------------------- 当前档

    Group(content, row, "当前配置档")

    local current = Widget:Font(content, 12, "pixel", "edge", "LEFT")
    current:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.rowH) - 6)
    current:SetWidth(T.contentW)
    current:SetWordWrap(false)

    local nameLabel = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    local nameY = row(T.dropH)
    nameLabel:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, nameY - 6)
    nameLabel:SetWidth(T.labelW)
    nameLabel:SetWordWrap(false)
    nameLabel:SetText("配置档名")

    local nameBox = MakeEdit(content, T.padX + T.labelW, nameY,
        math.max(120, T.contentW - T.labelW), T.ctrlH, false)

    local function SelectedName()
        local text = nameBox:GetText() or ""
        return (text:match("^%s*(.-)%s*$")) or ""
    end

    local list   -- 档数 / 名单那一行（Refresh 里写；必须声明在 Refresh 之前）

    --- 把"当前档 / 档数 / 名字"三处状态刷一遍（不重载界面的操作后调用）。
    local function Refresh()
        local now = P:Current()
        current:SetText("当前：|cffffffff" .. now .. "|r")
        nameBox:SetText(now)
        if list then
            local names = P:List()
            local tail
            if #names <= 6 then
                tail = table.concat(names, "、")
            else
                tail = table.concat({ names[1], names[2], names[3], names[4], names[5] }, "、") .. " …"
            end
            list:SetText("共 " .. #names .. " 个配置档：" .. tail)
        end
    end

    local y1 = row(T.rowH + 4)
    MakeButton(content, T.padX, y1, COL_W, "切换到此", function()
        local name = SelectedName()
        if name == "" then ns:Print("先在输入框里写配置档名。") return end
        local ok, err = P:Switch(name)
        if not ok then ns:Print(err) return end
        ReloadAfter("已切到「" .. name .. "」")
    end)
    MakeButton(content, T.padX + COL_W + 8, y1, COL_W, "复制当前到新名", function()
        local name = SelectedName()
        if name == "" then ns:Print("先在输入框里写新配置档名。") return end
        local ok, err = P:Create(name, P:Current())
        if not ok then ns:Print(err) return end
        ReloadAfter("已复制出「" .. name .. "」")
    end)

    local y2 = row(T.rowH + 4)
    MakeButton(content, T.padX, y2, COL_W, "新建（默认值）", function()
        local name = SelectedName()
        if name == "" then ns:Print("先在输入框里写新配置档名。") return end
        local ok, err = P:Create(name, nil, true)
        if not ok then ns:Print(err) return end
        ReloadAfter("已新建「" .. name .. "」（全默认）")
    end)
    MakeButton(content, T.padX + COL_W + 8, y2, COL_W, "重命名当前 → 此名", function()
        local name = SelectedName()
        local now = P:Current()
        if name == "" or name == now then ns:Print("输入框里写一个新名字。") return end
        local ok, err = P:Rename(now, name)
        if not ok then ns:Print(err) return end
        ReloadAfter("已重命名为「" .. name .. "」")
    end)

    local y3 = row(T.rowH + 4)
    MakeButton(content, T.padX, y3, COL_W, "删除此名", function()
        local name = SelectedName()
        if name == "" then ns:Print("先在输入框里写要删的配置档名。") return end
        local ok, err = P:Delete(name)
        if not ok then ns:Print(err) return end
        ns:Print("已删除「" .. name .. "」。")
        Refresh()
    end)

    -- 档数 / 名单（Refresh 里会写它）
    list = Widget:Font(content, 12, "pixel", "neutral", "LEFT")
    list:SetPoint("TOPLEFT", content, "TOPLEFT", T.padX, row(T.subH) - 4)
    list:SetWidth(T.contentW)
    list:SetWordWrap(false)

    -- ---------------------------------------------------------------- 分享

    Group(content, row, "文本分享")

    Hint(content, row, "导出串可以贴给别人或存起来；导入前会先把当前档存一份，导入后立即重载。")

    local share = MakeEdit(content, T.padX, row(92), T.contentW, 92, true)

    local y4 = row(T.rowH + 4)
    MakeButton(content, T.padX, y4, COL_W, "导出到框内", function()
        local text = P:Export()
        share:SetText(text)
        ns:Print("已导出当前设置（" .. #text .. " 字符）；点框内 Ctrl+A / Ctrl+C 复制。")
    end)
    MakeButton(content, T.padX + COL_W + 8, y4, COL_W, "从框内导入", function()
        local text = share:GetText() or ""
        if text == "" then ns:Print("先把配置串贴进框里。") return end
        local ok, extra, examples = P:Import(text)
        if not ok then ns:Print("导入失败：" .. tostring(extra)) return end
        local note = "已导入"
        if extra and extra > 0 then
            note = note .. "（忽略 " .. extra .. " 项不认识的键" ..
                (examples ~= "" and "：" .. examples or "") .. "）"
        end
        ReloadAfter(note)
    end)

    Hint(content, row, "切档 / 新建 / 重命名 / 导入都会重载界面：每个模块在启动时缓存了自己的设置表引用，热切换会有半个界面还是旧配置。")
    Hint(content, row, "导出串只包含与默认值不同的项，所以小；导入只接受本插件认识的顶层设置键，版本不同也能安全跳过。")

    Refresh()

    EndPage()
end })
