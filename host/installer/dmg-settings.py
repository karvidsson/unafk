# How the installer window looks; read by dmgbuild (scripts/package-host-mac.sh).
# The background is drawn by render.py, which also explains the tray.
import os.path

app = defines.get("app", "build/unafk-host.app")  # noqa: F821 (dmgbuild provides defines)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = os.path.join("host", "installer", "AppIcon.icns")
background = os.path.join("host", "installer", "background.png")
window_rect = ((200, 160), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
arrange_by = None
icon_size = 104
text_size = 12
icon_locations = {os.path.basename(app): (170, 176), "Applications": (490, 176)}
