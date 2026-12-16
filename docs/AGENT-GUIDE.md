# OpenHere agent guide

How agents drive OpenHere without disturbing the person at the keyboard.
This file is the contract; everything in it is implemented and tested.

## Rule 0: never hijack the screen

The user's visible desktop is theirs. Agent work must not:

- switch virtual desktops (no Win+Tab, no Win+Ctrl+arrows, no Task View automation),
- move the mouse or synthesize clicks/keystrokes against the visible screen,
- steal focus, raise windows, or leave floating UI on the visible desktop.

Work happens in the background instead: windows are *parked* on other
virtual desktops, arranged by rect, and driven through APIs. The user
inspects results only when they choose to switch over themselves.

## The command file

Agents write commands to `src\openhere.agent.cmd` (next to the running
`OpenHere.ahk`), one verb per line. OpenHere polls the file from its
watchdog, rename-consumes it (appends during a read are not lost), and
logs every command to `src\openhere.log`. Writing the file is the only
interface an agent needs for window management.

A `<match>` is one of:

- `proc:<name.exe>` — process name, exact, case-insensitive
- `pid:<n>` — process id of the *window* (beware launcher processes:
  e.g. Windows 11 Notepad's `notepad.exe` stub forwards to a different
  host PID; `proc:` or title is safer there)
- any other text — case-insensitive title substring

### Verbs

| Verb | Effect |
| --- | --- |
| `quiet on\|off` | park agent-launched windows small, behind the foreground window |
| `quiet proc:<name> on\|off` | per-process override of the above |
| `top <match>` / `bottom <match>` | raise / lower matched windows in z-order |
| `below <match>` / `above <match>` | place just under / over the current foreground window |
| `focus <match>` | activate the first match (this one *does* take focus — use sparingly) |
| `snap <match>` | tile into the next free grid slot on its monitor |
| `group <match> [<match>…]` | stack 2+ matched windows into one cell with a tab bar |
| `vdnew` | create a virtual desktop, without switching to it |
| `vdmove <index> <match>` | move matched window to desktop `<index>`, without switching |
| `vdremove <index>` | delete desktop `<index>`; refuses the current desktop |

Result lines land in `openhere.log` prefixed with `agent …`, e.g.
`agent vdmove: window 12345 -> desktop 2 ok=1`. When a command cannot
be applied it logs why (`bad desktop index …`, `failed …`) instead of
throwing. Check the log to confirm effect; never assume.

## Virtual desktops without switching

`vdnew` / `vdmove` / `vdremove` use the internal ImmersiveShell
virtual-desktop interface (`IVirtualDesktopManagerInternal`), because
the public API can neither enumerate desktops nor move another
process's window. Supported on Windows 11 builds 26100–26399
(24H2/25H2/26H2); elsewhere the verbs log `failed` and do nothing.

Semantics agents must respect:

- Indexes are 0-based in Task View order. `vdnew` appends at the end
  and logs the new desktop's GUID (`agent vdnew: {…}`). Track the
  count yourself, or derive indexes from enumeration order.
- Moving a window changes its desktop only. It keeps rendering and
  running; only pixel-level mouse/keyboard interaction would require
  switching there, which agents must not do (Rule 0). Drive parked
  windows through API-level means (their own automation interface,
  UIA patterns, files/IPC) instead.
- Windows on other desktops are invisible to placement: OpenHere
  excludes them from occupancy and never tiles, holds, or fights them.
  Agent *matching* is the opposite: it enumerates every top-level
  window including cloaked ones, so parked windows can be addressed
  directly by `vdmove`/`group`/`snap` from the command file.
- `vdremove` never removes the desktop the user is looking at. To
  clean up a demo desktop: move its windows home (or close them)
  first, then `vdremove` it. An empty non-current desktop can also be
  closed by the user in Task View.

## Grouping, including on background desktops

`group` stacks the matched windows into one cell (the speaker's grid
cell, or its current rect if no grid applies) and shows a tab bar.
Last match is the speaker. All members size to the same rect; the
speaker is what you see.

Grouping parked windows is safe by construction:

- Formation only repositions windows (`SetWindowPosRect`); it never
  activates, focuses, or raises them.
- The tab bar is moved to the members' virtual desktop after every
  render (`RenderBar`), so it can never appear on the user's screen.
- If a member is dragged out of the cell it leaves the group; if the
  whole stack moves together the group (and bar) follow. Below two
  members the group dissolves and minimized members are restored.

Interactive grouping (`Ctrl+Alt+G`, click to select) remains a human
feature on the current desktop; agents use the `group` verb.

## Computer use

- **Browser:** use the headless Playwright MCP server (configured and
  enabled in `~/.config/opencode/opencode.jsonc`). It drives Chromium
  off-screen; the user's browser is never touched. For autonomous
  multi-step web tasks, `browser-use` (github.com/browser-use/browser-use)
  on top of the same headless model is the usual next step.
- **Desktop apps:** there is no supported way to pixel-drive a window
  on a background desktop, and switching the user over to do it breaks
  Rule 0. Options, in preference order: the app's own API/automation
  interface; UIAutomation control patterns (pywinauto/FlaUI) against
  the parked window; or a VM (the setup every serious computer-use
  framework — Cua, Agent S, Anthropic/OpenAI CUA references — uses,
  precisely so the host screen is never commandeered).
- Screenshots an agent takes only ever show the *current* desktop.
  A parked window's absence from a screenshot is expected, not a
  failure; verify placement via the log and the `vd*` result lines.

## RAM hygiene

Each agent tool batch spawns helper trees (MCP servers, browsers)
under the long-lived OpenCode service, and dead batches never exit.
Before heavy local work, run the sweep from the repo root:

```powershell
.\ensure-ram.ps1                 # kill helper trees idle >10 min
.\ensure-ram.ps1 -DryRun         # list only
.\ensure-ram.ps1 -TargetFreeGB 12
```

The script never touches Strata (its memory is the loaded model, by
design), OpenCode itself, live shells, or trees still gaining
processes. Killed helpers respawn on demand.

## Cleanup duties

Agents that create desktops, groups, or parked windows clean them up
(move windows back or close them, `vdremove`, ungroup) unless the
user asked for the arrangement to stay. The demo arrangement this
guide shipped with — a fresh desktop holding low-memory windows, some
snapped and some grouped — is left in place for the user to inspect
by switching to it themselves.
