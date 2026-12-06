GeckoHarbor Backup for openSUSE Tumbleweed and Leap
====================================================

Before you start
  - The NAS owner turned on Desktop Backup and allowed backups for your NAS
    user (Desktop Backup on the NAS).
  - You know your NAS user and password (made in Teams on the NAS).

First: copy these files to your computer
  Drag geckoharbor-backup-client-1.6-2.noarch.rpm and
  GeckoHarbor-signing-key.asc from this share into your Downloads folder.
  The installer runs as the system, and the system can't read a share that
  your file manager opened for you ("Cannot copy package ... to temporary
  repository"). From your own disk it works.

Once per computer: trust the GeckoHarbor signing key
  In Downloads, right-click > Open Terminal Here (Dolphin) or Open in
  Terminal (Files), and run:

      sudo rpm --import GeckoHarbor-signing-key.asc

  The key's fingerprint is
      FF76 9ED9 1D08 224C BCB0  B862 60AF CBAD 14A6 3025
  (check it with: gpg --show-keys GeckoHarbor-signing-key.asc)

Install (double-click)
  1. In Downloads, double-click geckoharbor-backup-client-1.6-2.noarch.rpm.
     Discover (KDE) or Software (GNOME) opens; click Install and enter the
     administrator password. Everything it needs is installed with it.
  2. Click Launch (or open "GeckoHarbor Backup" from the application menu)
     and choose your language: English, Spanish, German or Hindi. Your
     computer's own language is preselected; if you just accept it and
     the NAS owner set a language for new PCs, the window offers that one
     after connecting.
  3. On "NAS connection", enter the NAS name (or its IP address), your NAS
     user and password and click Connect.
     openSUSE Leap's firewall blocks network discovery, so the name
     "geckoharbor" isn't found there: enter the NAS's IP address, or allow
     discovery once in a terminal:
         sudo firewall-cmd --permanent --add-service=mdns
         sudo firewall-cmd --reload
     Then click Connect. The administrator password is asked once, to connect
     the share.

Choose what to back up
  The GeckoHarbor Backup window has three tabs:
    What to back up   folders (Add folder, or Add a usual folder such as
                      Documents) and single files (Add files); patterns of
                      files to skip, such as *.iso
    When              every day at a time, every few hours, or only when you
                      click Back up now; and the tray icon at login
    NAS connection    reconnect, or remove it from this computer
  Click Save changes; you see what changes before it's saved.
  The language can be changed at the bottom left of the window.

The tray icon
  A GeckoHarbor icon in the system tray shows how the backup is doing: a
  green dot when the last backup was fine, blue while backing up, amber or
  red when something needs a look. Hover over it to see what's happening:
  the folder being copied, how many files so far, the last result and the
  next backup. Right-click it to back up now or open your backups.
  (GNOME shows tray icons only with the AppIndicator extension.)

Restore files
  Click Restore files... (also in the tray icon's menu). Choose a version, or
  the latest backup, select folders or files and restore them to their
  original place or to a folder. If a file is already there, you choose to
  replace it or keep both. Nothing on this computer is deleted.
  The first time, the NAS's read-only share of earlier versions is connected
  (the administrator password is asked once).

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
  After each backup the NAS keeps a read-only version, so files you changed
  or deleted can be brought back from an older version. The NAS owner sees the result of every backup
  in Desktop Backup and Health.

Prefer the terminal?
  bash install.sh   does the same without the package (see install.sh --help).

  A backup on the NAS is one copy. RAID on the NAS is NOT a backup of the NAS
  itself: keep important files somewhere else too.
