#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the GeckoHarbor Backup client .deb (Linux Mint / Ubuntu) without dpkg-deb.

    tools/build_deb.py VERSION OUT.deb        e.g. tools/build_deb.py 1.5-1 dist/x.deb

Uses the same files as the openSUSE RPM (linux/, the engine in
DesktopClient/openSUSE, lang/) and debian/control.in.
A .deb is an ar archive of debian-binary, control.tar.xz and data.tar.xz;
every file is owned by root, and the timestamps come from SOURCE_DATE_EPOCH
(or the newest input file) so the same sources give the same package.
"""
import gzip
import hashlib
import io
import os
import sys
import tarfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
O = os.path.join(ROOT, "linux")
ENGINE = os.path.join(ROOT, "DesktopClient", "openSUSE", "geckoharbor-backup")
DOC = "/usr/share/doc/geckoharbor-backup-client"

# (source, target, mode); same layout as geckoharbor-backup-client.spec
FILES = [
    (ENGINE, "/usr/bin/geckoharbor-backup", 0o755),
    (f"{O}/geckoharbor-backup-setup", "/usr/bin/geckoharbor-backup-setup", 0o755),
    (f"{O}/geckoharbor-backup-gui", "/usr/bin/geckoharbor-backup-gui", 0o755),
    (f"{O}/com.geckoharbor.Backup-tray.desktop", "/etc/xdg/autostart/com.geckoharbor.Backup-tray.desktop", 0o644),
    (f"{O}/mount-helper", "/usr/libexec/geckoharbor-backup/mount-helper", 0o755),
    (f"{O}/com.geckoharbor.backup.policy", "/usr/share/polkit-1/actions/com.geckoharbor.backup.policy", 0o644),
    (f"{O}/com.geckoharbor.Backup.desktop", "/usr/share/applications/com.geckoharbor.Backup.desktop", 0o644),
    (f"{O}/geckoharbor-backup.svg", "/usr/share/icons/hicolor/scalable/apps/geckoharbor-backup.svg", 0o644),
    (f"{O}/geckoharbor-backup.service", "/usr/lib/systemd/user/geckoharbor-backup.service", 0o644),
    (f"{O}/geckoharbor-backup.timer", "/usr/lib/systemd/user/geckoharbor-backup.timer", 0o644),
    (f"{O}/geckoharbor-backup-scheduled.service", "/usr/lib/systemd/user/geckoharbor-backup-scheduled.service", 0o644),
    (f"{O}/geckoharbor-backup-catchup.service", "/usr/lib/systemd/user/geckoharbor-backup-catchup.service", 0o644),
    (f"{O}/geckoharbor-backup-catchup.timer", "/usr/lib/systemd/user/geckoharbor-backup-catchup.timer", 0o644),
]
# symbolic links (link, target): the missed-backup check is on for every user (it does nothing unless chosen)
LINKS = [("/usr/lib/systemd/user/timers.target.wants/geckoharbor-backup-catchup.timer", "../geckoharbor-backup-catchup.timer")]
CONFFILES = ["/etc/xdg/autostart/com.geckoharbor.Backup-tray.desktop"]
COPYRIGHT = """Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: GeckoHarbor Backup
Source: https://geckoharbor.com

Files: *
Copyright: GeckoHarbor
License: GPL-3.0-or-later
 On Debian systems, the full text of the GNU General Public License version 3
 can be found in /usr/share/common-licenses/GPL-3.
"""


def main():
    version, out = sys.argv[1], sys.argv[2]
    files = list(FILES)
    langdir = os.path.join(ROOT, "lang")
    for fn in sorted(os.listdir(langdir)):
        if fn.endswith(".json"):
            files.append((os.path.join(langdir, fn), f"/usr/share/geckoharbor-backup/lang/{fn}", 0o644))
    mtime = int(os.environ.get("SOURCE_DATE_EPOCH") or max(os.path.getmtime(s) for s, _t, _m in files))

    def info(name, size, mode, kind=tarfile.REGTYPE):
        ti = tarfile.TarInfo(name)
        ti.size, ti.mode, ti.type, ti.mtime = size, mode, kind, mtime
        ti.uid = ti.gid = 0
        ti.uname = ti.gname = "root"
        return ti

    blobs = [(t, open(s, "rb").read(), m) for s, t, m in files]
    blobs.append((f"{DOC}/copyright", COPYRIGHT.encode(), 0o644))
    blobs.append((f"{DOC}/changelog.gz", gzip.compress(
        f"geckoharbor-backup-client ({version}) stable; urgency=medium\n\n"
        f"  * See https://geckoharbor.com/docs/#desktop-backup\n".encode(), mtime=mtime), 0o644))
    blobs.sort()

    data = io.BytesIO()
    md5 = []
    with tarfile.open(fileobj=data, mode="w:xz", format=tarfile.GNU_FORMAT) as tar:
        dirs = set()
        for target in [b[0] for b in blobs] + [l[0] for l in LINKS]:
            parts = target.strip("/").split("/")[:-1]
            for i in range(1, len(parts) + 1):
                dirs.add("/".join(parts[:i]))
        tar.addfile(info("./", 0, 0o755, tarfile.DIRTYPE))
        for d in sorted(dirs):
            tar.addfile(info(f"./{d}/", 0, 0o755, tarfile.DIRTYPE))
        for target, content, mode in blobs:
            tar.addfile(info("." + target, len(content), mode), io.BytesIO(content))
            md5.append(f"{hashlib.md5(content).hexdigest()}  {target.lstrip('/')}\n")
        for link, dest in LINKS:
            li = info("." + link, 0, 0o777, tarfile.SYMTYPE)
            li.linkname = dest
            tar.addfile(li)
    size_kb = (sum(len(c) for _t, c, _m in blobs) + 1023) // 1024

    control = open(os.path.join(ROOT, "debian", "control.in")).read()
    control = control.replace("@VERSION@", version).replace("@SIZE@", str(size_kb))
    ctl = io.BytesIO()
    with tarfile.open(fileobj=ctl, mode="w:xz", format=tarfile.GNU_FORMAT) as tar:
        tar.addfile(info("./", 0, 0o755, tarfile.DIRTYPE))
        for name, content in (("control", control), ("md5sums", "".join(md5)), ("conffiles", "\n".join(CONFFILES) + "\n")):
            b = content.encode()
            tar.addfile(info("./" + name, len(b), 0o644), io.BytesIO(b))
        # before an update: close the running window and tray icon (the same as the RPM's %pre)
        close = "\n".join("    " + l for l in open(os.path.join(O, "close-app.sh")).read().splitlines() if l.strip())
        b = open(os.path.join(ROOT, "debian", "preinst")).read().replace("@CLOSE_APP@", close).encode()
        tar.addfile(info("./preinst", len(b), 0o755), io.BytesIO(b))

    def member(name, content):
        hdr = f"{name:<16}{mtime:<12}{0:<6}{0:<6}{'100644':<8}{len(content):<10}`\n".encode()
        return hdr + content + (b"\n" if len(content) % 2 else b"")

    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    with open(out + ".tmp", "wb") as f:
        f.write(b"!<arch>\n")
        f.write(member("debian-binary", b"2.0\n"))
        f.write(member("control.tar.xz", ctl.getvalue()))
        f.write(member("data.tar.xz", data.getvalue()))
    os.replace(out + ".tmp", out)
    print(out)


if __name__ == "__main__":
    main()
