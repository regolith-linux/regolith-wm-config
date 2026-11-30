// gtklock-config-value: print a setting from gtklock's config file exactly
// as gtklock 4 reads it, for regolith-sway-gtklock.
//
// usage: gtklock-config-value [--list] <key> [<file>]
//        gtklock-config-value --module-dir
//        gtklock-config-value --module-major-version
//
// The setting is <key> in the [main] group of <file> or, without <file>, of
// the config.ini gtklock reads by default: the first gtklock/config.ini in
// the user's and then the system's XDG config directories. Like gtklock
// (its src/config.c and src/xdg.c), this reads the file with GLib's key
// file parser, so the same rules apply: a file GLib can't load gives no
// settings at all, the last of repeated keys wins, values are unescaped
// (\s, \n, \t, \r, \\, and \; for a ';' inside a list item), and a value
// with an invalid escape is no value.
//
// The value is printed followed by a NUL byte. With --list it is read as a
// list, as gtklock reads modules=, and each item is printed followed by a
// NUL byte.
//
// With --module-dir it prints, followed by a NUL byte, the directory where
// gtklock looks up a module named without a path (its LIBDIR/gtklock, for
// the libdir this is built for). With --module-major-version it prints,
// followed by a NUL byte, the major version of gtklock the PAM conversation
// module is built for (see gtklock-module-version.h).
//
// Exit status: 0 when gtklock gets a value for the key, 1 when it gets
// none, 2 on a usage error.

#include <glib.h>
#include <stdio.h>
#include <string.h>

#include "gtklock-module-version.h"

#define STR(x) #x
#define XSTR(x) STR(x)

// The config file gtklock reads when it is given none, as its
// xdg_get_config_path("config.ini") finds it, or NULL
static gchar *default_config(void) {
	gchar *path = g_build_path("/", g_get_user_config_dir(), "gtklock", "config.ini", NULL);
	if(g_file_test(path, G_FILE_TEST_IS_REGULAR)) return path;
	g_free(path);
	const gchar *const *dirs = g_get_system_config_dirs();
	for(int i = 0; dirs[i] != NULL; ++i) {
		path = g_build_path("/", dirs[i], "gtklock", "config.ini", NULL);
		if(g_file_test(path, G_FILE_TEST_IS_REGULAR)) return path;
		g_free(path);
	}
	return NULL;
}

static gboolean print_item(const gchar *item) {
	return fwrite(item, 1, strlen(item) + 1, stdout) == strlen(item) + 1;
}

int main(int argc, char **argv) {
	if(argc == 2 && strcmp(argv[1], "--module-dir") == 0)
		return print_item(GTKLOCK_MODULE_DIR) && fflush(stdout) == 0 ? 0 : 1;
	if(argc == 2 && strcmp(argv[1], "--module-major-version") == 0)
		return print_item(XSTR(GTKLOCK_MODULE_MAJOR_VERSION)) && fflush(stdout) == 0 ? 0 : 1;

	gboolean list = FALSE;
	int arg = 1;
	if(arg < argc && strcmp(argv[arg], "--list") == 0) {
		list = TRUE;
		++arg;
	}
	if(argc - arg < 1 || argc - arg > 2) {
		fprintf(stderr, "usage: gtklock-config-value [--list] <key> [<file>]\n"
			"       gtklock-config-value --module-dir\n"
			"       gtklock-config-value --module-major-version\n");
		return 2;
	}
	const gchar *key = argv[arg];
	gchar *path = argc - arg == 2 ? g_strdup(argv[arg + 1]) : default_config();
	if(path == NULL) return 1;

	int status = 1;
	GKeyFile *keyfile = g_key_file_new();
	if(g_key_file_load_from_file(keyfile, path, G_KEY_FILE_NONE, NULL) &&
	   g_key_file_has_key(keyfile, "main", key, NULL)) {
		gboolean printed = TRUE;
		if(list) {
			gchar **items = g_key_file_get_string_list(keyfile, "main", key, NULL, NULL);
			if(items != NULL) {
				for(int i = 0; items[i] != NULL && printed; ++i) printed = print_item(items[i]);
				status = printed ? 0 : 1;
				g_strfreev(items);
			}
		} else {
			gchar *value = g_key_file_get_string(keyfile, "main", key, NULL);
			if(value != NULL) {
				printed = print_item(value);
				status = printed ? 0 : 1;
				g_free(value);
			}
		}
	}
	g_key_file_unref(keyfile);
	g_free(path);
	if(fflush(stdout) != 0) status = 1;
	return status;
}
