# Before an update replaces the files: close the GeckoHarbor Backup window and tray icon of every user on this
# computer, so the new version is what opens next (the tray icon comes back at the next log-in, or open the app
# from the menu). A backup that is running isn't touched: it is the engine, not this window.
if command -v pkill >/dev/null 2>&1 && pkill -0 -f '^[^ ]*python3[^ ]* /usr/bin/geckoharbor-backup-gui' 2>/dev/null; then
    echo "Closing GeckoHarbor Backup before the update..."
    pkill -TERM -f '^[^ ]*python3[^ ]* /usr/bin/geckoharbor-backup-gui' 2>/dev/null || :
    sleep 2
fi
