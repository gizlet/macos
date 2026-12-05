# Gizlet for macOS

Gizlet Launcher for macOS: discover, install and play Gizlet games and apps on a Mac, keep a profile for everyone who plays, and write Gizlet OS to an SD card for the R36S and R36MAX2 handhelds. A native Swift and SwiftUI app for macOS 14 or later, on Apple silicon and Intel.

Download the latest release from [gizlet.io/install](https://gizlet.io/install), or directly: <https://gizlet.io/assets/macos/download>.

## Features

- **Discover, Games and Apps.** The [Gizlet Store](https://gizlet.io)'s featured gizlets, cover art, search from the sidebar, and each gizlet's page with screenshots and controls. The Store lists every gizlet; one with a package for this Mac's architecture (`aarch64-apple-darwin`, or `x86_64-apple-darwin`, under Rosetta too) has **Get**, the others are marked **Handheld**. Gizlets that have only development releases are listed too, marked **Dev**. Installed gizlets show **Play** or **Update**.
- **Library.** The installed games and apps as cover tiles: play, quit, favorite, update, choose the [update channel](#update-channels), uninstall and show their saves. Install a local `.gzl` from the toolbar, with ⌘O, or by opening it in Finder.
- **Profiles.** Installed packages are shared; each profile keeps its own saves, favorites, recently played order, language and appearance. Switching from the sidebar takes effect at once.
- **Flash.** Choose a downloaded Gizlet OS image by handheld and version, or open a local `.img` or `.img.gz`. Flash writes the card and reads it back to verify it. Downloaded images work offline across cards and Launcher restarts.
- **Logs.** View recent Launcher diagnostics, copy them, and open the macOS GitHub issue form to report a problem.
- **Updates.** The System Updates card groups the Launcher and Gizlet OS images for all handhelds in the release manifest. It checks for releases at startup, every two minutes and on request. Each handheld shows its locally stored version. Choose **Check Now** to check for a release or **Download** when a new image is available. The page also lists installed apps’ Store updates, each from its update channel.
- **Settings → Gizlet Site.** Picks one official Gizlet site for the Store, Launcher updates and OS images, shared across all profiles. Discovers official mirrors from the `sites.gizlet.io` TXT record over DoH (`doh.pub`, falling back to `cloudflare-dns.com`), detects the public IP region (racing IPIP.NET and MyIP.LA), or lets you pick a region or pin an official mirror from the list. Keeps the last good mirror list offline.
- **Settings → Store.** See and cancel Store downloads before installation starts.
- **Settings → Controllers.** Choose which keys and controller buttons act as each Gizlet button and stick direction, and how large each stick's dead zone is, for the current profile. The same sheet tests them: it lights the Gizlet controls held, draws both sticks before and after their dead zones, and shows how far the triggers are pulled. Keys still move around the sheet; turn on **Test Keyboard** to test Tab, the arrows, Space, Return and Esc as well, and press Esc to end it. Controllers are read through SDL 3 as standard gamepads. Escape, Tab, the function keys and the modifier keys belong to the system and cannot be bound, and a file that lists them has them dropped. Apps that read their controls through [gizlet/device-input](https://github.com/gizlet/device-input), whose rules and defaults (`spec/`) the sheet follows, use the mapping from their next start; other apps keep their own keys.
- **Menu bar.** Choose **Open Gizlet** from the `g_` icon to bring back the Launcher window, or **Quit Gizlet** (⌘Q) to exit. Opening another copy, including the development build, brings the running Launcher forward. Packages opened in Finder go to that same instance.
- Follows the system language by default. Each profile can choose English, Japanese, Simplified Chinese or Traditional Chinese in Settings. Light and dark appearance and keyboard navigation are supported throughout.

## Update channels

Each gizlet installed from the Store updates from one of the Store's two [release channels](https://github.com/gizlet/gizlet#release-channels): **Stable**, its stable releases, or **Dev**, its highest release counting development versions such as `0.2.3-dev.44`. The channel belongs to the Mac, so every profile shares it.

- A new install is on Stable. A gizlet with only development releases (marked **Dev** in the Store, **Dev only** on its page, where **Get Dev** installs it) is installed from Dev and stays on it, as is one whose stable release has no Mac package while its newer development release has (its page asks the Store, then offers **Get Dev**).
- Choose **Update Channel** from a cover's menu in the Library, or on the gizlet's Store page, which also picks the channel before installing. Each channel shows the version it installs, ✓ on the current one.
- Switching checks that gizlet for an update at once. A different version is offered, not installed: **Update to <version>** in the cover's menu, and in Updates. Going back to Stable when its release is older than the installed development version is a downgrade, offered as **Switch Back to Stable**; every profile keeps its saves. While a gizlet has no stable release, the installed development version stays.
- A gizlet on Dev has a **DEV** badge in the top-left corner of its cover in the Library, on Store cards and its page, and on its icon in Updates.
- Store lists, search and Discover ask with `channel=dev`, so development-only gizlets show. Installing sends the chosen `channel`, and update checks send each gizlet's `channel` in `POST /api/v1/updates`; an update for a channel the gizlet has left since is not installed.
- Versions compare as the Store's `compareVersions` does: any number of numeric parts, then SemVer prerelease order, so `0.2.2 < 0.2.3-dev.9 < 0.2.3-dev.44 < 0.2.3`.
- The Launcher's own updates (`macos/latest.json`) have no channel.

## Build and test

Desktop packages with a `.wasm` entry use the bundled Gizlet game player. The player owns the window, applies the current profile's bindings and sends logical control states to the game. See the [hosted game interface](https://github.com/gizlet/skill/tree/main/skills/gizlet-dev/assets/hosted-game).

Needs Xcode 16 or later on macOS 14 or later. The app target is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen); the logic and UI live in the `GizletKit` Swift package. The app embeds SDL 3 for Settings → Controllers: `scripts/fetch-sdl.sh` downloads the pinned release, checks its SHA-256 and keeps its framework in `build/sdl/`. `ci.sh`, `release.sh` and `dev-app.sh` run it; run it once before building in Xcode.

```sh
scripts/ci.sh                 # what CI runs: tests, a universal Release build, release tool tests
scripts/fetch-sdl.sh && bash scripts/fetch-game-host.sh  # bundled helpers for Xcode
open Gizlet.xcodeproj         # run the Gizlet scheme
xcodegen generate             # after changing project.yml
```

Without Xcode, the Command Line Tools build and test the package and a development app:

```sh
cd GizletKit
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F
cd .. && scripts/dev-app.sh --open    # build/dev/Gizlet Dev.app
```

| Variable | Effect |
| --- | --- |
| `GIZLET_PREFIX` | Data folder instead of `~/Library/Application Support/Gizlet` |
| `GIZLET_MIRROR` | Overrides the Gizlet site for Store, Launcher updates and OS images with any valid `http://` or `https://` origin without a path (such as `http://localhost:8787` for local development); skips DoH and IP detection, is not persisted, and is not passed to launched apps |
| `GIZLET_ALLOW_DISK_IMAGES=1` | Lists attached disk images in Flash, to test writing without a card |
| `GIZLET_PAGE` | The page to open on: `discover`, `games`, `apps`, `library`, `updates`, `flash`, `logs` or `settings` |

## Layout

| Path | Contents |
| --- | --- |
| `App/` | The app target's entry point, icon and generated `Info.plist` |
| `GizletKit/Sources/GizletCore/` | Packages (`ZipArchive`, `Manifest`, `AppLibrary`), profiles, official site selection (`GizletSite`), the Store client and installer, the OS release feed, image preparation, disks (`Disks`, `AuthOpen`, `CardWriter`) and updates (`SSHSignature`, `LauncherUpdate`, `UpdateInstaller`) |
| `GizletKit/Sources/GizletUI/` | The SwiftUI app: models for the window, Store, Flash and updates, and their views |
| `GizletKit/Tests/GizletCoreTests/` | Swift Testing suites, with a signed Gizlet OS manifest and a signed update manifest as fixtures |
| `scripts/` | `ci.sh`, `release.sh`, `dev-app.sh`, `fetch-sdl.sh` and `import-developer-id.sh` |
| `devops/` | `release.py` (update manifest and R2 upload) with its tests, `allowed_signers`, the Apple intermediate and `secrets/release.enc.yaml` |
| `design/app-icon.svg` | The icon's source; `App/Resources/Assets.xcassets` holds its rendered sizes |

## Data

`~/Library/Application Support/Gizlet` is laid out as a Gizlet OS card's data partition:

| Path | Holds |
| --- | --- |
| `device/packages/apps/<id>/` | An installed package, shared by every profile |
| `device/packages/apps/<id>/` extended attribute `io.gizlet.store-origin` | The source repository and GitHub repository id used to match Store updates, and the update channel, `"channel": "stable"` or `"dev"` (none is stable). Older installs fall back to their entry in `device/store/origins.json`, with the same fields; switching the channel of one writes its record here. Rewriting a record keeps the fields this version does not know, and Launchers from before channels ignore `channel`. |
| `device/current-profile` | The profile in use |
| `device/settings/site.json`, `mirrors.txt`, `site-location.json` | Device-wide Gizlet site preferences (region and official mirror), cached `sites.gizlet.io` mirror table, and cached IP region detection |
| `device/launcher.log` | Recent Launcher events, including card-writing stages and errors |
| `device/launcher/updates/` | Launcher updates being verified |
| `device/launcher/os-images/<vendor>/<model>/` | The verified card image for this handheld and its local version and checksum |
| `profiles/<id>/profile.ini` | A profile's name |
| `profiles/<id>/launcher/settings.ini`, `recent.ini` | Its language, appearance and favorites; when each app last ran |
| `profiles/<id>/launcher/input.json` | Its key and controller mapping, only while it differs from the defaults |
| `profiles/<id>/apps/<app-id>/` | An app's saves, `GIZLET_SAVE_DIR`; kept when the app is uninstalled |

Installing checks the package as Gizlet OS does: a zip of stored or deflated entries with canonical relative names, no links, devices, setuid files, encryption or ZIP64, names that do not collide by case or Unicode form, and every file matching `CHECKSUMS`. Its `manifest.json` must be an app for this Mac's target and tier, and its entry a Mach-O executable of that CPU (or a script). It is unpacked beside the installed version and swapped in whole. An app runs with its folder as the working directory and `GIZLET_APP_ID`, `GIZLET_APP_DIR`, `GIZLET_SAVE_DIR`, `GIZLET_LANG`, `GIZLET_SWAP_AB=0` and `GIZLET_PROFILE_ID`, and with `GIZLET_INPUT_CONFIG`, the path of the profile's `input.json`, when it has one.

## Writing a card

Select **Update Card** for an existing Gizlet OS card that uses the local profiles layout. The Launcher checks that the card and image have matching partitions and the Gizlet OS data filesystem, writes and verifies the boot and system area, and preserves the data partition with installed Gizlets, profiles, saves, Wi-Fi networks and settings. For cards with `setup.ini` or `authorized_keys` in the boot partition, use the [Gizlet OS update script](https://github.com/gizlet/os/blob/main/boards/gameconsole/r36s/README.md#writing-a-card) to carry those files forward. **Erase and Write** performs a whole-card install.

Flash lists the external and removable disks Disk Arbitration reports, as they are inserted, unmounted and ejected. The startup disk and every disk behind its APFS container, the disks holding the app and its data, internal fixed disks, disk images, APFS containers and write-protected cards are never offered.

Updates finds releases through `<site>/api/v1/os/releases/latest` (using the active Gizlet site) and verifies the manifest with the Gizlet OS release key. A downloaded image must match the size and SHA-256 in that manifest. A `.img.gz` is unpacked and its gzip CRC checked before the new version replaces the handheld’s previous cached image. Flash reads the selected local image. After the user confirms the exact card (and types its name when it is over 256 GB), the card is unmounted and macOS's `authopen` asks for an administrator password and passes back only the open device. The card's identity, including when it appeared, is checked before authorization, after it, and against the opened device, so a card taken out or swapped needs confirming again. The image is written in whole sectors, flushed and read back for a byte-for-byte comparison before the card is ejected.

## CI and code review

Pull requests to `main` need two checks, set up from the shared [Gizlet workflows](https://github.com/gizlet/.github). When a pull request from a branch in this repository is opened, pushed to, reopened or marked ready, `triage.yml` has gizlet-bot comment `/ci` and `/codex-review` for its head; a writer can comment either again. Fork pull requests are never built.

- `CI` (`ci.yml`) runs `scripts/ci.sh` on the self-hosted Mac that the `RUNNERS` organization variable maps to `macos-arm64`, falling back to GitHub's `macos-26` runner. The job checks out the pull request with a read-only token and no secrets, and builds are signed ad hoc.
- `Codex Code Review` (`codex-review.yml`) reviews the diff, with attention to disk-writing target checks, privilege boundaries, update verification and profile data.

Merging uses squash commits; `main` requires both checks.

## Releases and updates

Push a `vMAJOR.MINOR.PATCH` tag (minor and patch below 100) on a commit in `main`, annotated with the release notes. The Release workflow (`release.yml`) runs `scripts/ci.sh` and `scripts/release.sh`, the only job given the `SOPS_AGE_KEY` organization secret, which decrypts `devops/secrets/release.enc.yaml`. It runs where pull-request code never ran: the runner `RUNNERS` maps to `macos-arm64-release`, which must not also serve `macos-arm64`, or else GitHub's `macos-26`, a fresh virtual machine for each job. A persistent Mac that builds pull requests could keep something running that captures the next release's credentials.

1. Imports the Developer ID Application identity of team `D82Y886BX5` into a temporary keychain, and archives a universal `Gizlet.app` with the hardened runtime and a secure timestamp.
2. Notarizes the app with the App Store Connect API key, staples the ticket, and checks it with `spctl`; packs it as `Gizlet-<version>.zip` for updates.
3. Builds separate `Gizlet-<version>-arm64.dmg` and `Gizlet-<version>-x86_64.dmg` installers. CI notarizes and staples each image and checks both the image and its app with Gatekeeper.
4. `devops/release.py` writes `manifest.json` with the version, minimum macOS, notes, and the size and SHA-256 of both installers and the universal update ZIP. The manifest retains `dmg` as an alias for `dmgs.arm64` for schema 1 update clients. The script signs the manifest with `ssh-keygen -Y sign` (namespace `gizlet-macos-update`) and uploads `macos/releases/<tag>/` to the `gizlet-assets` R2 bucket. The signed manifest is uploaded last, and existing releases are immutable.
5. After every file downloads from `https://gizlet.io/assets/macos/releases/<tag>/` with its SHA-256, it uploads `macos/latest.json` (the manifest's text and signature), unless a newer version is already there.

A last job attaches both DMGs and the signed manifest to a GitHub release. gizlet.io serves version folders as immutable and `latest.json` with `Cache-Control: no-cache`, so each check revalidates it.

The Launcher reads `latest.json` when it starts and every 120 seconds. It verifies the signature with the key built into it (`TrustedKeys.swift`, the same as `devops/allowed_signers`), and offers a newer version that runs on this macOS. Installing downloads the archive, checks its size and SHA-256, and requires exactly one `Gizlet.app` of that version with bundle ID `io.gizlet.macos`, signed by Developer ID team `D82Y886BX5`, notarized, and valid with its nested code. Then it quits, and a helper replaces the app, keeping the old one until the new one is in place, and opens it. A card being written postpones the install; any failed check keeps the running version. Settings can also check at once and open Gizlet at login.

To set up the signing identity, run `scripts/import-developer-id.sh FILE.p12` and enter the file's password; it stores only the Developer ID Application identity under a new password. The notarization key, update key and R2 credentials are in the same file; edit it with `sops devops/secrets/release.enc.yaml`.
