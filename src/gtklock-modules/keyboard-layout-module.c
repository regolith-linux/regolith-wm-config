// The keyboard layout indicator of Regolith's sway lock screen: a module for
// the distribution's gtklock 4, loaded by regolith-sway-gtklock.
//
// Adds a button to the unlock form, next to the password field, showing the
// active keyboard layout's short name (en, de, …), with its full name as the
// tooltip, as the X11 unlock dialog does. A click advances every keyboard to
// its next layout, as the layout key does (input * xkb_switch_layout next).
// With a single layout there is no button. The button is named
// keyboard-layout-button, for stylesheets.
//
// Keyboards need not share a layout list. The button describes the keyboard
// in use: the one whose key most recently reached the lock screen; before
// any key, the first keyboard with two or more layouts that sway announced.
// When the keyboard in use goes away, the most recently used remaining
// keyboard with two or more layouts takes over, else the first announced of
// them. Keyboards set up alike are still separate keyboards, each with its
// own active layout and usage history; when one of them leaves while not in
// use, the most recently used of those that remain, whatever its active
// layout, takes over the pair's most recent use (and when nothing tells which
// one left, those that remain keep the most recent use).
//
// The keyboards, their layouts and active layouts come from sway's IPC
// (SWAYSOCK): get_inputs, asked on the connection that holds the input
// event subscription, so that replies and events arrive in the order sway
// produced them, again whenever sway reports an input change and whenever
// the Wayland seat hands over a keymap that no keyboard known so far has
// (sway's IPC events don't report a keyboard uploading a keymap of its own)
// or an active layout that no keyboard known with that keymap's layouts has
// (nor, after such an upload, a switch back to the layout it had before).
// A keymap starts on its first layout until modifiers say otherwise, so an
// upload of the very same keymap on a later layout is noticed too.
// Every IPC exchange is asynchronous: whatever happens to the IPC socket, the
// session locks, without the indicator if need be.
//
// Sway's IPC doesn't say which keyboard a key came from. The Wayland seat
// does: sway sends a client the keymap and modifiers of the keyboard a key
// comes from before the key itself. The module has a wl_keyboard of its own
// on gtklock's Wayland connection, and on a key press it picks the keyboard
// whose layout names (from that keymap) and active layout (from those
// modifiers) match. A key press asks sway nothing, unless no keyboard known
// so far matches it (a keyboard changed its keymap unannounced). Each
// keyboard's keymap is a file of its own, so the keymap also tells keyboards
// set up alike apart once one of their keys has come: the model remembers
// which keymap came with each keyboard's keys.

#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

#include <gdk/gdkwayland.h>
#include <gio/gio.h>
#include <gio/gunixsocketaddress.h>
#include <gtk/gtk.h>
#include <json-glib/json-glib.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "gtklock-module.h"
#include "layout-labels.h"

const gchar module_name[] = "keyboard-layout";
const guint module_major_version = GTKLOCK_MODULE_MAJOR_VERSION;
const guint module_minor_version = GTKLOCK_MODULE_MINOR_VERSION;

// sway IPC (the i3 IPC protocol)
#define IPC_MAGIC "i3-ipc"
#define IPC_MAGIC_SIZE 6
#define IPC_HEADER_SIZE 14
#define IPC_RUN_COMMAND 0
#define IPC_SUBSCRIBE 2
#define IPC_GET_INPUTS 100
#define IPC_EVENT_BIT 0x80000000u
#define IPC_MAX_PAYLOAD (16u << 20)
// Seconds a request may take before it is given up
#define IPC_TIMEOUT 3
// Seconds before subscribing again after the subscription failed
#define IPC_RESUBSCRIBE_DELAY 2

#define SWITCH_COMMAND "input * xkb_switch_layout next"

static int self_id = -1;
static GPtrArray *buttons;
static GHashTable *short_names;

// What the buttons show
static gboolean layouts_shown;
static gchar *layout_label;
static gchar *layout_name;

static void request_inputs(void);

// ---------------------------------------------------------------------------
// IPC

typedef void (*IpcReply)(guint32 type, const gchar *payload, gsize length, gpointer data);

struct IpcMessage {
	guint8 header[IPC_HEADER_SIZE];
	guint32 type;
	guint32 length;
	gchar *payload;
};

static GSocketConnection *ipc_connect_finish(GObject *source, GAsyncResult *result) {
	GError *error = NULL;
	GSocketConnection *connection = g_socket_client_connect_finish(G_SOCKET_CLIENT(source), result, &error);
	if(connection == NULL) {
		g_debug("keyboard-layout: no sway IPC: %s", error->message);
		g_error_free(error);
	}
	return connection;
}

// ipc_connect: connect to sway's IPC socket; FALSE when there is none
static gboolean ipc_connect(GAsyncReadyCallback callback, gpointer data) {
	const char *path = g_getenv("SWAYSOCK");
	if(path == NULL || *path == '\0') return FALSE;
	GSocketClient *client = g_socket_client_new();
	g_socket_client_set_timeout(client, IPC_TIMEOUT);
	g_socket_client_set_enable_proxy(client, FALSE);
	GSocketAddress *address = g_unix_socket_address_new(path);
	g_socket_client_connect_async(client, G_SOCKET_CONNECTABLE(address), NULL, callback, data);
	g_object_unref(address);
	g_object_unref(client);
	return TRUE;
}

static GBytes *ipc_encode(guint32 type, const char *payload) {
	guint32 length = strlen(payload);
	GByteArray *message = g_byte_array_sized_new(IPC_HEADER_SIZE + length);
	g_byte_array_append(message, (const guint8 *)IPC_MAGIC, IPC_MAGIC_SIZE);
	g_byte_array_append(message, (const guint8 *)&length, sizeof(length));
	g_byte_array_append(message, (const guint8 *)&type, sizeof(type));
	g_byte_array_append(message, (const guint8 *)payload, length);
	return g_byte_array_free_to_bytes(message);
}

// The parts of reading one message: the header, then the payload. A message
// that doesn't start with the magic, or claims an absurd size, ends the
// exchange as a failure.
static gboolean ipc_header_parse(struct IpcMessage *message) {
	if(memcmp(message->header, IPC_MAGIC, IPC_MAGIC_SIZE) != 0) return FALSE;
	memcpy(&message->length, message->header + IPC_MAGIC_SIZE, sizeof(message->length));
	memcpy(&message->type, message->header + IPC_MAGIC_SIZE + sizeof(message->length), sizeof(message->type));
	if(message->length > IPC_MAX_PAYLOAD) return FALSE;
	g_free(message->payload);
	message->payload = g_malloc(message->length + 1);
	message->payload[message->length] = '\0';
	return TRUE;
}

static gboolean ipc_read_finish(GObject *source, GAsyncResult *result, gsize expected) {
	gsize got = 0;
	GError *error = NULL;
	if(!g_input_stream_read_all_finish(G_INPUT_STREAM(source), result, &got, &error)) {
		g_debug("keyboard-layout: sway IPC read failed: %s", error->message);
		g_error_free(error);
		return FALSE;
	}
	return got == expected;
}

// One request on a connection of its own: connect, send, read the reply

struct IpcRequest {
	GBytes *message;
	GSocketConnection *connection;
	struct IpcMessage reply;
	IpcReply callback;
	gpointer data;
};

static void ipc_request_done(struct IpcRequest *request, gboolean ok) {
	if(request->callback)
		request->callback(request->reply.type, ok ? request->reply.payload : NULL,
			ok ? request->reply.length : 0, request->data);
	if(request->connection) {
		g_io_stream_close(G_IO_STREAM(request->connection), NULL, NULL);
		g_object_unref(request->connection);
	}
	g_bytes_unref(request->message);
	g_free(request->reply.payload);
	g_free(request);
}

static void ipc_request_payload(GObject *source, GAsyncResult *result, gpointer data) {
	struct IpcRequest *request = data;
	ipc_request_done(request, ipc_read_finish(source, result, request->reply.length));
}

static void ipc_request_header(GObject *source, GAsyncResult *result, gpointer data) {
	struct IpcRequest *request = data;
	if(!ipc_read_finish(source, result, IPC_HEADER_SIZE) || !ipc_header_parse(&request->reply)) {
		ipc_request_done(request, FALSE);
		return;
	}
	g_input_stream_read_all_async(G_INPUT_STREAM(source), request->reply.payload, request->reply.length,
		G_PRIORITY_DEFAULT, NULL, ipc_request_payload, request);
}

static void ipc_request_sent(GObject *source, GAsyncResult *result, gpointer data) {
	struct IpcRequest *request = data;
	if(!g_output_stream_write_all_finish(G_OUTPUT_STREAM(source), result, NULL, NULL)) {
		ipc_request_done(request, FALSE);
		return;
	}
	GInputStream *input = g_io_stream_get_input_stream(G_IO_STREAM(request->connection));
	g_input_stream_read_all_async(input, request->reply.header, IPC_HEADER_SIZE,
		G_PRIORITY_DEFAULT, NULL, ipc_request_header, request);
}

static void ipc_request_connected(GObject *source, GAsyncResult *result, gpointer data) {
	struct IpcRequest *request = data;
	request->connection = ipc_connect_finish(source, result);
	if(request->connection == NULL) {
		ipc_request_done(request, FALSE);
		return;
	}
	GOutputStream *output = g_io_stream_get_output_stream(G_IO_STREAM(request->connection));
	g_output_stream_write_all_async(output, g_bytes_get_data(request->message, NULL),
		g_bytes_get_size(request->message), G_PRIORITY_DEFAULT, NULL, ipc_request_sent, request);
}

// ipc_request: send a request to sway; the callback gets the reply, or a
// NULL payload when there is none. FALSE (and no callback) without IPC.
static gboolean ipc_request(guint32 type, const char *payload, IpcReply callback, gpointer data) {
	struct IpcRequest *request = g_new0(struct IpcRequest, 1);
	request->message = ipc_encode(type, payload);
	request->callback = callback;
	request->data = data;
	if(!ipc_connect(ipc_request_connected, request)) {
		g_bytes_unref(request->message);
		g_free(request);
		return FALSE;
	}
	return TRUE;
}

// ---------------------------------------------------------------------------
// The buttons
//
// The full name is the button's tooltip text, and so its accessible
// description. GTK can't show a tooltip window over gtklock's lock surfaces
// (it has no parent surface it can attach to), so the tooltip is shown in the
// lock window itself, as a popover, after the pointer rests on the button as
// long as for a tooltip.
//
// A layout name can be of any length (a keyboard uploading its own keymap
// names its layouts as it likes). A lock window can't be wider than its
// output (sway ends gtklock if it is), so the button shows at most
// BUTTON_MAX_CHARS characters of its label, cut short with an ellipsis, and
// the popover wraps the full name in lines of at most HOVER_MAX_CHARS. The
// button's accessible name is its label's whole text all the same.

#define HOVER_DELAY 500
#define BUTTON_MAX_CHARS 24
#define HOVER_MAX_CHARS 40

struct Hover {
	GtkWidget *popover;
	GtkWidget *label;
	guint source;
};

static void hover_update(struct Hover *hover) {
	if(hover->popover == NULL) return;
	if(!layouts_shown) gtk_popover_popdown(GTK_POPOVER(hover->popover));
	else if(g_strcmp0(gtk_label_get_text(GTK_LABEL(hover->label)), layout_name) != 0)
		gtk_label_set_text(GTK_LABEL(hover->label), layout_name);
}

static gboolean hover_show(gpointer data) {
	struct Hover *hover = data;
	hover->source = 0;
	if(hover->popover && layouts_shown) {
		hover_update(hover);
		gtk_popover_popup(GTK_POPOVER(hover->popover));
	}
	return G_SOURCE_REMOVE;
}

static gboolean hover_enter(GtkWidget *button, GdkEventCrossing *event, gpointer data) {
	struct Hover *hover = data;
	if(hover->source == 0) hover->source = g_timeout_add(HOVER_DELAY, hover_show, hover);
	return FALSE;
}

static gboolean hover_leave(GtkWidget *button, GdkEventCrossing *event, gpointer data) {
	struct Hover *hover = data;
	g_clear_handle_id(&hover->source, g_source_remove);
	if(hover->popover) gtk_popover_popdown(GTK_POPOVER(hover->popover));
	return FALSE;
}

// no_tooltip_window: keep GTK from trying its tooltip window (the default
// handler would show the tooltip text)
static gboolean no_tooltip_window(GtkWidget *button, gint x, gint y, gboolean keyboard, GtkTooltip *tooltip,
		gpointer data) {
	g_signal_stop_emission_by_name(button, "query-tooltip");
	return FALSE;
}

static void hover_free(gpointer data) {
	struct Hover *hover = data;
	g_clear_handle_id(&hover->source, g_source_remove);
	if(hover->popover) {
		g_object_remove_weak_pointer(G_OBJECT(hover->popover), (gpointer *)&hover->popover);
		gtk_widget_destroy(hover->popover);
	}
	g_free(hover);
}

static void hover_add(GtkWidget *button) {
	struct Hover *hover = g_new0(struct Hover, 1);
	hover->popover = gtk_popover_new(button);
	g_object_add_weak_pointer(G_OBJECT(hover->popover), (gpointer *)&hover->popover);
	gtk_popover_set_modal(GTK_POPOVER(hover->popover), FALSE);
	gtk_popover_set_position(GTK_POPOVER(hover->popover), GTK_POS_BOTTOM);
	gtk_widget_set_name(hover->popover, "keyboard-layout-tooltip");
	hover->label = gtk_label_new(NULL);
	gtk_label_set_line_wrap(GTK_LABEL(hover->label), TRUE);
	gtk_label_set_line_wrap_mode(GTK_LABEL(hover->label), PANGO_WRAP_WORD_CHAR);
	gtk_label_set_max_width_chars(GTK_LABEL(hover->label), HOVER_MAX_CHARS);
	gtk_widget_show(hover->label);
	gtk_container_add(GTK_CONTAINER(hover->popover), hover->label);
	g_object_set_data_full(G_OBJECT(button), "keyboard-layout-hover", hover, hover_free);

	gtk_widget_add_events(button, GDK_ENTER_NOTIFY_MASK | GDK_LEAVE_NOTIFY_MASK);
	g_signal_connect(button, "enter-notify-event", G_CALLBACK(hover_enter), hover);
	g_signal_connect(button, "leave-notify-event", G_CALLBACK(hover_leave), hover);
	g_signal_connect(button, "query-tooltip", G_CALLBACK(no_tooltip_window), NULL);
}

// The unlock form a button widens, and the side margins it has without the
// button. A lock window can't be wider than its output (sway ends gtklock if
// it is), and gtklock's default layout keeps the form 100 pixels from either
// side, so with the button the form would no longer fit outputs it fits
// without it: while the button shows, the form has no side margins (it is
// centred all the same); while it is hidden, the form is as gtklock lays it
// out.
struct Form {
	GtkWidget *box;
	gint margin_start, margin_end;
};

static void form_free(gpointer data) {
	struct Form *form = data;
	if(form->box) g_object_remove_weak_pointer(G_OBJECT(form->box), (gpointer *)&form->box);
	g_free(form);
}

static void form_add(GtkWidget *button, GtkWidget *box) {
	struct Form *form = g_new0(struct Form, 1);
	form->box = box;
	g_object_add_weak_pointer(G_OBJECT(box), (gpointer *)&form->box);
	form->margin_start = gtk_widget_get_margin_start(box);
	form->margin_end = gtk_widget_get_margin_end(box);
	g_object_set_data_full(G_OBJECT(button), "keyboard-layout-form", form, form_free);
}

static void form_update(struct Form *form, gboolean shown) {
	if(form == NULL || form->box == NULL) return;
	gtk_widget_set_margin_start(form->box, shown ? 0 : form->margin_start);
	gtk_widget_set_margin_end(form->box, shown ? 0 : form->margin_end);
}

static void button_update(GtkWidget *button) {
	if(layouts_shown) {
		GtkLabel *label = GTK_LABEL(gtk_bin_get_child(GTK_BIN(button)));
		if(g_strcmp0(gtk_label_get_text(label), layout_label) != 0) gtk_label_set_text(label, layout_label);
		g_autofree gchar *tooltip = gtk_widget_get_tooltip_text(button);
		if(g_strcmp0(tooltip, layout_name) != 0) gtk_widget_set_tooltip_text(button, layout_name);
	}
	form_update(g_object_get_data(G_OBJECT(button), "keyboard-layout-form"), layouts_shown);
	gtk_widget_set_visible(button, layouts_shown);
	hover_update(g_object_get_data(G_OBJECT(button), "keyboard-layout-hover"));
}

static void buttons_update(void) {
	for(guint idx = 0; buttons && idx < buttons->len; idx++)
		button_update(g_ptr_array_index(buttons, idx));
}

static void layouts_set(gboolean shown, const gchar *label, const gchar *name) {
	layouts_shown = shown;
	if(shown) {
		g_free(layout_label);
		layout_label = g_strdup(label);
		g_free(layout_name);
		layout_name = g_strdup(name);
	}
	buttons_update();
}

// ---------------------------------------------------------------------------
// The keyboards, as sway's IPC lists them
//
// get_inputs lists the most recently added input first, and sway adds a new
// input at the head of that list; the list order doesn't change otherwise.
// The model keeps one entry per keyboard in that order, so the last entries
// are the keyboards that announced themselves first. Keyboards can't be told
// apart by their IPC identifier (all virtual keyboards share one), so an
// entry follows its keyboard by position: an added event puts a new entry
// first, a removed event takes the keyboard's entry out, and a get_inputs
// reply, which comes after the events sway sent before it, then lines up
// with the model entry for entry.
//
// Keyboards set up alike (the same layouts, the same active layout) look the
// same in sway's list, so which of their entries a keyboard's key belongs to
// is a guess until sway reports them differently. What belongs to a keyboard
// rather than to its entry (the keymap its keys came with, its usage) then
// moves to the entry that fits.

struct Keyboard {
	gchar *identifier;
	gchar **names;     // layout names, "" for a layout without one
	gint64 active;     // active layout index, -1 when sway gives none
	guint64 used;      // when a key of it last reached the lock screen; 0: never
	guint64 keymap;    // the keymap its keys last came with; 0: none so far
	gboolean guessed;  // keymap was matched among keyboards set up alike
};

static GPtrArray *keyboards;
static gboolean keyboards_known;   // the model lines up with sway's list
static struct Keyboard *in_use;    // the keyboard in use, NULL when none
static guint64 use_clock;

// What the seat last showed with a keymap (one keyboard's, until it uploads
// another): its layout names, active layout and pressed modifiers
struct KeymapInfo {
	gchar **names;
	guint32 group;
	gboolean have_group;
	guint32 depressed;
};

static GHashTable *keymap_infos;   // keymap (inode) -> struct KeymapInfo

static void keymap_info_free(gpointer data) {
	struct KeymapInfo *info = data;
	g_strfreev(info->names);
	g_free(info);
}

static struct KeymapInfo *keymap_info(guint64 keymap) {
	return keymap_infos ? g_hash_table_lookup(keymap_infos, &keymap) : NULL;
}

static struct KeymapInfo *keymap_info_add(guint64 keymap) {
	if(keymap_infos == NULL)
		keymap_infos = g_hash_table_new_full(g_int64_hash, g_int64_equal, g_free, keymap_info_free);
	struct KeymapInfo *info = keymap_info(keymap);
	if(info) return info;
	if(g_hash_table_size(keymap_infos) > 256) g_hash_table_remove_all(keymap_infos);
	guint64 *key = g_new(guint64, 1);
	*key = keymap;
	info = g_new0(struct KeymapInfo, 1);
	g_hash_table_insert(keymap_infos, key, info);
	return info;
}

static void keyboard_free(gpointer data) {
	struct Keyboard *keyboard = data;
	g_free(keyboard->identifier);
	g_strfreev(keyboard->names);
	g_free(keyboard);
}

static gboolean is_keyboard(JsonObject *input) {
	return g_strcmp0(json_object_get_string_member_with_default(input, "type", ""), "keyboard") == 0;
}

static void keyboard_read(struct Keyboard *keyboard, JsonObject *input) {
	g_free(keyboard->identifier);
	keyboard->identifier = g_strdup(json_object_get_string_member_with_default(input, "identifier", ""));
	g_strfreev(keyboard->names);
	GPtrArray *names = g_ptr_array_new();
	JsonNode *list = json_object_get_member(input, "xkb_layout_names");
	if(list && JSON_NODE_HOLDS_ARRAY(list)) {
		JsonArray *array = json_node_get_array(list);
		for(guint idx = 0; idx < json_array_get_length(array); idx++) {
			JsonNode *name = json_array_get_element(array, idx);
			g_ptr_array_add(names, g_strdup(JSON_NODE_HOLDS_VALUE(name)
				&& json_node_get_value_type(name) == G_TYPE_STRING ? json_node_get_string(name) : ""));
		}
	}
	g_ptr_array_add(names, NULL);
	keyboard->names = (gchar **)g_ptr_array_free(names, FALSE);
	keyboard->active = json_object_get_int_member_with_default(input, "xkb_active_layout_index", -1);
}

static guint layout_count(const struct Keyboard *keyboard) {
	return g_strv_length(keyboard->names);
}

static gboolean names_equal(gchar **one, gchar **other) {
	return g_strv_equal((const gchar *const *)one, (const gchar *const *)other);
}

// keyboard_choose: the keyboard that takes over when there is none in use:
// the most recently used keyboard with two or more layouts, else the first
// such keyboard to announce itself
static struct Keyboard *keyboard_choose(void) {
	struct Keyboard *best = NULL;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(layout_count(keyboard) < 2) continue;
		if(best == NULL || keyboard->used > best->used || (keyboard->used == best->used && keyboard->used == 0))
			best = keyboard;
	}
	return best;
}

// The Wayland side, below: the keymap of the seat's keyboard as last sent (0
// when the seat has none), and asking the seat for it again
static guint64 seat_keymap(void);
static gboolean seat_probe(guint64 *keymap);
static void seat_keyboard_gone(guint64 keymap);

// keymap_fits: the keyboard could be the one the keymap belongs to, going by
// what the seat last showed with that keymap
static gboolean keymap_fits(const struct Keyboard *keyboard, guint64 keymap) {
	struct KeymapInfo *info = keymap_info(keymap);
	if(info == NULL || info->names == NULL) return TRUE;
	if(!names_equal(keyboard->names, info->names)) return FALSE;
	return !info->have_group || keyboard->active == (gint64)info->group;
}

// keyboards_swap: each of two entries holds the other's keyboard: swap what
// belongs to the keyboard rather than to sway's entry
static void keyboards_swap(struct Keyboard *one, struct Keyboard *other) {
	guint64 keymap = one->keymap;
	one->keymap = other->keymap;
	other->keymap = keymap;
	gboolean guessed = one->guessed;
	one->guessed = other->guessed;
	other->guessed = guessed;
	guint64 used = one->used;
	one->used = other->used;
	other->used = used;
	if(in_use == one) in_use = other;
	else if(in_use == other) in_use = one;
}

// keyboard_link: the keymap a key came with belongs to this keyboard; an
// entry taken for that keyboard so far holds the keyboard this one was taken
// for
static void keyboard_link(struct Keyboard *keyboard, guint64 keymap, gboolean guessed) {
	for(guint idx = 0; keymap != 0 && keyboard->keymap != keymap && idx < keyboards->len; idx++) {
		struct Keyboard *other = g_ptr_array_index(keyboards, idx);
		if(other != keyboard && other->keymap == keymap) keyboards_swap(other, keyboard);
	}
	keyboard->keymap = keymap;
	keyboard->guessed = guessed;
}

// links_resolve: once sway reports keyboards set up alike differently (their
// layouts, or the active layout the seat last showed with a keymap), a
// guessed keyboard moves to the one entry that fits it, with its usage
static void links_resolve(void) {
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(keyboard->keymap == 0 || !keyboard->guessed || keymap_fits(keyboard, keyboard->keymap)) continue;
		struct Keyboard *fit = NULL;
		guint fits = 0;
		for(guint other_idx = 0; other_idx < keyboards->len; other_idx++) {
			struct Keyboard *other = g_ptr_array_index(keyboards, other_idx);
			if(other == keyboard || !keymap_fits(other, keyboard->keymap)) continue;
			// An entry that fits the keymap of its own keyboard is taken
			if(other->keymap != 0 && (!other->guessed || keymap_fits(other, other->keymap))) continue;
			fit = other;
			fits++;
		}
		if(fits != 1) continue;
		keyboards_swap(keyboard, fit);
		guint alike = 0;
		for(guint other_idx = 0; other_idx < keyboards->len; other_idx++) {
			struct Keyboard *other = g_ptr_array_index(keyboards, other_idx);
			if(other != fit && keymap_fits(other, fit->keymap)) alike++;
		}
		fit->guessed = alike > 0;
	}
}

// keyboards_show: show what describes the keyboard in use
static void keyboards_show(void) {
	if(!keyboards_known) {
		layouts_set(FALSE, NULL, NULL);
		return;
	}
	links_resolve();
	if(in_use == NULL) in_use = keyboard_choose();
	guint count = in_use ? layout_count(in_use) : 0;
	if(count < 2 || in_use->active < 0 || in_use->active >= (gint64)count) {
		layouts_set(FALSE, NULL, NULL);
		return;
	}
	if(short_names == NULL) short_names = layout_short_names_load(NULL);
	g_auto(GStrv) labels = layout_labels(short_names, (const gchar *const *)in_use->names);
	layouts_set(TRUE, labels[in_use->active], in_use->names[in_use->active]);
}

static void keyboard_added(JsonObject *input) {
	struct Keyboard *keyboard = g_new0(struct Keyboard, 1);
	keyboard_read(keyboard, input);
	g_ptr_array_insert(keyboards, 0, keyboard);
}

// removed_choose: which of the entries sway's removed event fits equally well
// went away. When the seat's keyboard is among them, the seat tells: asked
// again, it has no keyboard once its keyboard is gone. Otherwise one not in
// use (a keyboard leaving while not in use changes nothing), and which one is
// a guess: the entries that could still be the one gone are flagged in
// maybe_gone.
static struct Keyboard *removed_choose(GPtrArray *found, gboolean *maybe_gone) {
	guint64 before = seat_keymap(), now = 0;
	gboolean seat_known = FALSE;
	for(guint idx = 0; before != 0 && idx < found->len && !seat_known; idx++)
		seat_known = ((struct Keyboard *)g_ptr_array_index(found, idx))->keymap == before;
	gboolean probed = seat_known && seat_probe(&now);
	struct Keyboard *best = NULL;
	gint best_score = 0;
	for(guint idx = 0; idx < found->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(found, idx);
		gint score = keyboard == in_use ? 1 : 2;
		if(probed && now == 0 && keyboard->keymap == before) score += 4;
		else if(probed && now != 0 && keyboard->keymap == now) score -= 4;
		if(best == NULL || score > best_score) {
			best = keyboard;
			best_score = score;
		}
	}
	for(guint idx = 0; idx < found->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(found, idx);
		maybe_gone[idx] = best_score < 6 && keyboard != in_use
			&& !(probed && now != 0 && keyboard->keymap == now);
	}
	return best;
}

// removed_merge: the keyboard gone is one of several that sway reports alike
// and the seat can't tell apart. Those that remain keep the most recent use
// among them: the entry taken out is the one used least recently, and it
// takes its keymap with it.
static void removed_merge(GPtrArray *found, const gboolean *maybe_gone, struct Keyboard *gone) {
	struct Keyboard *oldest = gone;
	for(guint idx = 0; idx < found->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(found, idx);
		if(maybe_gone[idx] && keyboard->used < oldest->used) oldest = keyboard;
	}
	if(oldest != gone) keyboards_swap(oldest, gone);
}

// removed_inherit: an idle keyboard gone leaves its last use to the twin it
// leaves behind (one set up with the same layouts in the same order, whatever
// its active layout): the most recently used of them, so that no third
// keyboard looks more recently used than the pair. Each keeps its own active
// layout and keymap.
static void removed_inherit(struct Keyboard *gone) {
	struct Keyboard *heir = NULL;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(keyboard == gone || !names_equal(keyboard->names, gone->names)) continue;
		if(heir == NULL || keyboard->used > heir->used) heir = keyboard;
	}
	if(heir != NULL && gone->used > heir->used) heir->used = gone->used;
}

static void keyboard_removed(JsonObject *input) {
	struct Keyboard removed = {0};
	keyboard_read(&removed, input);
	// The entries that match best
	g_autoptr(GPtrArray) found = g_ptr_array_new();
	gint found_score = 0;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(g_strcmp0(keyboard->identifier, removed.identifier) != 0) continue;
		gint score = 1;
		if(names_equal(keyboard->names, removed.names)) score += 2;
		if(score == 3 && keyboard->active == removed.active) score++;
		if(score > found_score) {
			g_ptr_array_set_size(found, 0);
			found_score = score;
		}
		if(score == found_score) g_ptr_array_add(found, keyboard);
	}
	g_free(removed.identifier);
	g_strfreev(removed.names);
	if(found->len == 0) {
		// Out of step: the next reply sets the model up again
		keyboards_known = FALSE;
		return;
	}
	struct Keyboard *gone = g_ptr_array_index(found, 0);
	if(found->len > 1) {
		g_autofree gboolean *maybe_gone = g_new0(gboolean, found->len);
		gone = removed_choose(found, maybe_gone);
		if(gone != in_use) removed_merge(found, maybe_gone, gone);
	}
	if(gone != in_use) removed_inherit(gone);
	if(gone->keymap != 0) seat_keyboard_gone(gone->keymap);
	if(gone == in_use) in_use = NULL;
	g_ptr_array_remove(keyboards, gone);
}

// keyboards_rebuild: set the model up from a list that doesn't line up with
// it; entries keep what they knew where they line up from the end
static void keyboards_rebuild(GPtrArray *list) {
	guint old_len = keyboards->len;
	for(guint idx = 0; idx < list->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(list, idx);
		guint from_end = list->len - idx;
		if(from_end > old_len) continue;
		struct Keyboard *old = g_ptr_array_index(keyboards, old_len - from_end);
		keyboard->used = old->used;
		keyboard->keymap = old->keymap;
		keyboard->guessed = old->guessed;
		if(old == in_use) in_use = keyboard;
	}
	gboolean kept = FALSE;
	for(guint idx = 0; idx < list->len; idx++) kept |= g_ptr_array_index(list, idx) == in_use;
	if(!kept) in_use = NULL;
	g_ptr_array_set_size(keyboards, 0);
	for(guint idx = 0; idx < list->len; idx++) g_ptr_array_add(keyboards, g_ptr_array_index(list, idx));
	g_ptr_array_set_free_func(list, NULL);
}

static void keyboards_update(JsonNode *root) {
	g_autoptr(GPtrArray) list = g_ptr_array_new_with_free_func(keyboard_free);
	JsonArray *inputs = json_node_get_array(root);
	for(guint idx = 0; idx < json_array_get_length(inputs); idx++) {
		JsonNode *node = json_array_get_element(inputs, idx);
		if(!JSON_NODE_HOLDS_OBJECT(node) || !is_keyboard(json_node_get_object(node))) continue;
		struct Keyboard *keyboard = g_new0(struct Keyboard, 1);
		keyboard_read(keyboard, json_node_get_object(node));
		g_ptr_array_add(list, keyboard);
	}
	if(!keyboards_known || list->len != keyboards->len) {
		keyboards_rebuild(list);
		keyboards_known = TRUE;
		return;
	}
	for(guint idx = 0; idx < list->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		struct Keyboard *fresh = g_ptr_array_index(list, idx);
		g_free(keyboard->identifier);
		keyboard->identifier = g_steal_pointer(&fresh->identifier);
		g_strfreev(keyboard->names);
		keyboard->names = g_steal_pointer(&fresh->names);
		keyboard->active = fresh->active;
	}
}

// ---------------------------------------------------------------------------
// Which keyboard a key comes from: the Wayland seat
//
// The module's own wl_keyboard, on a queue of its own on gtklock's Wayland
// connection (gtklock reads the connection; the module only dispatches its
// queue). Sway sends the keymap (when it differs) and the modifiers of the
// keyboard an event comes from before the event, so at a key press the
// last keymap and active layout (group) are the pressing keyboard's. Each
// keyboard's keymap is a file of its own; its inode tells keymaps apart.

static struct {
	struct wl_display *display;
	struct wl_event_queue *queue;
	struct wl_registry *registry;
	struct wl_seat *seat;
	guint32 seat_name;
	struct wl_keyboard *keyboard;
	struct xkb_context *xkb;
	gchar **names;          // the current keymap's layout names
	guint64 keymap;         // its inode
	guint32 group;          // the current active layout
	gboolean have_keymap;   // FALSE too once the seat's keyboard is gone
	gboolean probing;       // the seat is being asked for its keyboard
	gboolean press_held;    // a key came meanwhile
	guint fresh_source;     // a keymap came without modifiers so far
} seat;

// A key came: which keyboard it came from is picked at once when a keyboard
// known so far has its layouts and active layout, else once a get_inputs
// reply asked for after it arrives
static struct {
	gboolean pending;
	guint64 after;          // the first request whose reply may decide
	gchar **names;
	guint32 group;
	guint64 keymap;
} key_press;

static guint64 requests_sent;   // get_inputs requests sent on the event connection

// keyboard_better: of two keyboards a key could equally have come from, the
// one in use, else the more recently used, else the first announced (the
// later entry)
static gboolean keyboard_better(const struct Keyboard *keyboard, const struct Keyboard *than) {
	if(than == in_use) return FALSE;
	return keyboard == in_use || keyboard->used >= than->used;
}

// keymap_rank: how well a keyboard matches the keymap a key came with: the
// keyboard whose keys came with it before, else one whose keys haven't come
// yet, else one whose keys came with another keymap
static guint keymap_rank(const struct Keyboard *keyboard, guint64 keymap) {
	if(keymap != 0 && keyboard->keymap == keymap) return 3;
	return keyboard->keymap == 0 ? 2 : 1;
}

static void key_identify(void) {
	key_press.pending = FALSE;
	struct Keyboard *chosen = NULL;
	guint rank = 0, candidates = 0;
	for(int exact = 1; exact >= 0 && chosen == NULL; exact--) {
		candidates = 0;
		for(guint idx = 0; idx < keyboards->len; idx++) {
			struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
			if(!names_equal(keyboard->names, key_press.names)) continue;
			if(exact && keyboard->active != key_press.group) continue;
			candidates++;
			guint keyboard_rank = keymap_rank(keyboard, key_press.keymap);
			if(chosen == NULL || keyboard_rank > rank || (keyboard_rank == rank && keyboard_better(keyboard, chosen))) {
				chosen = keyboard;
				rank = keyboard_rank;
			}
		}
	}
	g_clear_pointer(&key_press.names, g_strfreev);
	if(chosen == NULL) return;
	// Picked among keyboards set up alike, it is a guess
	keyboard_link(chosen, key_press.keymap, candidates > 1 && (rank < 3 || chosen->guessed));
	in_use = chosen;
	in_use->used = ++use_clock;
}

// key_known: a keyboard known so far has the pressing keyboard's layouts and
// active layout
static gboolean key_known(void) {
	if(!keyboards_known) return FALSE;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(names_equal(keyboard->names, key_press.names) && keyboard->active == key_press.group) return TRUE;
	}
	return FALSE;
}

// A keymap that differs from the keyboard in use's comes when a key of
// another keyboard is on its way, when a layout switch passes the seat to
// another keyboard, or when a keyboard uploads a keymap of its own, which
// sway doesn't report on its IPC. A keymap no keyboard known so far has is
// an upload: sway is asked at once. A keymap of another known keyboard is
// asked about only when no key follows it soon.
#define KEYMAP_CHECK_DELAY 250

static guint keymap_check_source;

static gboolean keymap_check(gpointer data) {
	keymap_check_source = 0;
	request_inputs();
	return G_SOURCE_REMOVE;
}

static void keymap_arrived(void) {
	if(!keyboards_known || (in_use && names_equal(in_use->names, seat.names))) return;
	gboolean known = FALSE;
	for(guint idx = 0; idx < keyboards->len && !known; idx++)
		known = names_equal(((struct Keyboard *)g_ptr_array_index(keyboards, idx))->names, seat.names);
	if(!known) {
		g_clear_handle_id(&keymap_check_source, g_source_remove);
		request_inputs();
	} else if(keymap_check_source == 0) {
		keymap_check_source = g_timeout_add(KEYMAP_CHECK_DELAY, keymap_check, NULL);
	}
}

// group_changed: the seat shows an active layout that no keyboard known with
// the seat keyboard's layouts has. Sway's IPC can miss a layout switch: when
// a keyboard uploads a keymap, its active layout goes back to the first
// without sway noticing, so that a switch back to the layout it had before
// changes nothing sway reports. The seat's modifiers do show it: sway is
// asked again. A switch sway reports changes the model first, or the reply
// to this request does.
static void group_changed(void) {
	if(!keyboards_known || seat.probing) return;
	gboolean listed = FALSE;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(!names_equal(keyboard->names, seat.names)) continue;
		if(keyboard->active == (gint64)seat.group) return;
		listed = TRUE;
	}
	if(listed) request_inputs();
}

// key_pressed: a key (a modifier included) of the keyboard whose keymap and
// modifiers the seat last sent was pressed; that keyboard is now in use
static void key_pressed(void) {
	if(!seat.have_keymap) return;
	if(seat.probing) {
		// The model is being changed; the key counts once that is done
		seat.press_held = TRUE;
		return;
	}
	g_clear_handle_id(&keymap_check_source, g_source_remove);
	// Another key of the keyboard in use changes nothing; nor does another key
	// of a keyboard already waiting for its reply
	if(in_use && !key_press.pending && in_use->keymap != 0 && seat.keymap == in_use->keymap
			&& names_equal(in_use->names, seat.names))
		return;
	if(key_press.pending && seat.keymap == key_press.keymap && seat.group == key_press.group
			&& names_equal(key_press.names, seat.names))
		return;
	g_clear_pointer(&key_press.names, g_strfreev);
	key_press.names = g_strdupv(seat.names);
	key_press.group = seat.group;
	key_press.keymap = seat.keymap;
	if(key_known()) {
		key_identify();
		keyboards_show();
		return;
	}
	key_press.pending = TRUE;
	key_press.after = requests_sent + 1;
	request_inputs();
}

// A keymap comes with a fresh state: its first layout is active until the
// seat's modifiers say otherwise. Sway sends them right after the keymap when
// a key of another keyboard passes the seat to it; when a keyboard uploads a
// keymap (the same one included), its active layout goes back to the first
// and nothing follows, neither on the seat nor on sway's IPC. Once the
// events at hand are through without modifiers, a keyboard with that keymap's
// layouts went back to its first layout: unless every keyboard known with
// those layouts is on its first layout already, sway is asked which one.
static gboolean keymap_fresh(gpointer data) {
	seat.fresh_source = 0;
	if(!keyboards_known || seat.probing || !seat.have_keymap) return G_SOURCE_REMOVE;
	for(guint idx = 0; idx < keyboards->len; idx++) {
		struct Keyboard *keyboard = g_ptr_array_index(keyboards, idx);
		if(names_equal(keyboard->names, seat.names) && keyboard->active != 0) {
			request_inputs();
			break;
		}
	}
	return G_SOURCE_REMOVE;
}

static void keyboard_keymap(void *data, struct wl_keyboard *keyboard, uint32_t format, int32_t fd, uint32_t size) {
	struct stat info;
	guint64 keymap = fstat(fd, &info) == 0 ? (guint64)info.st_ino : 0;
	// Asking the seat for its keyboard sends its keymap to every wl_keyboard
	// again: nothing new
	gboolean again = seat.probing && seat.have_keymap && keymap == seat.keymap;
	g_clear_pointer(&seat.names, g_strfreev);
	seat.have_keymap = TRUE;
	seat.keymap = keymap;
	if(!again) seat.group = 0;
	GPtrArray *names = g_ptr_array_new();
	if(format == WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1 && size > 0 && seat.xkb) {
		char *text = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fd, 0);
		if(text != MAP_FAILED) {
			struct xkb_keymap *xkb_keymap = xkb_keymap_new_from_buffer(seat.xkb, text, strnlen(text, size),
				XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
			munmap(text, size);
			if(xkb_keymap) {
				for(xkb_layout_index_t idx = 0; idx < xkb_keymap_num_layouts(xkb_keymap); idx++) {
					const char *name = xkb_keymap_layout_get_name(xkb_keymap, idx);
					g_ptr_array_add(names, g_strdup(name ? name : ""));
				}
				xkb_keymap_unref(xkb_keymap);
			}
		}
	}
	g_ptr_array_add(names, NULL);
	seat.names = (gchar **)g_ptr_array_free(names, FALSE);
	close(fd);
	struct KeymapInfo *keymap_seen = keymap_info_add(keymap);
	g_strfreev(keymap_seen->names);
	keymap_seen->names = g_strdupv(seat.names);
	if(again) return;
	keymap_seen->group = 0;
	keymap_seen->have_group = TRUE;
	if(seat.fresh_source == 0) seat.fresh_source = g_idle_add(keymap_fresh, NULL);
	keymap_arrived();
}

static void keyboard_enter(void *data, struct wl_keyboard *keyboard, uint32_t serial, struct wl_surface *surface,
		struct wl_array *keys) {
}

static void keyboard_leave(void *data, struct wl_keyboard *keyboard, uint32_t serial, struct wl_surface *surface) {
}

static void keyboard_key(void *data, struct wl_keyboard *keyboard, uint32_t serial, uint32_t time, uint32_t key,
		uint32_t state) {
	if(state == WL_KEYBOARD_KEY_STATE_PRESSED) key_pressed();
}

// A modifier that moves on a keyboard is a key press of that keyboard too,
// even when sway keeps the rest of the combination to itself: one newly held
// (even when another keyboard holds the same modifier already) or one held
// since earlier that comes back up. The modifiers are the keyboard's own,
// compared with what that keyboard (its keymap) held before; when they are
// the same (a layout switched, a state sent again), only the active layout
// may have changed
static void keyboard_modifiers(void *data, struct wl_keyboard *keyboard, uint32_t serial, uint32_t depressed,
		uint32_t latched, uint32_t locked, uint32_t group) {
	seat.group = group;
	g_clear_handle_id(&seat.fresh_source, g_source_remove);
	if(!seat.have_keymap) return;
	struct KeymapInfo *info = keymap_info_add(seat.keymap);
	gboolean moved = depressed != info->depressed;
	info->depressed = depressed;
	info->group = group;
	info->have_group = TRUE;
	if(moved) key_pressed();
	else group_changed();
}

static void keyboard_repeat_info(void *data, struct wl_keyboard *keyboard, int32_t rate, int32_t delay) {
}

static const struct wl_keyboard_listener keyboard_listener = {
	.keymap = keyboard_keymap,
	.enter = keyboard_enter,
	.leave = keyboard_leave,
	.key = keyboard_key,
	.modifiers = keyboard_modifiers,
	.repeat_info = keyboard_repeat_info,
};

static void seat_keyboard_drop(void) {
	if(seat.keyboard == NULL) return;
	if(wl_keyboard_get_version(seat.keyboard) >= WL_KEYBOARD_RELEASE_SINCE_VERSION) wl_keyboard_release(seat.keyboard);
	else wl_keyboard_destroy(seat.keyboard);
	seat.keyboard = NULL;
	seat.have_keymap = FALSE;
	g_clear_pointer(&seat.names, g_strfreev);
	g_clear_handle_id(&seat.fresh_source, g_source_remove);
}

// Asking the seat for its keyboard: a new wl_keyboard gets the keymap of the
// seat's keyboard at once, and none when the seat has no keyboard, which is
// the case once the keyboard it had is gone (sway takes a keyboard leaving
// off the seat before it reports it on its IPC)

struct Probe {
	gboolean have_keymap;
	guint64 keymap;
};

static void probe_keymap(void *data, struct wl_keyboard *keyboard, uint32_t format, int32_t fd, uint32_t size) {
	struct Probe *probe = data;
	struct stat info;
	probe->have_keymap = TRUE;
	probe->keymap = fstat(fd, &info) == 0 ? (guint64)info.st_ino : 0;
	close(fd);
}

static void probe_modifiers(void *data, struct wl_keyboard *keyboard, uint32_t serial, uint32_t depressed,
		uint32_t latched, uint32_t locked, uint32_t group) {
}

static void probe_key(void *data, struct wl_keyboard *keyboard, uint32_t serial, uint32_t time, uint32_t key,
		uint32_t state) {
}

static const struct wl_keyboard_listener probe_listener = {
	.keymap = probe_keymap,
	.enter = keyboard_enter,
	.leave = keyboard_leave,
	.key = probe_key,
	.modifiers = probe_modifiers,
	.repeat_info = keyboard_repeat_info,
};

static guint64 seat_keymap(void) {
	return seat.have_keymap ? seat.keymap : 0;
}

// seat_probe: the keymap of the seat's keyboard now, 0 when it has none;
// FALSE when the seat can't be asked
static gboolean seat_probe(guint64 *keymap) {
	if(seat.seat == NULL || seat.keyboard == NULL || seat.probing) return FALSE;
	struct Probe probe = {0};
	guint64 before = seat_keymap();
	struct wl_keyboard *keyboard = wl_seat_get_keyboard(seat.seat);
	wl_keyboard_add_listener(keyboard, &probe_listener, &probe);
	seat.probing = TRUE;
	int result = wl_display_roundtrip_queue(seat.display, seat.queue);
	seat.probing = FALSE;
	if(wl_keyboard_get_version(keyboard) >= WL_KEYBOARD_RELEASE_SINCE_VERSION) wl_keyboard_release(keyboard);
	else wl_keyboard_destroy(keyboard);
	if(result < 0) return FALSE;
	*keymap = probe.have_keymap ? probe.keymap : 0;
	// No keyboard on the seat: the next keyboard to send anything sends its
	// keymap first
	if(!probe.have_keymap && seat_keymap() == before) seat_keyboard_gone(before);
	return TRUE;
}

// seat_keyboard_gone: the keyboard with this keymap went away; if it was the
// seat's, the seat has none now
static void seat_keyboard_gone(guint64 keymap) {
	if(seat.have_keymap && seat.keymap == keymap) {
		seat.have_keymap = FALSE;
		g_clear_pointer(&seat.names, g_strfreev);
	}
}

// seat_press_release: a key that came while the seat was asked counts now
static void seat_press_release(void) {
	if(!seat.press_held) return;
	seat.press_held = FALSE;
	key_pressed();
}

static void seat_capabilities(void *data, struct wl_seat *wl_seat, uint32_t capabilities) {
	if((capabilities & WL_SEAT_CAPABILITY_KEYBOARD) && seat.keyboard == NULL) {
		seat.keyboard = wl_seat_get_keyboard(wl_seat);
		wl_keyboard_add_listener(seat.keyboard, &keyboard_listener, NULL);
	} else if(!(capabilities & WL_SEAT_CAPABILITY_KEYBOARD)) {
		seat_keyboard_drop();
	}
}

static void seat_name(void *data, struct wl_seat *wl_seat, const char *name) {
}

static const struct wl_seat_listener seat_listener = {
	.capabilities = seat_capabilities,
	.name = seat_name,
};

static void registry_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface,
		uint32_t version) {
	if(seat.seat || strcmp(interface, wl_seat_interface.name) != 0) return;
	seat.seat = wl_registry_bind(registry, name, &wl_seat_interface, MIN(version, 5));
	seat.seat_name = name;
	wl_seat_add_listener(seat.seat, &seat_listener, NULL);
}

static void registry_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
	if(seat.seat == NULL || name != seat.seat_name) return;
	seat_keyboard_drop();
	if(wl_seat_get_version(seat.seat) >= WL_SEAT_RELEASE_SINCE_VERSION) wl_seat_release(seat.seat);
	else wl_seat_destroy(seat.seat);
	seat.seat = NULL;
}

static const struct wl_registry_listener registry_listener = {
	.global = registry_global,
	.global_remove = registry_global_remove,
};

// The module's queue is dispatched from the main loop whenever it has
// events; gtklock's own event source reads them from the connection.
static gboolean queue_pending(void) {
	if(wl_display_prepare_read_queue(seat.display, seat.queue) != 0) return TRUE;
	wl_display_cancel_read(seat.display);
	return FALSE;
}

static gboolean queue_prepare(GSource *source, gint *timeout) {
	*timeout = -1;
	return queue_pending();
}

static gboolean queue_check(GSource *source) {
	return queue_pending();
}

static gboolean queue_dispatch(GSource *source, GSourceFunc callback, gpointer data) {
	if(wl_display_dispatch_queue_pending(seat.display, seat.queue) < 0) return G_SOURCE_REMOVE;
	return G_SOURCE_CONTINUE;
}

static GSourceFuncs queue_funcs = {
	.prepare = queue_prepare,
	.check = queue_check,
	.dispatch = queue_dispatch,
};

static void seat_watch(void) {
	GdkDisplay *display = gdk_display_get_default();
	if(display == NULL || !GDK_IS_WAYLAND_DISPLAY(display)) return;
	seat.display = gdk_wayland_display_get_wl_display(display);
	if(seat.display == NULL) return;
	seat.xkb = xkb_context_new(XKB_CONTEXT_NO_DEFAULT_INCLUDES | XKB_CONTEXT_NO_ENVIRONMENT_NAMES);
	seat.queue = wl_display_create_queue(seat.display);
	struct wl_display *wrapper = wl_proxy_create_wrapper(seat.display);
	wl_proxy_set_queue((struct wl_proxy *)wrapper, seat.queue);
	seat.registry = wl_display_get_registry(wrapper);
	wl_proxy_wrapper_destroy(wrapper);
	wl_registry_add_listener(seat.registry, &registry_listener, NULL);
	wl_display_flush(seat.display);
	GSource *source = g_source_new(&queue_funcs, sizeof(GSource));
	g_source_set_name(source, "keyboard-layout seat");
	g_source_attach(source, NULL);
	g_source_unref(source);
}

// ---------------------------------------------------------------------------
// The connection holding the input event subscription for the whole lock;
// get_inputs is asked on it too

struct Events {
	gint refs;
	gboolean dead;
	GSocketConnection *connection;
	struct IpcMessage message;
	GQueue writes;          // messages to send, the first one being sent
	gboolean writing;
	gboolean subscribed;
	gboolean outstanding;   // a get_inputs request awaits its reply
	gboolean again;         // and another one is wanted after it
	guint64 serial;         // the request awaiting its reply
};

static struct Events *events;
static guint resubscribe_source;

static void subscribe(void);

static struct Events *events_ref(struct Events *conn) {
	conn->refs++;
	return conn;
}

static void events_unref(struct Events *conn) {
	if(--conn->refs > 0) return;
	if(conn->connection) g_object_unref(conn->connection);
	g_queue_clear_full(&conn->writes, (GDestroyNotify)g_bytes_unref);
	g_free(conn->message.payload);
	g_free(conn);
}

static gboolean resubscribe(gpointer data) {
	resubscribe_source = 0;
	subscribe();
	return G_SOURCE_REMOVE;
}

static void events_failed(struct Events *conn) {
	if(conn && !conn->dead) {
		conn->dead = TRUE;
		if(conn->connection) g_io_stream_close(G_IO_STREAM(conn->connection), NULL, NULL);
		if(conn == events) {
			events = NULL;
			events_unref(conn);
		}
	}
	// Without a subscription, nothing tells what changes
	keyboards_known = FALSE;
	keyboards_show();
	if(resubscribe_source == 0)
		resubscribe_source = g_timeout_add_seconds(IPC_RESUBSCRIBE_DELAY, resubscribe, NULL);
}

static void events_write_next(struct Events *conn);

static void events_sent(GObject *source, GAsyncResult *result, gpointer data) {
	struct Events *conn = data;
	gboolean sent = g_output_stream_write_all_finish(G_OUTPUT_STREAM(source), result, NULL, NULL);
	g_bytes_unref(g_queue_pop_head(&conn->writes));
	conn->writing = FALSE;
	if(!conn->dead) {
		if(sent) events_write_next(conn);
		else events_failed(conn);
	}
	events_unref(conn);
}

// One write at a time, in order
static void events_write_next(struct Events *conn) {
	if(conn->writing || g_queue_is_empty(&conn->writes)) return;
	gsize size;
	const guint8 *bytes = g_bytes_get_data(g_queue_peek_head(&conn->writes), &size);
	GOutputStream *output = g_io_stream_get_output_stream(G_IO_STREAM(conn->connection));
	conn->writing = TRUE;
	g_output_stream_write_all_async(output, bytes, size, G_PRIORITY_DEFAULT, NULL, events_sent, events_ref(conn));
}

static void events_send(struct Events *conn, guint32 type, const char *payload) {
	g_queue_push_tail(&conn->writes, ipc_encode(type, payload));
	events_write_next(conn);
}

// request_inputs: ask sway for the inputs; one request at a time, and one
// more after it when something wants a newer answer meanwhile
static void request_inputs(void) {
	if(events == NULL || !events->subscribed) return;
	if(events->outstanding) {
		events->again = TRUE;
		return;
	}
	events->outstanding = TRUE;
	events->again = FALSE;
	events->serial = ++requests_sent;
	events_send(events, IPC_GET_INPUTS, "");
}

static void inputs_received(struct Events *conn) {
	conn->outstanding = FALSE;
	JsonParser *parser = json_parser_new();
	if(json_parser_load_from_data(parser, conn->message.payload, conn->message.length, NULL)
			&& JSON_NODE_HOLDS_ARRAY(json_parser_get_root(parser))) {
		keyboards_update(json_parser_get_root(parser));
		if(key_press.pending && conn->serial >= key_press.after) key_identify();
	} else {
		keyboards_known = FALSE;
	}
	g_object_unref(parser);
	keyboards_show();
	if(conn->again) request_inputs();
}

static void input_event(struct Events *conn) {
	JsonParser *parser = json_parser_new();
	if(json_parser_load_from_data(parser, conn->message.payload, conn->message.length, NULL)
			&& JSON_NODE_HOLDS_OBJECT(json_parser_get_root(parser))) {
		JsonObject *root = json_node_get_object(json_parser_get_root(parser));
		const gchar *change = json_object_get_string_member_with_default(root, "change", "");
		JsonNode *node = json_object_get_member(root, "input");
		JsonObject *input = node && JSON_NODE_HOLDS_OBJECT(node) ? json_node_get_object(node) : NULL;
		if(input && is_keyboard(input)) {
			if(keyboards_known && strcmp(change, "added") == 0) keyboard_added(input);
			else if(keyboards_known && strcmp(change, "removed") == 0) keyboard_removed(input);
			keyboards_show();
			// A key held back while the seat was asked which keyboard left
			seat_press_release();
			request_inputs();
		}
	}
	g_object_unref(parser);
}

static void event_header(GObject *source, GAsyncResult *result, gpointer data);

static void event_read(struct Events *conn) {
	GInputStream *input = g_io_stream_get_input_stream(G_IO_STREAM(conn->connection));
	g_input_stream_read_all_async(input, conn->message.header, IPC_HEADER_SIZE, G_PRIORITY_DEFAULT, NULL,
		event_header, events_ref(conn));
}

static void event_payload(GObject *source, GAsyncResult *result, gpointer data) {
	struct Events *conn = data;
	if(conn->dead) {
		events_unref(conn);
		return;
	}
	if(!ipc_read_finish(source, result, conn->message.length)) {
		events_failed(conn);
		events_unref(conn);
		return;
	}
	if(conn->message.type & IPC_EVENT_BIT) {
		input_event(conn);
	} else if(conn->message.type == IPC_GET_INPUTS && conn->outstanding) {
		inputs_received(conn);
	} else if(conn->message.type == IPC_SUBSCRIBE && !conn->subscribed) {
		JsonParser *parser = json_parser_new();
		gboolean subscribed = FALSE;
		if(json_parser_load_from_data(parser, conn->message.payload, conn->message.length, NULL)) {
			JsonNode *root = json_parser_get_root(parser);
			subscribed = JSON_NODE_HOLDS_OBJECT(root)
				&& json_object_get_boolean_member_with_default(json_node_get_object(root), "success", FALSE);
		}
		g_object_unref(parser);
		if(!subscribed) {
			events_failed(conn);
			events_unref(conn);
			return;
		}
		// The inputs as they are now; events tell what changes from here on
		conn->subscribed = TRUE;
		request_inputs();
	}
	if(!conn->dead) event_read(conn);
	events_unref(conn);
}

static void event_header(GObject *source, GAsyncResult *result, gpointer data) {
	struct Events *conn = data;
	if(conn->dead) {
		events_unref(conn);
		return;
	}
	if(!ipc_read_finish(source, result, IPC_HEADER_SIZE) || !ipc_header_parse(&conn->message)) {
		events_failed(conn);
		events_unref(conn);
		return;
	}
	GInputStream *input = g_io_stream_get_input_stream(G_IO_STREAM(conn->connection));
	g_input_stream_read_all_async(input, conn->message.payload, conn->message.length, G_PRIORITY_DEFAULT, NULL,
		event_payload, conn);
}

static void subscribe_connected(GObject *source, GAsyncResult *result, gpointer data) {
	GSocketConnection *connection = ipc_connect_finish(source, result);
	if(connection == NULL) {
		events_failed(NULL);
		return;
	}
	// Events come whenever they come: no timeout from here on
	g_socket_set_timeout(g_socket_connection_get_socket(connection), 0);
	struct Events *conn = g_new0(struct Events, 1);
	conn->refs = 1;
	conn->connection = connection;
	g_queue_init(&conn->writes);
	events = conn;
	events_send(conn, IPC_SUBSCRIBE, "[\"input\"]");
	event_read(conn);
}

static void subscribe(void) {
	if(!ipc_connect(subscribe_connected, NULL)) {
		keyboards_known = FALSE;
		keyboards_show();
	}
}

static void switch_layout(GtkButton *button, gpointer data) {
	// The input events sway sends for the switch update the label
	ipc_request(IPC_RUN_COMMAND, SWITCH_COMMAND, NULL, NULL);
}

static void button_destroyed(GtkWidget *button, gpointer data) {
	g_ptr_array_remove(buttons, button);
}

// ---------------------------------------------------------------------------
// gtklock's module hooks

const gchar *g_module_check_init(GModule *module) {
	// Asynchronous requests may still be pending when gtklock closes its
	// modules
	g_module_make_resident(module);
	return NULL;
}

void on_activation(struct GtkLock *gtklock, int id) {
	self_id = id;
	buttons = g_ptr_array_new();
	keyboards = g_ptr_array_new_with_free_func(keyboard_free);

	seat_watch();
	subscribe();
}

void on_window_create(struct GtkLock *gtklock, struct Window *win) {
	if(buttons == NULL || win->body_grid == NULL || !GTK_IS_GRID(win->body_grid)) return;

	// The button's label, as gtk_button_new_with_label() makes it, but cut
	// short when too long
	GtkWidget *label = gtk_label_new("");
	gtk_label_set_ellipsize(GTK_LABEL(label), PANGO_ELLIPSIZE_END);
	gtk_label_set_max_width_chars(GTK_LABEL(label), BUTTON_MAX_CHARS);
	gtk_widget_show(label);
	GtkWidget *button = gtk_button_new();
	gtk_container_add(GTK_CONTAINER(button), label);
	gtk_style_context_add_class(gtk_widget_get_style_context(button), "text-button");
	gtk_widget_set_name(button, "keyboard-layout-button");
	gtk_widget_set_no_show_all(button, TRUE);
	gtk_widget_set_focus_on_click(button, FALSE);
	gtk_widget_set_valign(button, GTK_ALIGN_CENTER);
	g_signal_connect(button, "clicked", G_CALLBACK(switch_layout), NULL);
	g_signal_connect(button, "destroy", G_CALLBACK(button_destroyed), NULL);

	// After the password field, in the unlock form
	if(win->input_field && gtk_widget_get_parent(win->input_field) == win->body_grid)
		gtk_grid_attach_next_to(GTK_GRID(win->body_grid), button, win->input_field, GTK_POS_RIGHT, 1, 1);
	else
		gtk_grid_attach(GTK_GRID(win->body_grid), button, 3, 0, 1, 1);
	hover_add(button);

	// The button widens the form (struct Form), in gtklock's default layout
	if(win->window_box && !gtklock->layout_path) form_add(button, win->window_box);

	g_ptr_array_add(buttons, button);
	if(self_id >= 0) win->module_data[self_id] = button;
	button_update(button);
}

void on_window_destroy(struct GtkLock *gtklock, struct Window *win) {
	if(self_id < 0 || win == NULL || win->module_data[self_id] == NULL) return;
	g_ptr_array_remove(buttons, win->module_data[self_id]);
	win->module_data[self_id] = NULL;
}
