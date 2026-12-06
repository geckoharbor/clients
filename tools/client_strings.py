#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""
The Desktop Backup clients' language packs (lang/<code>.json).

  tools/client_strings.py check      every text the clients show has a translation in every pack, with the
                                     same {0}, {1}; no left-over texts; the Windows copies are the same
  tools/client_strings.py missing    the texts a pack lacks, as JSON to fill in
  tools/client_strings.py sync       copy the packs to the Windows client (DesktopClient/Windows/lang)

The texts are the English ones, taken from the code:
  openSUSE window   T("...") and N(n, "...", "...") in linux/geckoharbor-backup-gui
  openSUSE engine   t "..." and n count "..." "..." in DesktopClient/openSUSE/geckoharbor-backup
  Flatpak engine    t("...") and n(count, "...", "...") in flatpak/ghsmb.py
  Windows           T "..." and N count "..." "..." in DesktopClient/Windows/*.ps1
Packs may write "..." where the openSUSE window shows "…".
"""

import ast
import glob
import json
import os
import re
import shutil
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LANG = os.path.join(ROOT, "lang")
WIN_LANG = os.path.join(ROOT, "DesktopClient", "Windows", "lang")
GUI = os.path.join(ROOT, "linux", "geckoharbor-backup-gui")
ENGINE = os.path.join(ROOT, "DesktopClient", "openSUSE", "geckoharbor-backup")
SMB_ENGINE = os.path.join(ROOT, "flatpak", "ghsmb.py")
PS = sorted(glob.glob(os.path.join(ROOT, "DesktopClient", "Windows", "*.ps1")))
# texts passed through T() as variables
EXTRA = ["Documents", "Pictures", "Music", "Videos", "Desktop", "Downloads", "Files"]


def gui_texts(path=GUI, one="T", plural="N"):
    out = set()
    for node in ast.walk(ast.parse(open(path, encoding="utf-8").read())):
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name) and node.func.id in (one, plural):
            args = node.args[:1] if node.func.id == one else node.args[1:3]
            for a in args:
                if isinstance(a, ast.Constant) and isinstance(a.value, str):
                    out.add(a.value.replace("…", "..."))
    return out


def _quoted(src, i):
    """A quoted shell/PowerShell string starting at src[i]: (text, end)."""
    q = src[i]
    j, buf = i + 1, []
    while j < len(src):
        ch = src[j]
        if q == '"' and ch == "`" and j + 1 < len(src):      # PowerShell escape
            buf.append(src[j + 1])
            j += 2
            continue
        if q == '"' and ch == "\\" and src[j + 1:j + 2] in ('"', "\\", "$"):  # bash escape
            buf.append(src[j + 1])
            j += 2
            continue
        if ch == q:
            return "".join(buf), j + 1
        buf.append(ch)
        j += 1
    raise ValueError("unterminated string")


def shell_texts(path, one, plural):
    """T "..." / t "..." and N n "..." "..." / n n "..." "..." calls."""
    src = open(path, encoding="utf-8").read()
    out = set()
    for m in re.finditer(r"(?<![\w$-])%s\s+(?=[\"'])" % one, src):
        out.add(_quoted(src, m.end())[0])
    out = {t for t in out if not re.fullmatch(r"\$\w+", t)}          # t "$2": a variable, not a text
    for m in re.finditer(r"(?<![\w$-])%s\s+(\S+)\s+(?=[\"'])" % plural, src):
        a, end = _quoted(src, m.end())
        while src[end] == " ":
            end += 1
        b, _ = _quoted(src, end)
        out.update((a, b))
    return {t for t in out if not re.fullmatch(r"\$\w+", t)}


def all_texts():
    texts = gui_texts() | gui_texts(SMB_ENGINE, "t", "n") | shell_texts(ENGINE, "t", "n") | set(EXTRA)
    for p in PS:
        texts |= shell_texts(p, "T", "N")
    for t in texts:
        if "$" in t:
            raise SystemExit("a text with a PowerShell variable in it can't be translated: %r" % t)
    return texts


def holes(s):
    return sorted(re.findall(r"\{\d+\}", s))


def packs():
    return {os.path.basename(p)[:-5]: p for p in sorted(glob.glob(os.path.join(LANG, "*.json")))}


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def check():
    texts = all_texts()
    bad = 0
    for code, path in packs().items():
        pack = load(path)
        keys = {k for k in pack if not k.startswith("_")}
        for k in sorted(texts - keys):
            print("%s: missing: %r" % (code, k))
            bad += 1
        for k in sorted(keys - texts):
            print("%s: not used any more: %r" % (code, k))
            bad += 1
        for k in sorted(keys & texts):
            if holes(k) != holes(pack[k]):
                print("%s: the values differ (%s / %s): %r" % (code, holes(k), holes(pack[k]), k))
                bad += 1
            if "{" in re.sub(r"\{\d+\}", "", pack[k]) or "}" in re.sub(r"\{\d+\}", "", pack[k]):
                print("%s: stray brace: %r" % (code, pack[k]))
                bad += 1
        # Windows PowerShell 5.1's ConvertFrom-Json refuses names that differ only in case
        low = {}
        for k in pack:
            if k.lower() in low:
                print("%s: %r and %r differ only in case" % (code, low[k.lower()], k))
                bad += 1
            low[k.lower()] = k
        if not pack.get("_language"):
            print("%s: no _language (the name shown in the language list)" % code)
            bad += 1
        win = os.path.join(WIN_LANG, code + ".json")
        if not os.path.exists(win) or open(win, "rb").read() != open(path, "rb").read():
            print("%s: the Windows copy differs: run tools/client_strings.py sync" % code)
            bad += 1
    for p in glob.glob(os.path.join(WIN_LANG, "*.json")):
        if os.path.basename(p)[:-5] not in packs():
            print("%s: in the Windows client but not in lang/" % p)
            bad += 1
    if bad:
        raise SystemExit("%d problem(s) in the language packs" % bad)
    print("Language packs: %d texts, %s complete." % (len(texts), ", ".join(packs()) or "no packs"))


def missing():
    texts = all_texts()
    out = {}
    for code, path in packs().items():
        pack = load(path)
        lack = sorted(texts - set(pack))
        if lack:
            out[code] = {k: "" for k in lack}
    print(json.dumps(out, ensure_ascii=False, indent=1))


def sync():
    os.makedirs(WIN_LANG, exist_ok=True)
    for code, path in packs().items():
        shutil.copyfile(path, os.path.join(WIN_LANG, code + ".json"))
    for p in glob.glob(os.path.join(WIN_LANG, "*.json")):
        if os.path.basename(p)[:-5] not in packs():
            os.remove(p)


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else "check"
    {"check": check, "missing": missing, "sync": sync}.get(cmd, lambda: sys.exit(__doc__))()
