# 字体来源与授权

`Assets/Fonts/` 里每个字体文件的出处与授权，取自文件内嵌的 `name` 表（copyright / license / vendor 字段），逐条对照过，不凭印象。**新增字体必须在这里补一行**，否则一律视为不得分发。

**两个目录分工**（2026-11-01 定）：`Assets/Fonts/` = **随包分发**（`tools/deploy-retail.ps1` 用
`robocopy /MIR` 镜像整个 `Assets/`，所以放进这里就会进玩家手上的包）；`Assets-src/Fonts/` =
候选 / 未接线的字体，**进 git 但不进包**。判断标准只有一条：`Media.font` 里有键指向它，才留在
`Assets/Fonts/`。

| 文件 | 字体 | 版权 / 作者 | 授权 | 用在何处 |
|---|---|---|---|---|
| `Nowar-UI-GB18030.ttf` | 有愛銳方 UI GB18030 Condensed Medium | Nowar Typeface（https://github.com/nowar-fonts），保留字名 `Nowar` / `有爱` / `有愛` | **SIL OFL 1.1**，全文见 `OFL-Nowar.txt`——**允许原样再分发**；改了内容（含子集化 / 改名）才能避开保留字名 | **`M.font.large`（大字轨 >13px）**，2026-12-11 由霞鹜文楷换入，文件从本机 `Fonts\2.ttf` 原样复制 |
| `Pingfangpixel.ttf` | 点阵苹方 | © 2015 DynaComware；PingFang 为 Apple Inc. 商标 | **字人自用许可**（作者授权，2026-11-01 取得；条款见下方「点阵苹方授权」一节）——**允许随公开 Release 分发** | **`M.font.pixel`（正文默认）+ 小字轨**（<12px 一律走它）。2026-11-01 起 `pixel` 键改指本文件（原先名不副实指向文楷），任务追踪 / Toast / 战斗文字 / 信息栏 / 单位框正文 / 名牌小字 / 光环时长都走它 |
| `super-effective.ttf` | Super Effective v1.0 | © The Ender 2012（FontStruct） | **CC BY-SA 3.0**（http://creativecommons.org/licenses/by-sa/3.0/）—— 使用需署名，字体文件本身须以同协议分发 | 倒计时数字 `M.font.cooldown`（任何字号都用它自己） |

### 已移出分发目录（在 `Assets-src/Fonts/`，进 git 不进包）

| 文件 | 字体 | 版权 / 作者 | 授权 | 为什么留仓 |
|---|---|---|---|---|
| `fusion-pixel-12.ttf` | Fusion Pixel 12px Prop zh-Hans（release 2026.10.25，2026-11-01 更新） | © 2022 TakWolf（https://fusion-pixel-font.takwolf.com） | **SIL OFL 1.1**，全文见 `OFL-FusionPixel.txt` | **点阵苹方的 OFL 替代候选**，见下面「授权状态」待办 |
| `ark-pixel-12.ttf` | Ark Pixel 12px Prop zh-Hans（release 2026.10.25，2026-11-01 新增） | © 2021 TakWolf（https://github.com/TakWolf/ark-pixel-font） | **SIL OFL 1.1**，全文见 `OFL-ArkPixel.txt`（2026-11-01 起已由 ark 仓库 `LICENSE-OFL` 替换为 Ark 原文，修正此前误置 Fusion 那份的缺陷） | 同上（像素轨替代候选） |
| `zhuque-fangsong.ttf` | 朱雀仿宋 Zhuque Fangsong v0.212（technical preview） | © 2023 浙江璇玑信息科技 / JadeFoci（https://github.com/TrionesType/zhuque） | **SIL OFL 1.1**（内嵌 name 表实测 + 仓库 LICENSE.txt，见 `OFL-ZhuqueFangsong.txt`） | 开源仿宋候选（面板标题 / 日志文体）；笔画细，小字号需实机验 |
| `roadway.ttf` | Roadway | © 2005 Keith Bates / K-Type Freebie | **无授权声明**（文件内无 license 字段；K-Type Freebie 的条款以官网当时说明为准） | 未使用（57 KB，`MonetUI.md` 记为"遗留保留，回滚用"；旧存档值 `roadway` 经 `GetFontKey` 归一到 `pixel`，不需要文件本体）。**不在版本库也不在包里**：公开仓库可下载 = 分发，无授权声明的字体不能待在那里（`.gitignore` 已排除），只在本地留一份。**2026-12-05 作者拍板：保留本地副本**（曾评估过删除，作者选保留）——此事已裁决，别再提 |

## 结论与待办

- **键与字体一一对应**（2026-11-01 定，玩家要求"要指向清晰"）：`pixel` = 点阵苹方（正文默认）、
  `large` = 有愛銳方（大字轨，2026-12-11 由霞鹜文楷换入）、`cooldown` = Super Effective。
  已删的键：`wenkai`（大字轨改按轨道命名，字体换了名字就不该留）、`pingfang`（与 `pixel` 重复）、
  `supereff`（与 `cooldown` 同文件，当初为省事写的缩写）、`thin`（nfdcsCN16，实机效果不好且
  需要额外维护 10px 下限与 FontFor 特例，字体文件已删除）。
- **字体政策**（2026-11-01 玩家定，执行点是 `Media:FontFor`，**字号说了算、key 不再决定字体**）：
  - **冷却时间** —— 唯一例外，任何字号都用 `super-effective.ttf`；
  - **≤ 13px**（偏小的字体）—— `Pingfangpixel.ttf`，描边 `OUTLINE, MONOCHROME`（**非抗锯齿**硬边）；
  - **> 13px** —— `Nowar-UI-GB18030.ttf`（有愛銳方，OFL 1.1 + 保留字名），**无硬描边** + 2,-2 纯黑阴影
    （2026-12-27 按 Andromeda 口径修正：`OUTLINE` / `THICKOUTLINE` 在抗锯齿矢量字上会发毛糊粗，硬边轨才保留描边）。
    **必须放在插件目录里**：实测本客户端不认 `Fonts\` 根目录的路径（`SetFont("Fonts\\2.ttf")` 不报错但
    拿到的是默认字体），只有 `Interface\AddOns\` 下的文件生效；新加的字体文件还要**整客户端重启**才进文件索引。
    `LXGWWenKai-Regular.ttf` 及其 OFL 全文已于 2026-12-11 删除（包体省 25.9MB）。
  - 动作条的热键 / 堆叠数 / 宏名属"偏小的字体"，走 `pixel`；光环时长同理。
  - 小字压图标需要加粗时用 `Media.emphasisFlags`（`THICKOUTLINE, MONOCHROME`），别再散写这串字面量。
  - 漏斗四件套：`Media:FontFor`（字体）/ `Media:FlagsFor`（描边）/ `Media:EffectiveFlags`
    （调用方传的"默认口径"被换成字号对应轨；显式自定义 flags 仍尊重调用方）/ `Media:ShadowFor`
    （硬边轨不加阴影；大字轨给 2,-2 黑阴影）；落地统一由 `Widget:SetFont` → `Widget:ApplyFontShadow` 完成。
- **授权状态（2026-11-01 更新）**：点阵苹方**已取得作者授权**（字人自用许可），
  **允许随公开 Release 分发**，转公开前不再需要替换。授权条款记在下面「点阵苹方授权」一节，
  不另放授权文件（文件内嵌 name 表没有 license 字段，与原厂授权文本分离）。
  ⚠️ 仍需注意：`roadway.ttf`（57 KB，未接线）至今无授权声明 —— 它只作回滚参考、
  不进包（在 `Assets-src/Fonts/`），转公开前若要留在分发目录里需先补授权。
  另：`Assets-src/Fonts/OFL-ArkPixel.txt` 已于 2026-11-01 由 ark 仓库的授权原文
  （`LICENSE-OFL`，SIL OFL 1.1，Copyright (c) 2021 TakWolf）替换 —— 之前误置的是 Fusion
  那份的复制（头部写 "Fusion Pixel Font"、年份 2022），已修正。Ark Pixel 尚未接线
  （仍是像素轨替代候选），此前"接线前要换"的提醒已落地，接线时再说。
- 渲染口径：`pixel` / 小字轨 = `OUTLINE, MONOCHROME`（硬边）；`large` >13px = 无描边 + 2,-2 黑阴影（抗锯齿）。
  实机验收：15px / 24px 大字标题边缘干净（不再有粗黑边），小字点阵仍然清晰。

## 点阵苹方授权（2026-11-01 取得）

- **字体**：Pingfangpixel.ttf（点阵苹方，PingFang Pixel Semibold，Version 6.66-2018.09.18）
- **版权**：© 2015 DynaComware；PingFang 为 Apple Inc. 的商标（字体文件内嵌 name 表的
  `copyright` / `trademark` 字段实测即为此）
- **授权类型**：**字人自用许可**（作者授权，自定义条款）
- **取得日期**：2026-11-01（作者提供给 MonetUI 项目）
- **允许范围**：可用于 MonetUI 插件，**允许随公开 Release 分发**。
- **条款存放**：按授权方要求，**不单独放授权文件**，条款记录在本节（文件内嵌 name 表
  没有 `license` / `licenseURL` 字段，与原厂文本分离）。

> 备注：DynaComware 的原厂授权文本未随字体分发；本条目依据的是 2026-11-01 取得的
> 授权。若日后要转公开或重新分发，建议把授权方提供的书面凭据一并留档
> （不必进 `Assets/Fonts/`，放项目外即可）。

## 参考

- SIL OFL 1.1 全文：https://openfontlicense.org/
- CC BY-SA 3.0 全文：https://creativecommons.org/licenses/by-sa/3.0/legalcode
