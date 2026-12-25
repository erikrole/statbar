# Monitor

Formerly **StatBar**. Part of the **Expand · Monitor · Remote · Refresh** Mac utility family.
See the [shared design language](docs/brand/FAMILY.md) for naming, icons and native UI conventions.

The shared interface is implemented and installed locally as **1.0.0 (6)**.
See [interface and installation verification](docs/verification-2026-10-28-family-ui.md)
for the changed surfaces, native checks and release boundaries.

The display name is **Monitor**. The `StatBar` repository, Xcode target, bundle ID,
app filename and update assets retain their existing identities for compatibility.
The first renamed build was installed locally on October 28, 2026. See
[installation checks](docs/verification-2026-10-28-naming.md).

Monitor is a native macOS menu bar utility for the system stats that matter on a
personal M5 Max MacBook Pro used for video and motion work. It is a lean,
from-scratch take on the idea behind iStat Menus, and it absorbs the battery and
network views that used to live in PowerBar and NetBar, so one menu bar item
covers the whole machine.

- **Menu bar:** CPU percentage beside a gauge. The item measures its widest contents
  once, leaving outer padding to macOS, and keeps that compact width fixed. It is redrawn
  only when that percentage or the attention state changes. A warning replaces the
  gauge with a yellow triangle; a critical condition uses a red one.
  With Tweaks' compact Monitor option on, the item shows only its symbol and widens to
  "CPU 83% GPU 71%" after CPU or GPU stays at 75% or more for 15 seconds, returning to
  the symbol once both stay under 50% for 30 seconds. Alerts and the popover are unchanged.
- **Header:** one line that says how things are and why: "All quiet", "Xcode is using 12 of
  18 cores", "Warm · GPU is fully busy", "Needs attention · …". An app is named only when it
  uses at least two cores and a quarter of the load.
- **Alerts:** warnings and critical conditions sit above the readings, most serious first, each
  with a button for the next step (Storage Settings, Show App). Conditions have to hold for a
  while before they show, so one busy second never flickers in:
  - memory pressure, naming the biggest app;
  - the Mac running hot, naming an app only if it uses at least two cores;
  - battery under 20% or 10% and not charging, or the level really falling while plugged in
    (2 points at 10 W or more, 8 at a slower drain; holding a charge is not an alert);
  - any drive under 10% free, or under 50 GB on drives of 500 GB or more. Mounted disk
    images are skipped, and a full camera card or stick is only a note;
  - being offline for 20 seconds.

  Warnings and above replace the menu bar gauge with a triangle. They can also send
  a notification (memory pressure only when critical), at most once per condition every 30
  minutes; Alerts in the footer settings menu turns that off, and Mute Alerts for 1 Hour pauses
  them (alerts that start while muted and are still active arrive when the mute ends).
- **Notes and recent events:** the last line. Notes are worth knowing and never interrupt: an app
  using at least 1.5 cores for a minute, swap growing fast, the Mac running warm, the GPU at 90%
  for two minutes, an app keeping the Mac awake for half an hour. Events are a drive mounting or
  ejecting, going offline and back, switching Wi-Fi and Ethernet, GlobalProtect connecting or dropping.
- **CPU and GPU:** side-by-side load summaries with about two minutes of history. "Cores and
  heat" shows macOS thermal state and fan effort; expand it for each core group (Super and
  Performance on M5), per-core bars and fan speeds.
- **Top apps:** the five busiest by CPU (in cores, the unit alerts use) or memory, with helper
  processes counted as their app and macOS background work named plainly (Spotlight indexing,
  Photos analysis, Time Machine). Click an app to show it; right-click to quit or force quit it.
- **Memory:** used memory and pressure at a glance; expand for a history graph,
  compressed memory, cached files and swap. Uses Activity Monitor's definition of Memory Used.
- **Power:** battery level, charging state and time remaining; expand for battery
  flow, charger wattage, health and cycles, and apps keeping the Mac awake. Desktops
  without a battery list what is keeping them awake in its own section.
- **Network:** status and live download/upload graphs; expand for the active interface,
  Ethernet link speed, IP address, router, GlobalProtect status, the
  two-minute peak and totals since the connection came up. Both graphs share one
  scale with a 100 KB/s floor. Other VPNs, such as Tailscale, are not reported as GlobalProtect.
  Wi-Fi network names are left out because they need Location Services.
- **Disks:** free space on the startup disk and any local media drives (network
  shares are skipped so a slow NAS can't stall the menu), plus live read and write. Free space
  is what macOS will make available, as Finder shows it. When little is free this instant and macOS
  still has files to clear, the row adds "13 GB free now".
  Four volumes show, then "N more". Click to open; right-click an external drive to eject it.

Charts use blue for CPU, cores and downloads, purple for GPU, teal for disks,
and orange for uploads. Healthy memory, battery and network indicators are green;
warning is orange and critical red. Status words use darker variants in light
appearance so they stay readable. In the menu bar, warning shows a triangle and
critical a filled triangle.

Detail sections start collapsed and remember their state, along with the Top apps
sort order, when the popover reopens. The fixed footer keeps Activity Monitor one
click away; its settings menu contains Alerts (and muting), Menu Bar Shows (CPU,
Memory or icon only), Open at login, Copy Report (the `--report` text), updates and Quit Monitor.

Everything is read through public, unprivileged interfaces (Mach host statistics,
sysctl, the IORegistry, IOKit power assertions, SystemConfiguration, read-only SMC
fan keys and `ps`). The network reader is adapted from NetBar's. There is no privileged
helper. CPU, GPU, memory and network throughput share one timer, sampling every two
seconds. With the popover closed that timer allows a one-second leeway so the system
can coalesce the wake; with the popover open the leeway is a quarter of a second.
Battery samples every ten seconds in the background and every two seconds with the
popover open. Detail readings refresh at startup, after wake, and every thirty
seconds in the background; opening the popover refreshes detail every two seconds,
with the app list normally refreshing every ten seconds. Sampling continues
while only the displays sleep, so an unattended render still raises alerts, and pauses
while the Mac itself sleeps, along with the network path monitor. A stalled
disk or process read retains one worker slot until it returns; fast readings, fans
and network details continue independently. The popover's view exists only while it
is open.

With nothing expanded and nothing wrong, every section fits the 360 × 600-point popover
without scrolling. One alert pushes only the notes line below the fold.

## Install

Download [the latest published release](https://github.com/erikrole/StatBar/releases/latest),
expand the ZIP, move `StatBar.app` into Applications, and open it. The app appears
in the menu bar. Requires Apple Silicon and macOS 27 or later.

The release is Developer ID-signed and notarized, with its ticket stapled. A
SHA-256 checksum file is attached to the release alongside the ZIP.

**[Monitor 1.0.6 (build 12)](https://github.com/erikrole/statbar/releases/tag/v1.0.6)**
uses Sparkle’s native update window. See the
[release record](docs/releasing.md#monitor-106-build-12) for the live upgrade check.

## Build and run

The layered app icon lives in [`docs/brand/StatBar.icon`](docs/brand/StatBar.icon).
Edit it in Icon Composer; Xcode compiles the default, dark, and monochrome
appearances plus the fallback icon. See [icon editing notes](docs/brand/README.md).

Requirements: macOS 27 or later, Xcode, and XcodeGen.

```sh
./script/build_and_run.sh --verify
```

The Codex Run action uses the same script. It builds an unsigned local app under
`build/run`, then replaces the running copy after the build succeeds. Use
`STATBAR_CONFIGURATION=Release` for an optimized build. Optional modes are
`--debug`, `--logs` and `--telemetry`.

`StatBar --report [seconds]` samples (4.5 s by default; up to 86400 s) and prints every reading and
active insight;
`StatBar --snapshot file.png` renders the popover's cards to an image after 40 seconds.
Add `--snapshot-light` for light appearance, and `--snapshot-fixture` to render a fixed
worst-case state (three alerts, critical heat, five volumes, no GPU reading, long
names) with every disclosure open, immediately and without sampling. `--snapshot-typical`
does the same for an ordinary day with everything collapsed. Launch-only defaults
such as `-showCoreDetails YES`, `-showMemoryDetails YES`, `-showPowerDetails YES`
and `-showNetworkDetails YES` expand details for diagnostics without changing
the saved disclosure preferences.

Diagnostic commands suppress notifications and skip Login Items setup and update
checks. Invalid report durations and snapshot paths fail with a nonzero exit code.
Normal launches keep one menu-bar instance; a second copy allows the older one a
short grace period to exit without blocking the main thread.

## Test

```sh
./scripts/check-macos.sh test
./scripts/check-macos.sh release-test
```

The suite includes `MetricFormatTests`, which covers parsing and formatting for CPU,
GPU, memory, power, network, disk and heat without reading the live machine.

For optimized reader benchmarks (median and p95, with no machine-specific pass/fail
thresholds):

```sh
./scripts/check-macos.sh benchmark
```

All check modes regenerate the Xcode project and save the full log and `.xcresult`
under the ignored `build/checks` directory. Benchmarks enable testability for the
Release test host. To measure a built app's CPU and sampled resident memory with
the popover closed:

```sh
python3 scripts/measure-idle.py build/run/Build/Products/Release/StatBar.app/Contents/MacOS/StatBar
```

The profiler runs a temporary, ad-hoc signed app with a unique bundle identity,
suppresses notifications, and terminates only that copy. See [performance validation](docs/performance.md)
for measured results and their limits. Logs and snapshots can contain local system
details; keep them in ignored build directories.

## License

Monitor is released under the MIT License.

## App updates

Monitor shows release notes and installation controls in Sparkle’s native update window. Normal Release launches check the GitHub appcast automatically. Use **Check for Updates…** in the popover Settings menu. Installing an offered update on ordinary quit is optional.

The Sparkle private key lives in the login Keychain as **Private key for signing
Sparkle updates** (account `ed25519`). Its mode-600 backup is
`~/Code Support/Certificates/sparkle-eddsa-private-key`. Restore it on a new
release Mac with `generate_keys -f` and compare `generate_keys -p` with the built
app's public key. Losing both copies strands installed Sparkle builds on the
current signed-ZIP update path.

The [release workflow](docs/releasing.md) covers key preflight, local signing,
GitHub draft upload, and the bridge from 1.0.4.
