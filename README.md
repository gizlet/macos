# Gizlet for macOS

Gizlet Launcher for macOS: discover, install and play Gizlet games and apps on a Mac, keep a profile for everyone who plays, write Gizlet OS to the TF card of an R36S or R36MAX2 handheld, and manage the apps and files on that card offline. A native Swift and SwiftUI app for macOS 14 or later, on Apple silicon and Intel.

Download the latest release from [gizlet.io/install](https://gizlet.io/install), or directly: <https://gizlet.io/assets/macos/download>.

## Features

- **Discover, Games and Apps.** The [Gizlet Store](https://gizlet.io)'s featured gizlets, cover art, search from the sidebar, and each gizlet's page with screenshots and controls. The Store lists every gizlet; one with a package for this Mac's architecture (`aarch64-apple-darwin`, or `x86_64-apple-darwin`, under Rosetta too) has **Get**, the others are marked **Handheld**. Gizlets that have only development releases are listed too, marked **Dev**. Installed gizlets show **Play** or **Update**.
- **Favorites.** ★ on every Store card and gizlet page stars it for the current profile; these are the Library's favorites too, and a gizlet need not be installed on this Mac to be starred. Starring one that has a handheld package (`aarch64-unknown-linux-gnu`, else the static `-musl`, `lite` tier, as the R36 handhelds run) downloads that package in the background, shown in Settings → Store, so it can be put on a card offline; the gizlet's page says whether it is downloaded. At launch and when the TF Card page opens, each starred gizlet's package is brought to the newest release of its channel (Stable, or Dev for a gizlet with only development releases, or the channel of its Mac install), and a cached package whose file no longer matches its recorded SHA-256 is downloaded again. Unstarred in every profile, the package is deleted. Uninstalling a Store gizlet from this Mac keeps its star, and whichever profile uninstalls it, its Store repository and channel are kept while any profile stars it, so its handheld package is still updated.
- **Library.** The installed games and apps as cover tiles: play, quit, favorite, update, choose the [update channel](#update-channels), uninstall and show their saves. Install a local `.gzl` from the toolbar, with ⌘O, or by opening it in Finder.
- **Profiles.** Installed packages are shared; each profile keeps its own saves, favorites, recently played order, language and appearance. Switching from the sidebar takes effect at once.
- **TF Card.** Lists the cards in the reader, marking each a Gizlet OS card (it has the `GIZLETBOOT` boot partition) or another card, and writes and manages them; see [TF cards](#tf-cards). Downloaded images and handheld packages work offline across cards and Launcher restarts.
- **Logs.** View recent Launcher diagnostics, copy them, and open the macOS GitHub issue form to report a problem.
- **Updates.** The System Updates card groups the Launcher and Gizlet OS images for all handhelds in the release manifest. It checks for releases at startup, every two minutes and on request. Each handheld shows its locally stored version. Choose **Check Now** to check for a release or **Download** when a new image is available. The page also lists installed apps’ Store updates, each from its update channel.
- **Settings → Gizlet Site.** Picks one official Gizlet site for the Store, Launcher updates and OS images, shared across all profiles. Discovers official mirrors from the `sites.gizlet.io` TXT record over DoH (`doh.pub`, falling back to `cloudflare-dns.com`), detects the public IP region (racing IPIP.NET and MyIP.LA), or lets you pick a region or pin an official mirror from the list. Keeps the last good mirror list offline.
- **Settings → Store.** See and cancel Store downloads before installation starts, and the handheld packages of starred gizlets being downloaded for cards.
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
scripts/fetch-sdl.sh && bash scripts/fetch-game-host.sh && bash scripts/fetch-card-tool.sh  # bundled helpers for Xcode
open Gizlet.xcodeproj         # run the Gizlet scheme
xcodegen generate             # after changing project.yml
```

The app also bundles `gizlet-card`, the helper that reads and writes a card's data partition: `scripts/fetch-card-tool.sh` downloads the release it pins by URL and SHA-256 (now [v0.1.1](https://github.com/gizlet/card-tool/releases/tag/v0.1.1), universal) into `build/card-tool/`, and every build embeds it beside the app's executable and signs it with the app. `GIZLET_CARD_TOOL=/path/to/gizlet-card` makes that script use a local build instead, for development only; `ci.sh` and `release.sh` always use the pinned release.

Without Xcode, the Command Line Tools build and test the package and a development app:

```sh
cd GizletKit
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
L=/Library/Developer/CommandLineTools/Library/Developer/usr/lib
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker $L
cd .. && scripts/dev-app.sh --open    # build/dev/Gizlet Dev.app
```

The end-to-end tests of the card helper run a real `gizlet-card` (`GIZLET_CARD_TOOL`, or `build/card-tool/gizlet-card`) against a disk image laid out as a Gizlet OS card, whose data filesystem e2fsprogs' `mke2fs` makes (`brew install e2fsprogs`, or `GIZLET_MKE2FS`); when `e2fsck` is there too (`GIZLET_E2FSCK`), every write must leave the filesystem clean under `e2fsck -fn`. Locally, without the helper or `mke2fs`, they are skipped. `ci.sh` installs e2fsprogs with Homebrew when it is missing and runs them against the pinned release with `GIZLET_REQUIRE_CARD_E2E=1`, which makes a missing tool a failure.

| Variable | Effect |
| --- | --- |
| `GIZLET_PREFIX` | Data folder instead of `~/Library/Application Support/Gizlet` |
| `GIZLET_MIRROR` | Overrides the Gizlet site for Store, Launcher updates and OS images with any valid `http://` or `https://` origin without a path (such as `http://localhost:8787` for local development); skips DoH and IP detection, is not persisted, and is not passed to launched apps |
| `GIZLET_ALLOW_DISK_IMAGES=1` | Lists attached disk images on the TF Card page, to test writing and managing a card without one (`hdiutil attach -nomount card.img`) |
| `GIZLET_PAGE` | The page to open on: `discover`, `games`, `apps`, `library`, `updates`, `card` (or its earlier name `flash`), `logs` or `settings` |

## Layout

| Path | Contents |
| --- | --- |
| `App/` | The app target's entry point, icon and generated `Info.plist` |
| `GizletKit/Sources/GizletCore/` | Packages (`ZipArchive`, `Manifest`, `AppLibrary`), profiles, official site selection (`GizletSite`), the Store client and installer, the OS release feed and its system updates (`OSSystemBundle`), image preparation, disks (`Disks`, `AuthOpen`, `CardWriter`), cards (`BootPartition`, `CardTool` for `gizlet-card`, `CardInbox` for plans and results, `HandheldPackage`, `HandheldCache`) and updates (`SSHSignature`, `LauncherUpdate`, `UpdateInstaller`) |
| `GizletKit/Sources/GizletUI/` | The SwiftUI app: models for the window, Store, favorites and handheld packages (`HandheldModel`), images and disks (`FlashModel`), the TF Card page (`CardModel`) and updates, and their views |
| `GizletKit/Tests/GizletCoreTests/` | Swift Testing suites, with a signed Gizlet OS manifest and a signed update manifest as fixtures |
| `GizletKit/Tests/GizletUITests/` | Swift Testing suites for the app's models: one `AppModel` per launch, whatever SwiftUI rebuilds, **Update System…** requests and confirmations, the TF Card page getting its image from a fake Gizlet site signed with a test key, and a card written but not ejected reported done, with Eject Again |
| `scripts/` | `ci.sh`, `release.sh`, `dev-app.sh`, `fetch-sdl.sh`, `fetch-game-host.sh`, `fetch-card-tool.sh` and `import-developer-id.sh` |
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
| `device/launcher.log` | Recent Launcher events: a line per launch, card openings, each **Update System…** request with its confirmation or why it was refused, and card-writing stages and errors |
| `device/launcher/updates/` | Launcher updates being verified |
| `device/launcher/os-images/<vendor>/<model>/` | The verified card image for this handheld and its local version and checksum |
| `device/launcher/os-bundles/<tag>/`, `<tag>.json` | The offline system update of each downloaded image's release: its signed `manifest.json` and `manifest.json.sig` and the Runtime and Launcher files `ota.runtime.path` and `ota.launcher.path` name, laid out as under `<site>/assets/releases/<tag>/`; the `.json` beside it marks it complete |
| `device/store/handheld/<id>/` | A starred gizlet's newest handheld package, `<id>-<version>-<target>-<tier>.gzl`, and `<file>.json` with the fields of its `install` change: `id`, `version`, `kind`, `size`, `sha256`, `repo`, `repository_id`, `channel` |
| `device/store/favorites.json`, `device/store/favorites/<id>.icon` | What is kept of each starred Store gizlet so it shows without the Store: repository, names, color, category, channel, targets and tiers, and its icon |
| `profiles/<id>/profile.ini` | A profile's name |
| `profiles/<id>/launcher/settings.ini`, `recent.ini` | Its language, appearance and favorites (`favorite = <id>` lines, installed or not); when each app last ran |
| `profiles/<id>/launcher/input.json` | Its key and controller mapping, only while it differs from the defaults |
| `profiles/<id>/apps/<app-id>/` | An app's saves, `GIZLET_SAVE_DIR`; kept when the app is uninstalled |

Installing checks the package as Gizlet OS does: a zip of stored or deflated entries with canonical relative names, no links, devices, setuid files, encryption or ZIP64, names that do not collide by case or Unicode form, and every file matching `CHECKSUMS`. Its `manifest.json` must be an app for this Mac's target and tier, and its entry a Mach-O executable of that CPU (or a script). It is unpacked beside the installed version and swapped in whole. An app runs with its folder as the working directory and `GIZLET_APP_ID`, `GIZLET_APP_DIR`, `GIZLET_SAVE_DIR`, `GIZLET_LANG`, `GIZLET_SWAP_AB=0` and `GIZLET_PROFILE_ID`, and with `GIZLET_INPUT_CONFIG`, the path of the profile's `input.json`, when it has one.

## TF cards

The TF Card page lists the external and removable disks Disk Arbitration reports, as they are inserted, unmounted and ejected, each marked a Gizlet OS card or another card. Selecting a Gizlet OS card shows, without a password, its handheld's model (the kernel's `Machine model:` line in `gizlet.log` on the boot partition) and when it last started (that file's date). A Gizlet OS card offers **Open This Card…**, **Update System…** and **Erase and Write…**; another card offers **Erase and Write…**.

The page gets its Gizlet OS image itself; it never needs a visit to Updates. When a card is selected or opened, and when **Erase and Write…** shows, it asks the Gizlet site for the newest release (reusing an answer under a minute old), and when the handheld's image on this Mac is missing or older, downloads the newest one and its release's Runtime and Launcher, checked as Updates checks them. A newer image that is here without its Runtime and Launcher gets only those. Progress shows on the page: under the selected card, in the image section of **Erase and Write…**, and in the opened card's System row. **Update System…** and **Erase and Write…** wait while the newest release is looked for or downloaded (a notice says so if asked meanwhile), so an older image is never written then. Offline, or when the download fails, the image already on this Mac is used and the page says so, with **Try Again**; with no image at all, it says the newest could not be downloaded and why. After an offline check, the next release check that reaches the site (Updates checks every two minutes) starts the download by itself. An image never replaces one that a pending system update will write. The page uses the release's handheld: an image kept under a board name the release no longer lists gives way to the release's.

**Erase and Write…** takes a downloaded Gizlet OS image by handheld and version, or a local `.img` or `.img.gz`. With **Also write favorite apps**, the current profile's starred gizlets whose handheld packages are downloaded go on the new card (each ticked by default; a service asks for confirmation when ticked, as it runs as root on the handheld). The image is checked, the card written and read back byte for byte, its data partition grown with `gizlet-card grow` to fill the card (as Gizlet OS's `flash.sh` and the Windows Launcher do), and the apps put in its inbox; the handheld installs them at its first start and stars them on Home. Only images whose boot partition `features` file lists `card-inbox` (Gizlet OS 0.5.0 and later) take apps.

**Update System…** writes the downloaded image's boot and system areas and keeps the data partition with installed gizlets, profiles, saves, Wi-Fi networks and settings, checking first that the card and image have matching partitions and the Gizlet OS data filesystem. It then puts the same release's signed Runtime and Launcher update in the card's inbox, as `system-<tag>/`, which the handheld verifies and installs at its next start through its system update, with trial and rollback. When it cannot start now (something is being written to or read from the card, an update is being prepared, the disk cannot be written, it is not a Gizlet OS card, the newest image is being looked for or downloaded, no image is on this Mac, or the opened card can only be viewed), a notice says why instead. Every request, refusal, confirmation and step is recorded in `device/launcher.log`. For cards with `setup.ini` or `authorized_keys` in the boot partition, use the [Gizlet OS update script](https://github.com/gizlet/os/blob/main/boards/gameconsole/r36s/README.md#writing-a-card) to carry those files forward.

**Open This Card…** asks for an administrator password once: the card's volumes are unmounted after its boot partition was read, `authopen` opens the whole disk read/write, and the descriptor is handed to the bundled `gizlet-card serve --fd 3 --offset <partition 3>`, which reads and writes the ext4 data partition through it without any macOS file system driver, until **Eject** or leaving the page closes it. The card is never mounted in Finder. Opening replays a journal the handheld left (it lost power); a data partition a desktop write cut short, or one with errors, opens read-only and says to start the card in the handheld once, which repairs it. A card whose system's `features` lacks `card-inbox` (before Gizlet OS 0.5.0) can be viewed, and changed only after **Update System…**, in the same opening.

- **Apps** lists the installed apps and services with their version, kind, source (the Store repository, or a file) and **DEV** on the development channel, the card's handheld model, system release, free space, and how the last changes went (`results.json`). Online, Store updates are found as the Store's update check finds them, for the card's target and tier (from `device/info.json`, else an R36's) and each app's channel; offline, from newer handheld packages on this Mac. **Update**, **Uninstall**, **Install** from the profile's favorites, **Open .gzl File…** and **Update System** are recorded as pending changes, marked (Will install, Will update, Will uninstall, Will update the system) and undone with another click. Changes the card already has waiting from an earlier write are marked in blue as on the card (On the card · installs at next start, … updates to <version>, … uninstalls, … updates the system); their **Undo** takes them off the card at the next **Write Changes**. With no edits of its own, the page says how many changes are on the card and to eject it and start the handheld to apply them, with **Eject**; once the handheld has run that plan, its results show instead. Writing the plan again keeps their files as the card has them, so they need no copy on this Mac (`stage` entries without `src`). A package is checked first as the handheld checks it (`CHECKSUMS`, target, tier, ID); a service needs confirming once, on the Mac. **Write Changes** is available when everything fits: the files on the card first, and then each package unpacked in the order the handheld installs them. A package waiting on the card counts its unpacked size as this Mac checked it, or else from the sizes and count of its zip entries that `gizlet-card info` reads from its zip directory; only without either does its compressed size stand in. It writes a new system first if there is one, checks the data partition (`gizlet-card check`; with problems nothing is written), copies the packages and `plan.json` into `device/inbox/`, checks again and ejects the card.

Every write ejects the card the same way. Closing the card's device makes macOS read its partitions again, so its volumes stay blocked from mounting until the eject has ended; the eject unmounts first and, while Disk Arbitration says the card is busy, tries again for about five seconds. If it still cannot be ejected, the write is reported done, since what was written is on the card and checked, with why it could not be ejected (the dissenting app's own words, or the processes with files open on its volumes, as Finder names them) and **Eject Again**. `device/launcher.log` records `Card: written; eject failed: …`. The handheld uninstalls, installs and updates at its next start, without a connection, and writes `results.json`.
- **Files** browses each profile's home folder (`/home` on the handheld) by the profile's name: **Add Files…** copies files and folders in (a name taken gets " (2)"; `._*`, `.DS_Store`, `Thumbs.db`, `desktop.ini`, links and special files are skipped, and the skipped ones are listed), **Export To…** copies the selection to a folder on this Mac (two names differing only in case get " (2)"), and **Delete** removes it. Copies stop before starting when the card lacks the space. The data partition is checked before the first write of an opening. The tab shows the first profile when it opens. A card with no profiles yet, or a profile without its home folder, says to start the handheld once and open the card again; a folder being read shows a spinner. A card whose system lacks `card-inbox` says at the top of the tab that files can be copied from it but not to it until its system is updated, with **Update System…** beside that. A disabled **Add Files…**, **Export To…** or **Delete** says why in its tooltip.

In the data partition the Launcher writes only `device/inbox/` (app changes) and the profiles' `home/` folders (files); it reads `device/info.json`, the packages' `manifest.json`, `device/store/origins.json` and `profiles/<id>/profile.ini`, and nothing else. While it writes, the filesystem is marked not valid, and closing marks it valid again and checks it; a check that fails is reported and recorded in `device/launcher.log`.

`gizlet-card` is [gizlet/card-tool](https://github.com/gizlet/card-tool), a separate program built from e2fsprogs' libext2fs and licensed under the GPL-2.0; its source and licence are in that repository. The Launcher runs it as the user with only the card's descriptor, and talks to it over its standard input and output. The startup disk and every disk behind its APFS container, the disks holding the app and its data, internal fixed disks, disk images, APFS containers and write-protected cards are never offered.

Updates and the TF Card page find releases through `<site>/api/v1/os/releases/latest` (using the active Gizlet site) and verifies the manifest with the Gizlet OS release key. A downloaded image must match the size and SHA-256 in that manifest. A `.img.gz` is unpacked and its gzip CRC checked before the new version replaces the handheld’s previous cached image. The TF Card page reads the selected local image. After the user confirms the exact card (and types its name when it is over 256 GB), the card is unmounted and macOS's `authopen` asks for an administrator password and passes back only the open device. The card's identity, including when it appeared, is checked before authorization, after it, and against the opened device, so a card taken out or swapped needs confirming again. The image is written in whole sectors, flushed and read back for a byte-for-byte comparison before the card is ejected. A card being written or copied to postpones the Launcher's own update.

## CI and code review

Pull requests to `main` need two checks, set up from the shared [Gizlet workflows](https://github.com/gizlet/.github). When a pull request from a branch in this repository is opened, pushed to, reopened or marked ready, `triage.yml` has gizlet-bot comment `/ci` and `/codex-review` for its head; a writer can comment either again. Fork pull requests are never built.

- `CI` (`ci.yml`) runs `scripts/ci.sh`, which includes the `gizlet-card` end-to-end tests, on the self-hosted Mac that the `RUNNERS` organization variable maps to `macos-arm64`, falling back to GitHub's `macos-26` runner. The job checks out the pull request with a read-only token and no secrets, and builds are signed ad hoc.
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
