# OpenHere — apps open where you are

A free, portable, single-file Windows tray utility that **moves every newly opened window to the monitor your mouse cursor is on**. One click to run, auto-starts with Windows if you want, and a tray toggle puts Windows back to 100% stock behavior at any moment.

Built for the 3-monitor life where everything always opened on the wrong screen.

```
   you are here                          window opens there
   ─────────────                         ─────────────────────────────
   cursor on screen 2      ──launch──▶   app appears on screen 2
   click icon on screen 1  ──launch──▶   app appears on screen 1
   tray icon ⏸ (paused)    ──launch──▶   stock Windows behavior
```

## Quick start

1. Install [AutoHotkey v2](https://www.autohotkey.com/) once:
   `winget install AutoHotkey.AutoHotkey`
2. Download `OpenHere.ahk` (or clone this repo) and double-click it. That's the whole install.
3. It registers itself to launch at Windows startup on first run (per-user Run key, no admin needed). To stop that, right-click the tray icon → **Run at startup** to untick it, or set `run_at_startup=0` in the ini.

Requirements: Windows 10/11. No admin rights. Nothing is installed; the only change outside the folder is an optional per-user Run key for autostart (untick **Run at startup** to remove it).

## What it does

- **Follows the cursor** — a new app window lands on the monitor your mouse is on. Desktop-icon launches, Start-menu launches, pinned-taskbar launches, folder windows — all covered. Windows that were already open before OpenHere started are left exactly where you had them; only genuinely new windows are moved.
- **Slot-ladder multi-monitor tiling** — OpenHere looks at the monitor under your cursor and fills the next free slot instead of stacking. Boundaries are fractions of that monitor's work area (halves and thirds only — no odd fragments), and the ladder follows the monitor's shape:

```
   horizontal / landscape -> 2 halves (left, right) -> 2x2 -> 2x3 -> 3x3   (2, 4, 6, 9 slots)
   vertical / portrait    -> 3 full-width thirds (top, middle, bottom) -> 2x3 -> 3x3

   fill order, horizontal -> down each column first: TL, BL, TR, BR
   fill order, vertical   -> across each row first:  TL, TR, BL, BR

   empty horizontal monitor -> first window takes the LEFT HALF, second the right half
   empty vertical monitor   -> first window takes the TOP THIRD, then middle, then bottom
   full-width PDF on a row  -> still a 2x3/3x3 grid; the other cells stay available
```

  The grid is picked from that ladder by matching the windows already on the monitor (work area only — taskbar excluded); an empty monitor starts at the first rung. A window spanning several slots (a full-width player) keeps the finer grid instead of collapsing it. The target monitor is always the one your **cursor is on** (or a `monitor:N` rule). Per-app rules still win. A maximized newborn is snapped into a free cell too. Toggle tiling any time: tray → **Snap into empty space**, or `placement=snap|center` in the ini.

  **When the monitor is full**, OpenHere does not drop a new window on top of the others:

  - up to **9 windows** on a monitor, a new window splits a window in half — the leftmost one on a horizontal monitor (so the first half gets halved), the top one on a vertical monitor. Browsers are only split by other browsers — other apps never take a browser's space.
  - if nothing can be split, the new window goes into the first empty gap at about **1/8 of the monitor's area**, with a gap around every existing window so their title-bar buttons stay clear.
  - past 9 windows, OpenHere switches to the overlapping fallback.
  - Split and small-window placements are not re-asserted, so the window stays where it was put instead of bouncing while an app restores its own geometry.
- **Preserves state** — maximized windows re-maximize on the target monitor; fullscreen borderless windows are moved whole; owned dialogs (Save As…) keep following their parent app. When you maximize a tiled window and restore it, OpenHere puts it back into a free slot instead of leaving the app's restored size floating over the grid.
- **Fights back gracefully** — apps that restore their own saved geometry on startup (browsers, Office) get re-asserted a few times, then OpenHere concedes and you can pin them with a rule.
- **Agent test windows stay out of the way** — windows opened by a coding agent (Playwright browsers, test terminals) are detected through their parent-process chain, placed small on the least crowded monitor, and put behind the active window. Permission prompts and "extract file" dialogs are left alone. Configure it under `[agent]` (`quiet=0` disables it, `procs=` sets the agent process names). Agents can write commands to `openhere.agent.cmd`, one per line: `quiet on|off`, `quiet proc:<name> on|off`, `top|bottom|below|above|focus|snap <match>`, `group <match>…`, `vdnew`, `vdmove <index> <match>`, `vdremove <index>`. A match is `proc:<name.exe>`, `pid:<n>`, or a title substring. `below`/`above` place windows just under/over your current foreground window. The `vd*` verbs manage virtual desktops without switching the one you're on (see Virtual desktops below): `vdnew` creates a desktop (appended at the end), `vdmove 2 proc:Code.exe` sends a window to desktop index 2 (0-based, Task View order — new desktops append, so track the count or read the GUID `vdnew` logs), `vdremove 2` deletes a desktop and refuses the current one. The full agent contract — background-only operation, virtual-desktop semantics, grouping on parked desktops, computer-use and RAM-hygiene rules — is in `docs/AGENT-GUIDE.md`.
- **Respects the shell** — taskbar, Start, search, Action Center, IME and XAML content-island ghosts are never touched.

The tray icon is OpenHere itself: **left-click it to pause/resume**. The state color is shared everywhere — **green = on, red = off** — on the tray icon and on the `OpenHere.lnk` desktop shortcut (created on first run, launching the app; its icon swaps files on every toggle so the color is always current). Right-click the tray icon for the full menu.

## Grouping (v0.3)

Press **Ctrl+Alt+G** to enter grouping mode: click the windows you want to group (a translucent highlight marks the selection, click again to unselect; selection clicks are swallowed, so they never reach the windows), then press **Ctrl+Alt+G** again to confirm. The members stack into one cell — unsnapped ones get snapped by construction — with a floating **tab bar** across the top of the cell: click a tab to switch windows, arrows appear when there are more tabs than fit (10+ on a half-cell, titles truncated), and the bar stays visible while the group exists (`bar_visibility=foreground` in the ini makes it show only while a member is the foreground window). The bar follows the stack if it moves; dragging one member out of the cell removes it from the group. Pressing **Ctrl+Alt+G** on a group member re-enters grouping to add/remove members live. Groups dissolve automatically when fewer than two members remain, and minimized members are restored on dissolve. Esc cancels grouping mode. **Ctrl+Alt+Right/Left** cycle the speaker within the foreground window's group.

The vocabulary is borrowed from [agent-bus](https://github.com/tototofu123/agent-bus): a group is a *room*, members join by clicking, and one member is the *speaker*. `mode=minimize` in the ini makes the previous speaker minimize on switch instead of stacking.

Two more hotkeys:

| Hotkey | Action |
|---|---|
| **Ctrl+Alt+O** | Enable/disable the whole app (same as the tray toggle) |
| **Ctrl+Alt+S** | Snap the active window into the next free cell of its monitor |
| **Ctrl+Alt+T** | Flush drifted grid windows on the current monitor into place |
| **Ctrl+Alt+Up/Down** | Raise/lower the active window one step in the z-order |
| **Ctrl+Alt+W** | Window switcher: all manageable windows grouped by monitor, arrows + Enter (or double-click) to focus |

### Protected monitors (v0.4)

A monitor already fully occupied is **not tiled over**:

- a **fullscreen or maximized** window covering ~95%+ of the monitor protects it;
- a **media player** (VLC, mpv, Media Player, Spotify…) covering 70%+ of a monitor protects it — your video never gets buried;

A new window on a protected monitor is still placed on **the monitor under your cursor**, at its own size, so it never disappears onto a different screen. It just isn't snapped into a grid cell or force-reasserted.

Extra media process names can be added under `[media]` in the ini. Browsers playing windowed video can't be detected (no reliable signal) — fullscreen video in a browser is covered by the fullscreen rule.

Hotkeys are configurable in `[grouping]` of the ini (`^` = Ctrl, `!` = Alt, `+` = Shift).

### Tray menu

| Item | What it does |
|---|---|
| **Enabled** ✓ | Master switch. Unchecked = OpenHere does nothing at all; Windows behaves exactly stock. |
| **Run at startup** | Adds/removes the per-user Run-key entry that launches OpenHere with Windows (on by default). |
| **Edit rules…** | Opens `openhere.ini` next to the script. |
| **Reload rules** | Re-reads the config without restarting. |
| **Quit** | Fully exits. |

### Config (`openhere.ini`, auto-created on first run)

```ini
[general]
enabled=1              ; the tray toggle writes here
placement=snap         ; snap = fill the next free slot | center = always center
run_at_startup=1       ; register a per-user Run key so OpenHere starts with Windows

[rules]
; per-app rules win over the global behavior:
;   never        = this app keeps Windows' own placement memory
;   cursor       = follow the cursor (the default anyway)
;   monitor:N    = pin this app to monitor N (1-based, Windows display settings order)
; vlc.exe=never
; obs64.exe=monitor:2

[selfmanaging]
; apps that arrange their own window (Task Manager, Performance Monitor)
; are placed once and then left alone
processes=taskmgr.exe,perfmon.exe,resmon.exe,procmon.exe,procexp.exe

[spawns]
; apps that open a new window from the running instance (Windows Terminal
; does): the new window stays with the app instead of following the cursor
processes=windowsterminal.exe,wt.exe
```

The override model is layered on purpose: **on** = OpenHere intercepts new windows before Windows' default placement matters; **paused** = literally no code runs; **per-app rules** = Windows' own per-app memory wins for that app. No Windows setting is ever modified — there is nothing to undo.

## How it works, in one breath

Windows tells us when a top-level window shows (`SetWinEventHook`, `EVENT_OBJECT_SHOW`). We check the window is real — top-level, visible, unowned, not cloaked (`DWMWA_CLOAKED`), not a tool window, not shell/UI-island plumbing — find the cursor's monitor (`MonitorFromPoint`), and quietly `SetWindowPos` (no activation, no z-order change) into that monitor's work area. The whole script runs per-monitor-DPI-aware, which is what makes mixed-scale monitor setups land correctly.

Virtual desktops (Task View) need no configuration: windows on other desktops are detected — via the public `IVirtualDesktopManager` COM interface when available, cloaking otherwise — and left alone entirely (no placement, no occupancy, no retry churn). Placement on each desktop is independent; switching desktops never moves windows across. Agents can also enumerate, create, and remove desktops and move windows between them **without switching the visible desktop** (`vdnew`, `vdmove <index> <match>`, `vdremove <index>` in the agent command file), via the internal ImmersiveShell interface on Windows 11 24H2+ (builds 26100–26399); elsewhere those verbs no-op with a log line. `vdremove` refuses to remove the desktop you're looking at.

Two filters proved load-bearing during testing: cloaked-ghost filtering (modern Windows creates invisible UWP/XAML windows constantly) and a deferred title check (Win11 Notepad shows its window before setting its title, so it gets one 400 ms retry instead of being rejected).

Dragging a window highlights the cell it will land in. Dropping it on a free cell snaps it there; dropping it on a taken cell halves that cell's window along its longer edge and puts the dragged window in the half under the cursor. On a portrait monitor that turns two stacked full-width windows into a side-by-side pair — drag the middle window onto the top one and the top row splits left/right. The highlight is click-through, so it never swallows the click that ends the drag.

Some apps refuse to shrink below their own minimum size — a Chromium-based app that wants 800 px will not fit in a 720 px half of a 1440 px portrait monitor. When that happens, the constrained window keeps its size and its partner gives up the space, so the pair still fits inside the original slot instead of overlapping.

### Keeping windows still (v1.0.2)

Windows that bounce usually share one cause: OpenHere and the app both think they own the window's geometry. Three rules keep the two from fighting:

- **A window is placed once.** Browsers fire a second `SHOW` when the first tab paints, when a popup closes and when the window comes back from the taskbar. That second event used to move the window into the next free cell, so it hopped across the screen. Now the second event is ignored and the window keeps its slot.
- **The hold is short.** Apps that restore their own size get one or two corrections, checked at 1.2 s, 2.7 s and 4.7 s after the placement. The old code kept pulling for eight seconds, which is what "bouncing and readjusting" looked like. A window that the user moved to another monitor is never pulled back.
- **The taskbar button follows on its own.** A cross-monitor `SetWindowPos` moves the button to the other taskbar, background windows included. OpenHere used to round-trip the window with `Win+Shift+Right` and `Win+Shift+Left` to force it; the window visibly jumped to the other screen and back, and those key presses landed in whatever app had the focus.

The automatic tidy follows the same rule: it only touches windows OpenHere placed itself, and never the window you are working in. Windows you arranged by hand stay where you put them.

### Expanding a window (v1.0.3)

A tiled window that you expand used to jump back: the hold that guards against apps restoring their own size also un-maximized your window and dropped it into its cell, so maximizing took three attempts. The same hold undid a window you widened by dragging its edge.

Now the hold never fights you:

- **A maximized window stays maximized.** OpenHere does not un-maximize anything. Restore it and it goes back into its slot, as before.
- **A window you are resizing is yours.** While the mouse button is held and the window's shape changes, that change came from you. The hold on that window is dropped and the size you gave it is remembered.
- **A drag to the top of the screen keeps the maximize.** Dropping a window on the top edge used to snap it back into a cell; it now stays maximized, and the slot it had is kept for the later restore.

### Filling what is left over (v1.0.4)

The slot ladder fills a screen one cell at a time, but the space that is left over is not a cell — it is the empty part of the screen. With three windows arranged as two side by side on top and one in the middle, the bottom row is one 1/3 slot, and the fourth window used to get 1/6 of it because the leftover was handed out cell by cell.

Now the empty part is one region:

- **A new window fills the whole empty region — when that region is a real slot.** An empty bottom row is one 1/3 slot and merges into a single region. Free cells only merge when the merged rectangle is exactly a slot of some rung of the ladder: the right column of a portrait screen is no rung's slot, so the next window takes the top-right cell instead of the whole right side.
- **The first rung still fills one cell at a time.** An empty landscape screen still gives the first window the left half and an empty portrait screen the top third — that is the base layout, not leftover space.
- **Dropping a window into an empty part fills that part.** The blue highlight shows the region the window will take — a whole bottom row when the row is one slot, one cell when it is not — instead of always halving it. Dropping on a window that is already there still splits that window in half, so two stacked full-width windows can become side by side.
- **Stopping picks the fine slot; moving always takes the band.** A direct drag — fast, slow, or a small nudge — lands the whole band (a 1/3 row on a portrait screen, a 1/2 on a landscape one). Only really stopping, cursor held still for a moment (the highlight switches live), takes the fine half of the band under the cursor (1/6 portrait, 1/4 landscape) — which is how a 1/3 window shrinks to 1/6 inside its own band, and moving again grows it straight back. A super-fast flick toward a screen edge works too, with no stop needed: flick left/right on portrait (top/bottom on landscape) and the fine half on that side is the target, mid-flick. If that half is already taken and the other half of the band is free, the window takes the free half instead of splitting anyone. The stop time is `dwell_ms` and the flick speed is `fast_speed` under `[dragging]` in the ini (defaults 400 ms / 2500 px/s).

### Apps that arrange themselves (v1.0.4)

Two kinds of app fight a window manager, and OpenHere now leaves both alone:

- **Apps that resize themselves** (Task Manager, Performance Monitor) are placed once and then not held and not tidied. OpenHere and the app no longer take turns pulling the window back.
- **Windows an app opened from its running instance** (Windows Terminal opens a second window that way) stay with the app: the new window goes to the screen where the app's other window is, instead of following the cursor onto another screen and scattering the app's windows. The main screen is found at runtime — the one carrying the primary taskbar — so this works on any machine.

Both lists live in `openhere.ini` (`[selfmanaging]` and `[spawns]`), so they can be changed without touching the script.

## Testing

`tests/` contains a PowerShell harness that places the cursor on a chosen monitor (geometry-based, since `EnumDisplayMonitors` order is not stable), launches an app, and asserts which monitor the new window landed on:

```
Test A  notepad follows cursor to each monitor .............. PASS
Test B1 rule notepad.exe=monitor:1 pins while cursor elsewhere  PASS
Test B2 rule notepad.exe=never respected ..................... PASS
Test B3 enabled=0 — stock Windows, untouched ................. PASS
Test C  explorer folder window (CabinetWClass) follows ....... PASS
```

Visual verification was done with per-monitor screenshots. Known benign quirk: Win11 Notepad spawns a few internal host windows (class `Notepad`) at startup that follow along invisibly — they land on the same monitor as the real window and are never seen.

## Source layout and building (v1.0.0)

The source is split so each concern can be changed on its own:

```
src/OpenHere.ahk      globals, constants, startup sequence, hotkeys
src/lib/win32.ahk     monitor/window geometry DllCall wrappers
src/lib/config.ahk    config file, logging, autostart registration
src/lib/grid.ahk      slot ladder, grid detection, occupied cells, split targets
src/lib/agents.ahk    agent parent-process detection and quiet placement
src/lib/placement.ahk window eligibility, MoveToMonitor, watchdog, event hook
src/lib/restore.ahk   maximize/fullscreen restore re-placement
src/lib/drag.ahk      live drag tracking and blue cell highlight
src/lib/tray.ahk      tray menu, icons, desktop shortcut
src/lib/groups.ahk    group mode, overlays, tab bar
src/lib/taskbar.ahk   taskbar button refresh, snap-active, tidy-now
dist/OpenHere.ahk     generated single-file release (what the download page serves)
```

After editing any module, rebuild the portable script and check both forms:

```
powershell -NoProfile -ExecutionPolicy Bypass -File tools\build-single.ps1
AutoHotkey64.exe /ErrorStdOut /validate src\OpenHere.ahk
AutoHotkey64.exe /ErrorStdOut /validate dist\OpenHere.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-grid.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-drag-split.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-bounce.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-drag-live.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-region-live.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-restore.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-groups.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-agents.ahk
AutoHotkey64.exe /ErrorStdOut tools\test-switcher.ahk
```

`tools/test-restore.ahk` checks that dead windows are pruned from the restore watcher without an error.

`tools/test-grid.ahk` checks ladder defaults, slot detection with a full-width bottom window, the browser split rule, and the free-space regions. `tools/test-drag-split.ahk` checks which half a drop takes on portrait and landscape cells, and that empty or tiny cells are never split. `tools/test-bounce.ahk` checks that a placed window is never placed again, that the hold is short and bounded, that a hold queued while the queue drains survives, that the automatic tidy leaves your own windows alone, and that an app that arranges itself is left alone. `tools/test-drag-live.ahk` drives the split against two real top-level windows, one of which refuses to shrink below 800 px, and checks that it keeps its width while its partner gives up the space. `tools/test-region-live.ahk` drives the placement against real windows: the newcomer takes the whole free region, and a window the running instance spawned stays on the screen of the app's other window. All write results to `%TEMP%` and exit non-zero on failure.

AHK v2 refuses to load a script that calls a function defined nowhere, even inside a function body that never runs. A test harness that includes one module must therefore stub every function the other modules call, or it fails to load with an error dialog.

The AHK launcher is a GUI program, so a shell that waits for it needs `Start-Process -Wait`; `AutoHotkey64.exe script.ahk` on its own returns before the script has written its result file.

## Known limitations

- The `Win+S` search panel is shell UI (`SearchHost.exe`) and is deliberately excluded in v0.1. Tip: on Windows 11 the search panel opens on whichever monitor's taskbar you click it from — use the taskbar search box on the screen you want.
- Apps launched **minimized** are left alone.
- With a maximized window covering the monitor there is no free cell to fill, so new windows are centered — close or unmaximize the big one and snapping resumes.
- A standalone `OpenHere.exe` (via Ahk2Exe) is still pending — the compiler's CLI mode misbehaves on the dev machine, so OpenHere ships as a script, which AutoHotkey runs natively with one click.

## Roadmap

- **v0.4** — compiled single-exe distribution, GitHub Release download, icon.
- **v1.0.0** — modular source, single-file release build, slot ladder, restore re-placement, taskbar button fixes. Done.
- **v1.0.1** — drag-to-split, click-through drag highlight, minimum-size aware splits, popup-bounce cooldown. Done.
- **v1.0.2** — one placement per window, short bounded holds, no taskbar round trip, tidy that leaves your windows alone. Done.
- **v1.0.3** — a maximized window stays maximized, a window you resize keeps your size, a drag to the top keeps the maximize. Done.
- **v1.0.4** — leftover space is filled as a region, apps that arrange themselves are left alone, spawned windows stay with their app. Done.
- **v1.0.5** — audit fixes: region merge never swallows an occupied cell, group tabs and the watchdog no longer wedge, paused means paused for drags, hand-resized windows are left alone, restore follows the window's current monitor, the tray toggles once per click, and the build fails loudly instead of shipping a broken single file. Done.
- **v1.0.6** — drag sizing by stopping: a direct drag always takes the whole band (1/3 portrait, 1/2 landscape), really stopping mid-drag takes the fine half (1/6 / 1/4), and dropping on a covered half splits the band-spanning owner so a half-window can grow back to a full band. Done.
- **v1.0.7** — dropping onto a maximized or fullscreen browser no longer squeezes the dropped window into a 320px stick: the partner is left untouched and the dropped window occupies its half over it; automatic splits that would sliver a newcomer fall back instead. Done.
- **v1.0.8** — audit round 3 and drag polish: cursor-owner split selection, dwell clock at drag activation, warmup destroy hook, taskbar focus guard; free regions pick the largest fully-free ladder slot (the middle band is reachable again as 1/3), and a super-fast flick toward a screen edge takes the fine half on that side. Done.
- **v1.1.0** — grouping revival (bar follows the stack, swallowed selection clicks, Ctrl+Alt+arrows cycling, live membership editing), agent control v2 (`below`/`above`/`focus`/`snap`/`group` commands, proc/pid matching, raise/lower hotkeys), virtual-desktop awareness via IVirtualDesktopManager, and a window switcher overlay (Ctrl+Alt+W). Done.
- **v1.2.0** — groups persist across restarts, drag group tabs to reorder, per-monitor placement presets, runtime-generated tray icons for standalone downloads, CI validation. Done.
- **later** — experimental shell-surface following (Start/search).

## Origin

This is [idea 032](https://github.com/tototofu123/ideas) — *"the window goes to the human, not the human to the window."* The only existing tool with this exact behavior is a paid feature (DisplayFusion Pro's Triggers); the free options cover slices of it (FancyZones, Open-Shell). OpenHere is the small, free, maintained thing that does exactly one job.

## License

MIT — see [LICENSE](LICENSE).

---

Lai Man To, AI engineer, Hong Kong. HKUST Computer Engineering and AI, graduating spring 2027.

- Portfolio: https://tototofu.com
- Portfolio: https://lai.codes
- Projects hub: https://tototofu123.github.io/
