#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
GeckoHarbor Backup for the Flatpak: the NAS is reached over SMB from inside the sandbox (smbprotocol),
without root, mounts or rsync.

    ghsmb.py run [--trigger=manual|scheduled|catch-up]   back up now (the tray icon runs this on schedule, a
                       missed backup when CATCHUP=1, and "Back up now")
    ghsmb.py status    the settings and the last result

It does what the rsync engine (geckoharbor-backup) does, with the same files:
  - the settings: ~/.config/geckoharbor-backup/config (the bash file the window writes)
  - progress for the tray icon and the window: ~/.local/state/geckoharbor-backup/status.json
  - the result for the NAS owner: <share>/<this computer>/.geckoharbor-backup.json (in English)
Each chosen folder is copied to \\\\NAS\\Backup-<user>\\<this computer>\\<folder> as MODE in the settings
says: sync (the default) copies new and changed files (size, or modification time more than 2 s apart) and
deletes there what is deleted here; add copies new and changed files and never deletes; keep copies only
files the NAS doesn't have yet, never replacing or deleting one.
Missed backups (decide(), asked by the tray icon): a scheduled time that passed while the computer was off,
asleep or offline is caught up once when CATCHUP=1, as soon as the NAS answers; several give one backup, and a
regular backup that is due covers them; with CATCHUP=0 (the default) it is only noted. The latest scheduled time
covered is kept in schedule-state; every backup and missed time is a line in history.jsonl (the Logs tab).
Single files go to ...\\Files\\<their full path>. A folder that is missing here is never mirrored
(that would empty its copy). The NAS password is kept in the desktop's password store (Secret Service,
KWallet on KDE) when it is unlocked, otherwise in a file only this user can read (in the app's own folder).
"""

import errno
import fcntl
import fnmatch
import json
import os
import re
import shlex
import shutil
import socket
import stat as stat_mod
import subprocess
import sys
import time

VERSION = "1.10"
HOME = os.path.expanduser("~")
CONF_DIR = os.path.join(os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config"), "geckoharbor-backup")
CONF = os.path.join(CONF_DIR, "config")
STATE = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local", "state"), "geckoharbor-backup")
STATUS = os.path.join(STATE, "status.json")
LOG = os.path.join(STATE, "last.log")
ATTEMPT = os.path.join(STATE, "last-attempt")
HISTORY = os.path.join(STATE, "history.jsonl")          # the same lines as the rsync engine writes (the Logs tab)
SCHED_STATE = os.path.join(STATE, "schedule-state")     # HANDLED=<the latest scheduled time covered>
HISTORY_KEEP = 500
LOGS_DIR = os.path.join(STATE, "logs")                  # each backup's full log, <started>.log (the Logs tab shows it)
LOGS_KEEP = 30
GRACE = 20 * 60             # a scheduled backup starting later than this after its time was missed
RETRY = 10 * 60             # a missed backup is tried again this often while the NAS can't be reached
PW_FILE = os.path.join(CONF_DIR, "nas-password")
LANG_FILE = os.path.join(CONF_DIR, "language")
LANG_DIRS = [os.path.join(os.path.dirname(os.path.abspath(__file__)), "lang"), "/app/share/geckoharbor-backup/lang",
             "/usr/share/geckoharbor-backup/lang"]
# like the rsync engine: never worth backing up
DEFAULT_EXCLUDES = [".cache/", ".Trash-*/", "*.tmp", "*~", ".~lock.*#", "node_modules/", ".local/share/Trash/"]
MTIME_WINDOW = 2.0          # SMB keeps times in 100 ns, but FAT-style servers round to 2 s: like rsync --modify-window=2
CHUNK = 1 << 20


# ------------------------------------------------------------------ language (the window's packs)

_tr = {}


def load_language():
    try:
        code = open(LANG_FILE).read().split()[0]
    except (OSError, IndexError):
        return
    if not re.match(r"^[a-z]{2,3}$", code) or code == "en":
        return
    for d in LANG_DIRS:
        try:
            with open(os.path.join(d, code + ".json"), encoding="utf-8") as f:
                _tr.update({k: v for k, v in json.load(f).items() if not k.startswith("_") and v})
            return
        except (OSError, ValueError):
            pass


def t(s, *args, en=False):
    r = s if en else _tr.get(s, s)
    for i, a in enumerate(args):
        r = r.replace("{%d}" % i, str(a))
    return r


def n(count, one, many, en=False):
    return t(one if count == 1 else many, count, en=en)


def what(folders, files, en=False):
    a = n(folders, "1 folder", "{0} folders", en) if folders else ""
    b = n(files, "1 file", "{0} files", en) if files else ""
    return t("{0} and {1}", a, b, en=en) if a and b else a + b


# ------------------------------------------------------------------ settings

def load_config():
    """The bash settings file, read with bash itself (exactly what the window wrote)."""
    if not os.path.exists(CONF):
        return None
    script = ('. "$1" || exit 1; for v in SERVER NAS_USER MOUNT DEVICE TIME SCHEDULE EVERY_HOURS MODE CATCHUP; do '
              'printf "%s=%s\\0" "$v" "${!v-}"; done; '
              'for a in FOLDERS FILES EXCLUDES; do printf "@%s\\0" "$a"; eval "for x in \\"\\${$a[@]}\\"; do printf \\"%s\\\\0\\" \\"\\$x\\"; done"; done')
    p = subprocess.run(["bash", "-c", script, "bash", CONF], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if p.returncode != 0:
        return None
    c = {"FOLDERS": [], "FILES": [], "EXCLUDES": []}
    cur = None
    for part in p.stdout.decode("utf-8", "surrogateescape").split("\0")[:-1]:
        if part.startswith("@") and part[1:] in c:
            cur = part[1:]
        elif cur:
            c[cur].append(part)
        elif "=" in part:
            k, _, v = part.partition("=")
            c[k] = v
    c["SCHEDULE"] = c.get("SCHEDULE") or "daily"
    c["TIME"] = c.get("TIME") or "12:30"
    c["EVERY_HOURS"] = c.get("EVERY_HOURS") or "4"
    c["MODE"] = c.get("MODE") if c.get("MODE") in ("add", "keep") else "sync"
    c["CATCHUP"] = "1" if c.get("CATCHUP") == "1" else "0"
    return c


# ------------------------------------------------------------------ the NAS password

SECRET_ATTRS = lambda server, user: {"application": "com.geckoharbor.Backup", "server": server, "user": user}  # noqa: E731


def _secret_collection():
    """The desktop's password store (Secret Service: KWallet on Plasma 6, GNOME Keyring...), only when it is
    already unlocked: a scheduled backup must never pop up a wallet password dialog. A locked or missing store
    raises, and the password goes to (or comes from) a file only this user can read instead."""
    import secretstorage
    bus = secretstorage.dbus_init()
    col = secretstorage.get_default_collection(bus)
    if col.is_locked():
        raise RuntimeError("the password store is locked")
    return col


def save_password(server, user, password):
    """Where the password went: 'keyring' or 'file'."""
    try:
        col = _secret_collection()
        for it in col.search_items({"application": "com.geckoharbor.Backup"}):
            it.delete()
        col.create_item("GeckoHarbor Backup: %s on %s" % (user, server), SECRET_ATTRS(server, user), password.encode(), replace=True)
        try:
            os.remove(PW_FILE)
        except OSError:
            pass
        return "keyring"
    except Exception:
        os.makedirs(CONF_DIR, exist_ok=True)
        fd = os.open(PW_FILE + ".new", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            f.write(password + "\n")
        os.replace(PW_FILE + ".new", PW_FILE)
        return "file"


def get_password(server, user):
    try:
        col = _secret_collection()
        items = list(col.search_items(SECRET_ATTRS(server, user)))
        if items:
            return items[0].get_secret().decode()
    except Exception:
        pass
    try:
        with open(PW_FILE) as f:
            return f.readline().rstrip("\n")
    except OSError:
        return None


def forget_password():
    try:
        col = _secret_collection()
        for it in col.search_items({"application": "com.geckoharbor.Backup"}):
            it.delete()
    except Exception:
        pass
    try:
        os.remove(PW_FILE)
    except OSError:
        pass


# ------------------------------------------------------------------ SMB

def resolve_host(name):
    """The address to connect to. The Flatpak runtime has no mDNS (nss-mdns), so a .local name is asked of the
    computer's Avahi over D-Bus; other names and addresses go to the normal resolver (and are returned as they are)."""
    try:
        socket.getaddrinfo(name, 445)
        return name
    except OSError:
        pass
    names = [name] if name.endswith(".local") else ([name + ".local"] if "." not in name else [])
    for n in names:
        try:
            from jeepney import DBusAddress, new_method_call
            from jeepney.io.blocking import open_dbus_connection
            with open_dbus_connection(bus="SYSTEM") as conn:
                addr = DBusAddress("/", bus_name="org.freedesktop.Avahi", interface="org.freedesktop.Avahi.Server")
                reply = conn.send_and_get_reply(new_method_call(addr, "ResolveHostName", "iisiu", (-1, 0, n, 0, 0)), timeout=5)
                if reply.body and len(reply.body) >= 5 and reply.body[4]:
                    return reply.body[4]
        except Exception:
            pass
    return None


def unc(server, share, *parts):
    p = "\\\\%s\\%s" % (server, share)
    for part in parts:
        part = part.replace("/", "\\").strip("\\")
        if part:
            p += "\\" + part
    return p


def open_share(c):
    """(smbclient, address) for the settings c, with the saved password."""
    host = resolve_host(c["SERVER"]) or c["SERVER"]
    return connect(host, c["NAS_USER"], get_password(c["SERVER"], c["NAS_USER"])), host


def connect(server, user, password, timeout=20):
    import smbclient
    smbclient.ClientConfig(require_secure_negotiate=False)
    smbclient.register_session(server, username=user, password=password, connection_timeout=timeout)
    return smbclient


def test_login(server, user, password):
    """None when \\\\server\\Backup-user opens with these credentials, else a short reason."""
    server = resolve_host(server) or server
    try:
        import smbclient
        smbclient.reset_connection_cache()     # a connection that's already open would accept any password
        smb = connect(server, user, password)
        smb.listdir(unc(server, "Backup-" + user))
        return None
    except Exception as e:                 # smbprotocol raises its own types: show the reason
        msg = str(e).strip().splitlines()[0] if str(e).strip() else type(e).__name__
        if "STATUS_LOGON_FAILURE" in msg:
            return "The NAS user or password is wrong."
        if "STATUS_BAD_NETWORK_NAME" in msg:
            return "The NAS has no share Backup-%s: the NAS owner must allow backups for this user (Desktop Backup)." % user
        if "STATUS_ACCESS_DENIED" in msg:
            return "This NAS user may not open Backup-%s." % user
        return msg


def put(smb, tmp, dst):
    """Move the finished upload over the old copy. Samba refuses a rename onto an existing file on the NAS
    (ACCESS_DENIED), so the old copy is removed first (a failed backup in that moment leaves the new one as .ghpart~)."""
    try:
        smb.replace(tmp, dst)
    except OSError:
        try:
            smb.remove(dst)
        except OSError:
            pass
        smb.rename(tmp, dst)


def remote_tree(smb, root):
    """{relative path ('/'-separated): (is_dir, size, mtime)} of everything under root ({} if root is missing)."""
    out = {}
    stack = [""]
    while stack:
        rel = stack.pop()
        try:
            entries = list(smb.scandir(root + ("\\" + rel.replace("/", "\\") if rel else "")))
        except OSError as e:
            if rel == "" and getattr(e, "errno", None) == errno.ENOENT:
                return {}
            if rel == "":
                return {}
            raise
        for e in entries:
            r = (rel + "/" if rel else "") + e.name
            if e.is_dir():
                out[r] = (True, 0, 0)
                stack.append(r)
            else:
                st = e.stat()
                out[r] = (False, st.st_size, st.st_mtime)
    return out


def excluded(rel, is_dir, patterns):
    """rsync-style excludes: 'name/' only folders; no '/' matches the name at any depth; a '/' anchors to the folder."""
    name = rel.rsplit("/", 1)[-1]
    for p in patterns:
        dir_only = p.endswith("/")
        q = p.rstrip("/")
        if not q or (dir_only and not is_dir):
            continue
        if "/" in q:
            if fnmatch.fnmatchcase(rel, q.lstrip("/")) or (not q.startswith("/") and fnmatch.fnmatchcase(rel, "*/" + q)):
                return True
        elif fnmatch.fnmatchcase(name, q):
            return True
    return False


# ------------------------------------------------------------------ the backup

def device_of(c):
    return c.get("DEVICE") or socket.gethostname().split(".")[0] or "linux-pc"


def history_add(device, trigger, result, started, finished, files=0, nbytes=0, errors=0, message="", slot=None, log=None):
    """One line for the Logs tab (the file is trimmed to the newest HISTORY_KEEP lines)."""
    try:
        os.makedirs(STATE, exist_ok=True)
        with open(HISTORY, "a", encoding="utf-8") as f:
            f.write(json.dumps({"device": device, "trigger": trigger, "result": result, "started": started,
                                "finished": finished, "files": files, "bytes": nbytes, "errors": errors,
                                "message": message, "slot": slot, "log": log}) + "\n")
        with open(HISTORY, encoding="utf-8", errors="replace") as f:
            lines = f.readlines()
        if len(lines) > HISTORY_KEEP + 50:
            with open(HISTORY + ".tmp", "w", encoding="utf-8") as f:
                f.writelines(lines[-HISTORY_KEEP:])
            os.replace(HISTORY + ".tmp", HISTORY)
    except OSError:
        pass


def _read_handled():
    try:
        for line in open(SCHED_STATE):
            if line.startswith("HANDLED="):
                return int(line.strip().split("=", 1)[1])
    except (OSError, ValueError):
        pass
    return None


def set_handled(slot):
    """The latest scheduled time covered (never backwards); kept across restarts."""
    cur = _read_handled()
    if slot is None or (cur is not None and cur >= slot):
        return
    os.makedirs(STATE, exist_ok=True)
    with open(SCHED_STATE + ".tmp", "w") as f:
        f.write("HANDLED=%d\n" % slot)
    os.replace(SCHED_STATE + ".tmp", SCHED_STATE)


def handled_slot(c, now):
    """The latest scheduled time covered; the first time, the latest one now (so nothing is caught up then)."""
    h = _read_handled()
    if h is None:
        s = slots(c, now)
        h = int(s[0]) if s else 0
        set_handled(h)
    return h


class Run:
    def __init__(self, c, trigger="manual"):
        self.c = c
        self.trigger = trigger
        self.name, self.user = c["SERVER"], c["NAS_USER"]
        self.server = resolve_host(self.name) or self.name       # the address (a .local name through Avahi)
        self.device = device_of(c)
        s = slots(c, time.time())
        self.slot = int(s[0]) if s else None          # the scheduled time this backup covers when it completes
        self.share = "Backup-" + self.user
        self.target = unc(self.server, self.share, self.device)
        self.started = int(time.time())
        self.files = self.bytes = self.errors = self.idx = 0
        self.item = ""
        self.total = len(c["FOLDERS"]) + (1 if c["FILES"] else 0)
        self.excludes = DEFAULT_EXCLUDES + [p for p in c["EXCLUDES"] if p]
        self.mode = c.get("MODE") if c.get("MODE") in ("add", "keep") else "sync"
        self.last_progress = 0
        self.log = open(LOG, "w")
        self.log.write("GeckoHarbor Backup %s (Flatpak) on %s, %s, started by: %s, to //%s/%s (%s)\n" % (
            VERSION, self.device, time.strftime("%Y-%m-%d %H:%M:%S"), trigger, self.name, self.share, self.mode))

    def keep_log(self):
        """This backup's full log, kept as logs/<started>.log for the Logs tab (the newest LOGS_KEEP); its name."""
        try:
            self.log.flush()
            os.makedirs(LOGS_DIR, exist_ok=True)
            name = "%d.log" % self.started
            shutil.copyfile(LOG, os.path.join(LOGS_DIR, name))
            old = sorted((f for f in os.listdir(LOGS_DIR) if re.match(r"^\d+\.log$", f)), key=lambda f: int(f[:-4]))
            for f in old[:-LOGS_KEEP]:
                os.remove(os.path.join(LOGS_DIR, f))
            return name
        except OSError:
            return None

    def logline(self, s):
        self.log.write(s + "\n")
        self.log.flush()

    def progress(self, state, message, result=None, finished=None, force=True):
        now = time.time()
        if not force and now - self.last_progress < 1:
            return
        self.last_progress = now
        d = {"state": state, "item": self.item, "index": self.idx, "total": self.total, "files": self.files,
             "bytes": self.bytes, "errors": self.errors, "message": message, "started": self.started,
             "updated": int(now), "result": result or "", "finished": finished, "pid": os.getpid()}
        tmp = STATUS + ".tmp"
        with open(tmp, "w") as f:
            json.dump(d, f)
        os.replace(tmp, STATUS)

    def nas_status(self, result, finished, message):
        folders = [os.path.basename(f.rstrip("/")) for f in self.c["FOLDERS"]]
        if self.c["FILES"]:
            folders.append("Files (%d)" % len(self.c["FILES"]))
        d = {"client": "flatpak", "client_version": VERSION, "os": os_name(), "device": self.device,
             "user": os.environ.get("USER", ""), "result": result, "started": self.started, "finished": finished,
             "files_copied": self.files, "bytes": self.bytes, "errors": self.errors, "message": message, "folders": folders,
             "mode": self.mode}
        try:
            tmp = self.target + "\\.geckoharbor-backup.json.tmp"
            with self.smb.open_file(tmp, mode="w", encoding="utf-8") as f:
                f.write(json.dumps(d) + "\n")
            put(self.smb, tmp, self.target + "\\.geckoharbor-backup.json")
        except Exception as e:
            self.logline("couldn't write the result to the NAS: %s" % e)

    def upload(self, local, remote, st):
        tmp = remote + ".ghpart~"
        with open(local, "rb") as src, self.smb.open_file(tmp, mode="wb") as dst:
            while True:
                b = src.read(CHUNK)
                if not b:
                    break
                dst.write(b)
        put(self.smb, tmp, remote)
        self.smb.utime(remote, times=(st.st_atime, st.st_mtime))
        self.files += 1
        self.bytes += st.st_size

    def mirror_folder(self, src, name):
        """src/ -> target/name/: copy new and changed files (keep: only new ones); sync also deletes what isn't
        here (or is excluded) any more."""
        root = self.target + "\\" + name
        self.smb.makedirs(root, exist_ok=True)
        remote = remote_tree(self.smb, root)
        keep = set()
        for top, dirs, files in os.walk(src):
            rel_top = os.path.relpath(top, src)
            rel_top = "" if rel_top == "." else rel_top.replace(os.sep, "/")
            for d in list(dirs):
                rel = (rel_top + "/" if rel_top else "") + d
                full = os.path.join(top, d)
                if os.path.islink(full) or excluded(rel, True, self.excludes):
                    dirs.remove(d)       # like rsync -r without -l: links aren't followed; excluded folders are skipped
                    continue
                keep.add(rel)
                if not (remote.get(rel) or (False,))[0]:
                    if rel in remote and self.mode != "sync":
                        dirs.remove(d)                  # a file there where a folder is here: never deleted
                        continue
                    try:
                        if rel in remote:               # a file where a folder belongs now
                            self.smb.remove(root + "\\" + rel.replace("/", "\\"))
                        self.smb.makedirs(root + "\\" + rel.replace("/", "\\"), exist_ok=True)
                    except OSError as e:
                        self.errors += 1
                        self.logline("%s: %s" % (rel, e))
                        dirs.remove(d)
            for fn in files:
                rel = (rel_top + "/" if rel_top else "") + fn
                full = os.path.join(top, fn)
                try:
                    st = os.lstat(full)
                except OSError:
                    continue                    # vanished
                if not stat_mod.S_ISREG(st.st_mode) or excluded(rel, False, self.excludes):
                    continue
                keep.add(rel)
                r = remote.get(rel)
                if r and not r[0] and r[1] == st.st_size and abs(r[2] - st.st_mtime) <= MTIME_WINDOW:
                    continue
                if r and self.mode != "sync" and (self.mode == "keep" or r[0]):
                    continue                    # keep: the NAS's file stays; add: a folder there is never deleted
                try:
                    if r and r[0]:                       # a folder where a file belongs now
                        self.rmtree(root + "\\" + rel.replace("/", "\\"))
                    self.upload(full, root + "\\" + rel.replace("/", "\\"), st)
                    self.progress("running", t("Copying {0}", "%s/%s" % (name, rel)), force=False)
                except OSError as e:
                    self.errors += 1
                    self.logline("%s: %s" % (rel, e))
        if self.mode != "sync":
            return                              # add and keep never delete on the NAS
        # deletions: files first, then folders from the deepest
        gone = sorted((r for r in remote if r not in keep), key=lambda r: (-r.count("/"), remote[r][0]))
        for rel in gone:
            path = root + "\\" + rel.replace("/", "\\")
            try:
                if remote[rel][0]:
                    self.smb.rmdir(path)
                else:
                    self.smb.remove(path)
            except OSError as e:
                if getattr(e, "errno", None) == errno.ENOENT:
                    continue                    # already gone (for example a partial upload that was finished since)
                if remote[rel][0]:
                    try:
                        self.rmtree(path)
                        continue
                    except OSError:
                        pass
                self.errors += 1
                self.logline("delete %s: %s" % (rel, e))

    def rmtree(self, path):
        for e in self.smb.scandir(path):
            p = path + "\\" + e.name
            if e.is_dir():
                self.rmtree(p)
            else:
                self.smb.remove(p)
        self.smb.rmdir(path)

    def single_files(self):
        """Single files under Files/<full path>, kept in step with the list (a missing file keeps its copy)."""
        root = self.target + "\\Files"
        self.smb.makedirs(root, exist_ok=True)
        remote = remote_tree(self.smb, root)
        keep, skipped = set(), []
        for f in self.c["FILES"]:
            rel = f.lstrip("/")
            keep.add(rel)
            try:
                st = os.stat(f)
            except OSError:
                skipped.append(os.path.basename(f))
                self.errors += 1
                continue
            if not stat_mod.S_ISREG(st.st_mode):
                continue
            r = remote.get(rel)
            if r and not r[0] and r[1] == st.st_size and abs(r[2] - st.st_mtime) <= MTIME_WINDOW:
                continue
            if r and (self.mode == "keep" or r[0]):
                continue                        # keep: the NAS's copy stays (and a folder there is never replaced)
            try:
                parent = rel.rsplit("/", 1)[0] if "/" in rel else ""
                if parent:
                    self.smb.makedirs(root + "\\" + parent.replace("/", "\\"), exist_ok=True)
                self.upload(f, root + "\\" + rel.replace("/", "\\"), st)
                self.progress("running", t("Copying {0}", f), force=False)
            except OSError as e:
                self.errors += 1
                self.logline("%s: %s" % (f, e))
        if self.mode != "sync":
            return skipped                      # add and keep: copies of files taken off the list stay
        for rel, (is_dir, _s, _m) in remote.items():
            if not is_dir and rel not in keep:
                try:
                    self.smb.remove(root + "\\" + rel.replace("/", "\\"))
                except OSError as e:
                    self.logline("delete %s: %s" % (rel, e))
        # empty folders left behind, deepest first
        for rel in sorted((r for r, v in remote.items() if v[0]), key=lambda r: -r.count("/")):
            if not any(k.startswith(rel + "/") for k in keep):
                try:
                    self.smb.rmdir(root + "\\" + rel.replace("/", "\\"))
                except OSError:
                    pass
        return skipped

    def go(self):
        c = self.c
        self.progress("connecting", t("Connecting to {0}", self.name))
        password = get_password(self.server, self.user)
        err = None
        if password is None:
            err = "no saved NAS password: connect again in GeckoHarbor Backup"
        else:
            for attempt in range(6):            # give the network a moment after resume
                try:
                    self.smb = connect(self.server, self.user, password)
                    self.smb.makedirs(self.target, exist_ok=True)
                    err = None
                    break
                except Exception as e:
                    err = str(e).strip().splitlines()[0] if str(e).strip() else type(e).__name__
                    if "LOGON_FAILURE" in err or "ACCESS_DENIED" in err:
                        break
                    time.sleep(10)
        if err:
            self.logline("The NAS share //%s/%s isn't reachable: %s" % (self.name, self.share, err))
            self.progress("idle", t("The NAS {0} wasn't reachable", self.name), "unreachable", int(time.time()))
            history_add(self.device, self.trigger, "unreachable", self.started, int(time.time()),
                        message=t("The NAS {0} wasn't reachable", self.name), slot=self.slot, log=self.keep_log())
            return 2
        self.nas_status("running", None, "Backing up")
        failed, msg, lmsg, skipped = False, "", "", []
        for f in c["FOLDERS"]:
            self.idx += 1
            name = os.path.basename(f.rstrip("/"))
            self.item = name
            self.progress("running", t("Backing up {0}", name))
            if not os.path.isdir(f):
                skipped.append(name)            # never mirror a missing folder: that would empty its copy
                self.errors += 1
                continue
            self.logline("== %s -> %s\\%s" % (f, self.target, name))
            try:
                self.mirror_folder(f, name)
            except Exception as e:              # the connection went away, the share is full...
                failed = True
                msg = "Stopped on %s: %s" % (name, e)
                lmsg = t("The backup stopped on {0}: {1}", name, e)
                self.logline(msg)
                break
        if not failed and c["FILES"]:
            self.idx += 1
            self.item = "Files"
            self.progress("running", n(len(c["FILES"]), "Backing up 1 file", "Backing up {0} files"))
            try:
                skipped += self.single_files()
            except Exception as e:
                failed = True
                msg = "Stopped on your files: %s" % e
                lmsg = t("The backup stopped on {0}: {1}", "Files", e)
                self.logline(msg)
        finished = int(time.time())
        if failed:
            result = "failed"
        elif self.errors:
            result = "partial"
            msg = "Some files weren't copied%s; see %s" % (" (missing: %s)" % " ".join(skipped) if skipped else "", LOG)
            lmsg = (t("Some files weren't copied (missing: {0}); see {1}", " ".join(skipped), LOG) if skipped
                    else t("Some files weren't copied; see {0}", LOG))
        else:
            result = "ok"
            lmsg = t("Backup complete: {0}", what(len(c["FOLDERS"]), len(c["FILES"])))
            msg = "Backed up " + what(len(c["FOLDERS"]), len(c["FILES"]), en=True)     # the NAS copy in English
        self.nas_status(result, finished, msg)
        self.progress("idle", lmsg or msg, result, finished)
        self.logline("%s: %s (%d files, %d bytes copied)" % (result, msg, self.files, self.bytes))
        history_add(self.device, self.trigger, result, self.started, finished, self.files, self.bytes, self.errors,
                    lmsg or msg, self.slot, self.keep_log())
        if result != "failed":          # it copied (even partly): it covers the scheduled times up to its start
            set_handled(self.slot)
        return 1 if failed else 0


def os_name():
    for p in ("/run/host/os-release", "/etc/os-release"):     # the computer's, not the Flatpak runtime's
        try:
            for line in open(p):
                if line.startswith("PRETTY_NAME="):
                    return shlex.split(line.split("=", 1)[1])[0] + (" (Flatpak)" if p.startswith("/run/host") else "")
        except (OSError, ValueError, IndexError):
            pass
    return "Linux"


def reachable(c, timeout=5):
    """Whether the NAS answers on the SMB port (a missed backup only starts then)."""
    host = resolve_host(c["SERVER"]) or c["SERVER"]
    try:
        socket.create_connection((host, 445), timeout=timeout).close()
        return True
    except OSError:
        return False


def run_backup(trigger="manual"):
    c = load_config()
    if not c or not c.get("SERVER") or not c.get("NAS_USER"):
        print("geckoharbor-backup: not set up; connect in GeckoHarbor Backup", file=sys.stderr)
        return 1
    if not c["FOLDERS"] and not c["FILES"]:
        print("geckoharbor-backup: nothing to back up", file=sys.stderr)
        return 1
    os.makedirs(STATE, exist_ok=True)
    lock = open(os.path.join(STATE, "lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("geckoharbor-backup: a backup is already running", file=sys.stderr)
        return 1 if trigger == "manual" else 0          # scheduled or missed: the running backup covers it
    with open(ATTEMPT, "w") as f:
        f.write("%d\n" % time.time())
    if trigger == "catch-up" and not reachable(c):
        return 2                                        # not reachable yet: tried again later (decide)
    load_language()
    return Run(c, trigger).go()


# ------------------------------------------------------------------ the schedule (the tray icon runs it)

def last_attempt():
    try:
        return int(open(ATTEMPT).read().strip())
    except (OSError, ValueError):
        return 0


def slots(c, now):
    """(the latest scheduled time at or before now, the next one after now), as time stamps; None when manual."""
    mode = c.get("SCHEDULE", "daily")
    if mode == "manual":
        return None
    lt = time.localtime(now)
    if mode == "hourly":
        every = max(1, int(c.get("EVERY_HOURS") or 4))
        h = lt.tm_hour - lt.tm_hour % every
        prev = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, h, 0, 0, 0, 0, -1))
        nxt = prev + every * 3600
        if time.localtime(nxt).tm_mday != lt.tm_mday:          # like 00/N in systemd: start again at midnight
            nxt = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + 1, 0, 0, 0, 0, 0, -1))
        return prev, nxt
    hh, mm = (int(x) for x in (c.get("TIME") or "12:30").split(":"))
    today = time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday, hh, mm, 0, 0, 0, -1))
    if now >= today:
        return today, time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday + 1, hh, mm, 0, 0, 0, -1))
    return time.mktime((lt.tm_year, lt.tm_mon, lt.tm_mday - 1, hh, mm, 0, 0, 0, -1)), today


def next_run(c, now=None):
    now = now or time.time()
    s = slots(c, now) if c else None
    if not s:
        return None
    prev, nxt = s
    h = _read_handled()
    # a missed time that will be caught up runs as soon as possible
    if c.get("CATCHUP") == "1" and h is not None and prev > h:
        return int(now)
    return int(nxt)


def decide(c, now=None):
    """What the tray icon should start now: "scheduled" (a scheduled time has come), "catch-up" (one was missed and
    CATCHUP=1; at most every RETRY seconds while the NAS doesn't answer) or None. A missed time with CATCHUP=0 is
    noted in the history and counts as covered. A regular backup that is due covers earlier missed times."""
    now = now or time.time()
    s = slots(c, now) if c else None
    if not s:
        return None
    prev = int(s[0])
    handled = handled_slot(c, now)
    la = last_attempt()
    if now - prev <= GRACE:                     # on time: one regular backup (it covers missed ones too)
        return "scheduled" if la < prev else None
    if prev <= handled:
        return None                             # covered
    if c.get("CATCHUP") == "1":
        return "catch-up" if now - la >= RETRY else None
    load_language()
    history_add(device_of(c), "missed", "skipped", None, int(now), message=t(
        "The backup due at {0} didn't run (this computer was off, asleep or offline). Automatically run missed backups is off.",
        time.strftime("%Y-%m-%d %H:%M", time.localtime(prev))), slot=prev)
    set_handled(prev)
    return None


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "run":
        trig = next((a.split("=", 1)[1] for a in sys.argv[2:] if a.startswith("--trigger=")), "manual")
        return run_backup(trig if trig in ("manual", "scheduled", "catch-up") else "manual")
    if cmd == "status":
        c = load_config()
        print("GeckoHarbor Backup %s (Flatpak)" % VERSION)
        if not c:
            print("Not set up.")
            return 0
        print("NAS:      //%s/Backup-%s (as %s)" % (c["SERVER"], c["NAS_USER"], c["NAS_USER"]))
        print("Computer: %s" % c.get("DEVICE"))
        print("Missed:   %s" % ("run automatically" if c["CATCHUP"] == "1" else "not run (noted in the history)"))
        print("How:      %s" % {"keep": "never overwrite (only files the NAS doesn't have yet)",
                                    "add": "back up only (deleted files stay on the NAS)"}.get(c["MODE"], "keep in sync (an exact copy)"))
        print("Folders:  %s" % " ".join(c["FOLDERS"]))
        if c["FILES"]:
            print("Files:    %s" % " ".join(c["FILES"]))
        try:
            print("Last:     %s" % open(STATUS).read().strip())
        except OSError:
            pass
        return 0
    if cmd == "--version":
        print(VERSION)
        return 0
    print(__doc__.strip().split("\n\n")[1])
    return 2


if __name__ == "__main__":
    sys.exit(main())
