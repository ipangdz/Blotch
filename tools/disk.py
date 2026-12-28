# Finder layout for the single drag-to-install disk image.
from pathlib import Path

app = Path(defines["app"]).resolve()
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/Blotch.icns")
icon_locations = {"Blotch.app": (146, 183), "Applications": (414, 183)}
window_rect = ((220, 185), (560, 330))
icon_size = 90
text_size = 13
background = str(Path(defines["art"]).resolve())
filesystem = "APFS"
format = "ULFO"
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_status_bar = False
show_pathbar = False
show_tab_view = False
