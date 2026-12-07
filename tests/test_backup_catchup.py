"""Desktop Backup clients: missed backups ("Automatically run missed backups", CATCHUP) and the Logs tab.

  - Several scheduled times missed while the computer was off or offline: with CATCHUP=1, reconnecting starts
    exactly one backup (the catch-up check, a late timer start and further checks start nothing more); with
    CATCHUP=0 it starts none and the missed time is only noted in the history.
  - A regular backup that is due when the computer is back covers the missed times (no separate catch-up).
  - No overlapping runs: while a backup holds the lock, a catch-up or scheduled start does nothing.
  - A catch-up waits until the NAS is reachable.
  - The setting is saved in the settings file (so it survives a restart) and is off for new and old settings.
  - The Logs tab shows the history of the right computer, newest first, with clear messages when there is none
    or it can't be read.
The rsync engine (openSUSE, Mint) runs for real with a fake clock (GH_NOW) against a local folder (GH_TARGET);
the Flatpak engine's decide() is asked with a fake clock; the window runs off-screen. Windows isn't run here.
Run: python3 tests/test_backup_catchup.py"""
import importlib.machinery, importlib.util, json, os, shutil, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ENGINE = os.path.join(ROOT, "DesktopClient", "openSUSE", "geckoharbor-backup")
GUI = os.path.join(ROOT, "linux", "geckoharbor-backup-gui")
tmp = tempfile.mkdtemp(prefix="gh-catchup-")


def slot(day, hh=12, mm=30):
    """A scheduled time (local) in December 2026."""
    return int(time.mktime((2026, 12, day, hh, mm, 0, 0, 0, -1)))


class Box:
    """One computer with the rsync engine: its home, settings, state and the NAS folder it backs up to."""
    def __init__(self, name, catchup, device="pc", schedule="daily"):
        self.base = os.path.join(tmp, name)
        self.home = os.path.join(self.base, "home")
        self.conf = os.path.join(self.home, ".config", "geckoharbor-backup")
        self.state = os.path.join(self.home, ".local", "state", "geckoharbor-backup")
        self.nas = os.path.join(self.base, "nas")
        self.src = os.path.join(self.base, "Docs")
        os.makedirs(self.conf); os.makedirs(self.state); os.makedirs(self.src)
        open(os.path.join(self.src, "a.txt"), "w").write("a")
        self.write_config(catchup, device, schedule)

    def write_config(self, catchup, device="pc", schedule="daily"):
        lines = ["SERVER=nas", "NAS_USER=u", "MOUNT=%s" % os.path.join(self.base, "mnt"), "DEVICE=%s" % device,
                 "SCHEDULE=%s" % schedule, "TIME=12:30", "EVERY_HOURS=4", "FOLDERS=( '%s' )" % self.src, "FILES=( )", "EXCLUDES=( )"]
        if catchup is not None:
            lines.append("CATCHUP=%s" % catchup)
        open(os.path.join(self.conf, "config"), "w").write("\n".join(lines) + "\n")

    def handled(self, t=None):
        p = os.path.join(self.state, "schedule-state")
        if t is not None:
            open(p, "w").write("HANDLED=%d\n" % t)
        return int(open(p).read().strip().split("=")[1])

    def engine(self, now, *args, reachable=True):
        env = dict(os.environ, HOME=self.home, XDG_CONFIG_HOME=os.path.join(self.home, ".config"),
                   XDG_STATE_HOME=os.path.join(self.home, ".local", "state"), GH_NOW=str(now))
        env.pop("DISPLAY", None); env.pop("WAYLAND_DISPLAY", None)
        if reachable:
            env["GH_TARGET"] = self.nas
        else:
            env.pop("GH_TARGET", None)
            os.makedirs(os.path.join(self.base, "mnt"), exist_ok=True)     # a folder, not a mounted share
        r = subprocess.run(["bash", ENGINE] + list(args), env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=120)
        return r.returncode, r.stdout.decode()

    def history(self):
        p = os.path.join(self.state, "history.jsonl")
        return [json.loads(l) for l in open(p)] if os.path.exists(p) else []

    def backups(self):
        return [e for e in self.history() if e["trigger"] != "missed"]


# ---------------------------------------------------------------- rsync engine: several missed, catch-up on
b = Box("on", catchup=1)
b.handled(slot(1))                                   # the last backup covered Dec 1; Dec 2 and 3 were missed
now = slot(4, 9, 30)                                 # the computer is back on Dec 4 at 9:30
rc, out = b.engine(now, "catchup"); assert rc == 0, out
assert [(e["trigger"], e["result"]) for e in b.history()] == [("catch-up", "ok")], b.history()
assert os.path.exists(os.path.join(b.nas, "Docs", "a.txt"))
assert b.handled() == slot(3)
for t, args in ((now + 60, ["catchup"]), (now + 120, ["run", "--scheduled"]), (now + 600, ["catchup"])):
    rc, out = b.engine(t, *args); assert rc == 0, out
assert len(b.history()) == 1, "exactly one backup for the missed times: %s" % b.history()
rc, out = b.engine(slot(4, 12, 31), "run", "--scheduled"); assert rc == 0, out   # the next regular time runs as usual
assert [e["trigger"] for e in b.history()] == ["catch-up", "scheduled"], b.history()
assert b.handled() == slot(4)
print("ok: several missed backups, option on: one catch-up backup")

# ---------------------------------------------------------------- catch-up off: nothing runs, the miss is noted
b = Box("off", catchup=0)
b.handled(slot(1))
now = slot(4, 9, 30)
rc, out = b.engine(now, "catchup"); assert rc == 0, out
assert b.history() == [] and not os.path.exists(os.path.join(b.nas, "Docs")), "no catch-up when the option is off"
rc, out = b.engine(now + 30, "run", "--scheduled"); assert rc == 0, out     # the timer's late start after boot
h = b.history()
assert [(e["trigger"], e["result"]) for e in h] == [("missed", "skipped")], h
assert "12:30" in h[0]["message"] and h[0]["slot"] == slot(3), h
assert not os.path.exists(os.path.join(b.nas, "Docs")), "nothing was backed up"
rc, out = b.engine(now + 90, "run", "--scheduled"); assert rc == 0, out
assert len(b.history()) == 1 and b.backups() == []
rc, out = b.engine(slot(4, 12, 32), "run", "--scheduled"); assert rc == 0, out
assert [e["trigger"] for e in b.backups()] == ["scheduled"]
print("ok: option off: reconnecting starts no backup; the miss is noted")

# settings from before 1.9 (no CATCHUP): off
b = Box("old", catchup=None)
b.handled(slot(1))
rc, out = b.engine(slot(4, 9, 30), "catchup"); assert rc == 0, out
assert b.history() == [], "off unless chosen"

# ---------------------------------------------------------------- a regular backup that is due covers the missed times
b = Box("due", catchup=1)
b.handled(slot(1))
rc, out = b.engine(slot(4, 12, 32), "catchup"); assert rc == 0, out          # back right at the regular time
assert b.history() == [], "the regular backup is due: no separate catch-up"
rc, out = b.engine(slot(4, 12, 33), "run", "--scheduled"); assert rc == 0, out
rc, out = b.engine(slot(4, 14, 0), "catchup"); assert rc == 0, out
assert [e["trigger"] for e in b.history()] == ["scheduled"] and b.handled() == slot(4), b.history()
print("ok: a due regular backup covers the missed ones")

# ---------------------------------------------------------------- no overlapping runs
b = Box("lock", catchup=1)
b.handled(slot(1))
holder = subprocess.Popen(["bash", "-c", 'exec 9>"$1"; flock 9; echo held; sleep 30', "x", os.path.join(b.state, "lock")],
                          stdout=subprocess.PIPE)
assert holder.stdout.readline().strip() == b"held"
rc, out = b.engine(slot(4, 9, 30), "catchup"); assert rc == 0, out
rc2, out2 = b.engine(slot(4, 12, 31), "run", "--scheduled"); assert rc2 == 0, out2
assert b.history() == [], "nothing starts while a backup runs"
holder.kill(); holder.wait()
rc, out = b.engine(slot(4, 13, 0), "catchup"); assert rc == 0, out
assert [e["trigger"] for e in b.history()] == ["catch-up"]
print("ok: no overlapping runs")

# ---------------------------------------------------------------- the NAS not reachable yet: wait
b = Box("offline", catchup=1)
b.handled(slot(1))
rc, out = b.engine(slot(4, 9, 30), "catchup", reachable=False); assert rc == 0, out
assert b.history() == [] and b.handled() == slot(1), "waits for the NAS"
rc, out = b.engine(slot(4, 9, 40), "catchup"); assert rc == 0, out
assert [e["trigger"] for e in b.history()] == ["catch-up"]
print("ok: a catch-up waits until the NAS is reachable")

# every backup's full log is kept (logs/<started>.log, named in the history), the newest LOGS_KEEP
b = Box("logs", catchup=0)
b.handled(slot(1))
for i in range(32):
    rc, out = b.engine(slot(5, 8) + i * 60, "run"); assert rc == 0, out
h = b.history()
assert len(h) == 32 and all(e["log"] == "%d.log" % e["started"] for e in h), h[-1]
kept = sorted(os.listdir(os.path.join(b.state, "logs")))
assert len(kept) == 30 and kept[-1] == h[-1]["log"] and h[0]["log"] not in kept, kept
text = open(os.path.join(b.state, "logs", h[-1]["log"])).read()
assert text.startswith("GeckoHarbor Backup ") and "started by: manual" in text and "== " + b.src in text and "ok: " in text, text[:300]
print("ok: each backup's full log is kept, the newest 30")

# hourly: missed times give one catch-up too
b = Box("hourly", catchup=1, schedule="hourly")
b.handled(slot(4, 0, 0))
rc, out = b.engine(slot(4, 17, 30), "catchup"); assert rc == 0, out          # 4:00, 8:00, 12:00, 16:00 missed
rc, out = b.engine(slot(4, 17, 45), "catchup"); assert rc == 0, out
assert [e["trigger"] for e in b.history()] == ["catch-up"] and b.handled() == slot(4, 16, 0), b.history()
print("ok: every few hours: one catch-up")


# ---------------------------------------------------------------- the Flatpak engine's decide()
fstate = os.path.join(tmp, "flatpak-state")
os.environ["XDG_STATE_HOME"] = fstate
os.environ["XDG_CONFIG_HOME"] = os.path.join(tmp, "flatpak-conf")
spec = importlib.util.spec_from_file_location("ghsmb", os.path.join(ROOT, "flatpak", "ghsmb.py"))
G = importlib.util.module_from_spec(spec)
spec.loader.exec_module(G)


def reset_flatpak():
    shutil.rmtree(fstate, ignore_errors=True)
    os.makedirs(os.path.join(fstate, "geckoharbor-backup"))


def attempt(t):
    open(G.ATTEMPT, "w").write("%d\n" % t)


def fhistory():
    return [json.loads(l) for l in open(G.HISTORY)] if os.path.exists(G.HISTORY) else []


base = {"SERVER": "nas", "NAS_USER": "u", "DEVICE": "fp", "SCHEDULE": "daily", "TIME": "12:30", "EVERY_HOURS": "4",
        "FOLDERS": ["/x"], "FILES": [], "EXCLUDES": []}
# on: one catch-up for several missed times; tried again only after RETRY while it doesn't complete
reset_flatpak()
c = dict(base, CATCHUP="1")
G.set_handled(slot(1)); attempt(slot(1))
now = slot(4, 9, 30)
assert G.decide(c, now) == "catch-up"
attempt(now)                                     # the tray icon started it; it couldn't reach the NAS
assert G.decide(c, now + 60) is None and G.decide(c, now + G.RETRY - 1) is None
assert G.decide(c, now + G.RETRY) == "catch-up"
attempt(now + G.RETRY); G.set_handled(slot(3))   # this one completed
assert all(G.decide(c, now + G.RETRY + d) is None for d in (1, 60, 3600))
assert G.decide(c, slot(4, 12, 31)) == "scheduled"
# off: nothing starts; the miss is noted once
reset_flatpak()
c = dict(base, CATCHUP="0")
G.set_handled(slot(1)); attempt(slot(1))
assert G.decide(c, now) is None and G.decide(c, now + 3600) is None
assert [(e["trigger"], e["result"], e["device"]) for e in fhistory()] == [("missed", "skipped", "fp")], fhistory()
# a regular backup that is due covers the missed times
reset_flatpak()
c = dict(base, CATCHUP="1")
G.set_handled(slot(1)); attempt(slot(1))
assert G.decide(c, slot(4, 12, 31)) == "scheduled"
# the first start after the update: a time due now still runs, nothing older is caught up
reset_flatpak()
assert G.decide(c, slot(4, 12, 31)) == "scheduled"
reset_flatpak()
assert G.decide(c, slot(4, 9, 30)) is None
# no overlapping runs: a scheduled or catch-up start while a backup holds the lock does nothing
reset_flatpak()
import fcntl  # noqa: E402
os.makedirs(G.CONF_DIR, exist_ok=True)
open(G.CONF, "w").write("SERVER=nas\nNAS_USER=u\nDEVICE=fp\nCATCHUP=1\nFOLDERS=( /x )\nFILES=( )\nEXCLUDES=( )\n")
lk = open(os.path.join(G.STATE, "lock"), "w"); fcntl.flock(lk, fcntl.LOCK_EX)
assert G.run_backup("catch-up") == 0 and G.run_backup("scheduled") == 0 and G.run_backup("manual") == 1
assert not os.path.exists(G.ATTEMPT) and fhistory() == []
lk.close()
print("ok: Flatpak engine: one catch-up when on, none when off, no overlap")


# ---------------------------------------------------------------- the window: the setting persists, the Logs tab
try:
    import PyQt6  # noqa: F401
    have_qt = True
except ImportError:
    have_qt = False
if not have_qt:
    print("skipped: the window (PyQt6 isn't installed)")
else:
    home = os.path.join(tmp, "guihome")
    env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"),
               XDG_STATE_HOME=os.path.join(home, ".local", "state"), QT_QPA_PLATFORM="offscreen")
    conf = os.path.join(home, ".config", "geckoharbor-backup")
    state = os.path.join(home, ".local", "state", "geckoharbor-backup")
    os.makedirs(conf); os.makedirs(state)
    open(os.path.join(conf, "config"), "w").write(
        "SERVER=nas\nNAS_USER=u\nMOUNT=/mnt/x\nDEVICE=pc-b\nTIME=12:30\nSCHEDULE=daily\nEVERY_HOURS=4\nFOLDERS=( /tmp )\nFILES=( )\nEXCLUDES=( )\n")
    h = [{"device": "pc-a", "trigger": "scheduled", "result": "ok", "started": 100, "finished": 200, "files": 1, "bytes": 1, "message": "A"},
         {"device": "pc-b", "trigger": "scheduled", "result": "ok", "started": slot(2), "finished": slot(2) + 60, "files": 3, "bytes": 3000, "message": "old"},
         {"device": "pc-b", "trigger": "catch-up", "result": "ok", "started": slot(4, 9), "finished": slot(4, 9) + 60, "files": 2, "bytes": 2000, "message": "new", "log": "%d.log" % slot(4, 9)},
         {"device": "pc-b", "trigger": "missed", "result": "skipped", "started": None, "finished": slot(3, 13), "message": "missed"}]
    script = r'''
import importlib.machinery, importlib.util, json, os, sys
loader = importlib.machinery.SourceFileLoader("ghgui", sys.argv[1])
spec = importlib.util.spec_from_loader("ghgui", loader); G = importlib.util.module_from_spec(spec); loader.exec_module(G)
step, hist = sys.argv[2], sys.argv[3]
app = G.QtWidgets.QApplication([])
G.apply_schedule = lambda c: None
G.tray_autostart_on = lambda: False
class Stub:
    def __getattr__(self, name): return lambda *a, **k: None
w = G.Window(Stub())
out = {"catchup": w.c_catchup.isChecked(), "cfg": w.cfg["CATCHUP"]}
if step == "save":
    w.c_catchup.setChecked(True)
    out["changes"] = [x[1] for x in w.changes()]
    G.save_config(w.form_config())
if step == "logs":
    w.show_log()
    out["head"] = w.log_head.text()
    out["rows"] = [[w.log_list.topLevelItem(i).text(j) for j in range(5)] for i in range(w.log_list.topLevelItemCount())]
    out["msg"] = w.log_msg.text()
    out["visible"] = not w.log_split.isHidden()
    out["log_title"] = w.log_title.text(); out["log_text"] = w.log_text.toPlainText()
    w.log_list.setCurrentItem(w.log_list.topLevelItem(2)); out["log_old"] = w.log_text.toPlainText()
    w.log_list.setCurrentItem(w.log_list.topLevelItem(1)); out["log_missed"] = w.log_text.toPlainText()
    os.remove(hist) if os.path.exists(hist) else None
    w.show_log(); out["empty"] = w.log_msg.text(); out["empty_visible"] = not w.log_split.isHidden()
    os.mkdir(hist)                                   # can't be read as a file
    w.show_log(); out["error"] = w.log_msg.text()
    os.rmdir(hist)
print(json.dumps(out))
'''
    sp = os.path.join(tmp, "gui_step.py")
    open(sp, "w").write(script)
    hist = os.path.join(state, "history.jsonl")

    def gui(step):
        r = subprocess.run([sys.executable, "-I", sp, GUI, step, hist], env=env, cwd=tmp, stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, timeout=120)
        assert r.returncode == 0, r.stderr.decode()[-2000:]
        return json.loads(r.stdout.decode().strip().splitlines()[-1])

    first = gui("show")
    assert first == {"catchup": False, "cfg": "0"}, first                    # off for existing settings
    saved = gui("save")
    assert saved["changes"] == ["Missed backups: run automatically"], saved
    assert "CATCHUP=1" in open(os.path.join(conf, "config")).read()
    again = gui("show")                                                      # a new process, as after a restart
    assert again == {"catchup": True, "cfg": "1"}, again
    os.makedirs(os.path.join(state, "logs"), exist_ok=True)
    open(os.path.join(state, "logs", "%d.log" % slot(4, 9)), "w").write("GeckoHarbor Backup 1.9 on pc-b\n== /home/x/Docs -> ...\nsent 1 bytes\n")
    with open(hist, "w") as f:
        for e in h:
            f.write(json.dumps(e) + "\n")
        f.write('{"device": "pc-b", "trig')                                   # a line cut short is skipped
    logs = gui("logs")
    assert "pc-b" in logs["head"] and logs["visible"], logs
    assert [r[4] for r in logs["rows"]] == ["new", "missed", "old"], logs["rows"]     # only pc-b, newest first
    assert [r[1] for r in logs["rows"]] == ["Missed backup, run later", "Missed backup", "Scheduled"], logs["rows"]
    assert [r[2] for r in logs["rows"]] == ["OK", "Not run", "OK"], logs["rows"]
    assert "2026" in logs["rows"][0][0] and "09:" in logs["rows"][0][0], logs["rows"][0]
    assert logs["rows"][1][3] == "" and "2 files" in logs["rows"][0][3], logs["rows"]
    assert logs["msg"] == "3 entries", logs["msg"]
    assert "Log of the backup on" in logs["log_title"] and "== /home/x/Docs" in logs["log_text"], logs   # the newest, shown at once
    assert "No full log was kept" in logs["log_old"], logs["log_old"]       # an old one without a kept log
    assert logs["log_missed"] == "missed", logs["log_missed"]                # a missed backup: what happened
    assert "No backups of pc-b are recorded yet" in logs["empty"] and not logs["empty_visible"], logs
    assert "couldn't be loaded" in logs["error"], logs["error"]
    print("ok: the window: the setting persists; Logs shows the right computer, newest first")

shutil.rmtree(tmp, ignore_errors=True)
print("ALL MISSED-BACKUP AND LOGS TESTS PASSED")
