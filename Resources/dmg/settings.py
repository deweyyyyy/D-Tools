# dmgbuild settings for D-Tools.dmg  (used by build.sh)
import os.path

application = defines.get("app", "dist/D-Tools.app")
appname = os.path.basename(application)

format = "UDZO"
filesystem = "HFS+"
files = [application]
symlinks = {"Applications": "/Applications"}
icon = defines.get("volicon")                      # volume icon (the app's icns)
background = defines.get("bg")                     # retina TIFF (1x + 2x)

window_rect = ((200, 140), (660, 442))             # 420 px of content + title bar
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
icon_size = 128
text_size = 13
icon_locations = {appname: (180, 205), "Applications": (480, 205)}
hide_extensions = [appname]
