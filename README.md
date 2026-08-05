# window-layout-keeper

*[English](README.md) | [简体中文](README.zh-CN.md)*

Save and restore the position, size, and state of all top-level windows on
Windows. Built for the **"RDP in → local login → layout scrambled"** problem: when
an RDP client connects to a machine and changes the monitor topology, returning
to the physical console leaves every window crammed onto one screen. This tool
snapshots a good layout and puts it back.

## How it works

- Uses the Win32 `GetWindowPlacement` / `SetWindowPlacement` APIs, so positions
  are saved and restored in the **same coordinate space**. Maximized windows and
  windows on secondary monitors are handled correctly.
- A maximized window is restored by physically moving it **across a monitor
  boundary** onto the screen it was saved on, then maximizing. This makes the
  shell re-home the window's **taskbar button** to that monitor (mirroring the
  manual "drag to the other screen and back" fix); setting the placement alone
  repaints the window on the right monitor but leaves its taskbar button behind.
  Each restore therefore briefly flashes the maximized windows as they move.
- When RDP toggles the monitor topology, the window **handle does not change**,
  so restore matches by handle first (fast and exact), then falls back to
  *process name + window title* for windows that were recreated after a reboot.
- Saving is guarded: by default it only happens on the **local console session
  while it is active**, so a scrambled RDP layout never overwrites a good one.
  Detection uses the session's live **client protocol type** (console vs. RDP)
  plus its connect-state (Active vs. Disconnected). The `%SESSIONNAME%` env var
  is *not* used — it is frozen at logon and still reads `Console` even after an
  RDP client takes over the same session.
- The watcher **debounces** that signal (`-StableSamples`): it must read
  local+active on several consecutive polls before acting. The two underlying
  queries are not atomic, and an RDP disconnect/reconnect briefly looks like
  "protocol cleared (console) + still Active" — a single sample can therefore
  report local while you are still remote. The streak resets instantly on any
  non-local sample, so the watcher stays quick to pause and slow to resume.
- Layouts are stored as JSON under `%LOCALAPPDATA%\WindowLayout\<profile>.json`.
  Each entry records the window handle, process id/name, title, show state
  (normal/min/max), the normal-position rectangle, and the screen the window
  was on.

## Files

| File | Purpose |
| --- | --- |
| `WindowLayout.Core.ps1` | Shared core library (native interop + save/restore logic). No side effects. |
| `WindowLayout.ps1` | CLI wrapper: `-Action save` / `-Action restore`. |
| `Watch-Layout.ps1` | Foreground watcher — one polling loop that auto-saves and auto-restores. No admin needed. |
| `Install-Tasks.ps1` | Register two Scheduled Tasks (AutoSave + RestoreOnUnlock). Run elevated. |
| `Uninstall-Tasks.ps1` | Remove those scheduled tasks. Run elevated. |
| `save-layout.cmd` | Double-click to save the current layout (forces past the local-session guard). |
| `restore-layout.cmd` | Double-click to restore the last saved layout. |
| `watch-layout.cmd` | Double-click to start the foreground watcher; extra args pass through. |

## Quick start

### CLI (manual)

```powershell
# Save the current layout
powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action save

# Restore the last saved layout
powershell -ExecutionPolicy Bypass -File WindowLayout.ps1 -Action restore
```

Or just double-click `save-layout.cmd` / `restore-layout.cmd`.

A manual save/restore also prints the affected windows grouped by the screen
they live on, with each window's process, state (normal/min/max), and title;
restore additionally marks each window `[ok]` or `[miss]`. The watcher logs only
counts, to avoid spamming.

### Automatic — choose one approach

You have two ways to automate this. Pick **one**.

**Option A — Foreground watcher (no admin):**

```powershell
powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1
# or with custom timing:
powershell -ExecutionPolicy Bypass -File Watch-Layout.ps1 -SaveIntervalMinutes 1 -PollSeconds 3
```

Keep the window open (e.g. drop `watch-layout.cmd` into `shell:startup`). It
auto-saves on an interval while you are local+active, and auto-restores on the
**Disconnected → Active** edge (the moment you return from RDP).

**Option B — Scheduled Tasks (set-and-forget, needs admin once):**

```powershell
# Run from an ELEVATED PowerShell
powershell -ExecutionPolicy Bypass -File Install-Tasks.ps1
```

This registers:

- `WindowLayout-AutoSave` — saves the layout every N minutes (skips RDP /
  disconnected sessions automatically).
- `WindowLayout-RestoreOnUnlock` — restores the layout when you unlock the
  workstation.

Inspect with `Get-ScheduledTask WindowLayout-*`, remove with
`.\Uninstall-Tasks.ps1`.

## Parameters

| Script | Parameter | Default | Meaning |
| --- | --- | --- | --- |
| `WindowLayout.ps1` | `-Action` | *(required)* | `save` or `restore`. |
| | `-ProfileName` | `default` | Named layout profile (separate JSON file). |
| | `-Force` | off | Save even when not on the local active session. |
| | `-DelaySeconds` | `0` | Wait before acting (lets monitor topology settle). |
| `Watch-Layout.ps1` | `-SaveIntervalMinutes` | `2` | How often to auto-save. |
| | `-PollSeconds` | `5` | Connect-state polling interval. |
| | `-RestoreDelaySeconds` | `2` | Delay before restoring after the active edge. |
| | `-StableSamples` | `3` | Consecutive polls that must read local+active before it counts. Costs `StableSamples × PollSeconds` of latency on a real return. |
| `Install-Tasks.ps1` | `-SaveIntervalMinutes` | `2` | AutoSave interval. |
| | `-RestoreDelaySeconds` | `2` | Delay before restore on unlock. |

## Notes & limitations

- **Lock/unlock vs. RDP:** a plain local lock/unlock does *not* change the
  session connect-state and is intentionally ignored — the layout is not
  disturbed in that case. Restore fires only on the RDP-return edge (scheduled
  tasks additionally fire on unlock).
- **Restore is guarded too:** like save, restore is skipped unless you are on
  the local console session, so unlocking or reconnecting *inside* an RDP
  session never scrambles the remote layout with the locally-saved one. The
  manual `restore-layout.cmd` (and `WindowLayout.ps1 -Action restore -Force`)
  overrides this guard.
- Requires PowerShell 5.1+ (Windows built-in).
- Tool windows and cloaked / virtual-desktop "ghost" windows are skipped when
  enumerating, to avoid moving things that aren't real top-level windows.
