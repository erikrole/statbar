# Changelog

## 1.0.7

With nothing expanded and nothing wrong, every section fits the popover without scrolling. Several wrong readings are fixed.

- The header says what is going on in one line, such as "Xcode is using 12 of 18 cores".
- Fixed a false "almost full" alert: free space now counts files macOS clears on demand, the same figure Finder shows. Mounted disk images no longer alert, and a full camera card is a note.
- Fixed Tailscale and other VPNs showing as GlobalProtect connected.
- Fixed "charger can't keep up" appearing while the battery simply held its charge. It now needs the level to fall.
- An app's CPU and memory no longer change source when the popover opens.
- Alerts have a button for the next step, and warnings stay on one line each after the first.
- Click a top app to show it. Force Quit asks first.
- macOS background work has plain names: Spotlight indexing, Photos analysis, Time Machine, Cloud sync.
- The whole title line opens Memory, Power, Network, and Cores and heat. Fans show how hard they are working.
- Alerts keep working while the displays sleep, so an overnight render is still watched. Monitor pauses only while the Mac itself sleeps.
- VoiceOver reads the settings menu as "Settings" instead of "Gear shape".
- "You're offline" waits 20 seconds, so waking the Mac doesn't trigger it.
- Optional compact menu bar, switched on from Tweaks: Monitor shows only its symbol and widens to CPU + GPU under sustained heavy load (75% for 15 s; back after 30 s under 50%). Alerts and menus are unchanged. Off by default.

## 1.0.6

- Updates use Sparkle's own window, which shows what changed and guides you through installing and restarting Monitor.

## 1.0.5

- Monitor uses Sparkle for updates. A dot in the menu bar and a row in the popover show when an update is ready.
- With automatic updates enabled, ready updates can install when Monitor quits.

## 1.0.4

- Monitor spends less time sampling background processes, especially on the first reading after launch or wake.
- CPU readings stay accurate when macOS reuses a process ID or a CPU tick counter wraps.
- Network session totals restart when an interface counter resets, even after a missed reading. A delayed reachability update from before sleep can no longer replace the current reading.
- The low-battery alert clears when charge recovers to 22%.

## 1.0.3

Interface and alert pass from the November 27 UI audit.

- Keep Top apps on screen without scrolling: it now follows CPU/GPU, Heat folds into a one-line row, and the sort picker and disk read/write move into their title rows.
- Status words (Normal, Online, battery and disk warnings) use darker light-mode colours: about 4.8–5.3:1 against the snapshot's window background, up from 1.8:1. Bar tracks and graph fills are stronger in light mode.
- Warning is orange and critical red everywhere. In the menu bar, critical uses a filled triangle, and the tooltip names the reason first.
- Hide the time remaining when plugged in and holding charge ("Plugged in, not charging · 12 h left").
- The header says "N notes" for informational items and keeps "Needs attention" for warnings.
- Disk and battery colours follow the alert list's thresholds. Busy cores stay blue.
- Top apps shows CPU in cores, the unit the alerts use. Network graphs share one scale with a 100 KB/s floor, so idle traffic no longer draws full-height spikes.
- Recent events expire after two hours, and the Recent disclosure is remembered. Busy-app and sleep-blocker alerts keep their changing numbers out of the title.
- Desktops show sleep blockers in their own section. Disks show four volumes, then "N more". Unavailable GPU and no-network states say so.
- Insights, disk rows and Top apps rows are buttons with accessible labels; the popover becomes key with `makeKey()`. Insights fade in and out unless Reduce Motion is on.
- Heat colour follows the alert list (warm is a note, throttling a warning), and the thermal state never truncates; fan readings shorten instead.
- `--snapshot` writes 8-bit sRGB PNGs again, so renders are valid colour evidence. `--snapshot-fixture` renders a fixed worst-case state with every disclosure open.

New:

- Click an alert to open the relevant place: Activity Monitor, Storage, Battery or Network settings.
- Right-click a Top apps row to show, quit or force quit that app.
- Right-click an external disk to eject it.
- Memory history graph and network peak / since-connected totals inside their disclosures.
- Settings: Mute Alerts for 1 Hour (alerts still active when the mute ends are delivered then), Menu Bar Shows (CPU, Memory or icon only; the tooltip stays current), and Copy Report.

## 1.0.2

- Check for updates while the app is open, including after sleep or reconnecting (`AppUpdater` `e40e410da1362a5fd4b88f5b479b34af9c530d5b`).
- Offer optional installation on quit and preserve the previous version until startup succeeds.
- Format zero byte counts and rates as `0 KB` / `0 KB/s` instead of `"Zero KB"`, and skip the baseline-only first process sample so Top apps never flash `0%`.
- Guard Login Items auto-registration so Debug builds and copies outside `/Applications` never replace the installed login item, and key cached volume identities by filesystem ID as well as mount path.

## 1.0.1 — 2026-11-06

- Pin AppUpdater to the quiet pill updater.


## 1.0.0 — 2026-10-27

First stable release, signed and notarized for Apple Silicon on macOS 27 or later.

- Keep one menu-bar instance when copies launch together, with an asynchronous
  grace period for an older copy to finish quitting.
- Isolate report, snapshot and idle-measurement runs from automatic updates,
  notification prompts and Login Items setup. Report invalid diagnostic arguments
  and failed snapshot writes as errors.
- Show the installed version and build in Settings.

## 0.1.3 - 2026-10-27

- Only one StatBar icon: a second copy waits briefly for the first to exit, then quits and brings the first forward.

## 0.1.2 - 2026-10-26

- Install stable updates automatically at launch (Settings > Update automatically, on by default). A failed update stops retrying after two tries.

## 0.1.1 - 2026-10-23

- Add signed ZIP self-updates through AppUpdater, preserving save and busy safeguards.
- Publish a notarized Apple Silicon release requiring macOS 27 or later.

## 0.1.0 — 2026-10-12

Initial signed and notarized release for Apple Silicon on macOS 27 or later.

- Monitor CPU, GPU, memory, battery, network, disks, thermal state and top apps
  from one menu-bar item, with attention summaries and optional notifications.
- Scan a compact CPU/GPU overview, expand technical details, and retain detail
  preferences and app sorting between popover openings.
- Open Activity Monitor or use Alerts, Launch at login and Quit from the footer.
- Keep blocked detail reads from accumulating, reset sampling baselines after
  pause/resume, and clear stale network details without false VPN events.
- Include repeatable tests, optimized reader benchmarks and idle measurements.

[Release and downloads](https://github.com/erikrole/StatBar/releases/tag/v0.1.0).
