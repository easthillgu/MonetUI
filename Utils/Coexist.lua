-- Utils/Coexist.lua
-- 共存归因注册表：模块声明「我拥有哪个表面 + 怎么判断被别的插件接管 + 接管者是谁」，Coexist:Scan() 扫一遍，/mui report 出「某表面被某 addon 接管」。
-- 硬约束①：只读检测、绝不自动静默 —— 误判静默 = 模块无声失效（比「自愈重挂父」更糟）；需要降级的模块自己调 ContestedBy 决定。
-- 硬约束②：detect(surfaceObj) 不写任何东西、pcall 兜住、返回 (contested?, takerName)；读暴雪来的字符串/数字前按 Secrets 规矩（taker 走 GetName，进 format 前由调用方守卫）。
local ADDON_NAME, ns = ...

local Coexist = {}
ns.Coexist = Coexist

-- key -> { surface = "点路径", detect = function(obj)->contested,taker, note }
local owned = {}

--- 模块登记一个"我拥有的表面"。surface 可省（detect 自己取对象）。
function Coexist:Own(key, spec)
    if type(key) ~= "string" or type(spec) ~= "table" then return end
    owned[key] = spec
end

--- 扫一遍所有登记的表面。返回按 key 排序的 { {key, contested, taker, note}, ... }。
--- 单个检测器抛错不影响其余（pcall 兜住，当"没被接管"）。
function Coexist:Scan()
    local out = {}
    for key, spec in pairs(owned) do
        local contested, taker
        if type(spec.detect) == "function" then
            local obj = spec.surface and ns.ResolveObject and ns.ResolveObject(spec.surface) or nil
            local ok, c, t = pcall(spec.detect, obj)
            if ok then contested = c and true or false; taker = t end
        end
        out[#out + 1] = { key = key, contested = contested, taker = taker, note = spec.note }
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end

--- 我这个表面现在被谁接管了？没被接管返回 nil。
--- 用它来"有依据地降级"（接管者已经做得够好就我们让位），而不是盲目常驻。
function Coexist:ContestedBy(key)
    for _, e in ipairs(self:Scan()) do
        if e.key == key and e.contested then return e.taker end
    end
    return nil
end

return Coexist
