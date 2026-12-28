-- Modules/UnitFrames/Auras.lua
-- UnitFrames 的光环子系统：输入 M.frames / M.Shared；输出 M.auras.{EnsureTargetAuras, RebuildTargetAuras,
-- StyleAuraButton}；兼容导出 ns.AuraButtonStyle / ns.PrepareAuraStyle（BuffFrame 的战斗光环复用同一套样式）。

local ADDON_NAME, ns = ...

local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
local Secrets = ns.Secrets
local Widget  = ns.Widget
local Media   = ns.Media

-- GetRegions()/GetChildren() 返回**变长返回值**（不是表），收表统一走 Widget 的捕获函数。
local function ChildrenOf(frame)
    local ok, kids = ns.Widget:ChildrenOf(frame)
    if not ok then return nil end
    return kids
end
local function RegionsOf(frame)
    local ok, regions = ns.Widget:RegionsOf(frame)
    if not ok then return nil end
    return regions
end

--- 战斗中为真。**优先问 Core 的 ns:InCombat()**：本客户端先派发 PLAYER_REGEN_*、之后才翻
--- InCombatLockdown()，而 ns:AfterCombat 的排空就跑在那次派发里 —— 用原始标志会把重建排回队列。
local function InCombat()
    if type(ns.InCombat) == "function" then return ns:InCombat() end
    return type(InCombatLockdown) == "function" and InCombatLockdown()
end

local M = ns:GetModule("UnitFrames")
if not M then return end

local frames = M.frames
local Shared = M.Shared

-- ============================================================================
-- B 方案：Blizzard 原生 AuraContainer（当前启用；A 方案已停用并保留在文件下方）
-- 三个硬约束：① AuraContainer 属 LoD 插件，必须先 LoadAddOn 才能 CreateFrame；② 容器必须**先有
-- 可渲染的矩形**（SetSize(1,1)），否则引擎 run-when-visible 的 OnUpdate 永远不跑第一次布局；
-- ③ initializeFrame 里先建区域/上样式、最后才注册 —— 每个 Set* 会立刻触发 UpdateAuraDisplay -> SetText()。
-- ============================================================================

-- Icon size chosen so the justified row lands on integer spacing: 158px content / 24px icons
-- => 6 per row, gaps = (158 - 6*24) / 5 = 2.8px; height 18 (24:18 = 4:3) crops the square art.
-- 时长 / 堆叠数字的字号按**图标高度**等比算（见 StyleAuraButton），改图标尺寸字号自动跟随。
local TARGET_AURA_ICON_W   = 24
local TARGET_AURA_ICON_H   = 18
local TARGET_AURA_BORDER_PX = 0   -- no width inset: keeps the full 24px, so the art is not stretched
local TARGET_AURA_V_CROP_PX = 3   -- height crop top and bottom (24 - 3 - 3 = 18)
local TARGET_AURA_SPACING  = 2    -- base spacing (used when icons don't fill row)
local TARGET_AURA_ROWS     = 2

--- Justified aura layout: returns iconsPerRow, actualSpacing, rowWidth (left and right edges aligned).
local function ComputeAuraLayout(frameWidth)
    local border = (Shared("border") or 1)
    local contentWidth = frameWidth - border * 2  -- frame content width (inner)
    local maxIcons = math.floor((contentWidth + TARGET_AURA_SPACING) / (TARGET_AURA_ICON_W + TARGET_AURA_SPACING))
    if maxIcons < 1 then maxIcons = 1 end
    if maxIcons > 12 then maxIcons = 12 end  -- cap at reasonable max

    local actualSpacing
    if maxIcons > 1 then
        actualSpacing = (contentWidth - maxIcons * TARGET_AURA_ICON_W) / (maxIcons - 1)
        if actualSpacing < 0 then actualSpacing = 0 end
        if actualSpacing > 8 then actualSpacing = 8 end
    else
        actualSpacing = TARGET_AURA_SPACING
    end

    local rowWidth = maxIcons * TARGET_AURA_ICON_W + (maxIcons - 1) * actualSpacing
    return maxIcons, actualSpacing, rowWidth
end

--- TexCoord：宽度不裁，上下各裁 CROP 像素 => (0, 1, CROP/ICON_W, 1 - CROP/ICON_W)，
--- 24px 图标 + 3px 上下裁切即 (0, 1, 0.125, 0.875)。
local function AuraIconTexCoord()
    local n = TARGET_AURA_ICON_W
    local x0 = TARGET_AURA_BORDER_PX / n
    local x1 = 1 - TARGET_AURA_BORDER_PX / n
    local y0 = TARGET_AURA_V_CROP_PX / n
    local y1 = 1 - TARGET_AURA_V_CROP_PX / n
    return x0, x1, y0, y1
end

local auraAddonReady = false

--- AuraContainer 是 LoD 插件，没加载时 CreateFrame 拿不到那个模板（加载逻辑见 Utils/Compat.lua）。
local function EnsureAuraContainerAddOn()
    if auraAddonReady then return true end
    auraAddonReady = ns.Compat:EnsureAddOnLoaded("Blizzard_AuraContainer")
    return auraAddonReady
end

-- 两代 API：Flow* 是新名、AuraLayout* 是旧名；每个 setter「新名优先、旧名兜底」，「都没有就跳过」，
-- 绝不裸调（实现在 Utils/Compat.lua）。
local FlowCall = function(container, newName, oldName, ...)
    return ns.Compat:CallOneOf(container, newName, oldName, ...)
end

-- 引擎按钮只在我们手里一次：之后光环变机密（战斗中），Post-creation 访问会被拒。
local function TintAuraButton(button)
    local host = Marked(button, "borderHost")
    if not host then return end
    -- 只写我们自己的子帧：写在按钮 region 上会被 Bad self 拒掉（pcall 吞掉后边框永远是创建那刻的颜色）。
    Widget:TintIconBorder(host)   -- 与 NP 的 debuff 色带共用一点(review #4)
end

-- 时长文本的染色曲线：配色和动作条冷却（Modules/Cooldown）同一套 ——
--   <10s 红 · <60s 黄 · <1h 蓝 · <1d 绿 · 更长灰
-- 由**引擎**按剩余时长求值（DurationTextBinding 的 RemainingDuration），机密数值也会变色；
-- 只建一条，所有光环按钮共用。
local durationColorCurve

local function GetDurationColorCurve()
    if durationColorCurve ~= nil then return durationColorCurve or nil end

    local curveUtil = _G.C_CurveUtil
    if type(curveUtil) ~= "table" or type(curveUtil.CreateColorCurve) ~= "function"
        or type(_G.CreateColor) ~= "function" then
        durationColorCurve = false
        return nil
    end
    local ok, curve = pcall(curveUtil.CreateColorCurve)
    -- 注意：本客户端的曲线对象是 **userdata**（不是 table），只认 table 会把它当成失败。
    local curveType = type(curve)
    if not ok or (curveType ~= "table" and curveType ~= "userdata")
        or type(curve.AddPoint) ~= "function" then
        durationColorCurve = false
        return nil
    end

    local function point(x, r, g, b)
        local okColor, color = pcall(_G.CreateColor, r, g, b, 1)
        if okColor and color then pcall(curve.AddPoint, curve, x, color) end
    end
    -- 每个单位切换点两侧各放一个点，做出 1 秒的快速过渡（曲线本身是连续插值的）。
    point(0,        0.99, 0.21, 0.07)   -- 秒：红（<10s）
    point(10,       0.99, 0.21, 0.07)
    point(11,       1.00, 0.91, 0.00)   -- 秒：黄
    point(59,       1.00, 0.91, 0.00)
    point(61,       0.13, 0.78, 0.87)   -- 分钟：蓝
    point(3599,     0.13, 0.78, 0.87)
    point(3601,     0.31, 0.80, 0.21)   -- 小时：绿
    point(86399,    0.31, 0.80, 0.21)
    point(86401,    0.75, 0.75, 0.70)   -- 天：灰
    point(31536000, 0.75, 0.75, 0.70)

    durationColorCurve = curve
    return curve
end

--- debuff 的**解魔法类型色边框**：用引擎的 AddDispelTypeTexture 交回引擎上色（AuraUtil.SetAuraBorderColor），
--- 全程不经过插件代码，故不受「initializeFrame 之后按钮不可写」限制。样式用 PreserveAsset：引擎**只改
--- 顶点色**、不动贴图，形状还是我们的四条 1 物理像素直边（暴雪那种圆角厚图集边框不贴 Monet）。
--- 一个边框 = 一个 Texture，四条边各自注册一次，同时 Show/Hide、同时上色。
local function AddDispelBorder(button, pad, expand)
    local styles = _G.Enum and _G.Enum.CustomAuraButtonDispelTypeTextureStyle
    local style = styles and styles.PreserveAsset
    if style == nil or type(button.AddDispelTypeTexture) ~= "function" then return false end
    -- expand = 环相对按钮外扩多少（正数向外），厚度永远是 pad。默认外扩一个 pad（目标框用）；
    -- 玩家 buff 行传 0，环就画在按钮**里面**，和自绘那套一致。
    if type(expand) ~= "number" then expand = pad end

    -- 和暴雪原版一致：没有解魔法类型的 debuff（物理/流血）也画一圈灰边，不然后者完全没边框。
    local opts = {
        style = style,
        showWhenHarmful = true,     -- 有害光环（debuff）
        showWhenHelpful = false,
        showWithoutDispelType = true,
    }

    local edges = {
        -- { 起点, 终点, 起点偏移, 终点偏移, 方向 }
        { "TOPLEFT",     "TOPRIGHT",    -expand,  expand, "h" },
        { "BOTTOMLEFT",  "BOTTOMRIGHT", -expand, -expand, "h" },
        { "TOPLEFT",     "BOTTOMLEFT",  -expand,  expand, "v" },
        { "TOPRIGHT",    "BOTTOMRIGHT",  expand,  expand, "v" },
    }

    local made = 0
    for i = 1, #edges do
        local from, to, off, offY, axis = edges[i][1], edges[i][2], edges[i][3], edges[i][4], edges[i][5]
        -- 引擎按钮在受限窗口里生产时，对它的 Create* 会连本带拒绝（第一批按钮 style 完整、之后
        -- 批次全部失格）；不包 pcall 会把整个批次炸掉，所以每次创建都要及早退出。
        local okTex, texture = pcall(button.CreateTexture, button, nil, "OVERLAY")
        if okTex and texture then
            -- 先定白色（引擎随后把顶点色改成解魔法类型色），再定几何，最后才交给引擎。
            pcall(texture.SetColorTexture, texture, 1, 1, 1, 1)
            if axis == "h" then
                pcall(texture.SetPoint, texture, from, button, from, off, offY)
                pcall(texture.SetPoint, texture, to, button, to, -off, offY)
                pcall(texture.SetHeight, texture, pad)
            else
                pcall(texture.SetPoint, texture, from, button, from, off, offY)
                pcall(texture.SetPoint, texture, to, button, to, off, -offY)
                pcall(texture.SetWidth, texture, pad)
            end
            if pcall(button.AddDispelTypeTexture, button, texture, opts) then
                made = made + 1
                Mark(button, "dispelBorder", texture)
            else
                pcall(texture.Hide, texture)
            end
        end
    end
    return made > 0
end

-- 边框：debuff 优先用引擎的解魔法类型色边框，建不出来（枚举/方法缺失）时退回主题边框；buff 用主题边框。
local function EnsureAuraBorder(button, kind, spec, pad, buttonLevel)
    local borderInside = (type(spec) == "table" and spec.borderInside) and true or false
    if kind ~= "debuff" or not AddDispelBorder(button, pad, borderInside and 0 or nil) then
        -- 边框画在**我们自己的子帧**上：引擎按钮在 initializeFrame 返回后受 DenyTaintedAccessWhenAurasAreSecret
        -- 约束，再对它的 region 调 SetColorTexture 会被拒 —— 这就是"边框染色失败/换主题不跟随"的根因。
        -- 几何：默认比图标外扩 1 个**物理像素**（Media:Mult），层级压到按钮之下；用 ApplyBorder（只有边、
        -- 无底色），万一层级没压住也只露 1px 环。不许从 initializeFrame 里抛异常，抛了会带走整个批次。
        local okHost, borderHost = pcall(CreateFrame, "Frame", nil, button, "BackdropTemplate")
        if not okHost or not borderHost then
            return
        end
        if borderInside then
            borderHost:SetAllPoints(button)
        else
            borderHost:SetPoint("TOPLEFT", button, "TOPLEFT", -pad, pad)
            borderHost:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", pad, -pad)
        end
        borderHost:SetFrameLevel(math.max(0, buttonLevel - 1))
        borderHost:EnableMouse(false)
        Widget:ApplyBorder(borderHost, 1)
        Mark(button, "borderHost", borderHost)
    end
end

-- 图标：按 spec.iconInset 内缩，按 spec.crop 定裁切（nil = 3:4 槽裁切，false = 不裁，表 = 指定窗）。
local function EnsureAuraIcon(button, spec)
    -- 首参是**名字**、不是层：写 "ARTWORK" 等于把每颗图标都注册成全局 `_G.ARTWORK`；名字留空，层放第二位。
    local okIcon, icon = pcall(button.CreateTexture, button, nil, "ARTWORK")
    if not okIcon or not icon then return nil end
    local iconInset = (type(spec) == "table" and spec.iconInset) or 0
    if type(iconInset) == "number" and iconInset > 0 then
        icon:SetPoint("TOPLEFT", button, "TOPLEFT", iconInset, -iconInset)
        icon:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", -iconInset, iconInset)
    else
        icon:SetAllPoints(button)
    end
    -- 不能写成 `type(spec) == "table" and spec.crop or nil`：`spec.crop = false` 会被 `or nil` 吃掉。
    -- 三种取值：表 → Skin:CropIcon（登记进 0.5s 驱动，适合**我们自己的**贴图）；false + texCoordOnce
    -- → 只写一次 texcoord、不进驱动；false 且无 texCoordOnce → 一次都不写（引擎画不出图标）。
    local crop = nil
    local once = nil
    if type(spec) == "table" then crop = spec.crop; once = spec.texCoordOnce end
    if type(once) == "table" then
        -- 只写一次 texcoord、**不进裁切驱动**：驱动每拍 GetNumMaskTextures/SetTexCoord 是在往引擎机密
        -- 贴图上写，实机把整排图标写空；一次都不写时引擎一颗都画不出来（同 NDui 做法）。
        pcall(icon.SetTexCoord, icon, once[1], once[2], once[3], once[4])
    elseif crop == nil then
        local x0, x1, y0, y1 = AuraIconTexCoord()
        ns.Skin:CropIcon(icon, x0, x1, y0, y1)
    elseif type(crop) == "table" then
        ns.Skin:CropIcon(icon, crop[1], crop[2], crop[3], crop[4])
    end
    -- 记账：诊断要知道"引擎到底往这颗纹理里写了什么"（见 /mui nameplates auras）；只记旁表，不碰按钮。
    Mark(button, "auraIcon", icon)
    return icon
end

-- 冷却：覆盖图标本身（不是整颗按钮），这样扫过的底色不会染到边框那一圈。
local function EnsureAuraCooldown(button, icon)
    local okCd, cd = pcall(CreateFrame, "Cooldown", nil, button, "CooldownFrameTemplate")
    if not okCd or not cd then return nil end
    cd:SetAllPoints(icon)
    pcall(cd.SetDrawEdge, cd, false)
    pcall(cd.SetDrawSwipe, cd, true)
    return cd
end

-- 数字文本：时长（带颜色曲线的 FontString）+ 层数，全部建在冷却帧上（引擎自己那行数字就在图标
-- 之上；挂在按钮子帧里会被图标盖住）。字号**跟着图标实际尺寸走**：高度不超 45%、宽度保证最长
-- 5 字符（"1h37m"）不越界，两上限取小再夹可读下限。exact = true 让算出的值真的生效
-- （Widget:SetFont 默认会把 ≤10 的都夹到 10）。
local ReferenceSize   -- 定义在下面：时长 / 层数的字号自适应（按图标宽度估算）

local function EnsureAuraTexts(button, cd, spec)
    local okW, iconW = pcall(button.GetWidth, button)
    local okH, iconH = pcall(button.GetHeight, button)
    if not (okW and type(iconW) == "number" and iconW > 0) then iconW = TARGET_AURA_ICON_W end
    if not (okH and type(iconH) == "number" and iconH > 0) then iconH = TARGET_AURA_ICON_H end
    local fitH, fitW = math.round(iconH * 0.45), math.round(iconW / 3.4)
    local textSize = math.min(fitH, fitW)
    if textSize < 4 then textSize = 4 end
    -- 调用方可以强制字号（BuffFrame 要跟它自绘那套的 12px 对齐）。
    if type(spec) == "table" and type(spec.textSize) == "number" then
        textSize = spec.textSize
    end

    -- 时长文本：先给冷却自带的数字留后路（换像素字体、压进图标下沿），RegisterDurationText 不被
    -- 接受时继续用。字体键可由调用方指定（spec.fontKey）：左上 buff 要 Super Effective，目标框
    -- （4-8px）用 PingFangPixel —— 那个尺寸下像素字体认不出来。
    local fontKey  = (type(spec) == "table" and spec.fontKey) or "pixel"
    local stackKey = (type(spec) == "table" and spec.fontKey) or "pixel"

    -- **按图标宽度自适应字号**：用参考串估算，不依赖真实文本 —— 受限状态下 GetStringWidth 对真实
    -- 文本返回机密值，那条路在副本里是断的。估算放在**样式阶段**做，不靠轮询。
    local iconWNum = Secrets.Number(iconW) or TARGET_AURA_ICON_W
    local fitSize = ReferenceSize(fontKey, textSize, iconWNum * 0.72)
    if type(fitSize) == "number" and fitSize > 0 then textSize = fitSize end
    local inset = math.max(2, math.round(textSize * 0.55))
    local okRegions, regions = pcall(function() return { cd:GetRegions() } end)
    if okRegions then
        for i = 1, #regions do
            local region = regions[i]
            if type(region) == "table" and type(region.GetObjectType) == "function"
                and region:GetObjectType() == "FontString" then
                Widget:SetFont(region, textSize, fontKey, Media.outlineFlags, true)
                pcall(region.ClearAllPoints, region)
                pcall(region.SetPoint, region, "BOTTOM", button, "BOTTOM", 0, inset)
                pcall(region.SetJustifyH, region, "CENTER")
            end
        end
    end

    local okDur, duration = pcall(cd.CreateFontString, cd, nil, "OVERLAY")
    if not okDur or not duration then return nil end
    -- 时长数字：默认 PingFangPixel + 硬描边（4-8px 下像素字体才认得出）；spec.fontKey 可覆盖。
    Widget:SetFont(duration, textSize, fontKey, Media.outlineFlags, true)
    duration:SetPoint("BOTTOM", button, "BOTTOM", 0, inset)
    duration:SetJustifyH("CENTER")

    local okStack, stack = pcall(cd.CreateFontString, cd, nil, "OVERLAY")
    if not okStack or not stack then return nil end -- 与原函数同语义：任一文本串建不出就整批罢手
    Widget:SetFont(stack, textSize, stackKey, nil, true)
    stack:SetPoint("TOPRIGHT", button, "TOPRIGHT", -1, -1)
    stack:SetJustifyH("RIGHT")
    -- 第三个返回值是算出来的字号：调用方（自适应那套）要用它当"理想字号"回缩，不要自己再猜。
    return duration, stack, textSize
end

--- 把一个光环字体串缩进图标宽度以内（**每个 icon 各算各的**）。引擎写文本时没有回调，调用方用
--- 1 秒轮询驱动；只在"需要变"时才 SetFont。
--- **为什么不能只靠实测宽度**：受限状态（副本/战斗）下 GetStringWidth 返回**机密值**，
--- Secrets.Number 拿到 nil（"量不到"），而 buff 时间恰恰在副本里最容易被撑出格子。
--- 所以用**参考串**估字号：拿同字体、同字号的 "000" 量一次宽度（我们自己的串，永不是机密），
--- 按图标宽度等比折算出"能放下 3 个字符"的字号；量得到真实宽度时再在此基础上继续收。
--- @param maxWidth 图标宽度；@param basePx 理想字号
local REF_TEXT = "000"
local refSizes = {}          -- [fontKey .. basePx .. limit] = 估算字号（避免每秒重量）

function ReferenceSize(fontKey, basePx, limit)
    if type(basePx) ~= "number" or basePx <= 0 then return 12 end
    local floorPx = 6
    local key = tostring(fontKey) .. "|" .. tostring(basePx) .. "|" .. tostring(limit)
    local cached = refSizes[key]
    if cached then return cached end

    local scratch = UIParent:CreateFontString(nil, "OVERLAY")
    local size = basePx
    if scratch then
        scratch:Hide()
        -- **先上字体再 SetText**：新建的 FontString 没有字体，先 SetText 会抛 "Font not set"，
        -- 把整趟遍历打断在第一个字体串之前。
        local okFont = pcall(Widget.SetFont, Widget, scratch, basePx, fontKey, nil, true)
        scratch:SetText(REF_TEXT)
        if okFont then
            local ok, w = pcall(scratch.GetStringWidth, scratch)
            local refW = ok and Secrets.Number(w) or nil
            if refW and refW > limit and refW > 0 then
                size = math.floor(basePx * limit / refW)
                if size < floorPx then size = floorPx end
                if size > basePx then size = basePx end
            end
        end
    end
    refSizes[key] = size
    return size
end

local function FitAuraText(fs, maxWidth, fontKey, basePx, outline)
    if not fs or type(maxWidth) ~= "number" or maxWidth <= 0 then return end

    -- 上限取图标宽度的 72%（同项目"名字最多占框宽 70%"口径）：用满整个宽度视觉上就贴边了，长串必溢出。
    local limit = maxWidth * 0.72
    local size = ReferenceSize(fontKey, basePx, limit)

    -- 量得到真实宽度就在估算基础上继续收（机密状态下这里拿不到值，保持估算结果）
    local floorPx = 6
    local ok, width = pcall(fs.GetStringWidth, fs)
    local w = ok and Secrets.Number(width) or nil
    if w then
        local guard = 0
        while w > limit and size > floorPx and guard < 32 do
            size = size - 1
            guard = guard + 1
            Widget:SetFont(fs, size, fontKey, outline, true)
            local ok2, w2 = pcall(fs.GetStringWidth, fs)
            local plain = ok2 and Secrets.Number(w2) or nil
            if not plain then break end
            w = plain
        end
    end

    -- **第一次必须无条件上字体**：只比较字号时，算出来的字号恰好等于基准 → 判成"没变" → 连 SetFont
    -- 都不调，字体一直是 ARKai_T@17。所以尺寸和字体键**任一变化**就重设，首次（nil）必定重设。
    local lastSize = Marked(fs, "fitPx")
    local lastKey  = Marked(fs, "fitKey")
    if lastSize ~= size or lastKey ~= fontKey then
        Widget:SetFont(fs, size, fontKey, outline, true)
        Mark(fs, "fitPx", size)
        Mark(fs, "fitKey", fontKey)
    end
end

-- 时长注册：带颜色曲线（textColor.curve + RemainingDuration，引擎按剩余时长求值，机密值也有效）；
-- 不接受这套选项时退回最简形式，再不行才用冷却自带数字。返回 registered —— 生效后调用方关掉自带数字。
local function RegisterAuraDuration(button, cd, duration)
    local prop = _G.Enum and Enum.DurationTextBindingProperty
    prop = prop and prop.RemainingDuration
    -- 已有曲线可在机密期继续用；nil 时只能在非安全上下文创建，不能从引擎 initializeFrame 里建。
    local curve = durationColorCurve
    if curve == nil and not InCombat() then curve = GetDurationColorCurve() end
    if curve and prop ~= nil then
        if pcall(button.SetDurationText, button, duration,
            { textColor = { curve = curve, property = prop } }) then
            return true
        end
    end
    if not pcall(button.SetDurationText, button, duration, {}) then
        return false
    end
    -- 退一步：文本已注册、只是没接受颜色选项，就单独给绑定设曲线（各客户端对 options 校验不一致）。
    if curve and prop ~= nil and type(button.GetDurationTextBinding) == "function" then
        local okBinding, binding = pcall(button.GetDurationTextBinding, button)
        local bindingType = type(binding)
        if okBinding and (bindingType == "table" or bindingType == "userdata")
            and type(binding.SetTextColorCurve) == "function" then
            pcall(binding.SetTextColorCurve, binding, curve, prop)
        end
    end
    return true
end

--- 把按钮子树里**所有**冷却帧上的字体串按图标宽度上字体（含引擎自带那些）。引擎给自己光环按钮配的是
--- **它自己的**冷却帧，我们 CreateFrame 的那个往往不是屏幕上显示的那个（实机：字体仍是 ARKai_T@17）。
--- GetRegions()/GetChildren() 返回**变长返回值**（不是表），收表统一走 Widget 的捕获函数。
local function StyleAuraCooldownTexts(button, fontKey, basePx, outline, depth)
    if not button or type(button.GetChildren) ~= "function" then return end
    depth = depth or 0

    local okW, w = pcall(button.GetWidth, button)
    local width = okW and Secrets.Number(w) or nil
    -- 引擎光环按钮在受限状态下 GetWidth 返回**机密值**：读不到就用规格宽度，不能整段放弃。
    if not width or width <= 0 then width = TARGET_AURA_ICON_W end

    -- GetChildren 返回**多返回值**不是表，必须包成表（包表省不掉，能省的是每节点新建的闭包）。
    local okKids, kids = pcall(ChildrenOf, button)
    if not okKids or type(kids) ~= "table" then return end
    for i = 1, #kids do
        local child = kids[i]
        local okK, kind = pcall(child.GetObjectType, child)
        if okK and kind == "Cooldown" then
            local okR, regs = pcall(RegionsOf, child)
            if okR and type(regs) == "table" then
                for j = 1, #regs do
                    local rg = regs[j]
                    local okT, t = pcall(rg.GetObjectType, rg)
                    if okT and t == "FontString" then
                        FitAuraText(rg, width, fontKey, basePx, outline)
                    end
                end
            end
        elseif okK and depth < 3 then
            pcall(StyleAuraCooldownTexts, child, fontKey, basePx, outline, depth + 1)
        end
    end
end

--- 需要补扫字号/字体的光环按钮。弱键：按钮被引擎回收就自动掉出去。
local fitTargets = setmetatable({}, { __mode = "k" })
local fitTicker

--- 每个光环组一份账，owner = 容器 group key（BuffFrame 经 ns.AuraButtonStyle 进来的记在 "external"）。
--- 容器**藏了不能删条目**：initializeFrame 一个按钮只进来一次，摘掉等于"再勾回时长字体永远回不来"，
--- 所以只标成不干活；**容器被扔掉才删**。key 只有"目标框两组 + external"，不会长。
local fitGroups = {}
local TARGET_GROUPS = { "monetTargetDebuffs", "monetTargetBuffs" }

local RunAuraFit, SyncAuraFitTicker    -- 互引：ticker 的回调是 RunAuraFit，它自己又要摘 ticker

local function FitGroup(owner)
    local key = owner or "external"
    local g = fitGroups[key]
    if not g then
        g = { mounted = true, buttons = setmetatable({}, { __mode = "k" }) }
        fitGroups[key] = g
    end
    return g
end

--- 还有没有活可干：装着按钮且 mounted（显示中）的组至少一个。
local function HasAuraFitWork()
    for _, g in pairs(fitGroups) do
        if g.mounted and next(g.buttons) ~= nil then return true end
    end
    return false
end

RunAuraFit = function()
    for _, g in pairs(fitGroups) do
        if g.mounted then
            for btn in pairs(g.buttons) do
                local want = fitTargets[btn]
                -- **不能拿 Widget:Readable 当门**：这些引擎按钮只是读不到**可见性**（IsVisible 会抛），
                -- 但遍历子件/给 FontString SetFont 都成功；拿它当门等于把补扫关掉。这里用自己的
                -- pcall 遍历，不碰可见性，也就不会每拍告警一次。
                if want then
                    pcall(StyleAuraCooldownTexts, btn, want.fontKey, want.basePx, Media.outlineFlags)
                end
            end
        end
    end
    -- 计数归零就摘订阅（同 Nameplates SyncGuard / Tooltip SyncJobs 口径）。这是弱键条目被 GC 后
    -- **唯一**的回收点：ticker 建了就永不取消会让它一秒醒一次，跑到重载为止。
    SyncAuraFitTicker()
end

--- 一个中央 ticker 代替"每个按钮一条 PollWatch"；建/摘只看这一处，重复建容器不会攒出多条。
SyncAuraFitTicker = function()
    if HasAuraFitWork() then
        if fitTicker then return end
        if type(C_Timer) ~= "table" or type(C_Timer.NewTicker) ~= "function" then return end
        fitTicker = C_Timer.NewTicker(1, RunAuraFit)
        return
    end
    if fitTicker then
        -- 先置 nil 再 Cancel：回调里自摘时不能依赖 Cancel 成功，摘不成也只是多留一个空转 ticker。
        local stale = fitTicker
        fitTicker = nil
        pcall(stale.Cancel, stale)
    end
end

--- 某一组在场/退场（退场留账，见 fitGroups 注释）。
local function SetFitGroupMounted(owner, on)
    local g = FitGroup(owner)
    g.mounted = on and true or false
    SyncAuraFitTicker()
end

--- 容器被扔掉：这一组的按钮跟着没了，条目一起删（下次建容器是全新的一批按钮）。
local function ReleaseFitGroup(owner)
    local g = fitGroups[owner]
    if g then
        for btn in pairs(g.buttons) do fitTargets[btn] = nil end
        g.buttons = setmetatable({}, { __mode = "k" })
    end
    SetFitGroupMounted(owner, false)
end

--- owner 省略 = 目标框那两组（UnitFrames 整体禁用时走这条）。
local function SetAuraFitMounted(on, owner)
    if owner then
        SetFitGroupMounted(owner, on)
        return
    end
    for _, key in ipairs(TARGET_GROUPS) do SetFitGroupMounted(key, on) end
end

local function SetAuraContainerEnabled(container, enabled)
    if type(container) ~= "table" or type(container.SetEnabled) ~= "function" then return true end
    return pcall(container.SetEnabled, container, enabled and true or false)
end

--- 失败容器不发布引用，但必须真正停用并摘掉这一组可能已登记的按钮账。
local function DiscardAuraContainer(container, key)
    if type(container) ~= "table" then return end
    SetAuraContainerEnabled(container, false)
    pcall(container.Hide, container)
    pcall(container.ClearAllPoints, container)
    pcall(container.SetParent, container, nil)
    ReleaseFitGroup(key)
end

-- initializeFrame：一个引擎按钮只进来一次，碰按钮的事必须在这里做完。
-- spec（可选）：{ width, height, crop } —— BuffFrame 的战斗兜底复用这套样式（方形图标、不裁边）；
-- owner（可选）：补扫账本的分组键，省略 = "external"。
-- **必需件优先**：引擎把机密光环数据写进 SetIcon / SetDurationCooldown / SetApplicationCount 交来的
-- 三个对象。以前任一文本串/边框建不出来就整段 return，等于**连 SetIcon 一起放弃**（屏幕上就是
-- "按钮在、能悬停、没有图标"）。现在先建图标→冷却→层数并**立刻注册**，装饰件（边框/时长/染色）
-- 全排在注册之后、各自 pcall：装饰失败最多"不好看"，不会让图标消失。机密期不建颜色曲线。
local function StyleAuraButton(button, kind, spec, owner)
    if type(button) ~= "table" then return end

    local specW = (type(spec) == "table" and spec.width) or TARGET_AURA_ICON_W
    local specH = (type(spec) == "table" and spec.height) or TARGET_AURA_ICON_H
    pcall(button.SetSize, button, specW, specH)
    -- 引擎按钮默认**可点**：压在条上会吃掉换目标的点击。只有这个窗口能可靠关掉。
    pcall(button.SetMouseClickEnabled, button, false)

    -- 必需件 1/3：图标。
    local icon = EnsureAuraIcon(button, spec)
    if icon then pcall(button.SetIcon, button, icon) end

    -- 必需件 2/3：冷却（覆盖在图标上；时长数字也建在它上面）。
    local cd
    if icon then
        cd = EnsureAuraCooldown(button, icon)
        if cd then pcall(button.SetDurationCooldown, button, cd) end
    end

    -- 必需件 3/3：层数 + 我们自己的时长文本（建不出来不影响前两件）。
    local duration, stack, textSize
    if cd then
        local okTexts, d, s, px = pcall(EnsureAuraTexts, button, cd, spec)
        if okTexts then duration, stack, textSize = d, s, px end
    end
    if stack then pcall(button.SetApplicationCount, button, stack, {}) end

    -- 装饰 1/3：边框（我们自己的子件，写不进引擎数据，失败只丢边框）。
    local okLevel, buttonLevel = pcall(button.GetFrameLevel, button)
    if not (okLevel and type(buttonLevel) == "number") then buttonLevel = 1 end
    local pad = Media:Mult()
    if type(pad) ~= "number" or pad <= 0 then pad = 1 end
    pcall(EnsureAuraBorder, button, kind, spec, pad, buttonLevel)

    -- 装饰 2/3：时长文本绑定。机密期跳过颜色曲线（会被拒），退回冷却自带数字。
    if duration and cd then
        local registered = false
        if not Secrets.AurasSecret() then
            local okReg, res = pcall(RegisterAuraDuration, button, cd, duration)
            registered = okReg and res == true
        end
        if registered then
            pcall(cd.SetHideCountdownNumbers, cd, true)
        else
            pcall(duration.Hide, duration)
        end
    end

    -- 装饰 3/3：主题染色（同样只碰我们自己的子件）。
    pcall(TintAuraButton, button)

    -- 装饰 4/4：时长/层数文字按图标宽度上字体 + 自适应字号。引擎写文本时没有回调，只能 1 秒轮询。
    -- **不要用 `(duration or stack)` 门控**：EnsureAuraTexts 建不出字体串时，屏幕上是**引擎自带的**
    -- FontString，门一关就永远没人管。**也不能给每个按钮挂 PollWatch**：这些按钮只是读不到**可见性**
    -- （IsVisible 会抛），每拍问一次就告警一次。改成登记进这张表由 ticker 统一扫，扫描不碰可见性。
    local fitBase = textSize
    if type(fitBase) ~= "number" then fitBase = 8 end
    local fitFontKey = (type(spec) == "table" and spec.fontKey) or "pixel"
    local group = FitGroup(owner)
    group.buttons[button] = true
    fitTargets[button] = { fontKey = fitFontKey, basePx = fitBase }
    SyncAuraFitTicker()
    pcall(StyleAuraCooldownTexts, button, fitFontKey, fitBase, Media.outlineFlags)
end

--- 导出给 BuffFrame：战斗里插件读不到光环，玩家 buff 行改由引擎 AuraContainer 显示，样式必须与目标框一致。
ns.AuraButtonStyle = StyleAuraButton
--- 补扫账的开/关（owner 省略 = 目标框那两组）。BuffFrame 那一组记在 "external"，必须在**自己的
--- 生命周期边界**上成对调用（SetEnabled 两分支、建容器失败销账、容器成型挂回）。**不要接在
--- HideContainer**：那里只收它自己脱战绘制的行，会把补扫正好在按钮要显示时关掉。
ns.AuraFitMounted = SetAuraFitMounted
--- 曲线必须由**非 securecall** 的调用方先建好：引擎 initializeFrame 是 securecall 进去的，里面首次建曲线会被拒。
ns.PrepareAuraStyle = GetDurationColorCurve

--- 流式布局：贴左下、向右上长、每行自动算图标数并两端对齐（justified）。
local function ApplyContainerLayout(container, frame)
    local iconsPerRow, actualSpacing, rowWidth = ComputeAuraLayout(frame:GetWidth())

    FlowCall(container, "SetFlowLayoutAnchorPoint", "SetAuraLayoutAnchorPoint", "BOTTOMLEFT")
    -- 生长方向必须传 AnchorUtil.FlowDirection 的**枚举值**（Right=1 / Up=1）。传字符串 "RIGHT"/"UP"
    -- 会被 wrapper 里的 assert 拒掉，pcall 吞掉后方向仍是默认的向下；先试数字版，老客户端退字符串版。
    local flow = _G.AnchorUtil and _G.AnchorUtil.FlowDirection
    local growthSet = false
    if type(flow) == "table" and flow.Right ~= nil and flow.Up ~= nil then
        growthSet = FlowCall(container, "SetFlowLayoutGrowthDirection", "SetAuraLayoutGrowthDirection",
            flow.Right, flow.Up)
    end
    if not growthSet then
        FlowCall(container, "SetFlowLayoutGrowthDirection", "SetAuraLayoutGrowthDirection", "RIGHT", "UP")
    end

    local axes = _G.AnchorUtil and _G.AnchorUtil.FlowLayoutAxis
    if axes and type(container.SetFlowLayoutAxis) == "function" then
        pcall(container.SetFlowLayoutAxis, container, axes.Horizontal)
    end

    FlowCall(container, "SetFlowLayoutElementSpacing", "SetAuraLayoutElementSpacing", actualSpacing)
    FlowCall(container, "SetFlowLayoutLineSpacing", "SetAuraLayoutLineSpacing", actualSpacing)

    -- 最大行宽**不能**正好给 rowWidth：引擎判换行时会把一个 elementSpacing 也算进下一格位置
    -- （6 格需 6*24 + 6*2.8 = 160.8，而非 158），恰好排满的一行会在第 6 个之前换行；多给一个间距的余量。
    local lineSize = rowWidth + actualSpacing
    FlowCall(container, "SetFlowLayoutMaximumLineSize", "SetAuraLayoutRowWidth", lineSize)

    Mark(container, "auraLayout", {
        iconsPerRow = iconsPerRow,
        spacing = actualSpacing,
        rowWidth = rowWidth,
    })
    return iconsPerRow, actualSpacing, rowWidth
end

--- 建一个只装一组光环的容器。成功返回 container，失败返回 nil + 原因。
local function CreateAuraContainer(parent, key, filterString, kind)
    if not EnsureAuraContainerAddOn() then
        return nil, "Blizzard_AuraContainer 未加载"
    end

    local ok, container = pcall(CreateFrame, "AuraContainer", nil, parent, "CustomAuraContainerTemplate")
    if not ok or type(container) ~= "table" then
        return nil, "CreateFrame(AuraContainer) 失败（模板可能不存在）"
    end

    -- 约束 2：先给一个可渲染的矩形，否则引擎那轮 OnUpdate 永远不会跑第一次布局。
    if not pcall(container.SetSize, container, 1, 1) then
        DiscardAuraContainer(container, key)
        return nil, "SetSize 失败"
    end

    local okLayout, iconsPerRow, actualSpacing, rowWidth = pcall(ApplyContainerLayout, container, parent)
    if not okLayout then
        DiscardAuraContainer(container, key)
        return nil, "布局失败: " .. tostring(iconsPerRow)
    end

    local opts = {
        maxFrameCount = iconsPerRow * TARGET_AURA_ROWS,
        candidateFilters = {},              -- 空表 = 不设白名单，引擎自己决定显示什么
        layout = {
            elementSpacing = actualSpacing,
            lineSpacing    = actualSpacing,
            elementWidth   = TARGET_AURA_ICON_W,
            elementHeight  = TARGET_AURA_ICON_H,
            layoutIndex    = 1,
        },
        -- 闭包把"这是 debuff 组"带进 init（debuff 走引擎的解魔法类型色边框）。整个回调套 pcall：
        -- 这里是 securecall 进来的引擎生产链，我们的异常会把整个批次（连同其它 9 个按钮）带走。
        initializeFrame = function(button)
            pcall(StyleAuraButton, button, kind, nil, key)
        end,
    }
    -- 这两个是枚举**表**（AuraContainerSortMethod.Default / SortDirection.Normal），直接传表会被引擎拒
    -- （"sortMethod must be a valid AuraContainerSortMethod"）。取标量再传，取不到就不传。
    local sortMethod = _G.AuraContainerSortMethod
    if type(sortMethod) == "table" then sortMethod = sortMethod.Default end
    if type(sortMethod) == "number" then opts.sortMethod = sortMethod end

    local sortDirection = _G.AuraContainerSortDirection
    if type(sortDirection) == "table" then sortDirection = sortDirection.Normal end
    if type(sortDirection) == "number" then opts.sortDirection = sortDirection end

    local okAdd, err = pcall(container.AddAuraGroup, container, key, filterString, opts)
    if not okAdd then
        DiscardAuraContainer(container, key)
        return nil, "AddAuraGroup 失败: " .. tostring(err)
    end

    pcall(container.SetUnit, container, "target")
    if not SetAuraContainerEnabled(container, true) then
        DiscardAuraContainer(container, key)
        return nil, "SetEnabled(true) 失败"
    end
    pcall(container.UpdateAllAuras, container)
    return container
end

local targetAuraDebuffs, targetAuraBuffs
local EnsureTargetAuras
local RebuildTargetAuras   -- 前置声明：换主题的排队重试在下面实现

--- 只补建缺失的一组；绝不能借重试之名重建已经成功发布的另一组。
local function RetryTargetAuras()
    EnsureTargetAuras(frames.target)
end

--- 建/显示目标光环容器：buff 贴着血条、debuff 叠在 buff 之上，两组都是满一行往上换行。
EnsureTargetAuras = function(frame)
    if not frame then return end

    if not Shared("showTargetAuras") then
        if targetAuraDebuffs then
            SetAuraContainerEnabled(targetAuraDebuffs, false)
            pcall(targetAuraDebuffs.Hide, targetAuraDebuffs)
        end
        if targetAuraBuffs then
            SetAuraContainerEnabled(targetAuraBuffs, false)
            pcall(targetAuraBuffs.Hide, targetAuraBuffs)
        end
        -- 容器藏了 = 这一组没有活可干（账留着，勾回来立刻还能扫）；两组都藏了就摘 ticker。
        SetAuraFitMounted(false)
        return
    end

    local missing = not targetAuraDebuffs or not targetAuraBuffs
    -- 战斗中建容器会被拦：拿到的容器**永远是空的**（实测 0 个按钮、换目标不刷新），之后没人重建；
    -- 所以战斗里不建，排队到脱战补做（ns:AfterCombat）。
    if missing and InCombat() then
        ns:AfterCombat("unitframes-auras", RetryTargetAuras)
        return
    end

    -- 染色曲线必须在这里（不安全上下文）先建好；机密窗口不创建曲线。
    if missing then GetDurationColorCurve() end

    -- 两组分别记录、分别重试：任一组失败都不能阻断另一组，也不能摧毁已成功的一组。
    if not targetAuraDebuffs then
        local debuffs, why = CreateAuraContainer(frame, "monetTargetDebuffs", ns.Auras:Filter("HARMFUL"), "debuff")
        if not debuffs then
            if not M.__auraWarned then
                M.__auraWarned = true -- TAINT-OK: M 是本模块自建 table
                ns:Print("目标光环（原生 AuraContainer）不可用：" .. tostring(why))
            end
        else
            targetAuraDebuffs = debuffs
        end
    end
    if not targetAuraBuffs then
        local buffs, why = CreateAuraContainer(frame, "monetTargetBuffs", ns.Auras:Filter("HELPFUL"), "buff")
        if not buffs then
            if not M.__auraWarned then
                M.__auraWarned = true -- TAINT-OK: M 是本模块自建 table
                ns:Print("目标光环（原生 AuraContainer）不可用：" .. tostring(why))
            end
        else
            targetAuraBuffs = buffs
        end

    end

    if not targetAuraDebuffs and not targetAuraBuffs then return end

    -- 选项关掉时容器会真正停用；重新打开只恢复仍存活的引用，不重建。
    local debuffsReady, buffsReady = false, false
    if targetAuraDebuffs then
        debuffsReady = SetAuraContainerEnabled(targetAuraDebuffs, true)
        if not debuffsReady then pcall(targetAuraDebuffs.Hide, targetAuraDebuffs) end
    end
    if targetAuraBuffs then
        buffsReady = SetAuraContainerEnabled(targetAuraBuffs, true)
        if not buffsReady then pcall(targetAuraBuffs.Hide, targetAuraBuffs) end
    end

    -- 排法（都是 BOTTOMLEFT 锚点 + 向上生长）：buff 贴血条、满一行往上；debuff 再叠在 buff 上面。
    -- 只有 debuff 成功时按兜底位置贴血条，buff 后续独立重试成功再自动抬到 buff 上。
    local gap = Shared("targetAuraGap") or 22
    if buffsReady then
        targetAuraBuffs:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, gap)
    end
    if debuffsReady then
        if buffsReady then
            targetAuraDebuffs:SetPoint("BOTTOMLEFT", targetAuraBuffs, "TOPLEFT", 0, TARGET_AURA_SPACING)
        else
            targetAuraDebuffs:SetPoint("BOTTOMLEFT", frame, "TOPLEFT", 0, gap)
        end
    end

    -- 容器在场：这一组的账重新算活（ticker 关掉过的话在这里重新挂上）。
    SetAuraFitMounted(true)
    if debuffsReady then targetAuraDebuffs:Show() end
    if buffsReady then targetAuraBuffs:Show() end

    -- 换目标后上一个目标的光环还留在屏幕上：引擎只在光环**变化**时刷新按钮，换目标本身不算变化。
    -- 客户端留了口子（AuraContainerSharedMixin:UpdateAllAuras 注释提到 external events），这里是那个事件。
    if debuffsReady then pcall(targetAuraDebuffs.UpdateAllAuras, targetAuraDebuffs) end
    if buffsReady then pcall(targetAuraBuffs.UpdateAllAuras, targetAuraBuffs) end
end

--- 主题变化时**重建**容器：引擎光环按钮在 initializeFrame 返回后不可再写（连我们自建的子帧都被
--- DenyTaintedAccessWhenAurasAreSecret 拒掉，SetBackdropBorderColor/SetAlpha/Hide 全报 forbidden）。
--- 边框颜色只能在创建窗口里定稿；战斗中建容器会被拦，排队到 ns:AfterCombat 重试。
function RebuildTargetAuras()
    if InCombat() then
        ns:AfterCombat("unitframes-auras", RebuildTargetAuras)
        return
    end
    -- 旧容器连着按钮一起扔掉：补扫账本条目跟着删（新容器会带全新按钮各走一次 initializeFrame）。
    for _, key in ipairs(TARGET_GROUPS) do ReleaseFitGroup(key) end
    for _, container in ipairs({ targetAuraDebuffs, targetAuraBuffs }) do
        if container then
            SetAuraContainerEnabled(container, false)
            pcall(container.ClearAllPoints, container)
            pcall(container.Hide, container)
            pcall(container.SetParent, container, nil)
        end
    end
    targetAuraDebuffs, targetAuraBuffs = nil, nil
    EnsureTargetAuras(frames.target)
end

-- ================================ A 方案（已停用，保留以便回滚） ================================
--[==[
-- ⚠ 勿照抄：这一段是**已废弃的 A 方案**，含本仓明令禁止的写法 —— 往暴雪框写字段
-- （frame.blizzardAuras = lists）、hooksecurefunc 它的光环子件（之后暴雪代码全记在 MonetUI 名下
-- → 连环 ADDON_ACTION_BLOCKED）。结论见 docs/HANDOFF.md「借用模式必须连事件一起收掉」。
-- Borrow Blizzard's target aura list: TargetFrame keeps drawing its own, so its aura children are
-- reparented above our bar (the ForeverUI trick).  Position only.

-- Candidate aura children on Blizzard's TargetFrame; whichever are found stack above the frame.
local TARGET_AURA_CHILDREN = { "DebuffFrame", "AurasFrame", "BuffFrame" }

local function AuraChild(blizzard, name)
    if not blizzard then return nil end
    local child = rawget(blizzard, name)
    if not child then
        local ok, value = pcall(function() return blizzard[name] end)
        if ok then child = value end
    end
    if type(child) == "table" and type(child.SetParent) == "function" then
        return child
    end
    return nil
end

--- Anchor one borrowed list `gap` px above `below` (BOTTOMLEFT, growing up).
local function AnchorAuraList(list, below, gap)
    pcall(list.ClearAllPoints, list)
    pcall(list.SetPoint, list, "BOTTOMLEFT", below, "TOPLEFT", 0, gap)
end

-- Defined below; forward-declared for the option-off path.
local RestoreTargetAuras

--- (Re)stack the borrowed lists above the frame; also pulls them back after Blizzard re-anchors them.
local function StackTargetAuras(frame)
    local lists = frame.blizzardAuras
    if not lists then return end

    local gap = Shared("targetAuraGap") or 22
    for i, list in ipairs(lists) do
        -- Blizzard may have reparented it back to itself; claim it again.
        if list:GetParent() ~= frame then
            pcall(list.SetParent, list, frame)
        end
        pcall(list.SetAlpha, list, 1)
        local below = (i == 1) and frame or lists[i - 1]
        AnchorAuraList(list, below, i == 1 and gap or 2)
    end
end

--- Lift Blizzard's aura children onto our target frame; runs on every target change.
local function BorrowTargetAuras(frame)
    if not Shared("showTargetAuras") then
        RestoreTargetAuras(frame)
        return
    end

    local blizzard = _G.TargetFrame
    if not blizzard then return end

    local lists = {}
    for _, name in ipairs(TARGET_AURA_CHILDREN) do
        local child = AuraChild(blizzard, name)
        if child then lists[#lists + 1] = child end
    end

    if #lists == 0 then
        if not Marked(frame, "auraWarned") then
            Mark(frame, "auraWarned", true)
            print("|cffce3e2fMonetUI|r: 未在 TargetFrame 上找到光环子帧，目标框光环已跳过（帧名待实机核对）")
        end
        return
    end

    Mark(frame, "auraWarned", nil)
    frame.blizzardAuras = lists
    StackTargetAuras(frame)
end

--- Hand the list back to Blizzard (module off, or the option turned off).
function RestoreTargetAuras(frame)
    local lists = frame.blizzardAuras
    if not lists then return end

    local blizzard = _G.TargetFrame
    for _, list in ipairs(lists) do
        if blizzard and type(list.SetParent) == "function" then
            pcall(list.SetParent, list, blizzard)
        end
    end
    -- Let the game re-anchor its own list now that it owns it again.
    if blizzard and type(_G.TargetFrame_Update) == "function" then
        pcall(_G.TargetFrame_Update, blizzard)
    end

    frame.blizzardAuras = nil
end

-- Blizzard re-anchors the list on every target / aura update; the hook re-stacks it (same guard as Nameplates).
local function HookAuraRelayout()
    if M.__auraHooked then return end
    M.__auraHooked = true -- TAINT-OK: M 是本模块自建 table（幂等门控）

    local function restack()
        local frame = frames.target
        if frame and frame.blizzardAuras then StackTargetAuras(frame) end
    end

    for _, name in ipairs({ "TargetFrame_Update", "TargetFrame_UpdateAuras", "TargetFrame_SetUnit" }) do
        if type(_G[name]) == "function" and type(hooksecurefunc) == "function" then
            pcall(hooksecurefunc, name, restack)
        end
    end
end
]==]

-- P5：供主文件调用的接口面。SetFitMounted(on[, owner])：模块禁用时传 (false)；BuffFrame 那一组
-- （owner 省略时记在 "external"）由它自己按开关成对挂/销。
M.auras = {
    EnsureTargetAuras = EnsureTargetAuras,
    RebuildTargetAuras = RebuildTargetAuras,
    StyleAuraButton = StyleAuraButton,
    SetFitMounted = SetAuraFitMounted,
}
