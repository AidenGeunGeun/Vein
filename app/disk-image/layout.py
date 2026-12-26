"""Finder's window of the disk image, as settings of dmgbuild. `make dmg` runs it."""

from AppKit import NSURL, NSImage, NSURLBookmarkCreationSuitableForBookmarkFile, NSWorkspace


def link_applications(volume, _options):
    """An alias and not a symbolic link, because Finder draws a link as the blue folder with a badge."""
    path, kind = f"{volume}/Applications", NSURLBookmarkCreationSuitableForBookmarkFile
    target = NSURL.fileURLWithPath_("/Applications")
    bookmark, _ = target.bookmarkDataWithOptions_includingResourceValuesForKeys_relativeToURL_error_(
        kind, [], None, None
    )
    NSURL.writeBookmarkData_toURL_options_error_(bookmark, NSURL.fileURLWithPath_(path), kind, None)
    picture = NSImage.alloc().initWithContentsOfFile_("app/disk-image/applications.svg")
    if not (picture and NSWorkspace.sharedWorkspace().setIcon_forFile_options_(picture, path, 0)):
        raise RuntimeError("Applications got no icon")


create_hook = link_applications
files = ["build/Vein.app"]
icon = "build/Vein.app/Contents/Resources/Vein.icns"
background = "build/field.png"
# The line of field.svg goes on in the icon: at this size the icon's square is 104 points wide and its line 6.5 thick.
icon_size = 128
icon_locations = {"Vein.app": (173, 191), "Applications": (519, 191)}
text_size = 14
window_rect = ((400, 260), (692, 464))
