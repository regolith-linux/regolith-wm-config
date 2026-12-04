// Short names for keyboard layouts, as the X11 unlock dialog shows them.

#pragma once

#include <glib.h>

// layout_short_names_load: a table from a layout's description, as sway
// names it (xkb_layout_names), to its short name in the xkeyboard-config
// rules (rules/<ruleset>.xml): the variant's short description, or the base
// layout's when the variant has none. NULL for the default (evdev).
GHashTable *layout_short_names_load(const char *ruleset);

// layout_labels: the label of each layout in descriptions (NULL-terminated,
// in configured order), for a NULL-terminated result to free with
// g_strfreev. Layouts sharing a short name are told apart with subscript
// digits in configured order (en₁, en₂); a short name used once stays bare.
// A description the rules don't know is its own label, as it is: it is
// never numbered, and doesn't count as a use of a short name it spells.
gchar **layout_labels(GHashTable *short_names, const gchar *const *descriptions);
