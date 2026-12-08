# dmgbuild settings for iRelay's installer disk image.
# Used by scripts/build-dmg.sh: dmgbuild -s dmg/settings.py -D app=… -D background=… "iRelay" out.dmg
import os.path

app = defines.get("app", "build/iRelay.app")  # noqa: F821 (dmgbuild provides `defines`)
app_name = os.path.basename(app)

files = [app]
symlinks = {"Applications": "/Applications"}

# Window: 600×400, matching dmg/background.png (the @2x copy makes it sharp on Retina).
background = defines.get("background", "dmg/background.png")  # noqa: F821
window_rect = ((200, 120), (600, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

# Icons sit on either side of the arrow in the background.
icon_size = 128
text_size = 13
icon_locations = {app_name: (150, 205), "Applications": (450, 205)}

# The disk's own icon in Finder and on the desktop: the app's icon, when there is one.
icon_path = os.path.join(app, "Contents", "Resources", "AppIcon.icns")
if os.path.exists(icon_path):
    icon = icon_path

format = "UDZO"
