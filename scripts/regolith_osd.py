"""On-screen display for the Regolith setting keys.

Used by regolith-quick-toggle and regolith-sway-gsd-keys, and installed in
/usr/lib/regolith. show(icon, label, level) shows a key press where the
session has an on-screen display (OSD), and says whether it did:

1. When org.gnome.Shell has an owner on the session bus (gnome-flashback in
   the X11 session, or GNOME Shell), its ShowOSD method shows the icon, the
   label and the level, as gnome-settings-daemon does for these keys.
2. Otherwise, in a Wayland session, avizo shows them (avizo-client, which
   has avizo-service activated if it isn't running). The label is avizo's
   text and the level its progress; without a level the progress is hidden.
   The picture is the icon of the desktop's icon theme (the
   org.gnome.desktop.interface icon-theme setting, looked up as GTK does),
   drawn at 76 px as a flat shape in avizo's bar-fg-color, read from the
   configuration file avizo-client loads. Without an icon there is no
   picture.

When neither shows the press, or one fails, show() returns False and the
caller sends its notification instead.

A press has to show quickly on a slow machine too, so the pictures are kept
in the runtime directory (per icon file, size and colour), and so is where
the icon theme found each icon. A press whose picture is there neither loads
GTK nor draws: it only checks, as GTK does before it trusts what it found
earlier, that the icon directories have not changed since.
"""

import os
import shutil
import subprocess
import sys

import gi

gi.require_version("Gio", "2.0")
gi.require_version("GLib", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

PROG = "regolith-osd"

DBUS = ("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus")
SHELL = ("org.gnome.Shell", "/org/gnome/Shell", "org.gnome.Shell")
# What ShowOSD answers when org.gnome.Shell's owner doesn't implement it
NO_OSD = (Gio.DBusError.UNKNOWN_METHOD, Gio.DBusError.UNKNOWN_INTERFACE,
          Gio.DBusError.UNKNOWN_OBJECT)
INTERFACE_SCHEMA = "org.gnome.desktop.interface"

AVIZO_CLIENT = "avizo-client"
AVIZO_CONFIG = "avizo/config.ini"
# avizo-client's colour when no configuration file sets bar-fg-color
AVIZO_BAR_FG_COLOR = "rgba(0, 0, 0, 0.8)"
# The picture's size in px; avizo shows it at its own size.
PICTURE_SIZE = 76

CALL_TIMEOUT = 5000  # ms
CLIENT_TIMEOUT = 15  # s, enough for avizo-service to be activated

# Bump when the files kept in the cache directory change meaning.
CACHE_VERSION = "1"


def log(message):
    print(f"{PROG}: {message}", file=sys.stderr, flush=True)


def show(icon, label=None, level=None):
    """Show the press on the session's OSD; False when none showed it.

    level is a fraction between 0 and 1, or None for no level.
    """
    if level is not None:
        level = max(0.0, min(1.0, level))
    if show_shell(icon, label, level):
        return True
    if os.environ.get("WAYLAND_DISPLAY") and show_avizo(icon, label, level):
        return True
    return False


# ------------------------------------------------------- the desktop's OSD

def show_shell(icon, label, level):
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        owned = bus.call_sync(*DBUS, "NameHasOwner",
                              GLib.Variant("(s)", (SHELL[0],)),
                              GLib.VariantType("(b)"),
                              Gio.DBusCallFlags.NONE, CALL_TIMEOUT,
                              None).unpack()[0]
    except GLib.Error:
        return False
    if not owned:
        return False
    params = {"icon": GLib.Variant("s", icon)}
    if label is not None:
        params["label"] = GLib.Variant("s", label)
    if level is not None:
        params["level"] = GLib.Variant("d", level)
    try:
        bus.call_sync(*SHELL, "ShowOSD", GLib.Variant("(a{sv})", (params,)),
                      None, Gio.DBusCallFlags.NO_AUTO_START, CALL_TIMEOUT,
                      None)
    except GLib.Error as error:
        # Another service can own the name without the OSD: regolith-powerd
        # does in the sway session. That is no desktop OSD, not a failing one.
        if not any(error.matches(Gio.DBusError.quark(), code) for code in NO_OSD):
            log(f"the desktop's OSD failed: {error.message}")
        return False
    return True


# ------------------------------------------------------------------- avizo

def show_avizo(icon, label, level):
    client = shutil.which(AVIZO_CLIENT)
    if client is None:
        log(f"{AVIZO_CLIENT} is not installed")
        return False
    argv = [client]
    path = picture(icon)
    if path:
        argv.append("--image-path=" + path)
    else:
        argv.append("--image-opacity=0")
    if label:
        argv.append("--text=" + label)
    if level is None:
        argv.append("--disable-progress")
    else:
        argv.append(f"--progress={level!r}")
    try:
        result = subprocess.run(argv, stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL,
                                timeout=CLIENT_TIMEOUT)
    except (OSError, subprocess.SubprocessError) as error:
        log(f"cannot run {AVIZO_CLIENT}: {error}")
        return False
    if result.returncode != 0:
        log(f"{AVIZO_CLIENT} failed with exit status {result.returncode}")
        return False
    return True


def picture(icon):
    """The path of the icon's picture for avizo, or None without one."""
    theme_name = icon_theme_name()
    color = bar_fg_color()
    try:
        directory = cache_dir()
    except OSError as error:
        log(f"cannot keep the OSD pictures: {error}")
        directory = None
    filename = cached_lookup(directory, icon, theme_name)
    if filename is None:
        try:
            gi.require_version("Gtk", "3.0")
            from gi.repository import Gtk
        except (ImportError, ValueError) as error:
            log(f"GTK is not available, so the OSD has no picture: {error}")
            return None
        filename = lookup_icon(Gtk, directory, icon, theme_name)
        if filename is None:
            return None
    if directory is None:
        return None
    try:
        st = os.stat(filename)
        path = os.path.join(directory, checksum(
            "picture", filename, st.st_size, st.st_mtime_ns, PICTURE_SIZE,
            color) + ".png")
        if not os.path.exists(path):
            draw(filename, color, path)
    except (AttributeError, ImportError, OSError, ValueError) as error:
        log(f"cannot draw {icon}: {error}")
        return None
    return path


def draw(filename, value, path):
    """Draw the icon's picture into path, through a file of its own."""
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gdk
    color = Gdk.RGBA()
    if not color.parse(value):
        color.parse(AVIZO_BAR_FG_COLOR)
    tmp = "%s.%d.tmp" % (path, os.getpid())
    try:
        render(filename, color, tmp)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def icon_theme_name():
    """The desktop's icon theme (org.gnome.desktop.interface icon-theme)."""
    source = Gio.SettingsSchemaSource.get_default()
    if source is not None and source.lookup(INTERFACE_SCHEMA, True):
        return Gio.Settings.new(INTERFACE_SCHEMA).get_string("icon-theme")
    return ""


def lookup_icon(Gtk, directory, icon, theme_name):
    """The icon's file in the desktop's icon theme, found as GTK finds it."""
    theme = Gtk.IconTheme.new()
    if theme_name:
        theme.set_custom_theme(theme_name)
    info = theme.lookup_icon(icon, PICTURE_SIZE,
                             Gtk.IconLookupFlags.FORCE_SIZE)
    filename = info.get_filename() if info is not None else None
    if not filename or not os.path.isfile(filename):
        return None
    if directory is not None:
        remember_lookup(directory, icon, theme_name, filename,
                        theme.get_search_path())
    return filename


# Where the theme found an icon is kept with the state of every directory
# that could change the answer: each icon directory of GTK's search path,
# each theme in them (its directory, index.theme and icon-theme.cache), and
# the icon file with its directory. A running GTK program looks again only
# when the theme directories change; this checks at least as much.

def lookup_key(icon, theme_name):
    # GTK's search path follows these variables.
    env = [os.environ.get(name, "") for name in
           ("HOME", "XDG_DATA_HOME", "XDG_DATA_DIRS")]
    return checksum("lookup", icon, theme_name, PICTURE_SIZE, env)


def watched_paths(search_path, filename):
    paths = []
    for base in search_path:
        paths.append(base)
        try:
            entries = sorted(e.name for e in os.scandir(base) if e.is_dir())
        except OSError:
            continue
        for name in entries:
            theme = os.path.join(base, name)
            paths += [theme, os.path.join(theme, "index.theme"),
                      os.path.join(theme, "icon-theme.cache")]
    return paths + [os.path.dirname(filename), filename]


def stamp(paths):
    state = []
    for path in paths:
        try:
            st = os.stat(path)
            state.append((path, st.st_ino, st.st_size, st.st_mtime_ns))
        except OSError:
            state.append((path, None))
    return checksum("stamp", state)


def remember_lookup(directory, icon, theme_name, filename, search_path):
    paths = watched_paths(search_path, filename)
    if any("\n" in path for path in paths):
        return
    path = os.path.join(directory, lookup_key(icon, theme_name) + ".lookup")
    tmp = "%s.%d.tmp" % (path, os.getpid())
    try:
        with open(tmp, "w", encoding="utf-8",
                  errors="surrogateescape") as f:
            f.write("\n".join([CACHE_VERSION, stamp(paths)] + paths) + "\n")
        os.replace(tmp, path)
    except OSError as error:
        log(f"cannot keep where {icon} is: {error}")
        if os.path.exists(tmp):
            os.unlink(tmp)


def cached_lookup(directory, icon, theme_name):
    """The icon's file as last found, while nothing it depends on changed."""
    if directory is None:
        return None
    path = os.path.join(directory, lookup_key(icon, theme_name) + ".lookup")
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            lines = f.read().split("\n")
    except OSError:
        return None
    if len(lines) < 4 or lines[-1] != "" or lines[0] != CACHE_VERSION:
        return None
    paths = lines[2:-1]
    if stamp(paths) != lines[1] or not os.path.isfile(paths[-1]):
        return None
    return paths[-1]


def bar_fg_color():
    """bar-fg-color of the configuration file avizo-client loads, as text.

    As avizo-client does, read the first avizo/config.ini of the user's
    configuration directory, then the system ones. draw() parses it, and
    falls back to avizo-client's colour when it isn't one.
    """
    config = GLib.KeyFile()
    dirs = [GLib.get_user_config_dir()] + list(GLib.get_system_config_dirs())
    try:
        config.load_from_dirs(AVIZO_CONFIG, dirs, GLib.KeyFileFlags.NONE)
        group = config.get_start_group()
    except GLib.Error:
        group = None
    # "foreground" is avizo's deprecated name for bar-fg-color.
    for key in ("bar-fg-color", "foreground") if group else ():
        try:
            return config.get_string(group, key) or AVIZO_BAR_FG_COLOR
        except GLib.Error:
            continue
    return AVIZO_BAR_FG_COLOR


def checksum(*key):
    return GLib.compute_checksum_for_string(
        GLib.ChecksumType.SHA256, repr(key), -1)[:32]


def cache_dir():
    base = os.environ.get("XDG_RUNTIME_DIR")
    if not base:
        base = os.environ.get("XDG_CACHE_HOME") or \
            os.path.join(os.path.expanduser("~"), ".cache")
    path = os.path.join(base, PROG)
    os.makedirs(path, mode=0o700, exist_ok=True)
    return path


# ------------------------------------------------- drawing (cairo, librsvg)

# Through the libraries themselves: GdkPixbuf hands SVG files to sandboxed
# loaders that are not available everywhere. ctypes is only loaded to draw.

CAIRO_FORMAT_ARGB32 = 0
CAIRO_STATUS_SUCCESS = 0


def libraries():
    import ctypes

    class RsvgRectangle(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double),
                    ("width", ctypes.c_double), ("height", ctypes.c_double)]

    cairo = ctypes.CDLL("libcairo.so.2")
    rsvg = ctypes.CDLL("librsvg-2.so.2")
    gobject = ctypes.CDLL("libgobject-2.0.so.0")
    p, i, d = ctypes.c_void_p, ctypes.c_int, ctypes.c_double
    for lib, name, args, result in (
            (cairo, "cairo_image_surface_create", [i, i, i], p),
            (cairo, "cairo_image_surface_create_from_png", [ctypes.c_char_p], p),
            (cairo, "cairo_image_surface_get_width", [p], i),
            (cairo, "cairo_image_surface_get_height", [p], i),
            (cairo, "cairo_surface_status", [p], i),
            (cairo, "cairo_surface_flush", [p], None),
            (cairo, "cairo_surface_write_to_png", [p, ctypes.c_char_p], i),
            (cairo, "cairo_surface_destroy", [p], None),
            (cairo, "cairo_create", [p], p),
            (cairo, "cairo_status", [p], i),
            (cairo, "cairo_destroy", [p], None),
            (cairo, "cairo_scale", [p, d, d], None),
            (cairo, "cairo_set_source_surface", [p, p, d, d], None),
            (cairo, "cairo_set_source_rgba", [p, d, d, d, d], None),
            (cairo, "cairo_paint", [p], None),
            (cairo, "cairo_mask_surface", [p, p, d, d], None),
            (rsvg, "rsvg_handle_new_from_file", [ctypes.c_char_p, p], p),
            (rsvg, "rsvg_handle_render_document",
             [p, p, ctypes.POINTER(RsvgRectangle), p], i),
            (gobject, "g_object_unref", [p], None)):
        function = getattr(lib, name)
        function.argtypes, function.restype = args, result
    return ctypes, RsvgRectangle, cairo, rsvg, gobject


def render(filename, color, path):
    """Draw the icon in the colour, PICTURE_SIZE px square, as a PNG file."""
    ctypes, RsvgRectangle, cairo, rsvg, gobject = libraries()
    size = PICTURE_SIZE
    shape = cairo.cairo_image_surface_create(CAIRO_FORMAT_ARGB32, size, size)
    out = cairo.cairo_image_surface_create(CAIRO_FORMAT_ARGB32, size, size)
    try:
        cr = cairo.cairo_create(shape)
        try:
            if filename.endswith(".png"):
                drawn = paint_png(cairo, cr, filename, size)
            else:
                handle = rsvg.rsvg_handle_new_from_file(
                    os.fsencode(filename), None)
                if not handle:
                    raise ValueError(f"cannot read {filename}")
                viewport = RsvgRectangle(0, 0, size, size)
                drawn = rsvg.rsvg_handle_render_document(
                    handle, cr, ctypes.byref(viewport), None)
                gobject.g_object_unref(handle)
            if not drawn or cairo.cairo_status(cr) != CAIRO_STATUS_SUCCESS:
                raise ValueError(f"cannot draw {filename}")
        finally:
            cairo.cairo_destroy(cr)
        # The shape only gives the coverage: paint the colour through it.
        cr = cairo.cairo_create(out)
        cairo.cairo_set_source_rgba(cr, color.red, color.green, color.blue,
                                    color.alpha)
        cairo.cairo_mask_surface(cr, shape, 0, 0)
        cairo.cairo_destroy(cr)
        cairo.cairo_surface_flush(out)
        if cairo.cairo_surface_write_to_png(out, os.fsencode(path)) != \
                CAIRO_STATUS_SUCCESS:
            raise OSError(f"cannot write {path}")
    finally:
        cairo.cairo_surface_destroy(shape)
        cairo.cairo_surface_destroy(out)


def paint_png(cairo, cr, filename, size):
    image = cairo.cairo_image_surface_create_from_png(os.fsencode(filename))
    try:
        if cairo.cairo_surface_status(image) != CAIRO_STATUS_SUCCESS:
            return False
        width = cairo.cairo_image_surface_get_width(image)
        height = cairo.cairo_image_surface_get_height(image)
        if width <= 0 or height <= 0:
            return False
        cairo.cairo_scale(cr, size / width, size / height)
        cairo.cairo_set_source_surface(cr, image, 0, 0)
        cairo.cairo_paint(cr)
        return True
    finally:
        cairo.cairo_surface_destroy(image)
