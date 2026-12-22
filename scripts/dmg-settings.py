# dmgbuild settings for the installer disk image. Used by scripts/build-macos.sh:
#   dmgbuild -s scripts/dmg-settings.py -D app=PATH -D root=REPO [-D icon=PATH] "Less Limitless" out.dmg
import os

app = defines["app"]  # noqa: F821 (dmgbuild provides `defines`)
root = defines["root"]  # noqa: F821
name = os.path.basename(app)

files = [app]
symlinks = {"Applications": "/Applications"}
background = os.path.join(root, "Resources/dmg/background.tiff")
if defines.get("icon"):  # noqa: F821
    icon = defines["icon"]  # noqa: F821

format = "UDZO"
window_rect = ((200, 120), (660, 400))  # the size of the background image, in points
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
# The arrow in the background sits between these two, at y = 200.
icon_locations = {name: (170, 200), "Applications": (490, 200)}
