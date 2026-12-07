#
# spec file for package geckoharbor-backup-client
#
# SPDX-License-Identifier: GPL-3.0-or-later
#

%{!?_userunitdir: %global _userunitdir %{_prefix}/lib/systemd/user}

Name:           geckoharbor-backup-client
Version:        1.10
Release:        1
Summary:        Back up your folders to a GeckoHarbor NAS
License:        GPL-3.0-or-later
URL:            https://geckoharbor.com
Source0:        geckoharbor-backup
Source1:        geckoharbor-backup-setup
Source2:        mount-helper
Source3:        com.geckoharbor.backup.policy
Source4:        com.geckoharbor.Backup.desktop
Source5:        geckoharbor-backup.svg
Source6:        geckoharbor-backup.service
Source7:        geckoharbor-backup.timer
Source8:        geckoharbor-backup-gui
Source9:        com.geckoharbor.Backup-tray.desktop
# the language packs (Spanish, German, Hindi); English is built in
Source10:       geckoharbor-backup-lang.tar
Source11:       geckoharbor-backup-scheduled.service
Source12:       geckoharbor-backup-catchup.service
Source13:       geckoharbor-backup-catchup.timer
Source14:       close-app.sh
BuildArch:      noarch
Requires:       bash
Requires:       cifs-utils
Requires:       rsync
Requires:       polkit
Requires:       xdg-user-dirs
# the window and tray icon: PyQt6 (Tumbleweed, Leap 16) or PyQt5 (Leap 15.6)
Requires:       (python3-PyQt6 or python3-qt5)
# dialogs for geckoharbor-backup-setup (scripted or without Qt)
Recommends:     (kdialog or zenity)
Recommends:     libnotify-tools
# Hindi text in the window
Recommends:     google-noto-sans-devanagari-fonts

%description
GeckoHarbor Backup copies the folders you choose (Documents, Pictures and so
on) to your own share on a GeckoHarbor NAS every day, and keeps that copy the
same as your folders. The NAS keeps a version after every backup, so changed
or deleted files can be brought back.

Open "GeckoHarbor Backup" from the application menu to connect to the NAS
and choose what to back up (folders and single files), what to skip and
when, and whether missed backups run automatically; the Logs tab lists every
backup. A tray icon shows the state of the backup; hover over it to see
what's happening. In English, Spanish, German or Hindi, chosen at the first
start. For openSUSE Tumbleweed and Leap.

%pre
# an update ($1 is 2 or more): close the running window and tray icon first (the same as debian/preinst)
if [ "$1" -ge 2 ]; then
%(cat %{SOURCE14})
fi

%prep
%setup -q -c -T -a 10

%build

%install
install -Dm0755 %{SOURCE0} %{buildroot}%{_bindir}/geckoharbor-backup
install -Dm0755 %{SOURCE1} %{buildroot}%{_bindir}/geckoharbor-backup-setup
install -Dm0755 %{SOURCE8} %{buildroot}%{_bindir}/geckoharbor-backup-gui
install -Dm0644 %{SOURCE9} %{buildroot}%{_sysconfdir}/xdg/autostart/com.geckoharbor.Backup-tray.desktop
install -Dm0755 %{SOURCE2} %{buildroot}%{_libexecdir}/geckoharbor-backup/mount-helper
install -Dm0644 %{SOURCE3} %{buildroot}%{_datadir}/polkit-1/actions/com.geckoharbor.backup.policy
install -Dm0644 %{SOURCE4} %{buildroot}%{_datadir}/applications/com.geckoharbor.Backup.desktop
install -Dm0644 %{SOURCE5} %{buildroot}%{_datadir}/icons/hicolor/scalable/apps/geckoharbor-backup.svg
install -Dm0644 %{SOURCE6} %{buildroot}%{_userunitdir}/geckoharbor-backup.service
install -Dm0644 %{SOURCE7} %{buildroot}%{_userunitdir}/geckoharbor-backup.timer
install -Dm0644 %{SOURCE11} %{buildroot}%{_userunitdir}/geckoharbor-backup-scheduled.service
install -Dm0644 %{SOURCE12} %{buildroot}%{_userunitdir}/geckoharbor-backup-catchup.service
install -Dm0644 %{SOURCE13} %{buildroot}%{_userunitdir}/geckoharbor-backup-catchup.timer
# the missed-backup check is on for every user; it does nothing unless that user chose it
install -d %{buildroot}%{_userunitdir}/timers.target.wants
ln -s ../geckoharbor-backup-catchup.timer %{buildroot}%{_userunitdir}/timers.target.wants/geckoharbor-backup-catchup.timer
install -d %{buildroot}%{_datadir}/geckoharbor-backup/lang
install -m0644 lang/*.json %{buildroot}%{_datadir}/geckoharbor-backup/lang/

%files
%{_bindir}/geckoharbor-backup
%{_bindir}/geckoharbor-backup-setup
%{_bindir}/geckoharbor-backup-gui
%config %{_sysconfdir}/xdg/autostart/com.geckoharbor.Backup-tray.desktop
%dir %{_libexecdir}/geckoharbor-backup
%{_libexecdir}/geckoharbor-backup/mount-helper
%dir %{_datadir}/polkit-1
%dir %{_datadir}/polkit-1/actions
%{_datadir}/polkit-1/actions/com.geckoharbor.backup.policy
%{_datadir}/applications/com.geckoharbor.Backup.desktop
%dir %{_datadir}/icons/hicolor
%dir %{_datadir}/icons/hicolor/scalable
%dir %{_datadir}/icons/hicolor/scalable/apps
%{_datadir}/icons/hicolor/scalable/apps/geckoharbor-backup.svg
%dir %{_prefix}/lib/systemd
%dir %{_userunitdir}
%{_userunitdir}/geckoharbor-backup.service
%{_userunitdir}/geckoharbor-backup.timer
%{_userunitdir}/geckoharbor-backup-scheduled.service
%{_userunitdir}/geckoharbor-backup-catchup.service
%{_userunitdir}/geckoharbor-backup-catchup.timer
%dir %{_userunitdir}/timers.target.wants
%{_userunitdir}/timers.target.wants/geckoharbor-backup-catchup.timer
%{_datadir}/geckoharbor-backup

%changelog
* Sun Dec 06 2026 gumshoetech <gumshoetech@proton.me> - 1.10-1
- Logs tab: the full log of each backup under the list (the newest is shown
  at once; click another backup to see its log). The newest 30 are kept.
* Sun Dec 06 2026 gumshoetech <gumshoetech@proton.me> - 1.9-3
- An update closes the running window and tray icon before it installs,
  so the new version is what opens next (a running backup isn't touched)
* Sun Dec 06 2026 gumshoetech <gumshoetech@proton.me> - 1.9-2
- No change to this package: the release also has the Android app
  (GeckoHarbor.apk), signed with the GeckoHarbor app signing key
* Sun Dec 06 2026 gumshoetech <gumshoetech@proton.me> - 1.9-1
- Logs tab: every backup of this computer, newest first, with its time,
  what started it and the result
- When: Automatically run missed backups (off by default). A scheduled
  backup missed while the computer was off, asleep or offline runs once,
  as soon as the NAS is reachable (geckoharbor-backup-catchup.timer)
* Sat Dec 05 2026 gumshoetech <gumshoetech@proton.me> - 1.8-1
- How to copy (When tab), the same on every client: Never overwrite files
  (only files the NAS doesn't have yet), Back up only (new and changed
  files; deleted files stay on the NAS) or Keep in sync (an exact copy, as
  before and still the default)
* Wed Nov 11 2026 gumshoetech <gumshoetech@proton.me> - 1.7-2
- The icon's arrow points to the right
* Wed Nov 11 2026 gumshoetech <gumshoetech@proton.me> - 1.7-1
- The same window now also runs as a Flatpak (com.geckoharbor.Backup), which
  reaches the NAS over SMB itself; nothing changes for the RPM
* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.6-2
- Restored files get the usual permissions for the user (they came back
  read-only, like the versions share they were copied from); their date
  is kept
* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.6-1
- Restore files: choose a version (or the latest backup), browse this
  computer's folders in it and bring folders or files back to their
  original place or to a folder; existing files are replaced or kept beside
  the restored copy, as you choose; nothing is deleted
- The NAS's read-only share of earlier versions is connected with the
  backup share (mount-helper "versions" connects it for computers that
  connected before; it needs GeckoHarbor 0.5.14 on the NAS)
* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.5-2
- Maintainer and packager details changed to gumshoetech; no changes to
  the program
* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.5-1
- The same client is now also built as a .deb for Linux Mint 22 and
  Ubuntu 24.04 (tools/build_deb.py)
- "NAS not found" names the firewall command of this computer (ufw on
  Mint / Ubuntu, firewall-cmd on openSUSE)
- The result on the NAS says "opensuse" or "linux" client, from
  /etc/os-release
* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.4-1
- The language dialog preselects this computer's own language (English
  when there's no pack for it)
- After connecting, the NAS's "language for new PCs" (Desktop Backup on
  the NAS) is offered once, when the preselected language was only
  accepted, not picked

* Tue Nov 10 2026 gumshoetech <gumshoetech@proton.me> - 1.3-2
- Connect checks that the NAS can be found before asking for the
  administrator password; a name that isn't found (openSUSE Leap's
  firewall blocks network discovery by default) gets a clear message:
  use the IP address, or allow mdns in the firewall
- A bare NAS name that only network discovery knows is connected as
  <name>.local
- The next backup time is shown in the chosen language on systemd 257
  (Leap 16.1), which ignores --timestamp in systemctl show

* Mon Nov 09 2026 gumshoetech <gumshoetech@proton.me> - 1.3-1
- Choose the language at the first start: English (the default), Spanish,
  German or Hindi; it can be changed at the bottom of the window
- Progress, notifications, dates and numbers in the chosen language
- Menu entries and the administrator prompt in Spanish, German and Hindi

* Mon Nov 09 2026 gumshoetech <gumshoetech@proton.me> - 1.2-1
- A computer without a name of its own (localhost) gets linux-<machine id>
  as its folder on the NAS, so unnamed computers don't share one folder
- The computer's name on the NAS can be changed in the window

* Mon Nov 09 2026 gumshoetech <gumshoetech@proton.me> - 1.1-1
- A window to choose folders and single files, what to skip and when
- A tray icon with the backup status (hover for details)
- Live progress while backing up
* Mon Nov 09 2026 gumshoetech <gumshoetech@proton.me> - 1.0-1
- First package: graphical setup, daily backup, polkit helper for the share
