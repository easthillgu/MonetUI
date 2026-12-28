# Changelog

This file is used verbatim as the CurseForge release changelog (see `.pkgmeta`).
Update the top section before tagging a new release.

## 0.17.0 (2026-12-28)

- Motion: added a shared `Utils/Fx.lua` layer and migrated Toast / InfoBar / XP / KeyFeeder / Cursor / Social / Widget hover transitions onto it. Toast now uses a proper AnimationGroup (with `SetToFinalAlpha` and positive-only scale endpoints) instead of vanishing early or calling `Texture:SetScale(0)`.
- APIs: consolidated our Lua helpers onto official 1.60 APIs where available — Math delegates `clamp` / `round` / `lerp`; many manual string helpers moved to the client's string extensions; Currency prefers `NumberFormat` / `AbbreviateNumbers`; health percentages prefer `UnitHealthPercent`; chat/quest colour codes use `C_ColorUtil`; skin quality colours prefer `C_ColorOverrides`; tooltip unit colours prefer `UnitSelectionColor`; related API stubs and probes updated.
- Unit frames: long names are first shortened in place with the official `Ambiguate(text, "short")` + `FontString:SetTextToFit` path (width-bounded ellipsis), and only shrink the font size if still too long; player/target/focus/target-of-target and party/raid frames use this path, and party/raid dropped their old `HeadChars` hard truncation.
- Blizzard Raid UI: fixed `RaidGroupButton1..40` left-click targeting on 1.60 — the missing secure `type="target"` / `unit` attributes are filled in with side-table bookkeeping (and deferred via `AfterCombat` when restricted), including after the LoD `Blizzard_RaidUI` loads.
- KnownItems: merchant "already known" marks now also use official tooltip text detection (`C_TooltipInfo.GetHyperlink` lines matching `COLLECTED` / `ITEM_SPELL_KNOWN`), cached per merchant visit, in addition to learned recipes and collected mounts.
- Libs: bundle TaintLess.xml unmodified under `Libs/TaintLess/TaintLess.xml` with its original licence notice and load it from `Libs.xml`.
- Chat: the module now carries Andromeda's chat features that the 1.60 API allows without taint: clickable `http(s)://` / `www.` URLs wrapped as `moneturl:` links (click fills the client edit box and closes the ItemRef popup), official sender-name filter role icons (tank / healer / dps) for party / raid / say / yell / whisper lines, `Tab` / `Shift+Tab` channel cycling through the available channels via the `ChatEdit_CustomTabPressed` hook, Alt+left-click invite on player links (and cooperable Battle.net friends), a plugin-broadcast block list (`<大脚`, `【爱不易】`, `【有爱插件】`, …), loot-message filtering below Uncommon for other players' pickups, normalized + Levenshtein-similarity repeat detection with a `/mui chat spam white` allow-list, message style parity (1024 lines / 120 s stay / 6 s fade, with a 5 s re-assert), and `/mui chat copy` opening a read-only scrolling copy window. All of it is toggleable on a new "聊天增强" config tab; filters go through `ChatFrameUtil`, and channel-bar clicks now write the real `channelTarget` attribute (the old `channel` key was never read by the client).
- BuffFrame: icon sizes now follow Andromeda's defaults — 40 px buffs / 50 px debuffs (was 28 / 36), 6 px horizontal gap and 12 px gap between wrapped rows, with the row budget raised to 554 px so a full row is 12 buffs or 10 debuffs. Both the self-drawn grid and the engine AuraContainer flow layout use the same numbers.
- Action bars and bags now follow Andromeda's sizes too: action bar buttons 34 px with 3 px spacing (was 28 / 2), bag slots 44 px with 3 px spacing (was 34 / 4). DB schema v11 moves stored values that still sat on the old defaults (28 / 32 / 2 and 34 / 4) to the new numbers; the size dropdowns gained the 34 px and 3 px entries.
- QuestTracker styling follows Andromeda: on-level quest titles use Andromeda's gold (#D8C588), completed quests / objectives use its completion green (0.18, 0.835, 0.451), objective counters (`3/10`) are tinted along the orange → green progress ramp, zone headers are now a clean left-aligned name plus a right-aligned muted count over a 1 px hairline, and a quest title gets a 2 px gap before its first objective.
- Minimap drawer: the scattered-icon collector now walks the whole minimap subtree (four levels, `MinimapBackdrop` / `MinimapContainer` included) and adds a full-screen pass that catches icons parented to `UIParent` or to their own holder and only anchored to the minimap — that pass runs at login, on opening the panel and every ~30 s (never in combat), so addons that build their button late are picked up too. `Frame` icons that only carry `OnMouseUp` are accepted, and clicking them invokes their own script slot instead of assuming `Button:Click`. The Blizzard skip list covers the real 1.60 frame names (`MinimapZoneText`, `QueueStatusButton`, `MicroMenu`, unnamed children of Blizzard parents), and `GetRegions` is now captured as a table — the previous `pcall(frame.GetRegions, frame)` only ever saw the first region, so every scattered entry fell back to the question-mark icon. New probes: `/mui minimapdrawer miss` (why a given icon was not collected) and `/mui minimapdrawer deep` (force a full pass without relogging), with `tools/test-minimap-drawer.lua` covering the four cases that used to be dropped. Blizzard's own button referenced by `parentKey` is excluded and duplicate addon entries are merged into a single row.
- BuffFrame: added a collapse / expand toggle to the right of the last visible slot (engine `BUFF_SIZE` / `ICON_GAP` / `ROW_GAP` constants, state kept in the addon's own saved variables instead of calling into Blizzard's BuffFrame); the separate proc row was removed and the collapsed cap now excludes TempEnchant slots.
- Icons: page arrows, spellbook paging, scrollbar / ScrollBox steppers and the right-pane toggle use `MonetIcons.ttf` hollow chevrons (bitmap arrow art dropped), with new collapse / expand glyphs.
- Fonts / text: unified dual-track policy — ≤14 px uses the pixel face with a hard outline, >14 px uses Nowar without outline plus a 2,-2 pure-black shadow; applied through the shared `Widget:SetFont` / `ApplyFontShadow` funnel, including EditBoxes and global font overrides.
- Config: settings panel readability — denser panel fill (0.90 full-strength fill), row width now accounts for padding and the scrollbar slot, and section hairlines, tab chips and page titles follow the shared text tiers.
- API: number formatting and timing now prefer the official APIs when available (`AbbreviateNumbers`, `BreakUpLargeNumbers`, `GetTimePreciseSec`), with the old Lua implementations kept as fallbacks; `C_MerchantFrame` access is guarded when the API is absent.
- Core: the live `C_RestrictedActions.CheckAllowProtectedFunctions` answer is now trusted (refreshed on restriction events and flush ticks), so a `/reload` inside a long-lived restriction window restores party / raid frames and action bars instead of waiting for an unlock.
- Cleanup: removed the retired BossFrames module, action-bar / dev probes and one-off research scripts; refreshed the local API snapshot and extended the offline helper-API gate.

## 0.16.0 (2026-12-24)

- GroupFrames: party and raid frames now share one code path on our own buttons, with class-coloured bars, debuffs, ready check and raid marks. Blizzard group frames are parked by reparenting and their default-anchor funnel is intercepted, with a one-second geometry re-press and ghost-frame guard.
- Tooltip: placement modes (follow cursor / near minimap / Blizzard default), unit tips anchored beside their owner frame rather than the cursor, Alt for IDs, ghost tooltips killed by owner provenance with an owner ledger, and `/mui tooltip which` to name visible tooltip frames. Double border and headline divider added in Skins.
- Config: light configuration export / import (version header + whitelist, custom escaping, merge semantics) and an A6 animation category gate.
- Utils: AuraKit canonical aura filter strings and shared scanning (A5), zero-cost module gate (A7), retired setting keys cleaned on login, watch driver stops when the last watch is removed, mover in-place ghost and undo.
- Tweaks: terrain fog pulse (`volumeFogLevel`) and `RAIDweatherDensity` adoption; wuxian MCP lane rules removed in favour of offline gates + `/mui` probes.
- Performance: QuestTracker two-pass rendering with line-count cache and region folding; nameplate border / name colour caching to avoid redundant writes; hit-cache for character-window art.
- Skins / media: gradient bar fill texture regenerated, ItemRefTooltip gets the same tooltip plate treatment as GameTooltip.

## 0.15.2.3 (2026-12-20)

- Tweaks: the "fewer spell particles" switch no longer writes `particleDensity=0` — on 1.60.1 that
  value wipes ground-target effects entirely (rain of fire, poison pools, blizzard), while
  `projectedTextures` and spell density still read normal, so the symptom looked like a broken addon
  rather than a CVar. The switch now writes `60` and manages `particleMTDensity` alongside it (both are
  usually zeroed by the same "optimisation" scripts). The switch itself stays off by default.
- Tweaks: `/mui tweaks vision` gained a multi-threaded particle row, and multi-CVar switches now say
  plainly when a `set` command changed nothing instead of only printing "0/2 at target".
- Public API: `CanRead` was declared after `API:Has()` and resolved to a global nil, so any third-party
  call to `API:Has()` raised "attempt to call global 'CanRead'". Moved above its use, logic unchanged.
- Tools: the three `tweaks-*` probes gained the `ns.Compat:ReadCVar` stub they were missing (they could
  not start since the module moved its CVar reads) and their drifted assertions were corrected.

## 0.15.2.1 (2026-12-16)

- Page arrows: merchant and other `Skin:PageArrow` buttons now use the shared `MonetIcons.ttf` left / right triangle glyphs with native state textures faded, fixing stretched / deformed proportions on 32×32 buttons. Corrected the horizontal span of vertex-shape left / right arrows as well.

## 0.15.2 (2026-12-16)

- Boss frames: fixed combat updates stopping when `IsShown()` becomes a secret boolean, and moved range dimming to content regions so protected buttons are never written in combat. Added an optional boss cast bar with interruptible / channel / uninterruptible colours, event-driven updates, and a 0.25 s fallback tick.
- Experience: players below level 60 keep the InfoBar XP line even when `UnitXPMax` is unavailable; the Blizzard XP/status tracking bar is muted and re-asserted if the client resurrects it.
- Zero-texture icons: window close / maximize / minimize, checkboxes, arrows, tabs, and small utility buttons now draw from `MonetIcons.ttf` glyphs or vertex shapes instead of BLP files; settings checkboxes use the same glyph checkmark.
- Chat: added duplicate-message spam filtering through the official `ChatFrameUtil.AddMessageEventFilter` path.
- Performance: scheduler coalesces same-frame dirty marks; `Widget:Mute` gained the detached tombstone mode for non-protected HUD frames with re-assert support for frames the client recreates.
- Fonts: stripped the unused 15–24 ppem embedded bitmap strikes and glyph names from `Pingfangpixel.ttf`, shrinking it from 30.4 MB to 17.1 MB while keeping 8–14 ppem pixel rendering.
- Fixes: restored debuff stack display; corrected spellbook page arrow direction by using the `PrevPageButton` / `NextPageButton` fields instead of unreliable position sorting.

## 0.15.1 (2026-12-14)

Performance pass, plus the visual work that came with it.

- Performance: backdrops no longer paint a full nine-slice. A panel now creates one fill texture
  only when its colour has alpha, and four 1 px edges only when its border does — a frame with
  neither creates nothing. Geometry goes through `SetPoint` offsets instead of Lua-side edge
  arithmetic. This is the same pass that finally named where skinning memory goes: 300 skinned
  frames with 9 regions each add ~186 KB (66 B per texture), not the multi-megabyte figures an
  early reading suggested.
- Performance: the skin / hover / visibility poll sweep is budgeted at 4 ms per pass and resumes
  from a non-resetting cursor. A measured heavy pass used to take 49.3 ms (average 1.6 ms) and
  dropped frames; normal passes still finish inside a single tick, so responsiveness is unchanged.
- Performance: the scheduler keeps per-frame and timed subscriptions apart, cooldown drivers are
  skipped until they are due, and aura collapsing reuses its scratch lists instead of building new
  tables every update.
- Skins: the cooldown viewer gets a static treatment — only its existing regions are recoloured
  (swipe, bar, background, pip, charge/application counts, name and duration in the pixel face),
  applied on apply / `SPELLS_CHANGED` / restriction release. No timer, no hook.
- Unit frames: two size presets (large 170 px wide with 11 px text, normal 160 px with 10 px)
  replace the per-unit numbers; a soft hover halo is drawn with analytic gradient edges and
  textured corners on a layer below the frame, so clicks are untouched.
- Fonts: the large text track now ships Nowar (有爱) inside the package — the client does not load
  faces from the game's `Fonts\` folder in 1.60.1 — and the unreferenced 25.9 MB WenKai face is
  gone. A new face only takes effect after a full client restart, not `/reload`.
- Auras: the engine containers are kept in place out of combat as well (duration and click
  handling stay with the client); the self-drawn grid is now only a fallback.
- Action bars: hotkey letters drop the pill backdrop for pixel text with an outline, and stance
  bar buttons are sized width × 0.75.
- Config: category rail on the left, in-page sections, and search aliases for every label.
- Fixes: the cast-success icon no longer flashes for spells the server casts on its own; the +N
  aura collapse toggle stays on the engine containers; the info bar guild block opens the guild
  pane directly.

## 0.15.0 (2026-12-11)

- Skins: new "third-party addons" group for Auctionator, Dungeon Master, Postal, Questie and
  WhisperPop — window plates for their main frames plus control-level treatment (Postal's mail
  buttons and checkboxes, Auctionator's tabs and search box). Each panel follows the theme and is
  re-checked every three seconds while visible; nothing is written onto those addons' frames and
  none of their methods are hooked.
- Skins: DBM and BigWigs boss timers are adopted. DBM's `DBT_Bar_*` frames get our own status bar
  over the fill (re-applied after every tick, because DBM rewrites its texture and fonts), a
  repainted background and a 1 px theme border; BigWigs gets an `LSM` status bar and a registered
  bar style, so the skin wins after each redraw without polling, and the previous bar style is
  recorded so it can be rolled back.
- Skins: the character pane, trade window and world map are covered as well. Reused list rows
  (merchant, mailbox, auction house, group loot) now repaint the moment their content changes
  instead of waiting for the next poll — a controlled post-hook on the content `Set*` methods only
  — which also let that poll drop from one second to three.
- Config: cross-page settings search. Rows register themselves while their page is built;
  `/mui find` (alias `/mui search`, or the Search button at the bottom of the panel) ranks label
  over section over page name over alias and lists ten hits; clicking one opens that page and
  scrolls the row into view. Pages are built lazily, so the target page is created before it is
  measured.
- Config: the CVar page lists only the commonly changed entries, supports filtering, and now
  actually saves. A written value is read back and confirmed, and the module that owns that CVar
  is told to stand down so it does not write the old value back on the next login; character-scoped
  CVars that lock after the first write are refused with a message instead of failing silently.
- New module: world map enhancement. A 50 %–150 % scale handle in the bottom-right corner
  (right-click resets to 100 %) steps in 5 % and compensates the anchor so the map grows in place;
  quest area pins get a brighter fill and a thicker outline, restored to the client's values when
  turned off; hovering anywhere on the map shows the region name, its level range and whether it
  is explored.
- New module: merchant assistant — repair all with the cost shown (red when you cannot afford it),
  sell junk behind a second click within six seconds, and restock the first eight items at their
  unit price (left click buys one, right click buys five).
- New tools: auto-upgrade (switch action bar buttons from a low rank to the higher rank you have
  learned, after combat and never while the cursor holds something), quest dialog keys (space for
  the main button, 1–9 for numbered options, options labelled in place), zone grouping for the
  quest tracker (off by default), and enchant marks on the character pane's equipment slots.
- Info bar: three new read-only blocks — hearthstone cooldown, professions and instance lockout
  (this client only exposes the current instance's remaining lockout, so that block defaults off).
- Info bar: at max level the XP line now hands over to reputation. The old test
  (`UnitXPMax <= 0`) never fires on this client — at 60 it still reports 217400 — so the line stayed
  pinned at 0 % and the reputation mode was never reached.
- Minimap: the addon drawer is folded into the existing "addon tray" button instead of sitting next
  to it, and also picks up loose third-party buttons that place themselves on the minimap. Its
  panel could not be clicked before because the click catcher sat above it in the same strata.
- Config: pages are built on first visit instead of at login, and each page records its own first
  open time in `/mui perf`.

## 0.14.0 (2026-12-07)

- Init: first-run confirmation gate. On first use MonetUI now shows a self-built welcome
  dialog; the layout seeding (save an EditMode layout, align the chat frame and action bar
  bottoms) only runs after the player clicks "Apply layout". "Later" skips this session and
  prompts again on the next login; `/mui init run` applies it manually. Existing saves that
  already aligned are treated as confirmed and are not prompted again.
- Cooldown viewer: the four viewer frames are no longer forcibly muted. When the player enables
  the cooldown viewer from Blizzard's own settings (CVar `cooldownViewerEnabled`, or the EditMode
  "show cooldown viewer" account setting), they are left visible; otherwise they stay muted.
- Quest tracker: saved position no longer divides UI coordinates by `GetEffectiveScale()` a
  second time (which had magnified the offset and dragged the frame to the right screen edge).
  Old saves are migrated once by scaling the stored offset back; new saves store UI units directly.

## 0.13.23 (2026-12-06)

- Fix (instances): party/raid frames that were faded off-screen could end up "invisible but
  still hoverable and clickable" after the EditMode anchor system pushed parked frames back to
  their default anchor on zone change or encounter entry. A one-second watch now re-checks the
  four root frames' anchors through `GetPoint()` (not `GetLeft()`) and re-parks them when moved
  back.
- Action bars: the Blizzard bars are parked before the per-bar configuration runs, so an error in
  the stance-bar step no longer skips parking entirely. The stance branch is extracted into its
  own `pcall`-wrapped step. Park now records the pre-park alpha and restores that value on
  Restore; when the mute fails it still marks parked and presses alpha to 0.
- Blizzard action bar / stance bar frames: alpha is re-pushed to 0 unconditionally (alpha is not
  a protected aspect); turning the mouse off still waits until combat ends.
- Stance bar: the form count falls back to the last known value when unreadable, gated through
  `Secrets.CanRead` (secret numbers still report as `number`).
- Minimap: entries muted by alpha-only (micro menu, clock) now take their mouse input away two
  levels deep, so child buttons are not still clickable through a faded frame; restore releases
  the mouse as well, retried after combat if it was blocked.
- Health tick marks: their 1 px width now snaps to the pixel grid instead of using a raw unit,
  which stayed soft at lower UI scales.

## 0.13.22 (2026-12-06)

- Stability (combat): party and raid member frames are no longer written to at all — no alpha, region or
  mouse changes. Their containers are faded out and parked off-screen instead. This removes the
  "execution tainted by MonetUI" errors and the blocked-action dialog that appeared when entering
  combat with a group; verified in a live party: ten minutes of combat, zero blocked calls and zero
  errors from the unit-frame, text-status-bar and party-member families.
- Action bars: the stance bar's Blizzard shell is left completely untouched, so its own layout code no
  longer reports blocked SetPoint/SetShown calls (4446 → 0 over the same session).
- Cooldown manager: Blizzard's CooldownViewer frames are muted instead of having their OnShow/OnHide
  scripts hooked, and their names are added to the hook deny list; their aura updates no longer fail
  under MonetUI's name.
- Quest tracker / bags: the dragged position is stored as a screen-relative anchor instead of the raw
  `GetPoint()` anchor. Clients that collapse a two-point anchor into one on drag stop used to save a
  single "TOP" anchor, which put the tracker — and the category bags that follow it — in the middle of
  the screen on every login. Older collapsed saves are migrated once.
- Unit frames: optional 25 / 50 / 75% tick marks on health bars 10px or taller (party, raid and boss
  frames by default; not drawn on the 4px player/target bars or nameplates). Toggle in the unit frame
  settings, applies instantly and follows the theme colour.
- Action bars: hotkey and stack-count text gets a neutral dark backing so it stays readable over bright
  icons, and empty slots no longer show a stray dark square.
- Auction house: favourites star, row checkmark and sort arrows are kept (previously stripped as
  decoration), and row/nav artwork is faded without losing its selected and hover states.

## 0.13.21 (2026-12-05)

- Performance: skin, hover and visibility watches now share one driver, cache visibility reads and use OnShow/OnHide events where possible; hidden frames no longer spend per-tick time on checks that cannot change anything.
- Item-slot crops are recomputed when the icon changes instead of on every pass, and the fallback ledger runs once per second instead of twice.
- Info bar: the currency block refreshes every 5 seconds instead of every 2, removing a recurring ~39 ms spike during normal play.
- Fixes: nameplate absorb-shield textures now use the addon's own media path, and a pickup window no longer misses its first skin pass because the visibility gate ran too early.
- Stability: frame-owner lookup prefers our own named frames before reading global names, keeping unrelated dirty globals out of `taint.log`.
- Refactor (no intended behaviour change): settings reads, child-frame walking and CVar reads are routed through single funnels. New offline probes cover scheduler callbacks, watch drivers and comment/code-size gates; all offline gates pass.

## 0.13.20 (2026-12-03)

- Nameplates: optional tank mode reverses threat colours (holding aggro green / losing it yellow /
  not tanking red) and only paints when real threat data exists. Brighter health and danger colours
  make low-health and target states easier to read at a glance.
- Unit frames: brighter health fill against a deeper empty slot (lost/fill contrast ~3.8), and the
  health text turns red at 30% with secret-safe caching.
- Graphics defaults: weather, air particles and volumetric fog are no longer switched off by
  default (they made the world look flat and grey). Old saves migrate once, and a PEW re-assert
  restores our CVar choices after Blizzard resets them on reload.
- New opt-in preset: `/mui tweaks preset status|apply|restore` captures the author's current
  graphics settings (17 CVars), with a one-time backup and combat guard.
- Performance: skin packs are built only when their frames exist and are visible, scheduler uses an
  animation-group ticker at 20Hz when no every-frame subscribers are active, and skin/watch tables
  use weak references so replaced frames can be collected. No new errors or blocked actions in-game.

## 0.13.19 (2026-12-02)

- Window surfaces: the glass hairline is snapped to a physical texel and repaints with the theme;
  surface fill / border values now live in one place, and the border contrast check compares against
  the composited window plate instead of the raw environment colour.
- Depth: inset wells gain a second, inner hairline; the hover and disabled surface steps were
  rebalanced so the panel -> hover -> disabled progression no longer jumps.
- Diagonal weave is now the default on window backplates, inset wells and button slots. All three
  paths share the theme weave colour, repaint on a theme change, and use additive blending for
  decoration (health bars keep their original blend). No new textures were added.
- Fix: `Backdrop.lua:226 ... a secret number value` when a window was skinned during combat
  lockdown. Protected popup menus whose dimensions are secret no longer get a nine-slice backdrop,
  and the remaining weave-texcoord / backdrop-sizing paths now gate on `Secrets.Number()` and
  skip the API call when a protected frame's dimensions cannot be read.
- Tooling: two executable probes (taint fix, weave unification) and six new static regression
  assertions; all offline gates pass. Verified in-game after a real `/reload`: weave colours follow
  the theme across windows and slots, and the skin path stays clean during combat lockdown.

## 0.13.18 (2026-11-29)

- Refactor (no intended behaviour change): module list, config bindings and the 13-page settings
  panel are now generated from single sources; ActionBars is split into nine files behind a shared
  `ns.AB` table; database migrations run each step under `pcall`; slash commands use a registry.
- Unit frames: the four unlabelled `C_Timer` tickers in party/raid and boss frames now run through
  the labelled scheduler, so `/mui perf` reports them (failure count 0).
- Tooling: new gates for config structure, secure-snippet byte fidelity, action-bar file layout and
  scheduler migration; the stale AuraContainer assertion is fixed. All offline gates pass.
- In-game verified across all stages: 23/23 modules, action-bar paging/casting/drag-drop, pet and
  stance bars, config panel, and the four new perf labels.

## 0.13.17 (2026-11-28)

- Character sheet: equipment slots now show the item quality border, item level and durability;
  the quality/level keys come from `GetInventoryItemLink("player", slot)` because these slots have no
  `.itemID`/`GetItemID()`, and item level reads the 4th `GetItemInfo` return (the 3rd is quality).
- Skins: theme callbacks are deduplicated by owner and their slots reused, so toggling the skin module
  no longer grows the refresh list; `GetChildren` goes through one guarded funnel.
- Performance: hover/show/poll drivers cache their frame key lists by subscription version, and the
  crop/quality drivers no longer allocate closures per tick. Measured per-call time dropped from
  1.36 to 0.73 ms (custom poll), 0.91 to 0.56 ms (hover) and 2.29 to 0.95 ms (crop).
- KeyFeeder: a new optional module shows the just-cast spell icon in the screen centre and fades it
  out over 0.3 s; can be disabled in Settings → 提醒与系统 → 按键反馈.

## 0.13.16 (2026-11-27)

- Chat: the button row is replaced by a channel strip - one bar as wide as the chat frame, 3px
  tall, split into seven equal cells (say / yell / whisper / party / raid / guild / world). Each
  cell takes its colour from `ChatTypeInfo`, dims when that channel is unavailable, brightens
  when it is the active one, and clicking it switches the client's own edit box to that channel.
- Chat: the addon no longer keeps its own edit box. Everything you type goes through the
  client's `ChatFrame1EditBox` again, so `/commands`, whispers and item links behave normally.
- Chat: the edit box is handed back to the client untouched - the addon writes no geometry on it
  at all, so it stays wherever the client puts it and never gets pulled back.
- Chat: chat tabs now sit along the bottom edge of the chat frame and stay visible, instead of
  sharing the input row and hiding behind the edit box.
- Chat: custom channels did not appear at all - `Enum.PermanentChatChannelType` is a table, not a
  value, so every custom channel was filtered out. BigFoot's world channel and the local defence
  channels now show up in the strip.
- Minimap: third-party addon buttons are collected into the addon drawer, so no second ring of
  icons is left around the minimap.
- Info bar: the friends block now counts Battle.net friends (`C_FriendList` returns an empty
  roster on this client), and shows blank instead of a fake 0/0 before the roster loads.
- Info bar: new guild block (online / total, from `GetGuildInfo`, verified on 1.60).
- Info bar: durability shows an overall verdict plus the lowest item and a per-slot list,
  `/mui infobar dura` prints the live readings, and the slot table follows `InventorySlotId`
  (17 = off-hand, 18 = ranged; 15 was the cloak).
- Info bar: clicking the money / currency cell again closes the bags, the per-second refresh is
  one shared 1s tick, and the bar no longer eats mouse input across the whole screen width.
- Nameplates: turning the module off now walks Blizzard's own plates independently and reports
  what it restored; a restore is only marked failed when `SetAlpha` was really refused.
- Merchant: empty slots no longer get a plate and a quality border.
- Tools: `/mui compat legacy` lists what is left of the old global families, and a new
  `asserted-api-audit` gate checks every "this API does not exist" note in the code against the
  local API snapshot - two of them (GetPetActionInfo, LFGParentFrame) were already wrong.

## 0.13.15 (2026-11-24)

- Nameplates: Blizzard's own nameplate is now really dimmed while ours is shown, and really
  restored when the module is turned off. The walker never ran at all - `GetChildren` returns
  multiple values rather than a table, so the loop was silently skipped.
- Skins: dropdown expand arrows are dressed again. The same multiple-return-value mistake made
  that walker throw before it reached a single button, which is why the arrows stayed Blizzard's.
- Action bars: the drop catchers now share one 10 Hz mouse poll for the whole module instead of
  one per bar - eight bars meant eighty ticks a second, forever, and none were ever unregistered.
  The shared poll detaches itself when no catcher is left, so an idle addon costs nothing.
- Action bars: slot events (`ACTIONBAR_UPDATE_USABLE` and friends) are coalesced to at most one
  full redraw per frame. They arrive in bursts during combat and each one used to repaint every bar.
- Nameplates / group frames: a name is only re-measured and re-fitted when the name, the available
  width or the font size actually changed, instead of on every single health update.
- Group frames: a roster change now schedules one re-stagger chain (0.05 / 0.3 / 1.0 s) instead of
  three full refreshes per event, and each refresh asks for dead / connected state once per unit
  rather than twice.
- Info bar: the durability and currency blocks debounce event bursts by 0.25 s. Both recompute in
  bulk (about 110 bag slots, up to 400 currency rows) and their events arrive in strings.
- Tooltip: anchor placement keys are built from reused numeric tables instead of three
  `string.format` calls every frame.

## 0.13.14 (2026-11-23)

- Nameplates: debuffs now come from Blizzard's own aura container and show only auras cast by
  you. The row sits above the name, left-aligned, grows right then up, and uses the same
  24x18 rectangular crop as the target-frame auras.
- Nameplates: cast-bar countdown, health colour and the "casting on you" cue now use the
  client's own engine bindings, so they keep working while secret values are locked down.
- Group frames: the raid frames sit to the right of the minimap with 48px units so all eight
  groups fit; party frames stay hidden while you are in a raid. Narrow raid units show the
  first three characters of a name instead of compressing it into an unreadable squiggle.
- Group frames: clicking a member re-suppresses Blizzard's newly created target-highlight
  regions, so the stray yellow box no longer appears next to the minimap.
- Action bars: the drop catcher no longer writes to its protected button while in combat,
  removing the "interface action blocked" spam. Quest tracker no longer errors when dragging
  a locked header.
- Auras: engine-written icons get their texture coordinates set exactly once; addon-owned
  icons keep the existing crop driver. A new nameplate checkbox controls the aura row.

## 0.13.13 (2026-11-22)

- Nameplates / unit frames: Blizzard raid target markers now show on nameplates and on the
  target / focus / targettarget frames. The index goes straight into SetSpriteSheetCell, so
  secret indices keep rendering in combat; both can be turned off in the settings.
- BuffFrame: long and permanent buffs can be collapsed again. A "+N" button holds them,
  clicking expands and swaps in a "-" button to collapse; in combat the engine aura
  container is capped to the short-duration buffs and the count comes from Blizzard's own
  ledger, so nothing secret is read.
- BuffFrame: temporary weapon enchants (poison, sharpening stones) now stay visible in
  combat through the engine's item-enchantment slots, and aura tooltips resolve the aura by
  instance ID so the text matches the icon after sorting.
- Tweaks: two new spell-density switches (graphicsSpellDensity / raidGraphicsSpellDensity),
  both defaulting to "all", so ground spell effects render in dungeons and raids again.
- Minimap: fixed the in-instance skin gate. Map restriction is permanently active inside
  instances while the minimap itself is not protected, so the old gate left it unskinned
  and the main menu exposed.
- Skins: atlas / name strings are read-checked before comparison (secret strings in
  restricted content), the full skin pass is sliced to a 12ms per-frame budget, and the
  death recap button is skinned.
- InfoBar: durability averaging guards bag slot counts and item durability as secret values.

## 0.13.12 (2026-11-20)

- Buffs: temporary weapon enchants are now shown in their own row with icon, duration,
  charges and right-click cancellation, following the same combat rules as other auras.
- Nameplates: cast bars gain a travelling spark, an uninterruptible shield badge, a short
  red interrupt/failure flash and a pushback tail flash.
- InfoBar: numeric blocks keep a fixed width and right alignment so changing digits no
  longer shift the strip; the centre block now includes the local real-world time (HH:MM).
- Bags: category windows stack bottom-up as free space / equipment / quest / consumables /
  other / travel / materials / junk.
- Art direction: section and caption text tiers are wired up, white HUD numbers use a single
  palette key, window titles share one tier, and decorative weave / brush accents are applied
  to quest details, bank, collections and the config title. A rejected enhancement proposal is
  documented only; the shipped look stays unchanged.
- Widgets: disabled controls use a dedicated dark surface instead of a faded alpha shell,
  hover lifts fade in over 0.1s, and all animation timings come from one shared table.
- Tooltip: party and raid buttons now show unit tooltips via polling; all tooltips can be
  disabled in combat with a setting (on by default).
- Performance: dropdown/editbox deep-sweep passes, throttled arrow scans, on-demand texture
  updates, cached item quality checks, and hover fades all run through profiled drivers.
- Fix: secret item links and atlas/name strings are now read-checked before comparison,
  resolving combat-time errors in the LFG group window and related skin passes.

## 0.13.11 (2026-11-19)

- Config: the settings panel is now paginated -- one page per main-menu entry, with a
  fixed 440x620 window and per-page scrolling instead of one long scroll. Row heights
  and widths come from a single design-token table, and hand-drawn accents (dividers,
  carets, scroll thumb, page indicator) repaint with the theme.
- Config: removed the Atmosphere (screen vignette) module and its textures.
- Skins: world map and spell book dropdowns are now skinned (backplate plus a new
  self-drawn caret), and check/radio marks in expanded dropdown menus are tinted with
  the theme colour, including marks created while the menu is open.
- Skins: character frame -- the paper-doll puzzle background and the title art band are
  stripped, and a hairline rule is drawn under the title; equipment slot icons are
  left untouched.
- Skins: spell book / talent window -- square book tabs get the square tab treatment
  (they were wrongly routed to the round-button path), talent node square frames are
  suppressed, specialization badges get a themed ring plus a small plate behind the
  point count, and page-turn arrows are replaced with themed chevrons.
- Skins: profession window side tabs are now recognised by structural fingerprint;
  the previous object-type filter missed Frame-based tab templates entirely.
- Skins: LFG refresh/options buttons and the bag sort icon are cleaned up before
  their icons are drawn.

## 0.13.10 (2026-11-16)

- Colours: fixed the zone-change theme refresh chain. A CallbackHandler registration
  key collision (Core and the animation layer both used the library table as `self`)
  silently dropped one of the two callbacks, so map changes never repainted nor
  announced the new primary colour; the fallback zone hook was suppressed as well.
- Toast: a "primary colour changed" notice now fires on real zone shifts, and notices
  display in up to three parallel columns instead of a single lane.
- Toast: notice and warning toasts now carry icons -- an info glyph for theme changes
  and new mail (tinted with the theme highlight), a warning glyph for full bags and
  low durability (tinted danger red), matching the combat enter/leave banners.
- Skins: round icon buttons (transmog wardrobe slot navigation, spell book / talent
  page tabs) get a self-drawn dark well and a thin ring that follows hover and
  selection, using two new stencil textures.
- Skins: side tabs are unified on the Collections window look (button styling plus
  selection underline) across the character, professions, friends, quest map, legacy
  and group-finder windows; the legacy window's tabs are now skinned and kept that
  way on page switches. Functional icons are exempt from art stripping again.
- Textures: new square-line icon master set (Aurora-style, B size) and the two round
  button stencils, all shipped as BLP2 with full mip chains.
- Defaults: factory defaults now have a single source of truth in Core; new profiles
  pick up the revised values while existing saved variables keep their own settings.
- Fixes: colour readability guards, secret-value read checks, icon vertex-colour
  resets and scheduler diagnostics lookups hardened throughout.

## 0.13.9 (2026-11-15)

- Colour readability: a configurable minimum-contrast control (default 1.8) lifts
  health-bar fill and plate separation on bright zones such as Tanaris; the River-forest
  default palette is left untouched.
- Unit frames: positions are locked by default (`/mui unlock` or the options checkbox
  to move them), and zone changes repaint health / resource / empty-slot colours instead
  of only refreshing numbers.
- Group finder: the LFG eye and the minimap queue status share one animated glyph badge.
- Library sync: vendored LibMonetColor 1.3.0 lets the state layer consume the
  contrast-adjusted palette, so dynamic borders match static frame borders.

## 0.13.8 (2026-11-14)

- Look & feel: panels are noticeably more see-through (window fill 0.96 -> ~0.58,
  content wells -> ~0.40) and the border hairlines are finer. Large surfaces get a
  subtle glass edge (1px top highlight + 1px bottom shadow) instead of reading as
  flat grey slabs.
- Text hierarchy: window titles are one step larger and use the theme's signature
  colour; body text and secondary/caption text now sit on distinct tiers.
- Spacing: our content plates are inset (2-4px) so panels, cards and list rows get
  a visible gutter instead of merging into one block. Blizzard layouts are not moved.
- Vanilla group finder (Looking For Group): interior art, category rows, role
  buttons, side tabs, dropdown chevrons, search/filter buttons and scroll bars are
  skinned; the leader/guide role got its own icon.
- Professions: content wells for the overview cards, the recipe list and the detail
  pane; the selected recipe row is marked with the diagonal weave; side tabs follow
  the character window.
- World map + quest log (merged window): the quest pane interior is skinned --
  side tabs, quest rows, search box and the remaining log backgrounds.
- Friends / social window: side tabs unified with the character window, the stray
  plate that floated outside the window removed, recruitment and card decorations
  cleared.
- Character window: azerite and enchant glows, the PvP side bar and the transfer
  log backgrounds are cleared.
- All windows: one shared list now clears the generic metal-frame / inner-frame /
  divider family, which previously survived on every window.
- Fixes: a crash when a polled callback unregistered itself (`attempt to index
  local 'cb'`); role icons no longer disappear after skinning; 10 frame names that
  do not exist in this client were removed from the diagnostics.

## 0.13.7 (2026-11-12)

- Skins (regression fix): decorations that were "cleared but came back" after
  page switches, maximize/minimize or re-rendering are now re-applied on every
  refresh instead of hidden once. Affected windows: character window (paper
  doll and reputation pages), spell book and talent window, world map.
- Character window: the skin now reaches deeper -- equipment slot backdrops,
  the outer metal frame art and the divider lines are cleared, while the
  paper-doll background artwork and our own dark plate stay visible.
- Spell book / talents: pages keep a faint paper tint instead of going fully
  black; the talent tree artwork is untouched. Newly learned spells and tab
  switches get skinned as well.
- World map: the border decorations stay cleared when maximizing/minimizing,
  and the close button is visible again (a container-level fade was swallowing
  it).
- Chat: fixed the input box border not following the channel color when
  switching chat types (a dead frame name made the lookup miss).
- Colors: the fallback palette (used for maps without color data, or with the
  color engine disabled) is now derived from the Helin (河林) environment
  instead of neutral grey / warm ochre tones.
- Unit frames: fixed a white frame flashing when joining a group while in
  combat, and a one-shot notice row for that case.
- Skins: texture detection now also recognizes `file=` art paths, keeping
  functional icons exempt from skinning.

## 0.13.6 (2026-11-11)

- Mailbox: fixed the parchment stationery background staying visible on the
  read-mail and send-mail pages. It is now cleared like the rest of the
  window, and stays cleared while the mailbox is open.
- Skins: removed obsolete frame entries that do not exist on this client
  (legacy chat-channel popups and the legacy auction house). The auction
  house entry in the Skins settings is gone because it never matched
  anything on this client; skinning the current auction UI is planned for a
  later release.

## 0.13.5 (2026-11-11)

- Chat input: new idle state with three modes (Settings -> Skins -> "input box
  idle state"): Fade (new default -- dims to 25% after 3 s idle, back to full on
  focus), Hide (the previous auto-hide behavior) and Always shown. Switching
  takes effect immediately, no reload needed.
- Chat tabs: fixed a regression where clicking a tab focused the input box
  instead of switching windows (introduced together with the fade mode; the
  input box now yields every click on the tab strip, including while typing).
- Settings panel: dropdown rows now use the same chevron artwork as the rest of
  the UI instead of a font glyph.
- Old-style dropdown menus: submenu arrows are now skinned with the same
  chevron (the last batch of stock Blizzard art in the coverage ledger).
- Sliders: skinned everywhere, including lazily created windows (e.g. the
  Blizzard chat opacity slider).
- Bags & Bank: the title-row tool buttons (Sort / Deposit All / Slot
  Management) are now compact icon-only buttons.
- World map: the close button is now actually skinned (the previous global
  name does not exist on this client).
- Gossip: the "Goodbye" button is now skinned (it sits two levels deep, past
  the one-level deep scan).

## 0.13.4 (2026-11-11)

- Chat frame: the outer plate is now exactly as tall as the minimap, with its
  top edge on the minimap's top edge. The tab row and the input box moved out of
  the frame body and now ride on the top border.
- Chat frame: tabs and input box share that strip. While the input box has focus
  it is raised above the tabs (and its own backdrop raised with it); when focus
  is lost it drops back and hides again.
- Chat frame: tab backdrop, input box backdrop and the frame plate now use one
  shared opacity and one shared border strength, so the tab block no longer
  reads as a solid slab next to a hollow frame. Blizzard's own dark plate plus
  its eight border textures on the chat frame are faded out too -- they were
  stacking roughly 0.25 extra opacity on top of ours, which is why the frame
  body looked denser than the tabs sitting on it.
- Chat frame: the native menu / channel / minimize buttons, the "quick join"
  social button and the text-to-speech button now follow the same show/hide
  rhythm as the tabs, so nothing is left floating beside the frame when idle.
  They are click-through while hidden and fade back in together with the tabs
  when you hover the chat frame.
- Chat input: fixed the channel color and the hidden backdrop not taking effect
  in game (an internal call used a dot call on a colon method, so it always
  evaluated to nothing).
- TOC: the version file is deployed along with the code again, so the in-game
  version number matches the release.

## 0.13.3 (2026-11-11)

- Chat tabs: tabs now fade in only while the chat frame is hovered and fade
  out two seconds after the mouse leaves, so the tab row no longer takes space
  when idle. The fade duration is configurable.
- Chat tabs: tab text uses three configurable colors (unselected / selected /
  unread-flash) instead of a single border color.
- Chat input: the edit box border follows the active chat channel color
  (say / party / guild / channel N) and updates immediately when you switch.
- Chat input: the box can auto-hide (on by default). It folds away when idle
  and pops up in the top band when you press Enter or click the chat frame; it
  can be turned off from the options panel. When auto-hide is off, the box can
  sit either at the top or at Blizzard's native bottom position.
- Chat windows: dynamically created temporary windows (numbered above 10, e.g.
  whispers opened in a new window) are now skinned like the main windows.
- Tweaks: removed a settings entry for a loot-range option that no longer
  exists.

## 0.13.2 (2026-11-10)

- Tooltips: fixed tooltips occasionally appearing on top of the minimap when
  "above minimap" anchoring was selected. Blizzard re-anchors GameTooltip on
  every show, so the anchor is now read back each frame and reclaimed whenever
  another writer touched it. A temporarily unavailable minimap panel pins the
  tooltip to absolute screen coordinates instead of following the cursor.
- Anchors: fixed target-of-target placement, and fixed windows drifting to the
  screen edge when a module such as the minimap or quest tracker is disabled.
  Hidden anchor panels now fall back to the correct parent and self-heal.
- Startup: a new Init layer aligns the default chat frame's bottom edge with
  the action bar by saving a separate Edit Mode layout named "MonetUI".
  Blizzard presets and existing custom layouts are never modified; check with
  `/mui init status|run`.
- Currency: gold is always tracked by default; other currencies are opt-in via
  the right-click watch list and its suggestions. The bag title row now draws a
  compact icon plus a short amount (e.g. `35g`) with full values on hover, so
  many tracked currencies still fit. Toggle with `/mui bags currency icons on|off`.
- Category bags: fixed the B key failing to close the bags after enabling
  "show currencies on backpack" in Blizzard's own options.
- Info bar: the durability block is now hover-only and shows average durability;
  clicking it no longer opens the character panel.
- Release builds no longer ship developer diagnostics or dev-only slash
  commands. Local and repository builds keep them.
- Addon version is now read from the TOC instead of being hard-coded.

## 0.13.1 (2026-11-09)

- Group frames: fixed a fallback bug that could make the frames disappear when
  their anchor panel was hidden or not yet laid out. Anchors now fall back to
  absolute screen coordinates with the correct parent, and self-heal when the
  resulting frame would land off-screen.
- Position correction: only the **raid** frame is anchored to the left of the
  minimap panel (14-unit gap, vertically centered). The **party** frame keeps
  its original screen position. `/mui groupframes minimap` now moves the raid
  frame only; `/mui groupframes defaults|reset` restores both;
  `/mui groupframes status` writes an anchor / visibility report to
  `MonetUIDB.groupReport`. Saved positions matching the old 0.13.0 default are
  migrated once; player-dragged positions are never overwritten.
- Category bags: added a "Sort" button to the "free space" title row
  (`C_Container.SortBags`, skipped in restricted windows), also available as
  `/mui bags sort`. The title row now stays visible even when every slot is full,
  and the watched currencies give way to the button.
- Note: the 0.13.0 entry below about *both* party and raid frames sitting left of
  the minimap is superseded by this release.

## 0.13.0 (2026-11-09)

- Info bar currency block: a fully customizable watch list. Pick currencies by
  right-clicking the block (or via `/mui infobar currency ...`), with three
  sources (backpack-flagged / custom / all), a 1-8 display cap with `+N`
  overflow, an optional zero-value switch, and compact number formatting.
  The list comes from the same character-panel currency tab data and is
  resolved by currency ID, with per-ID fallbacks when categories are collapsed.
- Category bags: the "free space" title row now shows the same watched
  currencies, auto-fitted to the available width and kept clear of the bank
  buttons. Toggle with `/mui bags currency on|off` (default on).
- Party and raid frames now sit to the left of the minimap panel, vertically
  centered with a 14-unit gap; group anchors accept named frames and fall back
  to absolute coordinates. `/mui groupframes minimap` snaps them back.
  *(Superseded by 0.13.1: only the raid frame is anchored there, and the
  fallback could make frames disappear.)*

## 0.12.0 (2026-11-08)

- Initial public release for WoW Forever (Interface 16001 / game version 1.60.1).
- Zone-driven Monet-inspired palette: 33 precisely sampled zones, offline color
  sources prioritized as official map art > wuxianwow trip captures > in-game screenshots.
- LibMonetColor-1.0 derives edge / ambient / highlight / neutral tones at runtime,
  with smooth transitions between zones and parent-map inheritance fallback.
- Modular frames and skins: unit, group and boss frames, self-drawn action bars,
  bags, nameplates, minimap, cooldowns, quest tracker, info bar, tooltips,
  window skins and more.
- Every module can be toggled independently and fully reverts to the Blizzard default.
- No hard dependencies (LibStub embedded); `/mui` slash commands; MIT licensed.
