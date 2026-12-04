-- Utils/Layout.lua
-- 全局贴底基线（UI 单位）：第一动作条、小地图、聊天框共用这一个数，底边才是真的齐。
-- 真正的来源是 Init.lua 的 SETUP.bottom（加载期写回，聊天框底边也由它对齐暴雪编辑模式布局），这里只是兜底默认 —— 要改基线改那边。

local ADDON_NAME, ns = ...

ns.Layout = {
    -- 31 = 小地图遮罩下裁(33) − 面板内边(2)：画布底正好贴屏幕底，遮罩才是严格 1:1。
    -- 被屏幕切过的画布会按可见高度重算遮罩、露出面板底色，别乱改（见 Modules/Minimap/Minimap.lua 头部）。
    bottom = 31,
}
