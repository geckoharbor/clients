"""Desktop Backup's three ways of copying (MODE, chosen per PC in the client), on the Linux engines:
  keep  Never overwrite files: only files the NAS doesn't have yet; nothing there is replaced or deleted
  add   Back up only: new and changed files; nothing on the NAS is deleted
  sync  Keep in sync (the default, and settings from before 1.8): an exact copy, deletions included
The rsync engine (openSUSE, Mint) runs for real against a local folder (GH_TARGET); the Flatpak engine (ghsmb.py)
runs against a local folder through a stand-in for smbclient. Both write the mode into the result for the NAS
(.geckoharbor-backup.json), which the NAS's Desktop Backup shows. Run: python3 tests/test_backup_modes.py"""
import importlib.util, json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINE = os.path.join(ROOT, "DesktopClient", "openSUSE", "geckoharbor-backup")
tmp = tempfile.mkdtemp(prefix="gh-modes-")


def tree(d):
    """{relative path: content} of the files under d."""
    out = {}
    for top, _dirs, files in os.walk(d):
        for f in files:
            if f.startswith(".geckoharbor-backup"):
                continue
            p = os.path.join(top, f)
            out[os.path.relpath(p, d)] = open(p).read()
    return out


def write(p, text, age=0):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, "w") as f:
        f.write(text)
    if age:
        t = time.time() - age
        os.utime(p, (t, t))


def scenario(run, base, mode):
    """First backup, then on the PC: change a.txt, delete b.txt, add c.txt, take one single file off the list;
    the NAS also has old.txt that never was on the PC. Returns what the NAS has after the second backup."""
    src, single, other = os.path.join(base, "pc", "Docs"), os.path.join(base, "pc", "notes.txt"), os.path.join(base, "pc", "todo.txt")
    nas = os.path.join(base, "nas")
    write(os.path.join(src, "a.txt"), "a1", age=3600)
    write(os.path.join(src, "b.txt"), "b1", age=3600)
    write(os.path.join(src, "sub", "d.txt"), "d1", age=3600)
    write(single, "n1", age=3600)
    write(other, "t1", age=3600)
    run(base, mode, [src], [single, other])
    write(os.path.join(nas, "Docs", "old.txt"), "o1")
    write(os.path.join(src, "a.txt"), "a2-changed")
    os.remove(os.path.join(src, "b.txt"))
    write(os.path.join(src, "c.txt"), "c1")
    run(base, mode, [src], [other])
    return tree(nas)


EXPECT = {
    "keep": {"Docs/a.txt": "a1", "Docs/b.txt": "b1", "Docs/c.txt": "c1", "Docs/sub/d.txt": "d1", "Docs/old.txt": "o1"},
    "add": {"Docs/a.txt": "a2-changed", "Docs/b.txt": "b1", "Docs/c.txt": "c1", "Docs/sub/d.txt": "d1", "Docs/old.txt": "o1"},
    "sync": {"Docs/a.txt": "a2-changed", "Docs/c.txt": "c1", "Docs/sub/d.txt": "d1"},
}


def with_single(mode, base):
    """The single file's copy: kept unless the mode is sync (it was taken off the list)."""
    e = {k: v for k, v in EXPECT[mode].items()}
    e["Files/" + os.path.join(base, "pc", "todo.txt").lstrip("/")] = "t1"
    if mode != "sync":
        e["Files/" + os.path.join(base, "pc", "notes.txt").lstrip("/")] = "n1"
    return e


# ---------------------------------------------------------------- the rsync engine

def run_rsync(base, mode, folders, files):
    home = os.path.join(base, "home")
    conf = os.path.join(home, ".config", "geckoharbor-backup")
    os.makedirs(conf, exist_ok=True)
    q = lambda xs: " ".join("'%s'" % x for x in xs)  # noqa: E731
    lines = ["SERVER=nas", "NAS_USER=u", "MOUNT=/nonexistent", "DEVICE=pc"]
    if mode is not None:
        lines.append("MODE=%s" % mode)
    lines += ["FOLDERS=( %s )" % q(folders), "FILES=( %s )" % q(files), "EXCLUDES=( )"]
    open(os.path.join(conf, "config"), "w").write("\n".join(lines) + "\n")
    env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"),
               XDG_STATE_HOME=os.path.join(home, ".local", "state"), GH_TARGET=os.path.join(base, "nas"))
    env.pop("DISPLAY", None); env.pop("WAYLAND_DISPLAY", None)
    r = subprocess.run(["bash", ENGINE, "run"], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    assert r.returncode == 0, r.stdout.decode()


if shutil.which("rsync"):
    for mode in ("keep", "add", "sync"):
        base = os.path.join(tmp, "rsync-" + mode)
        got = scenario(run_rsync, base, mode)
        assert got == with_single(mode, base), (mode, got)
        res = json.load(open(os.path.join(base, "nas", ".geckoharbor-backup.json")))
        assert res["mode"] == mode and res["result"] == "ok", res
    # settings from before 1.8 (no MODE): an exact copy, as before
    base = os.path.join(tmp, "rsync-old")
    got = scenario(run_rsync, base, None)
    assert got == with_single("sync", base), got
    assert json.load(open(os.path.join(base, "nas", ".geckoharbor-backup.json")))["mode"] == "sync"
    print("ok: rsync engine")
else:
    print("skipped: the rsync engine (rsync isn't installed)")


# ---------------------------------------------------------------- the Flatpak engine, through a local stand-in for SMB

class FakeSMB:
    """smbclient on a local folder: \\\\server\\share\\a\\b -> <root>/share/a/b."""
    def __init__(self, root):
        self.root = root

    def p(self, unc):
        parts = unc.lstrip("\\").split("\\")[1:]
        return os.path.join(self.root, *parts)

    def makedirs(self, path, exist_ok=False):
        os.makedirs(self.p(path), exist_ok=exist_ok)

    def scandir(self, path):
        return os.scandir(self.p(path))

    def listdir(self, path):
        return os.listdir(self.p(path))

    def open_file(self, path, mode="r", **kw):
        return open(self.p(path), mode, **kw)

    def remove(self, path):
        os.remove(self.p(path))

    def rmdir(self, path):
        os.rmdir(self.p(path))

    def rename(self, a, b):
        os.rename(self.p(a), self.p(b))

    def replace(self, a, b):
        os.replace(self.p(a), self.p(b))

    def utime(self, path, times=None):
        os.utime(self.p(path), times)


state = os.path.join(tmp, "gstate")
os.environ["XDG_STATE_HOME"] = state
os.environ["XDG_CONFIG_HOME"] = os.path.join(tmp, "gconf")
os.makedirs(os.path.join(state, "geckoharbor-backup"), exist_ok=True)
spec = importlib.util.spec_from_file_location("ghsmb", os.path.join(ROOT, "flatpak", "ghsmb.py"))
G = importlib.util.module_from_spec(spec)
spec.loader.exec_module(G)
G.resolve_host = lambda name: name


def run_smb(base, mode, folders, files):
    c = {"SERVER": "nas", "NAS_USER": "u", "DEVICE": "pc", "FOLDERS": folders, "FILES": files, "EXCLUDES": []}
    if mode is not None:
        c["MODE"] = mode
    r = G.Run(c)
    os.makedirs(os.path.join(base, "smb", "Backup-u"), exist_ok=True)
    r.smb = FakeSMB(os.path.join(base, "smb"))
    r.smb.makedirs(r.target, exist_ok=True)
    for f in folders:                    # what Run.go() does, without the connection
        r.mirror_folder(f, os.path.basename(f))
    if files:
        r.single_files()
    r.nas_status("ok", int(time.time()), "")
    assert r.errors == 0, open(G.LOG).read()
    # what the NAS has, at the place the rsync engine's GH_TARGET points to
    nas = os.path.join(base, "nas")
    if not os.path.lexists(nas):
        os.symlink(os.path.join(base, "smb", "Backup-u", "pc"), nas)


for mode in ("keep", "add", "sync"):
    base = os.path.join(tmp, "smb-" + mode)
    got = scenario(run_smb, base, mode)
    assert got == with_single(mode, base), (mode, got)
    res = json.load(open(os.path.join(base, "nas", ".geckoharbor-backup.json")))
    assert res["mode"] == mode, res
base = os.path.join(tmp, "smb-old")
got = scenario(run_smb, base, None)
assert got == with_single("sync", base), got
print("ok: Flatpak engine")


shutil.rmtree(tmp, ignore_errors=True)
print("ALL BACKUP MODE TESTS PASSED")
