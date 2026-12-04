# dmgbuild settings for the installer window. scripts/make-dmg.sh passes the app and the
# background with -D. Icon positions match the card drawn by make-background.py.
import os.path

app = defines["app"]
name = os.path.basename(app)

format = "ULFO"
files = [app]
symlinks = {"Applications": "/Applications"}
badge_icon = None
icon = defines.get("icon")

background = defines["background"]
# 28 points taller than the picture, for the title bar.
window_rect = ((200, 160), (660, 428))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
show_icon_preview = False
include_icon_view_settings = True
include_list_view_settings = False

arrange_by = None
icon_size = 112
text_size = 13
label_pos = "bottom"
icon_locations = {name: (180, 146), "Applications": (480, 146)}
