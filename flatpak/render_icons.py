#!/usr/bin/python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Render the app icon (SVG) as PNGs for the icon theme: render_icons.py ICON.svg OUT_DIR

Plasma's menu and task bar find an app icon most reliably as PNGs in hicolor/<size>x<size>/apps (KDE apps
on Flathub ship them too); the SVG goes to hicolor/scalable/apps as well. Runs in the Flatpak build with Qt's
own SVG renderer (QT_QPA_PLATFORM=offscreen)."""
import os
import sys

from PyQt6 import QtCore, QtGui, QtSvg

SIZES = (16, 22, 24, 32, 48, 64, 128, 256, 512)


def main():
    svg, out = sys.argv[1], sys.argv[2]
    app = QtGui.QGuiApplication(sys.argv)
    r = QtSvg.QSvgRenderer(svg)
    if not r.isValid():
        sys.exit("not a valid SVG: %s" % svg)
    for s in SIZES:
        img = QtGui.QImage(s, s, QtGui.QImage.Format.Format_ARGB32_Premultiplied)
        img.fill(QtCore.Qt.GlobalColor.transparent)
        p = QtGui.QPainter(img)
        p.setRenderHint(QtGui.QPainter.RenderHint.Antialiasing)
        p.setRenderHint(QtGui.QPainter.RenderHint.SmoothPixmapTransform)
        r.render(p, QtCore.QRectF(0, 0, s, s))
        p.end()
        d = os.path.join(out, "%dx%d" % (s, s), "apps")
        os.makedirs(d, exist_ok=True)
        if not img.save(os.path.join(d, os.path.basename(svg)[:-4] + ".png")):
            sys.exit("couldn't write the %d px icon" % s)
    print("icons:", ", ".join(map(str, SIZES)))
    del app


if __name__ == "__main__":
    main()
