# GeckoHarbor Backup as a Flatpak

`com.geckoharbor.Backup`: the same window and tray icon as the openSUSE and
Mint/Ubuntu clients (`linux/geckoharbor-backup-gui`), running fully
sandboxed. For immutable desktops such as openSUSE Kalpa and Aeon, Fedora
Silverblue/Kinoite, and any distribution with Flatpak.

## How it differs from the RPM and .deb

The packages mount the NAS share as root (pkexec, cifs, systemd units) and
back up with rsync on a systemd timer. None of that is possible in a sandbox,
so with `FLATPAK_ID` set the window switches to:

- **SMB from the app itself.** `ghsmb.py` (smbprotocol) logs in to
  `\\NAS\Backup-<user>`, mirrors each folder like `rsync -rt --delete
  --delete-excluded --modify-window=2` (new and changed files copied, files
  deleted here deleted there, the same default and own skip patterns, a missing
  folder never mirrored), puts single files under `Files/<full path>`, and writes
  the same `status.json` (tray icon) and `.geckoharbor-backup.json` (the NAS's
  Desktop Backup page; client `flatpak`). Samba refuses a rename onto an existing
  file, so an upload replaces the old copy by removing it first.
- **The password** goes to the desktop's password store (Secret Service: KWallet,
  GNOME Keyring) when it is unlocked, otherwise to a file only the user can read
  in the app's own folder. A scheduled backup never pops up a wallet dialog.
- **The schedule** is run by the program itself (the tray icon), started at
  login through the background portal; a time missed while the computer was
  off runs at the next start, like `Persistent=true`. Hiding the tray icon
  keeps the schedule running.
- **Restore** browses the latest backup and the read-only versions share over
  SMB and downloads the chosen folders and files. **Open my backups** opens
  `smb://NAS/Backup-<user>/<computer>` in the file manager.
- **`.local` names**: the runtime has no mDNS, so `geckoharbor.local` is asked
  of the computer's Avahi over D-Bus.

Permissions: network, Wayland/X11, `home` (the folders you choose, and
restoring into them), `org.freedesktop.secrets`, the tray icon and
notifications, and Avahi on the system bus.

## Building

On a computer with flatpak (for example the Kalpa test VM), once:

```sh
flatpak install --user flathub org.flatpak.Builder org.kde.Sdk//6.11 com.riverbankcomputing.PyQt.BaseApp//6.11
```

Then:

```sh
make flatpak-src                       # dist/flatpak: the manifest (pinned wheels with SHA-256) and the sources
# copy dist/flatpak to the build computer, there:
flatpak run org.flatpak.Builder --user --force-clean --repo=repo build com.geckoharbor.Backup.json
flatpak build-bundle --runtime-repo=https://dl.flathub.org/repo/flathub.flatpakrepo \
    repo GeckoHarbor-Backup-1.9-1.flatpak com.geckoharbor.Backup stable
```

Copy the bundle back and sign it here (the signing key never leaves this computer):

```sh
gpg --homedir ~/.local/share/geckoharbor/signing-gnupg --local-user FF769ED91D08224CBCB0B86260AFCBAD14A63025 \
    --armor --detach-sign GeckoHarbor-Backup-1.9-1.flatpak
```

The base app's QtWebEngine and Qt PDF are removed in the build (the app is
54 MB installed, the bundle about 10 MB).

## Where it's published

Only on the website (`MicroOS-NAS-Web/download`, listed in the docs under
*Back up your PCs*). It is **not** part of the NAS package or the DesktopClient
share: the NAS's Desktop Backup page links to the website instead.

## Installing

Double-click the `.flatpak` file (Discover installs it), or:

```sh
flatpak install --user GeckoHarbor-Backup-1.9-1.flatpak
```

The KDE 6.11 runtime comes from Flathub if it isn't installed yet. Then open
**GeckoHarbor Backup** from the menu and connect to the NAS: no administrator
password is needed.
