#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""A reproducible zip of a folder (sorted names, fixed times, no owners):
    tools/mkzip.py OUT.zip FOLDER [PREFIX]    the files of FOLDER, under PREFIX/ in the zip when given"""
import os
import sys
import zipfile

out, folder = sys.argv[1], sys.argv[2]
prefix = sys.argv[3].strip("/") + "/" if len(sys.argv) > 3 and sys.argv[3] else ""
names = []
for top, dirs, files in os.walk(folder):
    dirs[:] = sorted(d for d in dirs if d != "__pycache__")
    for f in sorted(files):
        names.append(os.path.relpath(os.path.join(top, f), folder))
os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
with zipfile.ZipFile(out + ".tmp", "w", zipfile.ZIP_DEFLATED) as z:
    for n in sorted(names):
        zi = zipfile.ZipInfo(prefix + n.replace(os.sep, "/"), date_time=(2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        mode = os.stat(os.path.join(folder, n)).st_mode
        zi.external_attr = ((0o755 if mode & 0o111 else 0o644) | 0o100000) << 16
        with open(os.path.join(folder, n), "rb") as f:
            z.writestr(zi, f.read())
os.replace(out + ".tmp", out)
print(out)
