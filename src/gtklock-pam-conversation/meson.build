# The PAM conversation of the sway lock screen: a module for the
# distribution's gtklock 4, loaded by regolith-sway-gtklock.

project(
  'regolith-gtklock-pam-conversation', 'c',
  license : 'MIT',
  default_options : ['c_std=gnu11', 'warning_level=2'],
)

gtk = dependency('gtk+-3.0')
gmodule_export = dependency('gmodule-export-2.0')
pam = meson.get_compiler('c').find_library('pam')

add_project_arguments('-Wno-unused-parameter', language : 'c')

# The PAM side, which runs in a child process of gtklock: C library and PAM
# only
conversation = static_library(
  'pam-conversation',
  'pam-conversation.c',
  dependencies : pam,
  pic : true,
)

# Next to regolith-sway-gtklock's other files; the wrapper loads it by path.
shared_module(
  'pam-conversation-module',
  'pam-conversation-module.c',
  name_prefix : '',
  link_with : conversation,
  dependencies : [gtk, gmodule_export, pam],
  install : true,
  install_dir : get_option('prefix') / 'lib' / 'regolith' / 'gtklock',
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
  dependencies : [dependency('glib-2.0')],
  install : true,
  install_dir : get_option('prefix') / 'lib' / 'regolith' / 'gtklock',
)

test(
  'pam-conversation',
  executable('test-pam-conversation', 'test-pam-conversation.c', link_with : conversation,
             dependencies : pam),
)
