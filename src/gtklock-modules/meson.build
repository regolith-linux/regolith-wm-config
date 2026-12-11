# Regolith's modules for the distribution's gtklock 4, loaded by
# regolith-sway-gtklock: the PAM conversation of the unlock form, and the
# keyboard layout indicator.

project(
  'regolith-gtklock-modules', 'c',
  license : 'MIT',
  default_options : ['c_std=gnu11', 'warning_level=2'],
)

glib = dependency('glib-2.0')
gtk = dependency('gtk+-3.0')
gmodule_export = dependency('gmodule-export-2.0')
pam = meson.get_compiler('c').find_library('pam')
gio_unix = dependency('gio-unix-2.0')
json_glib = dependency('json-glib-1.0')
wayland_client = dependency('wayland-client')
xkbcommon = dependency('xkbcommon')
xkbregistry = dependency('xkbregistry')

add_project_arguments('-Wno-unused-parameter', language : 'c')

# Next to regolith-sway-gtklock's other files; the wrapper loads them by path.
module_dir = get_option('prefix') / 'lib' / 'regolith' / 'gtklock'

# The PAM side, which runs in a child process of gtklock: C library and PAM
# only
conversation = static_library(
  'pam-conversation',
  'pam-conversation.c',
  dependencies : pam,
  pic : true,
)

shared_module(
  'pam-conversation-module',
  'pam-conversation-module.c',
  name_prefix : '',
  link_with : conversation,
  dependencies : [gtk, gmodule_export, pam],
  install : true,
  install_dir : module_dir,
)

# The layouts' short names, from the xkeyboard-config rules
labels = static_library(
  'layout-labels',
  'layout-labels.c',
  dependencies : [glib, xkbregistry],
  pic : true,
)

shared_module(
  'keyboard-layout-module',
  'keyboard-layout-module.c',
  name_prefix : '',
  link_with : labels,
  dependencies : [gtk, gio_unix, gmodule_export, json_glib, wayland_client, xkbcommon],
  install : true,
  install_dir : module_dir,
)

# gtklock's own module directory, LIBDIR/gtklock, where it looks up a module
# named without a path: LIBDIR as gtklock's meson.build defines it
if import('fs').is_absolute(get_option('libdir'))
  libdir = get_option('libdir')
else
  libdir = get_option('prefix') / get_option('libdir')
endif

# What gtklock reads from its config file (its modules= and style=), and its
# module directory, for regolith-sway-gtklock, read with GLib's key file
# parser as gtklock does
executable(
  'gtklock-config-value',
  'gtklock-config-value.c',
  c_args : ['-DGTKLOCK_MODULE_DIR="@0@"'.format(libdir / 'gtklock')],
  dependencies : glib,
  install : true,
  install_dir : module_dir,
)

test(
  'pam-conversation',
  executable('test-pam-conversation', 'test-pam-conversation.c', link_with : conversation,
             dependencies : pam),
)

# Reads the installed xkeyboard-config rules (xkb-data)
test(
  'layout-labels',
  executable('test-layout-labels', 'test-layout-labels.c', link_with : labels,
             dependencies : [glib, xkbregistry]),
)
