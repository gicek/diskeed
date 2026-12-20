# dmgbuild settings for the Diskeed DMG (used by scripts/release.sh; not run on its own).
# dmgbuild writes the volume's .DS_Store directly instead of scripting Finder, so it needs no automation
# permission and gives the same layout every time.
# The window size, icon size and icon positions must match Layout in scripts/make_dmg_art.swift, which draws
# the background.
# ruff: noqa: F821  # `defines` is injected by dmgbuild

import os.path

app = defines["app"]  # path to Diskeed.app
art = defines["art"]  # design/dmg (rendered by make dmg-art)
app_name = os.path.basename(app)

format = "UDZO"  # zlib; opens on every supported macOS version
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}

# The mounted volume: the removable disk of macOS with the app icon of Diskeed (make dmg-art).
icon = os.path.join(art, "volume.icns")
# dmgbuild picks up background@2x.png from the same folder and combines both into a multi-resolution TIFF.
background = os.path.join(art, "background.png")

# The window rect includes the title bar (about 32 pt with the toolbar hidden); the content area below it
# shows the 700 x 400 pt background.
window_rect = ((200, 160), (700, 432))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {
    app_name: (170, 190),
    "Applications": (510, 190),
}
# No hide_extensions: it sets Finder info on the app bundle, which then fails `codesign --strict` after
# it is copied to Applications. Finder hides the .app extension by default anyway.
