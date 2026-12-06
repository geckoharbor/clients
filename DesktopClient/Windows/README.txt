GeckoHarbor Backup for Windows 10 and 11
=========================================

Before you start
  - The NAS owner turned on Desktop Backup and allowed backups for your NAS
    user (Desktop Backup on the NAS).
  - You know your NAS user and password (made in Teams on the NAS).

Install
  1. Open \\<your NAS>\DesktopClient\Windows in File Explorer.
  2. Double-click Install.cmd. It installs GeckoHarbor Backup for your Windows
     account (nothing needs administrator rights), asks for your language
     (English, Spanish, German or Hindi) and opens it. The language the NAS
     owner set for new PCs is preselected, otherwise your Windows language.
  3. On "NAS connection", enter the NAS name, your NAS user and password and
     click Connect. The password is kept in Windows Credential Manager.

Choose what to back up
  GeckoHarbor Backup (Start menu) has four tabs:
    What to back up   folders (Add folder, or Add a usual folder such as
                      Documents) and single files (Add files); patterns of
                      files to skip, such as *.iso
    When              every day at a time, every few hours, or only when you
                      click Back up now; the tray icon at sign-in; and How
                      to copy: Never overwrite files (only files the NAS
                      doesn't have yet), Back up only (files deleted here
                      stay on the NAS) or Keep in sync (the default: an
                      exact copy, files deleted here are deleted there);
                      and Automatically run missed backups (off unless
                      ticked: a backup missed while the PC was off, asleep
                      or offline runs once when the NAS can be reached)
    NAS connection    reconnect, or remove it from this computer
    Logs              Show log: every backup of this PC, newest first,
                      with the time, what started it and the result
  Click "Save changes..."; you see what changes before it's saved.
  The language can be changed at the bottom left of the window.

The tray icon
  A GeckoHarbor icon in the notification area (next to the clock; it may be
  under the ^ arrow) shows how the backup is doing: a green dot when the last
  backup was fine, blue while backing up, amber or red when something needs a
  look. Hover over it to see what's happening: the folder being copied, how
  many files so far, the last result and the next backup. Right-click it to
  back up now or open your backups; click it to open the window.

Getting files back
  "Open my backups" opens \\<your NAS>\Backup-<NAS user>\<computer name>.
  For an older version or a deleted file, right-click the folder >
  Properties > Previous Versions: the NAS keeps a version after every backup.
  Single files are under Files\<drive>\<their path>.

  Windows connects to a NAS as one user at a time. Use the same NAS user for
  the DesktopClient share and for your backups.

Remove
  Double-click Uninstall.cmd (your backups on the NAS stay).

  A backup on the NAS is one copy. RAID on the NAS is NOT a backup of the NAS
  itself: keep important files somewhere else too.

Restore files
  Click Restore files... (also in the notification-area icon's menu): File
  Explorer opens the NAS's read-only share of earlier versions, one folder
  per version (date and time). Copy what you need back. Right-click a folder
  on the backup share > Previous Versions works too.
