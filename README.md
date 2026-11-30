# Monitor

Formerly **StatBar**. Part of the **Expand · Monitor · Remote · Refresh** Mac utility family.
See the [shared design language](docs/brand/FAMILY.md) for naming, icons and native UI conventions.

The shared interface is implemented and installed locally as **1.0.0 (6)**.
See [interface and installation verification](docs/verification-2026-10-28-family-ui.md)
for the changed surfaces, native checks and release boundaries.

The display name is **Monitor**. The `StatBar` repository, Xcode target, bundle ID,
app filename and update assets retain their existing identities for compatibility.
The renamed build was installed locally on October 28, 2026. A renamed public
release has not been published. See [installation checks](docs/verification-2026-10-28-naming.md).

Monitor is a native macOS menu bar utility for the system stats that matter on a
personal M5 Max MacBook Pro used for video and motion work. It is a lean,
from-scratch take on the idea behind iStat Menus, and it absorbs the battery and
network views that used to live in PowerBar and NetBar, so one menu bar item
covers the whole machine.

- **Menu bar:** CPU percentage beside a gauge. The item measures its widest contents
  once, leaving outer padding to macOS, and keeps that compact width fixed. It is redrawn
  only when that percentage or the attention state changes. A warning replaces the
  gauge with a yellow triangle; a critical condition uses a red one.
- **Now:** a short list of what needs attention, most serious first, and a log of what
  just happened. Conditions have to hold for a while before they show, so one busy
  second never flickers in:
  - an app using at least 1.5 cores for a minute (informational; renders do this);
  - memory pressure, naming the biggest app, and swap growing fast;
  - the Mac running warm or throttling, naming the busiest app;
  - battery under 20% or 10% on battery, or a charger that can't keep up while plugged in;
  - any drive under 10% free, or under 50 GB on drives of 500 GB or more (so camera
    cards and USB sticks don't trip it);
  - being offline for more than a few seconds;
  - the GPU at 90% or higher for two minutes, or an app keeping the Mac awake for half an hour;
  - events as they happen: a drive mounting or ejecting, going offline and back,
    switching Wi-Fi and Ethernet, GlobalProtect connecting or dropping.

  Warnings and above replace the menu bar gauge with a triangle. Serious ones
  (offline, low battery, a struggling charger, a nearly full disk, critical memory,
  throttling) can also send
  a notification, at most once per condition every 30 minutes; Alerts in the
  footer settings menu turns that off, and Mute Alerts for 1 Hour pauses them (alerts
  that start while muted and are still active arrive when the mute ends). Click an
  alert to open Activity Monitor or the relevant Storage, Battery or Network settings.

  **Alert When** (footer settings menu) adds your own notified alerts, each held
  for five minutes: one app above 1/2/4/8 cores, total CPU above 70/80/90%, or
  uploads above 1/5/20/50 MB/s. Monitor also warns when the startup disk is on
  track to fill within two weeks (from its last three days of free space) and
  notes when battery health drops below 80%.
- **CPU and GPU:** side-by-side load summaries with about two minutes of history. Expand
  CPU cores for each core group (Super and Performance on M5) and per-core bars. A
  one-line Heat row shows macOS thermal state (whether the Mac is throttling) and fan speeds.
- **Top apps:** by CPU (in cores, the unit alerts use) or memory, with helper processes
  counted as their app. Right-click an app to show, quit or force quit it.
- **Memory:** pressure and used memory at a glance; expand for a history graph,
  compressed memory, cached files and swap. Uses Activity Monitor's definition of Memory Used.
- **Power:** battery level, charging state and time remaining; expand for battery
  flow, charger wattage, health and cycles, and apps keeping the Mac awake. Desktops
  without a battery list what is keeping them awake in its own section.
- **Network:** online status, live download/upload graphs and the active interface;
  expand for Ethernet link speed, IP address, router, GlobalProtect status, the
  two-minute peak and totals since the connection came up. Both graphs share one
  scale with a 100 KB/s floor.
  Wi-Fi network names are left out because they need Location Services.
- **Disks:** free space on the startup disk and any local media drives (network
  shares are skipped so a slow NAS can't stall the menu), plus live read and write.
  Four volumes show, then "N more". Click to open; right-click an external drive to eject it.

- **Past 7 days:** daily average and peak CPU and network totals. Monitor keeps
  an hourly summary of system-wide numbers only (no app names or addresses) for
  30 days in `~/Library/Application Support/StatBar/history.json`. Diagnostic
  launches never write it.

Select **CPU graph** under **Menu Bar Shows** for recent CPU usage. Warning and critical alerts temporarily replace the graph with their status symbol.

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
with the full app list normally refreshing every ten seconds. Sampling pauses when
the displays sleep, and the network path monitor is cancelled with it. A stalled
disk or process read retains one worker slot until it returns; fast readings, fans
and network details continue independently. The popover's view exists only while it
is open.

The compact overview fits CPU, GPU, memory, power and network in the first
360 × 600-point view when there are no active alerts. Additional details, disks,
heat and the app list remain available by expanding or scrolling.

## Install

Download [the latest published release (still named StatBar)](https://github.com/erikrole/StatBar/releases/latest),
expand the ZIP, move `StatBar.app` into Applications, and open it. The app appears
in the menu bar. Requires Apple Silicon and macOS 27 or later.

The release is Developer ID-signed and notarized, with its ticket stapled. A
SHA-256 checksum file is attached to the release alongside the ZIP.

**[StatBar 1.0.0 (build 5)](https://github.com/erikrole/StatBar/releases/tag/v1.0.0)**
was published October 27, 2026, signed, notarized and stapled. See the
[1.0 readiness record](docs/1.0-readiness.md) for validation and remaining acceptance
checks. The release tag points to source `987aba0f0821f4e11adea5e8bbe30503eac42ad1`.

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
worst-case state (alerts, critical heat, five volumes, no battery or GPU reading, long
names) with every disclosure open, immediately and without sampling. Launch-only defaults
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

AppUpdater checks [erikrole/StatBar](https://github.com/erikrole/StatBar/releases) for signed ZIP releases. Normal Release launches check automatically; tests and helper/command launches skip automatic checks. Use **Check for Updates…** in the popover Settings menu.

Stable updates install automatically at launch by default. Turn this off with
**Settings → Update automatically**. Failed automatic installation stops retrying
after two attempts. The Settings menu also shows the installed version and build.

`project.yml` pins the public [AppUpdater](https://github.com/erikrole/app-updater) package to `e40e410da1362a5fd4b88f5b479b34af9c530d5b`; rerun XcodeGen after changing the pin. Keep package resolution checked in. App and package targets require **macOS 27**. The host retains its save and busy checks during updater relaunch; no forced-exit fallback is configured.

See [releasing](docs/releasing.md) for the signed ZIP workflow and recorded release
evidence. GitHub publication is a separate step from preparing the local artifact.

Monitor uses the shared updater schedule and its verified stable feed. Install on Quit is optional.
