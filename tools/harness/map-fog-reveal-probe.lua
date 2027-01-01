-- 世界地图未探索揭示离线回归：抽取 Modules/Map/Map.lua 的 ④ 段原文执行，
-- 验证 FogOfWarPin 隐藏 + MapExploration 数据贴图图层（Skip 已探索、分块、换图、清理、透明开关）
-- 以及 Modules/Map/RevealData.lua 的数据完整性。
--   lua tools/harness/map-fog-reveal-probe.lua

local root = arg[1] or "."
local function exists(path)
    local f = io.open(path, "r")
    if f then f:close(); return true end
    return false
end

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print("  ✓ " .. name)
    else fail = fail + 1; print("  ✗ " .. name .. (detail and ("  (" .. tostring(detail) .. ")") or "")) end
end

-- ---------------------------------------------------------------- 数据文件完整性
local dataPath = root .. "/Modules/Map/RevealData.lua"
check("RevealData.lua 存在", exists(dataPath))
local dataNs = {}
if exists(dataPath) then
    local f = assert(io.open(dataPath, "r"))
    local src = f:read("*a"); f:close()
    local chunk, err = (loadstring or load)(src, "RevealData")
    assert(chunk, err)
    chunk(nil, dataNs)
    local data = dataNs.MapRevealData
    local maps, areas, bad, files = 0, 0, 0, 0
    if type(data) == "table" then
        for _, list in pairs(data) do
            maps = maps + 1
            if type(list) ~= "table" then bad = bad + 1 else
                for i = 1, #list do
                    local o = list[i]
                    areas = areas + 1
                    if type(o) ~= "table" or #o < 5 or type(o[1]) ~= "number" or type(o[2]) ~= "number"
                        or type(o[3]) ~= "number" or type(o[4]) ~= "number" or o[1] <= 0 or o[2] <= 0
                        or o[3] < 0 or o[4] < 0 then
                        bad = bad + 1
                    else
                        for j = 5, #o do
                            if type(o[j]) ~= "number" or o[j] <= 0 then bad = bad + 1 end
                            files = files + 1
                        end
                    end
                end
            end
        end
    end
    check("数据表已挂到 ns.MapRevealData", type(data) == "table", type(data))
    check("45 张地图 / 572 块区域", maps == 45 and areas == 572, maps .. "/" .. areas)
    check("每个区域四元组与贴图 fileID 合法", bad == 0, bad)
    check("总贴图 fileID > 900", files > 900, files)
    check("含 mapArtID 2169（东部王国某图）", data and type(data[2169]) == "table" and #data[2169] > 0)
end

-- ---------------------------------------------------------------- 抽取 ④ 段源码
local mapPath = root .. "/Modules/Map/Map.lua"
local f = assert(io.open(mapPath, "r"))
local src = f:read("*a"); f:close()

local startAt = src:find("local fogPins = setmetatable", 1, true)
local endAt = src:find("local function IsMaximized", 1, true)
assert(startAt and endAt and endAt > startAt, "找不到 ④ 未探索区域揭示代码段")
local chunk = src:sub(startAt, endAt - 1)

-- 模块开关：Initialize 必须把 active 置真（否则 On() 永远为假，整个 Map 特性都不生效），
-- SetEnabled 必须随开关同步 active。
local initAt = src:find("function M:Initialize()", 1, true)
local initBlock = initAt and src:sub(initAt, initAt + 240) or ""
check("Map:Initialize 置 self.active = true", initBlock:find("self.active = true", 1, true) ~= nil)
local setAt = src:find("function M:SetEnabled(value)", 1, true)
local setBlock = setAt and src:sub(setAt, setAt + 340) or ""
check("Map:SetEnabled 同步写 self.active", setBlock:find("self.active = value and true or false", 1, true) ~= nil)

-- ---------------------------------------------------------------- 模拟环境
local frames, textures = {}, {}
local function NewTexture(layer)
    local t = { shown = false, layer = layer }
    function t:SetSize(w, h) self.width, self.height = w, h end
    function t:SetTexCoord(l, r, b, top) self.texcoord = { l, r, b, top } end
    function t:ClearAllPoints() self.point = nil end
    function t:SetPoint(...) self.point = { ... } end
    function t:SetTexture(id, a, b, filter) self.texture = id; self.filter = filter end
    function t:SetVertexColor(r, g, b, a) self.color = { r, g, b, a } end
    function t:Show() self.shown = true end
    function t:Hide() self.shown = false end
    return t
end
local function NewFrame(parent)
    local fr = { parent = parent, textures = {}, events = {}, scripts = {}, shown = true, alpha = 1 }
    function fr:SetAllPoints() self.allPoints = true end
    function fr:SetFrameLevel(level) self.frameLevel = level end
    function fr:SetScript(name, fn) self.scripts[name] = fn end
    function fr:Show() self.shown = true end
    function fr:Hide() self.shown = false end
    function fr:IsShown() return self.shown end
    function fr:SetAlpha(a) self.alpha = a end
    function fr:RegisterEvent(ev) self.events[ev] = (self.events[ev] or 0) + 1 end
    function fr:UnregisterEvent(ev) self.events[ev] = nil end
    function fr:CreateTexture()
        local t = NewTexture(self)
        self.textures[#self.textures + 1] = t
        textures[#textures + 1] = t
        return t
    end
    frames[#frames + 1] = fr
    return fr
end
local function CreateFrameMock(_, _, parent) return NewFrame(parent) end
local function ShowCount(layer)
    local n = 0
    for i = 1, #layer.textures do
        if layer.textures[i].shown then n = n + 1 end
    end
    return n
end
local function FindShown(layer, textureID)
    for i = 1, #layer.textures do
        local t = layer.textures[i]
        if t.shown and t.texture == textureID then return t end
    end
    return nil
end
local function Wipe(t)
    for k in pairs(t) do t[k] = nil end
    return t
end

local function NewPin()
    local pin = { alpha = 1, shown = true, limits = nil, updates = 0 }
    function pin:SetAlpha(a) self.alpha = a end
    function pin:GetAlpha() return self.alpha end
    function pin:Show() self.shown = true end
    function pin:Hide() self.shown = false end
    function pin:SetAlphaLimits(f, s, e) self.limits = { f, s, e } end
    function pin:UpdateFogOfWar()
        self.updates = self.updates + 1
        self.shown = true
        self.alpha = 1   -- 暴雪 UpdateFogOfWar 末尾会 Show()，并受 alpha 规则影响
    end
    return pin
end

local fog, exploration = NewPin(), NewPin()
local pins = { FogOfWarPinTemplate = { fog }, MapExplorationPinTemplate = { exploration } }

local currentMapID, currentArtID, currentAlpha, wmShown = 9001, 9001, 1, true
local mapData = {
    [9001] = {
        { 256, 128, 10, 20, 111 },              -- 单 tile
        { 300, 300, 100, 50, 222, 223, 224, 225 }, -- 2x2 tile，末行末列各 44 px
        { 128, 128, 0, 0, 333, 334 },           -- 已探索（首个 fileID 命中）
    },
    [9002] = { { 256, 256, 0, 0, 555 } },
}
local explored = { { fileDataIDs = { 333, 334 } } }
local nsMock = { MapRevealData = mapData }
local dbMock = { reveal = true }
local M = { active = true, name = "Map" }
local dbf = function() return dbMock end

local wm = {
    ScrollContainer = { Child = {} },
    EnumeratePinsByTemplate = function(_, template)
        local list = pins[template] or {}
        local i = 0
        return function() i = i + 1; return list[i] end
    end,
    GetPinFrameLevelsManager = function()
        return { GetValidFrameLevel = function(_, name) return name == "PIN_FRAME_LEVEL_MAP_EXPLORATION" and 42 or 1 end }
    end,
    GetFrameLevel = function() return 10 end,
    GetMapID = function() return currentMapID end,
    GetGlobalAlpha = function() return currentAlpha end,
    IsShown = function() return wmShown end,
    AddDataProvider = function(self, p)
        p._canvas = self
        self.provider = p
    end,
    RemoveDataProvider = function(self, p)
        if p.RemoveAllData then p:RemoveAllData() end
        p._canvas = nil
        self.provider = nil
    end,
}

local function CreateFromMixinsMock(mixin)
    local out = {}
    for k, v in pairs(mixin) do out[k] = v end
    return out
end
local mixin = { GetMap = function(self) return self._canvas end }

-- 代码里通过 _G.C_Map / _G.C_MapExplorationInfo 取 API；探针直接挂到真实 _G
local realMap, realExploration = _G.C_Map, _G.C_MapExplorationInfo
_G.C_Map = {
    GetMapArtID = function() return currentArtID end,
    GetMapArtLayers = function() return { { tileWidth = 256, tileHeight = 256 } } end,
}
_G.C_MapExplorationInfo = {
    GetExploredMapTextures = function() return explored end,
}

local loader, err = (loadstring or load)([[
    local MapFrame, M, DB, ns, MapCanvasDataProviderMixin, CreateFromMixins, CreateFrame, wipe = ...
]] .. chunk .. "\nreturn ApplyReveal", "map-reveal")
assert(loader, err)
local ApplyReveal = loader(
    function() return wm end, M, dbf, nsMock, mixin, CreateFromMixinsMock, CreateFrameMock, Wipe
)

-- ---------------------------------------------------------------- 开启：Fog 隐藏 + 贴图绘制
local n = ApplyReveal(true)
check("命中 1 个 FogOfWarPinTemplate（不是 MapExplorationPinTemplate）", n == 1, n)
check("迷雾 pin alpha 压到 0 且取消自动 alpha 规则", fog.alpha == 0 and fog.limits[1] == nil)
check("已探索图层 MapExplorationPin 完全没被碰", exploration.alpha == 1 and exploration.limits == nil)
fog:UpdateFogOfWar()
check("UpdateFogOfWar 的 Show 后仍被压回 alpha 0", fog.updates == 1 and fog.alpha == 0)

local layer = frames[1]
check("建出独立 ARTWORK 图层并挂在 ScrollContainer.Child", layer and layer.parent == wm.ScrollContainer.Child and layer.allPoints == true)
check("图层 frame level 用 PIN_FRAME_LEVEL_MAP_EXPLORATION（42）", layer and layer.frameLevel == 42, layer and layer.frameLevel)
check("data provider 已挂到世界地图", wm.provider ~= nil)
check("OnShow 注册了 MAP_EXPLORATION_UPDATED", layer and layer.events.MAP_EXPLORATION_UPDATED == 1)
check("画出了 5 片未探索贴图（A=1 + B=4，跳掉已探索 C）", layer and ShowCount(layer) == 5, layer and ShowCount(layer))
check("已探索区域的首个 fileID 333/334 未被绘制", layer and not FindShown(layer, 333) and not FindShown(layer, 334))

local tA = layer and FindShown(layer, 111)
check("A 贴图尺寸 / 位置 / 过滤方式", tA and tA.width == 256 and tA.height == 128
    and tA.point and tA.point[1] == "TOPLEFT" and tA.point[2] == layer and tA.point[3] == "TOPLEFT"
    and tA.point[4] == 10 and tA.point[5] == -20 and tA.filter == "TRILINEAR")
check("A 贴图 UV 与全彩顶点色", tA and tA.texcoord[1] == 0 and tA.texcoord[2] == 1
    and tA.texcoord[3] == 0 and tA.texcoord[4] == 1
    and tA.color[1] == 1 and tA.color[2] == 1 and tA.color[3] == 1 and tA.color[4] == 1)

local tB = layer and FindShown(layer, 225)
local lastW, lastH = 44, 44
check("B 末行末列 44x44 tile 位置正确", tB and tB.width == lastW and tB.height == lastH
    and tB.point and tB.point[4] == 356 and tB.point[5] == -306)
check("B 末行末列 UV 按 2 的幂文件边长（64）取 44/64", tB and math.abs(tB.texcoord[2] - lastW / 64) < 1e-9
    and math.abs(tB.texcoord[4] - lastH / 64) < 1e-9)

currentAlpha = 0.5
wm.provider:OnGlobalAlphaChanged()
check("全局透明变化时图层 alpha 跟随", math.abs(layer.alpha - 0.5) < 1e-9, layer.alpha)

-- 探索动态更新：A 被探索后重画只剩 B 的 4 片
explored[2] = { fileDataIDs = { 111 } }
layer.scripts.OnEvent("MAP_EXPLORATION_UPDATED")
check("MAP_EXPLORATION_UPDATED 后已探索 A 被移出、剩 4 片", ShowCount(layer) == 4 and not FindShown(layer, 111), ShowCount(layer))

-- 换图：9002 只画 1 片 555，旧贴图隐藏
currentMapID, currentArtID = 9002, 9002
wm.provider:OnMapChanged()
check("换图后旧图贴图全部隐藏，只画新图 1 片 555", ShowCount(layer) == 1 and FindShown(layer, 555) ~= nil
    and FindShown(layer, 111) == nil)

-- 无数据地图：全清空
currentMapID, currentArtID = 9999, 9999
wm.provider:RefreshAllData(true)
check("无数据地图画 0 片且不残留旧贴图", ShowCount(layer) == 0)

-- 关闭：Fog 恢复 + provider 摘除 + 图层隐藏 + 事件注销
currentMapID, currentArtID = 9001, 9001
wm.provider:OnMapChanged()
ApplyReveal(false)
check("关闭揭示后恢复 alpha 1 与暴雪 alpha 规则", fog.alpha == 1 and fog.limits[1] == 1 and fog.limits[2] == 1 and fog.limits[3] == 1)
check("关闭揭示允许暴雪重新显示迷雾", fog.shown == true)
check("关闭后摘除 provider、隐藏图层、清空贴图并注销事件",
    wm.provider == nil and layer.shown == false and ShowCount(layer) == 0 and layer.events.MAP_EXPLORATION_UPDATED == nil)

-- 迷雾 pin 未创建 / LoD 晚出现
pins.FogOfWarPinTemplate = {}
check("迷雾 pin 尚未创建时返回 0 不报错", ApplyReveal(true) == 0)
local late = NewPin()
pins.FogOfWarPinTemplate = { late }
check("LoD 后新出现的迷雾 pin 能被后续轮询压住", ApplyReveal(true) == 1 and late.alpha == 0)
late:UpdateFogOfWar()
check("晚出现的迷雾 pin 同样在更新后保持隐藏", late.alpha == 0)
check("重新开启后 provider 重新挂载、图层显示并重画 4 片（A 已探索只剩 B）",
    wm.provider ~= nil and layer.shown == true and wm.provider:GetMap() == wm and ShowCount(layer) == 4,
    ShowCount(layer))

-- 恢复全局 API
_G.C_Map = realMap
_G.C_MapExplorationInfo = realExploration

print(("map-fog-reveal-probe: %d PASS, %d FAIL"):format(pass, fail))
if fail > 0 then os.exit(1) end
