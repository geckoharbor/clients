#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Write the Flatpak build folder for GeckoHarbor Backup:

    tools/flatpak_manifest.py OUT_DIR

OUT_DIR gets com.geckoharbor.Backup.json (the flatpak-builder manifest) and src/ (the program, its
language packs, desktop file, icon and AppStream metadata). The Python modules the SMB engine needs are
pinned wheels from PyPI with their SHA-256 (flatpak-builder works offline); the PyPI JSON gives the URLs.
Build it on a computer with flatpak (see flatpak/README.md).
"""
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP_ID = "com.geckoharbor.Backup"
KDE = "6.11"
# the SMB engine (smbprotocol, with pyspnego, cryptography, cffi, pycparser) and the password store
# (secretstorage, with jeepney, which also asks Avahi for .local names). PyQt6 comes with the base app.
WHEELS = [("smbprotocol", "1.17.0"), ("pyspnego", "0.12.4"), ("cryptography", "50.0.2"), ("cffi", "2.1.1"),
          ("pycparser", "3.12"), ("secretstorage", "3.5.0"), ("jeepney", "0.9.0")]
PY = "cp313"                                 # Python in org.kde.Platform 6.11


def pick(name, version):
    """The wheel for x86_64 Linux and Python 3.13: pure Python, cp313, or abi3 (manylinux)."""
    with urllib.request.urlopen("https://pypi.org/pypi/%s/%s/json" % (name, version), timeout=30) as r:
        files = json.load(r)["urls"]
    best = None
    for f in files:
        fn = f["filename"]
        if not fn.endswith(".whl"):
            continue
        tags = fn[:-4].split("-")[-3:]       # python, abi, platform
        py, abi, plat = tags
        if plat == "any" and abi == "none":
            rank = 0
        elif "x86_64" in plat and "manylinux" in plat and (py == PY or abi == "abi3") and "musl" not in plat:
            # the newest glibc a manylinux tag may ask for: the runtime has glibc 2.42
            m = re.search(r"manylinux_(\d+)_(\d+)", plat)
            if m and (int(m.group(1)), int(m.group(2))) > (2, 42):
                continue
            rank = 1 if py == PY else 2
        else:
            continue
        if best is None or rank < best[0]:
            best = (rank, f)
    if not best:
        sys.exit("no usable wheel for %s %s" % (name, version))
    f = best[1]
    return {"type": "file", "url": f["url"], "sha256": f["digests"]["sha256"], "dest-filename": f["filename"]}


def main():
    out = os.path.abspath(sys.argv[1])
    src = os.path.join(out, "src")
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(os.path.join(src, "lang"))
    shutil.copy(os.path.join(ROOT, "linux/geckoharbor-backup-gui"), src)
    shutil.copy(os.path.join(ROOT, "flatpak/ghsmb.py"), src)
    shutil.copy(os.path.join(ROOT, "flatpak/render_icons.py"), src)
    shutil.copy(os.path.join(ROOT, "flatpak/%s.metainfo.xml" % APP_ID), src)
    shutil.copy(os.path.join(ROOT, "linux/geckoharbor-backup.svg"), os.path.join(src, APP_ID + ".svg"))
    for fn in os.listdir(os.path.join(ROOT, "lang")):
        if fn.endswith(".json"):
            shutil.copy(os.path.join(ROOT, "lang", fn), os.path.join(src, "lang"))
    with open(os.path.join(ROOT, "linux/com.geckoharbor.Backup.desktop"), encoding="utf-8") as f:
        desktop = f.read().replace("Icon=geckoharbor-backup", "Icon=" + APP_ID)
    with open(os.path.join(src, APP_ID + ".desktop"), "w", encoding="utf-8") as f:
        f.write(desktop)

    wheels = [pick(n, v) for n, v in WHEELS]
    manifest = {
        "id": APP_ID, "branch": "stable",
        "runtime": "org.kde.Platform", "runtime-version": KDE, "sdk": "org.kde.Sdk",
        "base": "com.riverbankcomputing.PyQt.BaseApp", "base-version": KDE,
        "command": "geckoharbor-backup-gui",
        "finish-args": [
            "--share=network",                       # SMB to the NAS
            "--share=ipc", "--socket=wayland", "--socket=fallback-x11", "--device=dri",
            "--filesystem=home",                     # the folders and files you choose, and restoring them
            "--talk-name=org.freedesktop.secrets",   # the NAS password in the password store (KWallet, GNOME Keyring)
            "--talk-name=org.kde.StatusNotifierWatcher",   # the tray icon
            "--talk-name=org.freedesktop.Notifications",
            "--system-talk-name=org.freedesktop.Avahi",    # finding geckoharbor.local (no mDNS in the runtime)
        ],
        # the base app brings QtWebEngine (a whole Chromium, ~300 MB) and Qt PDF: this program uses neither
        "cleanup-commands": ["/app/cleanup-BaseApp.sh",
                             "rm -rf /app/lib/x86_64-linux-gnu/libQt6WebEngine* /app/lib/x86_64-linux-gnu/libQt6Pdf* "
                             "/app/lib/libexec/QtWebEngineProcess /app/lib/libexec/webenginedriver /app/resources "
                             "/app/translations/qtwebengine_locales /app/qtwebengine_dictionaries "
                             "/app/lib/python3.13/site-packages/PyQt6/QtWebEngine* /app/lib/python3.13/site-packages/PyQt6/QtPdf* "
                             "/app/lib/python3.13/site-packages/PyQt6/QtWebChannel* /app/lib/python3.13/site-packages/pyqt6_webengine*"],
        "modules": [
            {"name": "python-modules", "buildsystem": "simple",
             "build-commands": ["pip3 install --no-index --no-deps --no-build-isolation --find-links=. --prefix=/app "
                                + " ".join(w["dest-filename"] for w in wheels)],
             "sources": wheels},
            {"name": "geckoharbor-backup", "buildsystem": "simple",
             "build-commands": [
                 "install -Dm0755 geckoharbor-backup-gui /app/bin/geckoharbor-backup-gui",
                 "install -Dm0755 ghsmb.py /app/lib/geckoharbor-backup/ghsmb.py",
                 "install -d /app/share/geckoharbor-backup/lang",
                 "install -m0644 lang/*.json /app/share/geckoharbor-backup/lang/",
                 "install -Dm0644 %s.desktop /app/share/applications/%s.desktop" % (APP_ID, APP_ID),
                 "install -Dm0644 %s.svg /app/share/icons/hicolor/scalable/apps/%s.svg" % (APP_ID, APP_ID),
                 # PNGs in every size too: Plasma's menu and task bar showed a blank page with only the SVG
                 "QT_QPA_PLATFORM=offscreen python3 render_icons.py %s.svg /app/share/icons/hicolor" % APP_ID,
                 "install -Dm0644 %s.metainfo.xml /app/share/metainfo/%s.metainfo.xml" % (APP_ID, APP_ID),
                 # the scripts start with #!/usr/bin/python3: inside the Flatpak that is the runtime's Python
             ],
             "sources": [{"type": "dir", "path": "src"}]},
        ],
    }
    with open(os.path.join(out, APP_ID + ".json"), "w") as f:
        json.dump(manifest, f, indent=2)
    print("wrote %s (%d wheels)" % (out, len(wheels)))
    for w in wheels:
        print("  ", w["dest-filename"])


if __name__ == "__main__":
    main()
