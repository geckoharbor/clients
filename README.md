# GeckoHarbor clients

The programs that back up computers and phones to a [GeckoHarbor](https://geckoharbor.com) NAS:

- **Desktop Backup** for **Windows 10 and 11**, **openSUSE Tumbleweed and Leap** (RPM), **Linux Mint and
  Ubuntu** (.deb), and any Linux with **Flatpak**. Each PC copies the folders and files you choose to your own
  share on the NAS, on a schedule you set; the NAS keeps a read-only version after every backup.
- **The GeckoHarbor app for Android** (Phone Connect): backs up the phone's original photos and videos to the
  NAS, and shows the NAS's alerts. Its source is in `android/`; the app itself is for GeckoHarbor accounts and
  is downloaded from the [portal](https://geckoharbor.com/portal/) (My NAS → Download the app).

**Download:** the newest release is under [Releases](https://github.com/geckoharbor/desktop-backup/releases/latest).
Your NAS also shares the clients itself, in the `DesktopClient` folder, while Desktop Backup is on.

## Install

The NAS owner first allows backups for your NAS user (Desktop Backup on the NAS). Then:

- **Windows:** unzip `GeckoHarbor-Backup-Windows-<version>.zip` and double-click `Install.cmd`.
- **openSUSE:** download the `.rpm` and the
  [signing key](https://geckoharbor.com/download/GeckoHarbor-signing-key.asc), trust the key once
  (`sudo rpm --import GeckoHarbor-signing-key.asc`), then double-click the `.rpm`, or run
  `sudo zypper install ./geckoharbor-backup-client-<version>.noarch.rpm`.
- **Linux Mint, Ubuntu:** download the `.deb` and double-click it.
- **Flatpak:** see [flatpak/README.md](flatpak/README.md).

Then open **GeckoHarbor Backup**, connect with your NAS user, and choose what to back up, when, and how
(never overwrite, back up only, or keep in sync). The guide: [geckoharbor.com/docs](https://geckoharbor.com/docs/backup.html).

**Check a download:** every file has a `.asc` signature by the GeckoHarbor signing key (fingerprint
`FF76 9ED9 1D08 224C BCB0 B862 60AF CBAD 14A6 3025`): `gpg --verify <file>.asc <file>`. `SHA256SUMS` lists
them all (`sha256sum -c SHA256SUMS`).

## What's here

| Folder | |
|---|---|
| `DesktopClient/` | the folder the NAS shares, as it is shared: the Windows client (PowerShell), the Linux backup engine (`openSUSE/geckoharbor-backup`, bash and rsync) with `install.sh`, and the READMEs |
| `linux/` | the window and tray icon (`geckoharbor-backup-gui`, Python and Qt), setup, mount helper, systemd user units and the RPM spec |
| `debian/` | the .deb control file |
| `flatpak/` | the Flatpak's own engine (`ghsmb.py`, SMB without root or mounts) and its build notes |
| `lang/` | the language packs (Spanish, German, Hindi; English is built in) |
| `android/` | the Android app (Kotlin, Jetpack Compose; `com.geckoharbor.photos`) and its unit tests |
| `tools/`, `tests/` | building, checking the language packs, the tests |

## Build

```sh
make check          # syntax, ASCII-only Windows scripts, complete language packs
make test           # check, then the tests
make release        # test, then build and sign: dist/<version>/
```

Building needs `rpm-build`, `rsync` and Python 3 with PyQt6 (for the window's test); signing needs the
GeckoHarbor signing key, which stays on the signing computer. The versions are `Version`/`Release` in
`linux/geckoharbor-backup-client.spec` and `$GhVersion` in `DesktopClient/Windows/GeckoHarbor-Backup-Common.ps1`.

**Android:** `cd android && ./gradlew testDebugUnitTest assembleDebug` (Android SDK; set `sdk.dir` in
`android/local.properties`, which stays out of git), or `make android-test`.

**Translations:** every text the clients show is English in the code; `python3 tools/client_strings.py missing`
lists what a language pack lacks, `sync` copies the packs to the Windows client.

## Help

Questions and problems: [r/GeckoHarbor](https://www.reddit.com/r/GeckoHarbor/). Security problems: please
report them privately, see [geckoharbor.com/security](https://geckoharbor.com/security/).

License: GPL-3.0-or-later.
