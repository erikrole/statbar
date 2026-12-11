# Releasing StatBar

StatBar is distributed directly as a signed and notarized Apple Silicon ZIP
attached to a GitHub Release. Homebrew is intentionally deferred until the app
has a stable release cadence.

The script defaults to preparing a signed local candidate. Uploading the app to
Apple for notarization is a separate, explicitly authorized action; use
`--notarize` only when that upload is authorized.

## Prerequisites

- Apple Developer Program membership.
- A **Developer ID Application** certificate and private key in the local
  keychain or in the release workflow's imported keychain.
- An App Store Connect API key authorized to submit notarization requests, or a
  local `notarytool` keychain profile.
- Xcode and XcodeGen.

If the checkout does not have a Developer ID Application identity, the release
script stops before archiving and explains what is missing.

## Signed local candidate

```sh
TEAM_ID="YOUR_TEAM_ID" ./scripts/release-macos.sh --stage
```

This builds, exports and signs locally, then writes a ZIP, SHA-256 file and
`release-manifest.json`. It verifies the signature, architecture, version/build,
minimum macOS and checksum after fresh extraction. The manifest records
notarization as `Not submitted`, the stapled ticket as false and Gatekeeper as
unverified. This candidate is not yet the notarized public download.

## Notarized release

Set `RELEASE_NOTES_FILE` to the path of a UTF-8 Markdown file. Put the most
important changes first as `- ` bullets. Monitor shows up to three highlights
from the appcast's inline notes, and the GitHub draft uses the same text.

```sh
export RELEASE_NOTES_FILE=/path/to/release-notes.md
```

Use a keychain profile created for `notarytool`:

```sh
TEAM_ID="YOUR_TEAM_ID" \
NOTARY_PROFILE="StatBar-notary" \
./scripts/release-macos.sh --notarize
```

Or provide an App Store Connect API key directly:

```sh
TEAM_ID="YOUR_TEAM_ID" \
NOTARY_KEY_ID="YOUR_KEY_ID" \
NOTARY_ISSUER_ID="YOUR_ISSUER_ID" \
NOTARY_PRIVATE_KEY_PATH="/path/to/AuthKey_KEYID.p8" \
./scripts/release-macos.sh --notarize
```

An existing ASC CLI authentication profile is also supported, without copying its
credentials into a notarytool profile:

```sh
TEAM_ID="YOUR_TEAM_ID" \
ASC_PROFILE="YOUR_EXISTING_ASC_PROFILE" \
./scripts/release-macos.sh --notarize
```

Commit the reviewed source first. The script regenerates the Xcode project and
refuses a dirty checkout. The default output is a new
`.release/<version>-<source-sha>/` directory (`-notarized` is appended in notarized
mode); an explicit `OUTPUT_DIR` must be empty.
Existing release evidence is never overwritten. If retrying a failed preparation,
choose a fresh output directory and retain the failed run's logs.
The archive builds from `git archive` of the captured commit, so subsequent
working-tree edits cannot alter the packaged source.

The script generates a Release archive, exports Developer ID-signed
`StatBar.app`, submits a ZIP to Apple's notary service, staples the ticket,
verifies a fresh extraction with codesign, stapler and Gatekeeper, and writes:

```text
StatBar-<version>-arm64.zip
StatBar-<version>-arm64.zip.sha256
release-manifest.json
appcast.xml
```

The manifest records the exact committed source, version/build, architecture,
minimum macOS, signing team, accepted notarization submission and final ZIP digest.
The raw Apple response is retained as `notarization.json`. The appcast contains
the EdDSA signature, byte length, GitHub download URL for `v<version>`, and both
the build number and marketing version. The script checks the embedded public
key before uploading to Apple and checks it again against the extracted ZIP
before signing the final bytes.

## Sparkle key and recovery

The Sparkle 2.10.1 tools resolve under
`build/release-packages/artifacts/sparkle/Sparkle/bin`. The login Keychain holds
**Private key for signing Sparkle updates** for account `ed25519`. Run
`generate_keys -p` to read the public key. Reuse the existing key and keep the
private export at `~/Code Support/Certificates/sparkle-eddsa-private-key` with
mode 600. Keep a protected recovery copy. On a replacement Mac, check `-p`
first and use `generate_keys -f "$HOME/Code Support/Certificates/sparkle-eddsa-private-key"`
to restore an absent key. Confirm the restored key with:

```sh
./scripts/release-macos.sh --preflight /path/to/StatBar.app
```

This compares the built public key with the Keychain without Apple or GitHub
credentials. Losing both copies strands every Sparkle installation on the
current signed-ZIP update path. Follow the [Sparkle key rotation guidance](https://sparkle-project.org/documentation/#rotating-signing-keys)
if a separate recovery release is needed. Keep the private key out of Git and logs.

## GitHub release

Use an annotated `v<version>` tag for the exact source commit in the manifest.
With separate authorization to upload to GitHub, add `--upload-draft` to
`--notarize` to upload all four artifacts and release notes in an unpublished
draft. This option requires the annotated tag to already be on GitHub at the
build commit. If using artifacts prepared locally, attach those same four files
to a draft for that tag. Verify the assets before publishing it as the latest
stable release. `SUFeedURL` resolves through GitHub's latest stable release, so
every release promoted to latest must already include its `appcast.xml`.
After publication, check that the latest appcast and its tagged enclosure
download, and verify the published ZIP digest and Sparkle signature.

## Bridge from classic AppUpdater

The final classic release was 1.0.4 (build 10). Its updater accepts
`StatBar-<version>-arm64.zip` and validates the archive and app identity. The
1.0.5 bridge (build 11) acknowledges classic startup after normal app startup
and starts only Sparkle's update checks.

1. Prepare the 1.0.5 candidate at build 11. Keep `StatBar.app`, `com.erole.StatBar`, the
   Developer ID team, the arm64 ZIP filename pattern and checksum. Preserve the
   classic startup acknowledgement at normal startup after the app is ready,
   without starting the classic update scheduler. Keep that compatibility for
   later releases that classic clients may reach directly.
2. Run the classic AppUpdater `swift run ReleaseCheck PREVIOUS.app ARCHIVE VERSION SHA256`
   at the revision used by the public app, against the extracted public app and
   the notarized candidate. Exercise the classic relaunch helper and the next
   launch after install-on-quit using temporary copies. Confirm startup clears
   the pending state and backup in both cases. Exercise interrupted cleanup,
   checksum rejection, and rollback. Test a subsequent higher build via Sparkle
   from a test feed.
3. Publish the verified ZIP, checksum, manifest and appcast in the same stable
   release. Verify the ZIP with AppUpdater's `verify-published-release.sh`, then
   refresh `erikrole/releases`'s `feeds/statbar.json` with `update-stable-feed.py`
   so classic automatic checks can select the release. The same ZIP also serves
   users who install manually.

For each migrating app, repeat these checks against that app's public build,
classic updater pin, archive format, and stable feed. Preserve its existing
distribution identity and quit guards. A signed Monitor ZIP validates the Monitor
path. Hosts that ship DMGs or embed widgets and extensions need checks of their
own signed artifacts and installed helpers.

Do not commit certificates, private keys, provisioning assets, or notarization
credentials.

## Monitor 1.0.6 (build 12)

[Monitor 1.0.6](https://github.com/erikrole/statbar/releases/tag/v1.0.6) shipped from `b8d88796e8c6e8f973e86672c834592ab3bf0555`. The full Debug suite passed 87 tests, including classic acknowledgement and cleanup. Apple accepted notarization `5c18c82a-9f82-4e06-be3b-3c3ec3db5919`. The installed public 1.0.5 downloaded and restarted into the exact build 12 through Sparkle. Gatekeeper accepted the installed app. Its native Check for Updates window confirmed 1.0.6 against the public appcast.

## Monitor 1.0.5 (build 11)

[Monitor 1.0.5](https://github.com/erikrole/statbar/releases/tag/v1.0.5) ships from
`076334744b47a3e198a5ac660a1ce196b83dafe5`. Apple accepted submission
`427213d0-c6aa-44df-8de9-611f6ac3c1ca`. All 87 optimized tests passed. The public
ZIP and appcast matched the verified local files. Feed commit `c72d53b` lists
1.0.5 for the classic updater.

The installed public 1.0.4 upgraded through **Check for Updates…** and
**Restart to update**. Build 11 relaunched from `/Applications`, cleared the
classic backup and receipts, and passed Gatekeeper. Separately, Sparkle installed
the same notarized ZIP on quit from a loopback test feed.

SHA-256: `1bcdf40dcf963305e629b17865b4312a905447546c31b09392dc587c29c96324`.

## Monitor 1.0.4 (build 10)

[Monitor 1.0.4](https://github.com/erikrole/statbar/releases/tag/v1.0.4) ships from
`56514f265554163b7a67e8f96f396b13e4920045`. Apple accepted notarization submission
`4adc70e1-0731-45d4-a911-15d64d796627`. The extracted ZIP passed signature, staple,
Gatekeeper and checksum checks. All 82 Release tests passed. AppUpdater verified the
upgrade from the public 1.0.3 app and rollback in an isolated directory. The public ZIP
matched the verified archive byte for byte. Stable feed commit `79c42c7` lists 1.0.4 first.

SHA-256: `9589787d2c7331445aaebe6366b8e2ee05ee6a2aab8d888e95e6d7d8222d8c52`.

## Verified release: 1.0.3 (build 9)

Published November 27, 2026 as [Monitor 1.0.3](https://github.com/erikrole/statbar/releases/tag/v1.0.3)
from `6a4658fe2d25e1b21aaae56a9f02db682d84fdf6` (tag `v1.0.3`). The user approved the
Apple upload. Notarized with the existing `ASC Agent` profile (`ASC_PROFILE`); Apple
accepted submission `8d30fa7f-37b9-4b21-8d4c-9d047fe6a934`. Signature, stapled ticket,
Gatekeeper and checksum passed after fresh extraction. AppUpdater `ReleaseCheck`
against the public 1.0.1 app verified the candidate, isolated swap and rollback, and
`verify-published-release.sh` matched the published ZIP. `feeds/statbar.json` in
`erikrole/releases` lists v1.0.3 (`d6c3a47`); the repository is now `erikrole/statbar`,
and the feed's lowercase download URL is accepted because AppUpdater compares it
case-insensitively. 1.0.2 (8) was installed locally only and never published.

SHA-256: `514548d8995fe1df594c3d8614b304c494ab0ce9d1a8d215298514611f34eab9`. Artifacts:
ignored `.release/1.0.3-6a4658f-notarized/`.

The downloaded ZIP was installed at `/Applications/StatBar.app` over 1.0.2 (8), which
is kept under `~/Code Support/backups/StatBar/`. Native menu, context-menu, keyboard and
VoiceOver checks of the new interface are still pending.

## Verified release: 1.0.0 (build 5)

Prepared October 27, 2026 from committed source
`987aba0f0821f4e11adea5e8bbe30503eac42ad1`. The user explicitly approved the Apple
notarization upload. Apple accepted submission
`da21602f-5f50-4e51-bad1-240c87a26cbd`; signature, stapled ticket and Gatekeeper
verification passed after fresh ZIP extraction. The app is arm64, requires macOS
27.0 in Info.plist and Mach-O, and reports version 1.0.0/build 5.

Final local artifacts are in the ignored `.release/1.0.0-987aba0-notarized/`:

- `StatBar-1.0.0-arm64.zip`
- `StatBar-1.0.0-arm64.zip.sha256`
- `release-manifest.json`

SHA-256: `4f89436e27ea21d2079a53eb52c18c81ec857dcd026ac4fbb590d88c5d6a844e`.
The earlier `.release/1.0.0-987aba0/` directory contains the signed-only staging
artifact; use the **notarized** directory for any publication.

Published October 27, 2026 as [StatBar 1.0](https://github.com/erikrole/StatBar/releases/tag/v1.0.0).
Tag `v1.0.0` points to the exact source commit above. GitHub's latest stable feed
returns 1.0.0, and the downloaded ZIP, checksum and manifest match the local
artifacts byte for byte. The app freshly extracted from that download passed
signature, ticket and Gatekeeper verification.

That downloaded app was installed at `/Applications/StatBar.app`, replacing
0.1.2/build 3 after a graceful quit. The previous app is retained under
`~/Code Support/StatBar/Backups/`. Installed signature, ticket, Gatekeeper and
version/build checks passed. The installed five-second diagnostic returned all
nine metric groups and exactly one normal installed process remained running.
This is manual installation acceptance; automatic updater swap/recovery remains
unverified. See [1.0 readiness](1.0-readiness.md) for tests, live checks and
remaining hardware/interaction boundaries.

## Verified release: 0.1.0 (build 1)

Built October 12, 2026 from source commit
`75e3d8c910cf41459dd6ac826814765350bd53a5`, for Apple Silicon and macOS 27 or later.
Artifacts are retained locally in the ignored `.release/0.1.0-75e3d8c/` directory:

- `StatBar-0.1.0-arm64.zip` — final app with its notarization ticket stapled.
- `StatBar-0.1.0-arm64.zip.sha256` — checksum for the final ZIP.
- `release-manifest.json` — source, version, signing and notarization evidence.

The archive and Developer ID export succeeded with Hardened Runtime and a secure
timestamp. The documented `StatBar-notary` profile was absent; the existing
`ASC Agent` profile was used through `asc notarization submit --wait` after
local Keychain approval, without copying or changing credentials. This was a
manual archive/export/ASC submission followed by the same stapling and ZIP
packaging steps as the release script.

Apple accepted submission `8abdccab-b09a-4ef3-81b7-677f521e57e2`. The final ZIP was
extracted and passed `codesign --verify --deep --strict`, `stapler validate`,
`spctl --assess --type execute` (Notarized Developer ID), and checksum verification.

SHA-256: `2a48078664f92b9706eabe702661ec661b2a6f9754a3b17a4ff6d3c7a27ae3f7`.

Published October 12, 2026 as [StatBar 0.1.0](https://github.com/erikrole/StatBar/releases/tag/v0.1.0).
Tag `v0.1.0` points to the exact source commit above. The signed ZIP and its
SHA-256 file are attached; both downloaded GitHub assets match the local files.
The same release was installed at `/Applications/StatBar.app` and launched,
replacing the development build; installed signature, ticket and Gatekeeper
verification passed.

The source validation and remaining hardware/UI verification limits are recorded
in [performance.md](performance.md).

## Verified updater release: 0.1.1 (build 2)

Published October 23, 2026 at [StatBar 0.1.1](https://github.com/erikrole/StatBar/releases/tag/v0.1.1). Source commit: `e35451c0088208307a1a92ce9f2a8bffd00debf5`. The app and its owned extensions/helpers require macOS 27.0 in Info.plist and Mach-O. The arm64 ZIP is Developer ID signed with Team `T26T3G8C7Q`, accepted by Apple notarization, stapled, and accepted by Gatekeeper after fresh extraction. ZIP/checksum/provenance digests match GitHub. Host tests: 53 reported, 0 skipped, zero failures. AppUpdater’s live download/verification path also passed for this public release.
