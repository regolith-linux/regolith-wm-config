// The indicator's labels for a few layout sets, from the installed
// xkeyboard-config rules (xkb-data).
//
// Layouts are named as in sway's configuration, us or cz(rus), and the
// test looks up the description sway reports for each in the same rules,
// since descriptions change between xkeyboard-config releases ("Russian
// (Czech, phonetic)" became "Russian (Czechia, phonetic)"). A name starting
// with ! is taken as it is, for names the rules don't know.

#include <locale.h>
#include <string.h>

#include <xkbcommon/xkbregistry.h>

#include "layout-labels.h"

static GHashTable *short_names;
static struct rxkb_context *rules;

// description: what sway reports for the layout, e.g. "us(dvorak)"
static gchar *description(const char *layout) {
	if(layout[0] == '!') return g_strdup(layout + 1);
	g_autofree gchar *name = g_strdup(layout);
	const char *variant = NULL;
	char *open = strchr(name, '(');
	if(open) {
		*open = '\0';
		variant = open + 1;
		open[strlen(variant)] = '\0';  // the closing parenthesis
	}
	for(struct rxkb_layout *entry = rxkb_layout_first(rules); entry; entry = rxkb_layout_next(entry)) {
		if(g_strcmp0(rxkb_layout_get_name(entry), name) == 0
				&& g_strcmp0(rxkb_layout_get_variant(entry), variant) == 0)
			return g_strdup(rxkb_layout_get_description(entry));
	}
	g_error("no layout %s in the xkeyboard-config rules", layout);
}

static void check(const char *const *layouts, const char *const *expected) {
	GPtrArray *array = g_ptr_array_new();
	for(const char *const *layout = layouts; *layout; layout++)
		g_ptr_array_add(array, description(*layout));
	g_ptr_array_add(array, NULL);
	g_auto(GStrv) descriptions = (gchar **)g_ptr_array_free(array, FALSE);
	g_auto(GStrv) labels = layout_labels(short_names, (const gchar *const *)descriptions);
	g_assert_cmpstrv(labels, expected);
}

static void test_distinct(void) {
	check((const char *[]){ "us", "de", NULL }, (const char *[]){ "en", "de", NULL });
	// cz short-describes as cs
	check((const char *[]){ "cz", "de", NULL }, (const char *[]){ "cs", "de", NULL });
}

static void test_duplicates(void) {
	check((const char *[]){ "gb", "us", NULL }, (const char *[]){ "en₁", "en₂", NULL });
	check((const char *[]){ "gb", "de", "us", "de", NULL }, (const char *[]){ "en₁", "de₁", "en₂", "de₂", NULL });
}

static void test_variants(void) {
	// us(dvorak) has no short description of its own: en, as us
	check((const char *[]){ "us", "us(dvorak)", "ru", NULL }, (const char *[]){ "en₁", "en₂", "ru", NULL });
	// cz(rus) has its own: ru
	check((const char *[]){ "cz(rus)", "de", "ru", NULL }, (const char *[]){ "ru₁", "de", "ru₂", NULL });
}

static void test_unknown(void) {
	check((const char *[]){ "!No Such Layout", "de", NULL }, (const char *[]){ "No Such Layout", "de", NULL });
	// Full names kept as labels aren't numbered, even when repeated
	check((const char *[]){ "!No Such Layout", "!No Such Layout", NULL },
		(const char *[]){ "No Such Layout", "No Such Layout", NULL });
	// nor counted with a short name they spell: the identifier de is no
	// description
	check((const char *[]){ "!de", "de", NULL }, (const char *[]){ "de", "de", NULL });
	check((const char *[]){ "!de", "de", "de", NULL }, (const char *[]){ "de", "de₁", "de₂", NULL });
	check((const char *[]){ NULL }, (const char *[]){ NULL });
}

int main(int argc, char *argv[]) {
	setlocale(LC_ALL, "C.UTF-8");
	g_test_init(&argc, &argv, NULL);
	rules = rxkb_context_new(RXKB_CONTEXT_NO_FLAGS);
	if(rules == NULL || !rxkb_context_parse(rules, "evdev")) g_error("can't read the xkeyboard-config rules");
	short_names = layout_short_names_load(NULL);
	g_test_add_func("/labels/distinct", test_distinct);
	g_test_add_func("/labels/duplicates", test_duplicates);
	g_test_add_func("/labels/variants", test_variants);
	g_test_add_func("/labels/unknown", test_unknown);
	return g_test_run();
}
