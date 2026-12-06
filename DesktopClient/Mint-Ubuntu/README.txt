GeckoHarbor Backup for Linux Mint and Ubuntu (preview)
======================================================

A preview: it works and is tested on Linux Mint 22.3 (Cinnamon), but it may
still change before it's finished. Ubuntu 24.04 uses the same packages and
should work the same way.

Before you start
  - The NAS owner turned on Desktop Backup and allowed backups for your NAS
    user (Desktop Backup on the NAS).
  - You know your NAS user and password (made in Teams on the NAS).

Install (double-click)
  1. Copy geckoharbor-backup-client_1.6-2_all.deb from this share to your
     Downloads folder.
  2. Double-click it there. The Package Installer opens; click Install
     Package and enter your password. What it needs (Python Qt) comes
     with it.
  3. Open "GeckoHarbor Backup" from the menu and choose your language:
     English, Spanish, German or Hindi.
  4. On "NAS connection", enter the NAS name (geckoharbor.local, or its IP
     address), your NAS user and password, and click Connect. Your password
     for this computer is asked once, to connect the share.
     If the NAS isn't found and the firewall is on, allow network discovery
     once in a terminal:
         sudo ufw allow 5353/udp
     or enter the NAS's IP address instead.

Check the package (optional)
  The .deb is signed by the GeckoHarbor signing key (the .asc next to it):
      gpg --import GeckoHarbor-signing-key.asc
      gpg --verify geckoharbor-backup-client_1.6-2_all.deb.asc geckoharbor-backup-client_1.6-2_all.deb
  The key's fingerprint is
      FF76 9ED9 1D08 224C BCB0  B862 60AF CBAD 14A6 3025

Choose what to back up
  The GeckoHarbor Backup window has three tabs:
    What to back up   folders and single files, and files to skip (*.iso)
    When              every day at a time, every few hours, or only when you
                      click Back up now; and the tray icon at login
    NAS connection    reconnect, or remove it from this computer
  The tray icon (bottom right) is green when the last backup was fine;
  hover over it to see what's happening.

Restore files
  Click Restore files... (also in the tray icon's menu). Choose a version, or
  the latest backup, select folders or files and restore them to their
  original place or to a folder. If a file is already there, you choose to
  replace it or keep both. Nothing on this computer is deleted.
  The first time, the NAS's read-only share of earlier versions is connected
  (your password is asked once).

What is backed up
  The folders you chose are copied to Backup-<NAS user>/<computer name> on
  the NAS.
  How they are copied is up to you (When tab > How to copy):
    Never overwrite files  only files the NAS doesn't have yet; a file
                           already there is never replaced or deleted
    Back up only           new and changed files; files deleted here stay
                           on the NAS
    Keep in sync           (the default) the NAS copy is kept the same as
                           here, so files deleted here are deleted there too
  Missed backups (When tab > Automatically run missed backups, off unless
  ticked): a backup missed while the computer was off, asleep or offline
  runs once as soon as the NAS can be reached. The Logs tab lists every
  backup of this computer, newest first.
  After each backup the NAS keeps a read-only version, so changed or deleted
  files can be brought back.

Remove it
  "Remove from this computer" on the NAS connection tab, then uninstall
  geckoharbor-backup-client in the Software Manager (or: sudo apt remove
  geckoharbor-backup-client). Your backups stay on the NAS.

  A backup on the NAS is one copy. RAID on the NAS is NOT a backup of the NAS
  itself: keep important files somewhere else too.
