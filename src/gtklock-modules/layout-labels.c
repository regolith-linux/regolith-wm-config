// Short names for keyboard layouts, as the X11 unlock dialog shows them.

#include <xkbcommon/xkbregistry.h>

#include "layout-labels.h"

GHashTable *layout_short_names_load(const char *ruleset) {
	GHashTable *names = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
	struct rxkb_context *rules = rxkb_context_new(RXKB_CONTEXT_NO_FLAGS);
	if(rules == NULL) return names;
	if(!rxkb_context_parse(rules, ruleset ? ruleset : "evdev")) {
		g_warning("keyboard-layout: can't read the xkeyboard-config rules");
		rxkb_context_unref(rules);
		return names;
	}

	// Base layouts' short descriptions, for variants without their own
	GHashTable *base = g_hash_table_new(g_str_hash, g_str_equal);
	for(struct rxkb_layout *layout = rxkb_layout_first(rules); layout; layout = rxkb_layout_next(layout)) {
		const char *brief = rxkb_layout_get_brief(layout);
		if(rxkb_layout_get_variant(layout) == NULL && brief && *brief)
			g_hash_table_insert(base, (gpointer)rxkb_layout_get_name(layout), (gpointer)brief);
	}

	for(struct rxkb_layout *layout = rxkb_layout_first(rules); layout; layout = rxkb_layout_next(layout)) {
		const char *description = rxkb_layout_get_description(layout);
		if(description == NULL || g_hash_table_contains(names, description)) continue;
		const char *brief = rxkb_layout_get_brief(layout);
		if(brief == NULL || *brief == '\0') brief = g_hash_table_lookup(base, rxkb_layout_get_name(layout));
		if(brief == NULL) continue;
		g_hash_table_insert(names, g_strdup(description), g_strdup(brief));
	}

	g_hash_table_unref(base);
	rxkb_context_unref(rules);
	return names;
}

// subscript: number in subscript digits
static void append_subscript(GString *text, guint number) {
	g_autofree char *digits = g_strdup_printf("%u", number);
	for(const char *digit = digits; *digit; digit++)
		g_string_append_unichar(text, 0x2080 + (*digit - '0'));
}

gchar **layout_labels(GHashTable *short_names, const gchar *const *descriptions) {
	guint count = descriptions ? g_strv_length((gchar **)descriptions) : 0;
	// Each layout's short name, or NULL for one the rules don't know
	const gchar **shorts = g_new0(const gchar *, count + 1);
	for(guint i = 0; i < count; i++)
		shorts[i] = short_names ? g_hash_table_lookup(short_names, descriptions[i]) : NULL;

	gchar **labels = g_new0(gchar *, count + 1);
	for(guint i = 0; i < count; i++) {
		// A full name kept as the label is never numbered, and isn't counted
		// with the short names, even one it spells the same
		if(shorts[i] == NULL) {
			labels[i] = g_strdup(descriptions[i]);
			continue;
		}
		guint same = 0, position = 0;
		for(guint j = 0; j < count; j++) {
			if(g_strcmp0(shorts[i], shorts[j]) != 0) continue;
			same++;
			if(j <= i) position = same;
		}
		GString *label = g_string_new(shorts[i]);
		if(same > 1) append_subscript(label, position);
		labels[i] = g_string_free(label, FALSE);
	}

	g_free(shorts);
	return labels;
}
