-- tools/harness/config-sources.lua
-- P3.3 后页面拆在 Config/Pages/*.lua：返回全部 Config 源码文本，供静态断言用。
-- 只列源码文件（不含工厂自身，它的注释里有 Bind("...") 示例会误导调用点闸门）。
local root = arg and arg[1] or "."

local function read(path)
    local f = assert(io.open(path, "r"), "missing " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

local function list(dir)
    local out = {}
    local p = io.popen('dir /b "' .. dir .. '\\*.lua" 2>nul')
    if not p then return out end
    for line in p:lines() do
        if line:match("%.lua$") then out[#out + 1] = line end
    end
    p:close()
    return out
end

return function()
    local parts = {}
    for _, f in ipairs(list(root .. "/Config")) do
        if f ~= "Widgets.lua" then parts[#parts + 1] = read(root .. "/Config/" .. f) end
    end
    for _, f in ipairs(list(root .. "/Config/Pages")) do
        parts[#parts + 1] = read(root .. "/Config/Pages/" .. f)
    end
    return table.concat(parts, "\n")
end
