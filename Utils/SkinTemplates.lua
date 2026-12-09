-- Utils/SkinTemplates.lua
-- 模板层：**先认出"这是什么控件"，再交给对应的皮肤件** —— 补深扫漏掉的类型（金币框 / 输入框 / ColoredProgressBar 底座）。
-- 识别一律**按结构特征**（对象类型 + 模板自己留下的字段），**不按帧名列表**：本客户端大量控件是匿名 + 按需创建的，名单永远追不上。
-- 纪律（违反任一条 = ADDON_ACTION_BLOCKED / 机密值算术抛错）：不往暴雪框体·贴图·字体串写字段（簿记走 `ns:Mark` 旁表）；不写脚本槽 / 方法槽；不 SetParent / SetShown / Hide；forbidden 对象上连 `GetObjectType` 都会抛，每次读都 pcall。

local ADDON_NAME, ns = ...

local Skin   = ns.Skin

local Mark   = function(o, k, v) return ns:Mark(o, k, v) end
local Marked = function(o, k) return ns:Marked(o, k) end
-- 模块私有的幂等守卫键走 per-module 弱旁表（ns:NewFrameData）。它在 Core.lua 定义、本文件随 Utils.xml 先加载，
-- 所以**首次调用时**才取句柄（同 Mark/Marked 把 ns:Mark 查找推迟到调用期一个道理）。
local _FD, _GetFD
local function GetFFD(frame)
    if not _GetFD then _FD, _GetFD = ns:NewFrameData() end
    return _GetFD(frame)
end

-- ---------------------------------------------------------------------------
-- 识别
-- ---------------------------------------------------------------------------

--- 带图标的按钮（奖励格 / 装备格）不能被 Button 皮肤淡掉原美术。
function Skin:LooksLikeItemButton(button)
    if not button then return false end
    return button.icon or button.Icon or button.iconTexture or button.IconTexture
        or button.itemButton or button.ItemButton
end

--- 这个对象是什么控件？
--- @return "money"|"coloredbar"|"scroll"|"slider"|"editbox"|"checkbox"|"radio"|"button"|"scrollbox"|"nineslice"|"selectable"|"templatelist"|"moneyinput"|"propertybutton"|nil（nil = 不认识或读不出来，如 forbidden 对象）
function Skin:Recognize(obj)
    if not obj then return nil end
    
    -- 第一层：查模板数据库（TemplateRecognizer.lua 的 Skin:RecognizeEnhanced，覆盖 387 个模板，含 Aurora 的 26 个 SharedXML 皮肤目标）
    if self.RecognizeEnhanced then
        local enhancedKind = self:RecognizeEnhanced(obj)
        if enhancedKind then return enhancedKind end
    end
    
    local okKind, kind = pcall(obj.GetObjectType, obj)
    if not okKind or type(kind) ~= "string" then return nil end

    if kind == "Frame" then
        -- MoneyFrameTemplate 会写 `moneyType`（实机 1.60：38 个框带这个字段）。
        local okMoney, moneyType = pcall(function() return obj.moneyType end)
        if okMoney and moneyType ~= nil then return "money" end

        -- ColoredProgressBarTemplate：**1.60 上它是 Frame，不是 StatusBar** —— 按 StatusBar 写会直接抛
        -- "SetStatusBarTexture is not a function"。Fill / Mask 由 ColoredProgressBarMixin 驱动，是可靠指纹。
        local okFill, fill = pcall(function() return obj.Fill end)
        local okMask, mask = pcall(function() return obj.Mask end)
        if okFill and okMask and fill ~= nil and mask ~= nil then return "coloredbar" end
        return nil
    end

    if kind == "ScrollFrame" then return "scroll" end
    if kind == "Slider"      then return "slider" end
    if kind == "EditBox"     then return "editbox" end
    if kind == "CheckButton" then return "checkbox" end
    if kind == "RadioButton" then return "radio" end
    if kind == "Button"      then return "button" end
    return nil
end

--- 按识别结果套皮肤。`kind` 省略时自己认；所有分支都返回传入的对象（链式用），不认识返回 nil。
function Skin:SkinControl(obj, kind, opts)
    if not obj then return nil end
    kind = kind or self:Recognize(obj)
    if not kind then return nil end

    if kind == "button" then
        if self:LooksLikeItemButton(obj) then return obj end
        return self:Button(obj, opts)
    elseif kind == "checkbox" then
        return self:CheckButton(obj, opts)
    elseif kind == "radio" then
        return self:RadioButton(obj, opts)
    elseif kind == "scroll" then
        return self:ScrollFrame(obj)
    elseif kind == "slider" then
        return self:Slider(obj)
    elseif kind == "editbox" then
        return self:EditBox(obj)
    elseif kind == "money" then
        return self:Money(obj)
    elseif kind == "coloredbar" then
        return self:ColoredBar(obj)
    -- 以下类型来自模板数据库；暂不处理的（nineslice / templatelist / propertybutton）直接返回对象
    elseif kind == "scrollbox" then
        return self:ScrollFrame(obj)
    elseif kind == "nineslice" then
        return obj
    elseif kind == "selectable" then
        return self:Button(obj, opts)
    elseif kind == "templatelist" then
        return obj
    elseif kind == "moneyinput" then
        return self:EditBox(obj)
    elseif kind == "propertybutton" then
        return obj
    elseif kind == "closebutton" then
        return self:Button(obj, opts)
    end
    return obj
end

-- ---------------------------------------------------------------------------
-- 两类以前完全没铺的控件
-- ---------------------------------------------------------------------------

--- 金币框（`MoneyFrameTemplate`）。结构：Frame 下三枚 Button `<名字>CopperButton / SilverButton / GoldButton`，每枚 = 1 张无名硬币贴图
--- + 1 个 `<按钮名>Text` 的 FontString（`.Text` 字段），**没有 NormalTexture、没有 `.Icon`**。
--- 所以**不能走 Skin:Button**（会把贴图 Strip 掉，硬币图标一起淡没）：只裁硬币图标 + 换字号，**绝不给面额按钮挂子框体** ——
--- 加子贴图 / SetPoint 会把它的几何标脏，随后 `MoneyFrame_Update` 对 `GetTextWidth() + iconWidth` 做算术，机密值环境下直接抛
--- "attempt to perform arithmetic on a secret number value"。裁切只改 texcoord，不动尺寸。
function Skin:Money(frame)
    if not frame or type(frame.GetChildren) ~= "function" then return frame end

    local function denom(button)
        if not button or GetFFD(button).moneyDenom then return end
        local okKind, kind = pcall(button.GetObjectType, button)
        if not okKind or kind ~= "Button" then return end
        local text = button.Text
        if not text then return end       -- 没有数值字体串 = 不是面额按钮
        GetFFD(button).moneyDenom = true
        for _, region in next, { button:GetRegions() } do
            local ok, rkind = pcall(region.GetObjectType, region)
            if ok and rkind == "Texture" then
                self:CropIcon(region, 0.07, 0.93, 0.07, 0.93)
            end
        end
        self:Font(text, 12, "pixel", nil, "neutral")
    end

    local kids = { frame:GetChildren() }
    for i = 1, #kids do
        local child = kids[i]
        denom(child)
        -- 备用币种框（`SmallAlternateCurrencyFrameTemplate`）再嵌一层 Item1..3
        if child and type(child.GetChildren) == "function" then
            for _, grand in next, { child:GetChildren() } do denom(grand) end
        end
    end
    return frame
end

--- 1.60 的 ColoredProgressBarTemplate（名望 / 技能条底座）：Fill / Mask 归 mixin，一个字节都不碰；只淡掉其余 chrome 贴图 + 挂我们的底衬。
function Skin:ColoredBar(frame)
    if not frame or GetFFD(frame).coloredBar then return frame end
    GetFFD(frame).coloredBar = true

    local keepFill, keepMask = frame.Fill, frame.Mask
    local okBar, barTexture = pcall(function()
        return frame.GetStatusBarTexture and frame:GetStatusBarTexture() or nil
    end)
    if not okBar then barTexture = nil end

    for _, region in next, { frame:GetRegions() } do
        local ok, rkind = pcall(region.GetObjectType, region)
        -- 有些继承这个模板的条声明成 <StatusBar>（Camelot 的 SkillsBarTemplate），那时 bar 贴图是普通 region —— 一起保住，否则条就空了。
        if ok and rkind == "Texture" and region ~= keepFill and region ~= keepMask
           and region ~= barTexture then
            self:Fade(region)
        end
    end

    self:Panel(frame, { bgAlpha = 0.9 })
    return frame
end

--- 彩色条的**材质细节**档（声望 / 名望条点名用）。与 `Skin:ColoredBar` 分开是必须的：
--- `ExtrasIn` 会先用无参数版本把 `coloredBar` 标记吃掉，之后从窗口侧带 opts 再进来会在门口早退。
---
--- 两件只做一次的事（都在**我们自己的**贴图 / 背板上，不写暴雪对象字段）：
---   ① `Fill` 换 `monet_barfill_gradient` 灰剖面。暴雪 `SetFillPercent` 写 `SetTexCoord(0,p,1,0)`、
---      `UpdateBarColor` 写顶点色（阵营等级红→绿→蓝是**语义色**，跟 health/resource 一样不跟环境换）——
---      两处都原样保留：剖面贴图横向均匀，u 裁到 p 不会拉伸竖向剖面；纯灰模具乘顶点色才出体积。
---      Mask 是独立 MaskTexture（端帽圆角），`SetTexture` 不碰它。
---   ② 槽底（ColoredBar 挂的 skinBg）加 45° 织纹。条底的 ADD 与大板 / 凹槽同口径（BLEND 在亮图上会塌）。
---
--- 幂等键走模块私有 `GetFFD`；织纹标 `art`，防止后续 `SweepDeep` 把我们的线当暴雪美术压成 α0。
--- @param opts { fillKey = Media.texture 键, weave = number|false }
function Skin:ColoredBarDetail(frame, opts)
    if not frame then return frame end
    opts = opts or {}
    local fd = GetFFD(frame)
    if fd.coloredBarDetail then return frame end

    local fill = frame.Fill
    local key  = opts.fillKey or "monet_barfill_gradient"
    local path = ns.Media and ns.Media:Texture(key)
    local fillDone = false
    if fill and type(fill.SetTexture) == "function" and path then
        fillDone = pcall(fill.SetTexture, fill, path)
    end

    local weaveDone = opts.weave == false
    local bg = ns:Marked(frame, "skinBg")
    if bg and opts.weave ~= false then
        local ok, weave = pcall(ns.Widget.BarWeave, ns.Widget, bg, {
            alpha = type(opts.weave) == "number" and opts.weave or 0.14,
            blend = "ADD",
        })
        if ok and weave then
            Mark(weave, "art", true)
            weaveDone = true
        end
    end
    if fillDone and weaveDone then fd.coloredBarDetail = true end
    return frame
end

-- ---------------------------------------------------------------------------
-- 深扫的补充：把上面这几类也铺进已登记的窗口
-- ---------------------------------------------------------------------------

--- 递归把 `editbox` / `money` / `coloredbar` 认一遍并套皮肤。不并进 SkinButtonsIn：那三个是每 0.2 秒跑一遍的热路径（SweepDeep 的 PollWatch），
--- 多一趟 3 层递归就是给每个可见窗口每拍多一倍遍历；这几类控件都是**静态的**，调用方用 2 秒间隔单独登记即可。
--- 已经铺过的直接跳过（旁表标记）。
function Skin:ExtrasIn(frame, opts, depth)
    if not frame or type(frame.GetChildren) ~= "function" then return end
    if ns.Widget:IsWalkExempt(frame) then return end
    depth = depth or 0

    -- 走 Widget:ChildrenOf（pcall 包住的 GetChildren）：本客户端受限框上连取子件都会抛，
    -- 直接 `{ frame:GetChildren() }` 会把整段 2 秒补扫炸掉。
    local okKids, kids = ns.Widget:ChildrenOf(frame)
    if not okKids or type(kids) ~= "table" then return end
    for i = 1, #kids do
        local child = kids[i]
        -- 豁免 / 别家插件子树整棵不进（与深扫同一套判据）
        if not ns.Widget:IsWalkExempt(child) and not ns.Widget:IsForeignFrame(child) then
            local okKind, kind = pcall(child.GetObjectType, child)
            if okKind then
                if kind == "EditBox" then
                    if not GetFFD(child).extras then
                        GetFFD(child).extras = true
                        pcall(self.EditBox, self, child)
                    end
                elseif kind == "Frame" then
                    local sub = self:Recognize(child)
                    if sub == "money" then
                        pcall(self.Money, self, child)
                    elseif sub == "coloredbar" then
                        pcall(self.ColoredBar, self, child)
                    end
                end
            end
            if depth < 3 then
                pcall(self.ExtrasIn, self, child, opts, depth + 1)
            end
        end
    end
end
