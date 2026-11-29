-- Modules/ActionBars/Probes.lua
-- P4.1：从 ActionBars.lua 原样搬出的实机取证探针（/mui actionbars probe …）。
-- 排在 ActionBars.lua 之后：ns.AB 要先建好；片段字符串与受保护按钮都不在这里。
local ADDON_NAME, ns = ...
local AB = ns.AB
if not AB then return end
local Secrets = ns.Secrets

-- ---------------------------------------------------------------------------
-- /mui actionbars probe … —— 实机取证（AGENTS：帧名与返回顺序一律不凭记忆）
--   pet    逐格打印 GetPetActionInfo 的 7 个返回值：这条旧全局**不在**本地 API 快照里，
--          **但 1.60.1 · 71139 实测存在**（2026-11-26 `/mui compat`，PetBar 的自动施法状态就在用它），
--          所以"第 4 位是 isActive、第 6 位是 autoCastEnabled"只能靠改状态看哪一位跟着变。
--   art    点名收养按钮的子件：ADOPTED_ART 是按名字压 alpha 的，名字错就是静默不压，
--          同时打印每个子对象的真实名字（字段名和纹理名不一定同名）。
--   range  挂一次事件，打印 ACTION_RANGE_CHECK_UPDATE 的三个载荷在战斗内外是否机密。
--   overlay 自动施法遮罩的子件（Shine / Corners / Mask）—— 蚂蚁和角标都压/留谁，靠它定。
-- 机密值一律先过 Secrets.IsSecret 再 tostring（否则 table.concat 直接抛 invalid value）。
-- ---------------------------------------------------------------------------
local PROBE_FRAMES = { "PetActionButton1", "StanceButton1", "ActionButton1" }
local PROBE_ART = {
    "NormalTexture", "PushedTexture", "HighlightTexture", "CheckedTexture",
    "SlotBackground", "SlotArt", "Border", "Flash", "NewActionTexture",
    "SpellHighlightTexture", "QuickKeybindHighlightTexture", "AutoCastShine",
    "AutoCastable", "AutoCastOverlay", "IconMask", "icon", "HotKey", "Count",
}

local function ProbeShow(value)
    if Secrets.IsSecret(value) then return "|cffffa940SEC|r" end
    if type(value) == "table" and value.GetName then
        local ok, name = pcall(value.GetName, value)
        if ok and Secrets.IsSecret(name) then return "SEC-name" end
        if ok and type(name) == "string" and name ~= "" then return name end
        return "table"
    end
    return tostring(value)
end

local function ProbePet()
    if type(_G.GetPetActionInfo) ~= "function" then
        -- api-audit:ok 运行时兜底文案（1.60 实测有这个全局；真缺才走这一行）
        ns:Print("|cffff6b6b读不到 GetPetActionInfo|r（本机确实没有这个旧全局时才该出现这行）。")
        return
    end
    ns:Print("GetPetActionInfo 逐格（改一个状态跑一次，比对哪一位变了）：")
    for i = 1, 10 do
        local ok, a, b, c, d, e, f, g = pcall(_G.GetPetActionInfo, i)
        if not ok then
            ns:Print(("|cffff6b6bP%d 调用失败|r %s"):format(i, tostring(a)))
        elseif a == nil then
            break
        else
            ns:Print(("P%d: 1=%s | 2=%s | 3=%s | 4=%s | 5=%s | 6=%s | 7=%s")
                :format(i, ProbeShow(a), ProbeShow(b), ProbeShow(c), ProbeShow(d),
                        ProbeShow(e), ProbeShow(f), ProbeShow(g)))
        end
    end
end

local function ProbeArt()
    for _, name in ipairs(PROBE_FRAMES) do
        local f = _G[name]
        if not f then
            ns:Print(("|cffff6b6b%s|r 这个客户端不存在"):format(name))
        else
            local yes, no = {}, {}
            for _, key in ipairs(PROBE_ART) do
                local region = f[key]
                if region == nil then
                    no[#no + 1] = key
                else
                    yes[#yes + 1] = key .. "=" .. ProbeShow(region)
                end
            end
            ns:Print(("%s |cff88ff88有|r: %s"):format(name, table.concat(yes, ", ")))
            if #no > 0 then ns:Print(("   |cffff6b6b无|r: %s"):format(table.concat(no, ", "))) end

            local regions, count = {}, select("#", f:GetRegions())
            for i = 1, count do
                local r = select(i, f:GetRegions())
                local rn = r and r.GetName and r:GetName()
                if rn and not Secrets.IsSecret(rn) and rn ~= "" then regions[#regions + 1] = rn end
            end
            ns:Print(("   子件真实名（%d 个）: %s"):format(count, table.concat(regions, ", ")))
        end
    end
end

--- 自动施法遮罩的子件：`probe art` 只能点名按钮自己那一层的字段，overlay 的
--- Shine / Corners / Mask 挂在 overlay 下面，所以单独一层再点一次。
--- 这三块决定三件事：蚂蚁要不要压（Shine）、角标能不能摆（Corners）、像素环边长跟谁（Mask）。
local PROBE_OVERLAY = { "Shine", "Corners", "Mask" }

local function ProbeOverlay()
    for _, name in ipairs({ "PetActionButton1", "PetActionButton2", "StanceButton1" }) do
        local btn = _G[name]
        if not btn then
            ns:Print(("|cffff6b6b%s|r 这个客户端不存在"):format(name))
        elseif not btn.AutoCastOverlay then
            ns:Print(("%s |cffff6b6b没有 AutoCastOverlay|r"):format(name))
        else
            local overlay = btn.AutoCastOverlay
            local yes, no = {}, {}
            for _, key in ipairs(PROBE_OVERLAY) do
                local child = overlay[key]
                if child == nil then
                    no[#no + 1] = key
                else
                    local size = ""
                    if child.GetWidth and child.GetHeight then
                        local okW, w = pcall(child.GetWidth, child)
                        local okH, h = pcall(child.GetHeight, child)
                        if okW and okH then size = (":%s×%s"):format(ProbeShow(w), ProbeShow(h)) end
                    end
                    yes[#yes + 1] = key .. "=" .. ProbeShow(child) .. size
                end
            end
            ns:Print(("%s overlay=%s |cff88ff88有|r: %s"):format(name, ProbeShow(overlay), table.concat(yes, ", ")))
            if #no > 0 then ns:Print(("   |cffff6b6b无|r: %s"):format(table.concat(no, ", "))) end

            -- SuppressAutoCastShine 找的是 shine.Anim：蚂蚁有没有动画、当前是不是显示着
            local shine = overlay.Shine
            if shine then
                local okS, shown = pcall(shine.IsShown, shine)
                local okA, alpha = pcall(shine.GetAlpha, shine)
                ns:Print(("   Shine: Anim=%s | shown=%s alpha=%s"):format(ProbeShow(shine.Anim),
                        okS and ProbeShow(Secrets.Bool(shown, "SEC")) or "读不到",
                        okA and ProbeShow(alpha) or "读不到"))
            end

            local regions, count = {}, select("#", overlay:GetRegions())
            for i = 1, count do
                local r = select(i, overlay:GetRegions())
                local rn = r and r.GetName and r:GetName()
                if rn and not Secrets.IsSecret(rn) and rn ~= "" then regions[#regions + 1] = rn end
            end
            ns:Print(("   overlay 子件真实名（%d 个）: %s"):format(count, table.concat(regions, ", ")))
        end
    end
end

local rangeProbe

local function ProbeRange(turnOn)
    if not turnOn then
        if rangeProbe then
            rangeProbe:UnregisterAllEvents()
            rangeProbe:SetScript("OnEvent", nil)
            rangeProbe = nil
        end
        ns:Print("距离事件探针已关闭。")
        return
    end
    if rangeProbe then
        ns:Print("探针已经开着（关掉：/mui actionbars probe range off）")
        return
    end
    rangeProbe = CreateFrame("Frame")
    rangeProbe:RegisterEvent("ACTION_RANGE_CHECK_UPDATE")
    rangeProbe:SetScript("OnEvent", function(_, _, slot, inRange, checks)
        ns:Print(("RANGE slot=%s inRange=%s checks=%s")
            :format(ProbeShow(slot), ProbeShow(inRange), ProbeShow(checks)))
    end)
    ns:Print("探针已开：选一个有距离要求的法术，靠近/远离目标各一次，战斗内外各一次。")
end

AB.Probes = {
    pet = ProbePet, art = ProbeArt, range = ProbeRange, overlay = ProbeOverlay,
}
