# Monitor roadmap

- December 25: **1.0.7 (13)** is prepared on `main` and not yet notarized, tagged or published: one-screen popover, header verdict, corrected disk, VPN, charger and app readings, and alerts that keep working while the displays sleep. See [CHANGELOG](CHANGELOG.md#107). Debug and Release suites pass (128 tests), including control names and opening sections through accessibility. Idle cost matches 1.0.6 (0.30% against 0.28% of one core, 60 s side by side with the displays asleep). Not yet confirmed on hardware: real display and system sleep transitions, GlobalProtect connected beside Tailscale, a real charger deficit, exFAT and HFS+ drives, a full card in the built-in SD slot, right-click menus, the Force Quit dialog, keyboard focus and a VoiceOver pass.
- Next to decide: whether the 7-day history in draft PR #4 is still wanted.

- November 27 UI audit pass, published as **[1.0.3 (9)](https://github.com/erikrole/statbar/releases/tag/v1.0.3)** and installed locally: layout keeps Top apps above the fold, light-mode status contrast, distinct warning/critical, actionable alerts, app and disk context menus, alert muting, menu bar reading choice and Copy Report. See [CHANGELOG](CHANGELOG.md#103). Debug and Release suites pass (62 tests); live and `--snapshot-fixture` renders checked in light and dark. Not yet launched as the installed app: native menu, keyboard, VoiceOver, context menus and status-item width still need a hands-on check.

- October 28 interface pass: **1.0.0 (6)** is installed locally with the shared family UI. A shared identity header with explicit quiet/attention status, consistent section spacing and Settings footer, and Reduced Motion-aware attention transitions. The existing metric palette, native disclosures and compact overview remain. [Verification](docs/verification-2026-10-28-family-ui.md). No public binary release was published.

- October 28: adopted **Monitor** as the display name, with the shared [Mac utility design language](docs/brand/FAMILY.md). Existing technical identities and update feeds remain compatible. The signed renamed build is now installed locally. Source validation, installation checks and distribution boundaries: [rename verification](docs/verification-2026-10-28-naming.md).

Current focus: hands-on check of the 1.0.3 interface (menus, context menus,
keyboard, VoiceOver), plus remaining hardware acceptance. The public release is **[1.0.4 (10)](https://github.com/erikrole/statbar/releases/tag/v1.0.4)**.
The monitoring overview, alerts, remembered disclosures, automatic signed ZIP
updates and single-instance behavior are implemented.

- Done: harden concurrent launches and keep diagnostic runs independent of the installed
  app, saved preferences, Login Items and automatic updates.
- Done: validate 57 tests in both Debug and Release, run live launch/reader checks,
  inspect light/dark card renders and measure the isolated Release process. Native
  menu/keyboard interaction remains unverified because UI automation timed out.
- Done: prepare the signed ZIP, checksum, provenance manifest and release
  notes. Apple notarization was explicitly approved and accepted; stapling and
  fresh-extraction Gatekeeper checks passed. Packaged source: `987aba0`.
- Done: publish [1.0](https://github.com/erikrole/StatBar/releases/tag/v1.0.0) from
  the exact packaged source, verify all three GitHub assets, and manually install
  the downloaded app over 0.1.2. Installed trust checks, live readings and one
  running instance passed; the old app is retained outside the checkout.
- Complete real display sleep/wake, Ethernet/Wi-Fi transitions with GlobalProtect,
  removable-drive stalls, longer idle/battery sessions and automatic updater/relaunch
  acceptance before calling those scenarios verified.
- Keep Homebrew deferred.

Current evidence and remaining boundaries: [1.0 readiness](docs/1.0-readiness.md).
Release workflow: [releasing](docs/releasing.md).

Monitor uses the shared updater schedule and its verified stable feed. Install on Quit is optional.
