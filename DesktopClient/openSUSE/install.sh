#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Install the GeckoHarbor Desktop Backup client on openSUSE Tumbleweed or Leap.
#
# Run it as yourself (not root) from the DesktopClient share of your NAS, or
# after copying the openSUSE folder:   bash install.sh
# It asks for sudo for the parts that need it (packages, the network mount
# and the saved NAS password, which only root can read).
#
# Options (all optional; you're asked for anything not given):
#   --server NAME       the NAS (default: the one this was started from, else geckoharbor)
#   --user LOGIN        your NAS user (default: your login name)
#   --folders "A:B"     folders to back up, separated by ":" (default: Documents, Pictures, Music, Videos, Desktop)
#   --time HH:MM        daily backup time (default 12:30; a missed backup runs at the next start)
#   --yes               don't ask; the password comes from GH_PASSWORD
#   --no-first-run      don't start a first backup at the end

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
SERVER="" NAS_USER="" FOLDERS_ARG="" TIME="" YES=0 FIRST=1

while [ $# -gt 0 ]; do
    case $1 in
        --server) SERVER=$2; shift ;;
        --user) NAS_USER=$2; shift ;;
        --folders) FOLDERS_ARG=$2; shift ;;
        --time) TIME=$2; shift ;;
        --yes) YES=1 ;;
        --no-first-run) FIRST=0 ;;
        -h|--help) sed -n '3,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown option $1 (see --help)"; exit 2 ;;
    esac
    shift
done

say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
die() { printf '\n\033[31m%s\033[0m\n' "$*" >&2; exit 1; }
ask() {  # ask "Question" default -> REPLY
    if [ "$YES" = 1 ]; then REPLY=$2; return; fi
    read -r -p "$1 [$2]: " REPLY
    REPLY=${REPLY:-$2}
}

[ "$(id -u)" = 0 ] && die "Run this as yourself, not as root. It asks for sudo where needed."

# ---- which openSUSE
ID="" PRETTY_NAME=""
# shellcheck source=/dev/null
. /etc/os-release 2>/dev/null
case "$ID" in
    opensuse-tumbleweed|opensuse-slowroll) FLAVOUR="Tumbleweed" ;;
    opensuse-leap) FLAVOUR="Leap" ;;
    *) die "This client is for openSUSE Tumbleweed and Leap; this is ${PRETTY_NAME:-unknown}." ;;
esac
say "GeckoHarbor Desktop Backup for openSUSE $FLAVOUR (${PRETTY_NAME})"

# ---- the NAS: started from \\NAS\DesktopClient through the file manager (gvfs or kio), or a mount
if [ -z "$SERVER" ]; then
    guess=$(printf '%s' "$HERE" | sed -n 's/.*smb-share:server=\([^,]*\),.*/\1/p')
    [ -z "$guess" ] && guess=$(findmnt -n -o SOURCE --target "$HERE" 2>/dev/null | sed -n 's#^//\([^/]*\)/.*#\1#p')
    ask "Name or address of your GeckoHarbor NAS" "${guess:-geckoharbor}"
    SERVER=$REPLY
fi
[[ "$SERVER" =~ ^[A-Za-z0-9.:-]+$ ]] || die "That doesn't look like a NAS name or address: $SERVER"
if [ -z "$NAS_USER" ]; then ask "Your NAS user (made in Teams on the NAS)" "$USER"; NAS_USER=$REPLY; fi
[[ "$NAS_USER" =~ ^[a-z][a-z0-9_-]{0,23}$ ]] || die "NAS user names are lowercase letters, digits, - and _"
SHARE="Backup-$NAS_USER"

if [ "$YES" = 1 ]; then
    PASSWORD=${GH_PASSWORD:-}
    [ -n "$PASSWORD" ] || die "--yes needs the password in GH_PASSWORD"
else
    read -r -s -p "NAS password of $NAS_USER: " PASSWORD; echo
fi
[ -n "$PASSWORD" ] || die "The password can't be empty"
case "$PASSWORD" in *$'\n'*) die "The password can't contain a line break" ;; esac

# ---- what to back up
FOLDERS=()
if [ -n "$FOLDERS_ARG" ]; then
    IFS=: read -r -a FOLDERS <<<"$FOLDERS_ARG"
else
    for k in DOCUMENTS PICTURES MUSIC VIDEOS DESKTOP; do
        d=$(xdg-user-dir "$k" 2>/dev/null)
        [ -n "$d" ] && [ "$d" != "$HOME" ] && [ -d "$d" ] && FOLDERS+=("$d")
    done
    [ ${#FOLDERS[@]} -eq 0 ] && for d in Documents Pictures Music Videos Desktop; do [ -d "$HOME/$d" ] && FOLDERS+=("$HOME/$d"); done
    if [ "$YES" != 1 ]; then
        echo "These folders are backed up:"; printf '   %s\n' "${FOLDERS[@]}"
        read -r -p "More folders (full paths separated by ':'), or Enter for none: " more
        [ -n "$more" ] && { IFS=: read -r -a extra <<<"$more"; FOLDERS+=("${extra[@]}"); }
    fi
fi
for d in "${FOLDERS[@]}"; do
    [ -d "$d" ] || die "Not a folder: $d"
    case "$d" in /*) ;; *) die "Use full paths: $d" ;; esac
done
names=$(for d in "${FOLDERS[@]}"; do basename "$d"; done | sort | uniq -d)
[ -n "$names" ] && die "Two folders have the same name ($names); they would land in the same place on the NAS"
[ ${#FOLDERS[@]} -gt 0 ] || die "Choose at least one folder"

if [ -z "$TIME" ]; then ask "Back up every day at (HH:MM)" "12:30"; TIME=$REPLY; fi
[[ "$TIME" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || die "Use a time like 12:30"

MOUNT="/mnt/geckoharbor/$USER"
UNIT=$(systemd-escape --path "$MOUNT")
DEVICE=$(h=$(hostnamectl --static 2>/dev/null); [ -n "$h" ] || h=$(hostname -s 2>/dev/null); h=${h%%.*}
         case "${h,,}" in ""|localhost|linux|"(none)") h="linux-$(head -c 6 /etc/machine-id 2>/dev/null || echo pc)" ;; esac
         printf '%s' "$h" | tr -c 'A-Za-z0-9._-' '-' | cut -c1-63)   # unnamed computers would all be "localhost"

say "Summary"
echo "  NAS share:   //$SERVER/$SHARE (as $NAS_USER)"
echo "  This PC:     $DEVICE  ->  $SHARE/$DEVICE"
echo "  Folders:"; printf '     %s\n' "${FOLDERS[@]}"
echo "  Every day:   $TIME (a missed backup runs at the next start)"
echo "  Mounted at:  $MOUNT (only when needed)"
echo "  The copy on the NAS is kept the same as these folders; the NAS keeps versions after each backup."
if [ "$YES" != 1 ]; then read -r -p "Install? [Y/n] " ok; case "$ok" in [nN]*) die "Nothing was changed." ;; esac; fi

# ---- packages
need=()
rpm -q cifs-utils >/dev/null 2>&1 || need+=(cifs-utils)
rpm -q rsync >/dev/null 2>&1 || need+=(rsync)
if [ ${#need[@]} -gt 0 ]; then
    say "Installing ${need[*]} (sudo)"
    if findmnt -n -o OPTIONS / | tr , '\n' | grep -qx ro; then
        die "This system has a read-only root (transactional). Install ${need[*]} with: sudo transactional-update pkg install ${need[*]}, reboot, then run this again."
    fi
    sudo zypper --non-interactive install --no-recommends "${need[@]}" || die "zypper couldn't install ${need[*]}"
fi

# ---- the password (root only) and the network mount, mounted on first use
say "Setting up the network mount (sudo)"
CRED="/etc/geckoharbor-backup/$USER.cred"
umask 077
printf 'username=%s\npassword=%s\n' "$NAS_USER" "$PASSWORD" |
    sudo sh -c "mkdir -p /etc/geckoharbor-backup && chmod 700 /etc/geckoharbor-backup && cat > '$CRED' && chmod 600 '$CRED'" ||
    die "Couldn't save the password"
unset PASSWORD GH_PASSWORD
umask 022
sudo tee "/etc/systemd/system/$UNIT.mount" >/dev/null <<EOF
# GeckoHarbor Desktop Backup for $USER (made by install.sh)
[Unit]
Description=GeckoHarbor backup share of $USER
After=network-online.target
Wants=network-online.target

[Mount]
What=//$SERVER/$SHARE
Where=$MOUNT
Type=cifs
Options=credentials=$CRED,uid=$(id -u),gid=$(id -g),file_mode=0600,dir_mode=0700,noperm,iocharset=utf8,_netdev
TimeoutSec=30
EOF
sudo tee "/etc/systemd/system/$UNIT.automount" >/dev/null <<EOF
# GeckoHarbor Desktop Backup for $USER (made by install.sh)
[Unit]
Description=GeckoHarbor backup share of $USER (mounted when used)

[Automount]
Where=$MOUNT
TimeoutIdleSec=600

[Install]
WantedBy=multi-user.target
EOF
sudo mkdir -p "$MOUNT"
sudo systemctl daemon-reload
sudo systemctl enable --now "$UNIT.automount" || die "Couldn't start the mount"
if ! ls "$MOUNT" >/dev/null 2>&1 || ! mountpoint -q "$MOUNT"; then
    echo "The share couldn't be opened. What the system says:"
    sudo journalctl -u "$UNIT.mount" -n 5 --no-pager -o cat 2>/dev/null
    sudo dmesg 2>/dev/null | grep -i cifs | tail -3
    die "Check the NAS name, your NAS user and password, and that the NAS owner allowed backups for $NAS_USER (Desktop Backup on the NAS). Then run install.sh again."
fi
echo "  //$SERVER/$SHARE is reachable."

# ---- the client, its settings and the daily timer (your own systemd user session)
say "Installing the client"
mkdir -p "$HOME/.local/bin" "${XDG_CONFIG_HOME:-$HOME/.config}/geckoharbor-backup" "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
install -m 755 "$HERE/geckoharbor-backup" "$HOME/.local/bin/geckoharbor-backup"
{
    echo "# GeckoHarbor Desktop Backup settings (made by install.sh)"
    printf 'SERVER=%q\nNAS_USER=%q\nMOUNT=%q\nDEVICE=%q\n' "$SERVER" "$NAS_USER" "$MOUNT" "$DEVICE"
    printf 'SCHEDULE=daily\nTIME=%q\n' "$TIME"
    echo "# 1: a backup missed while this computer was off, asleep or offline runs once when the NAS is reachable"
    echo "CATCHUP=0"
    printf 'FOLDERS=('; printf ' %q' "${FOLDERS[@]}"; printf ' )\n'
} > "${XDG_CONFIG_HOME:-$HOME/.config}/geckoharbor-backup/config"
cat > "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/geckoharbor-backup.service" <<EOF
[Unit]
Description=GeckoHarbor Desktop Backup

[Service]
Type=oneshot
ExecStart=%h/.local/bin/geckoharbor-backup run --scheduled
Nice=10
IOSchedulingClass=idle
EOF
cat > "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/geckoharbor-backup.timer" <<EOF
[Unit]
Description=GeckoHarbor Desktop Backup, every day at $TIME

[Timer]
OnCalendar=*-*-* $TIME:00
Persistent=true
RandomizedDelaySec=5min

[Install]
WantedBy=timers.target
EOF
cat > "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/geckoharbor-backup-catchup.service" <<EOF
[Unit]
Description=GeckoHarbor Desktop Backup, missed backups (only when CATCHUP=1)

[Service]
Type=oneshot
ExecStart=%h/.local/bin/geckoharbor-backup catchup
Nice=10
IOSchedulingClass=idle
EOF
cat > "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/geckoharbor-backup-catchup.timer" <<EOF
[Unit]
Description=GeckoHarbor Desktop Backup, looks for missed backups after start-up and every 10 minutes

[Timer]
OnStartupSec=2min
OnUnitActiveSec=10min

[Install]
WantedBy=timers.target
EOF
if systemctl --user daemon-reload 2>/dev/null; then
    systemctl --user enable --now geckoharbor-backup.timer geckoharbor-backup-catchup.timer
else
    echo "  (No systemd user session here; the timer starts at your next login: systemctl --user enable --now geckoharbor-backup.timer)"
fi

say "Done"
echo "  Back up now:    geckoharbor-backup run"
echo "  Status:         geckoharbor-backup status"
echo "  Restore help:   geckoharbor-backup restore"
echo "  Remove:         geckoharbor-backup uninstall   (backups on the NAS stay)"
if [ "$FIRST" = 1 ]; then
    ok=y
    [ "$YES" != 1 ] && read -r -p "Run the first backup now? [Y/n] " ok
    case "${ok:-y}" in [nN]*) ;; *) "$HOME/.local/bin/geckoharbor-backup" run ;; esac
fi
