// The PAM conversation of Regolith's sway lock screen: a module for the
// distribution's gtklock 4, loaded by regolith-sway-gtklock, that has the
// unlock form hold the conversation the X11 unlock dialog holds.
//
// gtklock's own password check offers whatever is typed as the answer to
// every question of the PAM service, shows none of them, shows the
// service's messages only after the check, errors first, and never asks
// for the account check. This module disconnects that check from the form
// (the input field's activate and the Unlock button's clicked handlers)
// and runs its own, one PAM transaction of the gtklock service per attempt
// (see pam-conversation.h), in a child process as gtklock does:
//
//   - the transaction begins as soon as the form is there: when the
//     session is locked, or once a key reveals the form when gtklock
//     starts with it hidden;
//   - the label next to the field shows the current question as the
//     service words it, typing is shown only when it is not secret, and
//     Enter or Unlock answers that question alone and clears the field;
//   - each info and error message is added to the form's message area as
//     it arrives;
//   - success ends gtklock; a failure shows gtklock's "Login failed" and
//     clears the field, and the next transaction begins at once.
//
// The failed attempt stays on the form, notice and messages, until the
// next one says or asks something: its first message or question takes
// the place of all that, and what follows is shown as it comes. What is
// submitted while no question is shown is the answer to the next one.
//
// A transaction that fails without asking anything (a stack that turns
// everyone away, say) and began on its own after a failure starts the next
// one only after RETRY_PAUSE_SECONDS, or once something is submitted,
// rather than one after the other without end.
//
// The form shows the same on each output, so it is all still there when it
// moves to another one (gtklock's follow-focus option). What is typed goes
// to the form wherever it is shown: the compositor keeps the keyboard on
// the lock surface it focused, which need not be the one the form has
// moved to, so keys arriving at another window are handled by the form's.

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include <glib-unix.h>

#include "gtklock-module.h"
#include "pam-conversation.h"

#define LOCK_SERVICE "gtklock"
#define RETRY_PAUSE_SECONDS 5

const guint module_major_version = GTKLOCK_MODULE_MAJOR_VERSION;
const guint module_minor_version = GTKLOCK_MODULE_MINOR_VERSION;

// A record from a transaction, or its end (type 0) when it ended without a
// result
struct event {
	char type;
	int number;
	char *text;
};

struct message {
	int style;
	char *text;
};

struct transaction {
	GPid pid;
	int fd;
	guint watch;
	GByteArray *input;
};

// What the module keeps for each window
struct window_data {
	// The text gtklock's layout gives the label next to the field, shown
	// while there is no question
	char *idle_label;
};

static struct {
	struct GtkLock *gtklock;
	int id;
	gboolean locked;
	gboolean done;

	struct transaction *transaction;

	// What the form shows: the attempt's messages, the current question,
	// whether the answer is being checked, and whether it still shows the
	// failed attempt, failure notice and messages, as the next has said
	// nothing yet
	GPtrArray *messages;
	char *question;
	gboolean echo;
	gboolean asking;
	gboolean busy;
	gboolean failed;

	// Whether the current transaction began on its own after a failure,
	// and whether it has asked anything
	gboolean automatic;
	gboolean asked;
	// The pause before the next transaction (see RETRY_PAUSE_SECONDS)
	guint pause_source;

	// What was submitted while no question was shown
	char *queued;
} conv;

static void receive(struct event *event);

// -- the form ---------------------------------------------------------------

static struct window_data *window_data(struct Window *win) {
	return win->module_data[conv.id];
}

static void destroy_child(GtkWidget *widget, gpointer data) {
	gtk_widget_destroy(widget);
}

static void add_message(struct Window *win, const struct message *message) {
	if(win->message_box == NULL) return;
	GtkWidget *bar = gtk_info_bar_new();
	gtk_info_bar_set_message_type(GTK_INFO_BAR(bar),
		message->style == PAM_ERROR_MSG ? GTK_MESSAGE_WARNING : GTK_MESSAGE_INFO);
	// The text as it was sent: no markup, nothing trimmed. Long messages
	// wrap rather than widen the form beyond the output.
	GtkWidget *label = gtk_label_new(message->text);
	gtk_label_set_line_wrap(GTK_LABEL(label), TRUE);
	gtk_label_set_line_wrap_mode(GTK_LABEL(label), PANGO_WRAP_WORD_CHAR);
	gtk_label_set_max_width_chars(GTK_LABEL(label), 50);
	gtk_label_set_xalign(GTK_LABEL(label), 0.0);
	GtkWidget *content = gtk_info_bar_get_content_area(GTK_INFO_BAR(bar));
	gtk_container_add(GTK_CONTAINER(content), label);
	gtk_container_add(GTK_CONTAINER(win->message_box), bar);
	gtk_widget_show_all(bar);

	if(win->message_revealer != NULL) {
		gtk_widget_show(win->message_revealer);
		gtk_revealer_set_reveal_child(GTK_REVEALER(win->message_revealer), TRUE);
	}
	if(win->message_scrolled_window != NULL) gtk_widget_show_all(win->message_scrolled_window);
}

// Show the attempt's messages, in the order they came, and nothing else
static void show_messages(struct Window *win) {
	if(win->message_box != NULL)
		gtk_container_foreach(GTK_CONTAINER(win->message_box), destroy_child, NULL);
	if(win->message_revealer != NULL) {
		gtk_revealer_set_reveal_child(GTK_REVEALER(win->message_revealer), FALSE);
		gtk_widget_hide(win->message_revealer);
	}
	for(guint i = 0; i < conv.messages->len; ++i)
		add_message(win, g_ptr_array_index(conv.messages, i));
}

static void show_form(struct Window *win) {
	gboolean visible = conv.question != NULL && conv.echo;
	if(win->input_field != NULL) {
		GtkEntry *entry = GTK_ENTRY(win->input_field);
		gtk_widget_set_sensitive(win->input_field, !conv.busy);
		if(gtk_entry_get_visibility(entry) != visible) {
			if(gtk_entry_get_icon_name(entry, GTK_ENTRY_ICON_SECONDARY) != NULL)
				gtk_entry_set_icon_from_icon_name(entry, GTK_ENTRY_ICON_SECONDARY,
					visible ? "view-conceal-symbolic" : "view-reveal-symbolic");
			gtk_entry_set_visibility(entry, visible);
		}
		gtk_entry_set_input_purpose(entry,
			visible ? GTK_INPUT_PURPOSE_FREE_FORM : GTK_INPUT_PURPOSE_PASSWORD);
	}
	if(win->unlock_button != NULL) gtk_widget_set_sensitive(win->unlock_button, !conv.busy);
	if(win->error_label != NULL)
		gtk_label_set_text(GTK_LABEL(win->error_label),
			conv.failed ? g_dgettext("gtklock", "Login failed") : "");
	// The question last: once it shows, the field takes what is typed
	if(win->input_label != NULL)
		gtk_label_set_text(GTK_LABEL(win->input_label),
			conv.question != NULL ? conv.question : window_data(win)->idle_label);
}

static void for_each_window(void (*fn)(struct Window *)) {
	GArray *windows = conv.gtklock->windows;
	for(guint i = 0; i < windows->len; ++i) fn(g_array_index(windows, struct Window *, i));
}

static void clear_field(struct Window *win) {
	if(win->input_field != NULL) gtk_entry_set_text(GTK_ENTRY(win->input_field), "");
}

static void focus_field(void) {
	struct Window *win = conv.gtklock->focused_window;
	if(win != NULL && win->input_field != NULL)
		gtk_entry_grab_focus_without_selecting(GTK_ENTRY(win->input_field));
}

// The answer is being checked: the form takes no input, as with gtklock's
// own check
static void set_busy(gboolean busy) {
	if(conv.busy == busy) return;
	conv.busy = busy;
	if(busy) g_application_mark_busy(G_APPLICATION(conv.gtklock->app));
	else g_application_unmark_busy(G_APPLICATION(conv.gtklock->app));
}

static void update_form(void) {
	for_each_window(show_form);
	if(!conv.busy) focus_field();
}

// A key that arrives at a window without the form: gtklock moves the form
// to the output the pointer enters, but the keyboard stays with the lock
// surface the compositor focused. The window with the form handles the key
// as if it had arrived there (its field, Unlock button and key bindings),
// and the window without the form doesn't.
static gboolean forward_key(GtkWidget *widget, GdkEvent *event, gpointer data) {
	struct Window *win = data;
	struct Window *form = conv.gtklock->focused_window;
	if(form == NULL || form == win || form->window == NULL || !gtk_widget_get_realized(form->window))
		return FALSE;
	gtk_widget_event(form->window, event);
	return TRUE;
}

// -- transactions -------------------------------------------------------------

static void free_event(struct event *event) {
	g_free(event->text);
	g_free(event);
}

static void free_message(gpointer data) {
	struct message *message = data;
	g_free(message->text);
	g_free(message);
}

static void forget(char **secret) {
	if(*secret == NULL) return;
	explicit_bzero(*secret, strlen(*secret));
	g_clear_pointer(secret, g_free);
}

static void end_transaction(struct transaction *transaction) {
	if(conv.transaction == transaction) conv.transaction = NULL;
	if(transaction->watch != 0) g_source_remove(transaction->watch);
	close(transaction->fd);
	g_byte_array_unref(transaction->input);
	g_free(transaction);
}

static void child_exited(GPid pid, gint status, gpointer data) {
	g_spawn_close_pid(pid);
}

static gboolean child_input(gint fd, GIOCondition condition, gpointer data) {
	struct transaction *transaction = data;
	GQueue events = G_QUEUE_INIT;
	gboolean ended = FALSE;

	unsigned char chunk[4096];
	ssize_t got = recv(fd, chunk, sizeof chunk, MSG_DONTWAIT);
	if(got > 0) g_byte_array_append(transaction->input, chunk, (guint)got);
	else if(got == 0 || (errno != EAGAIN && errno != EINTR)) ended = TRUE;

	while(transaction->input->len > 0) {
		char type;
		int32_t number;
		const unsigned char *text;
		uint32_t text_len;
		size_t size;
		int parsed = conversation_parse_record(transaction->input->data, transaction->input->len,
			&type, &number, &text, &text_len, &size);
		if(parsed == 0) break;
		if(parsed < 0) {
			ended = TRUE;
			break;
		}
		struct event *event = g_new0(struct event, 1);
		event->type = type;
		event->number = number;
		// GTK shows UTF-8 only
		gchar *raw = g_strndup((const gchar *)text, text_len);
		event->text = g_utf8_make_valid(raw, -1);
		g_free(raw);
		g_byte_array_remove_range(transaction->input, 0, (guint)size);
		g_queue_push_tail(&events, event);
		if(type == CONVERSATION_RESULT) {
			ended = TRUE;
			break;
		}
	}

	// Without a result, the transaction failed (its process died, say)
	if(ended && (g_queue_is_empty(&events) ||
			((struct event *)g_queue_peek_tail(&events))->type != CONVERSATION_RESULT))
		g_queue_push_tail(&events, g_new0(struct event, 1));
	if(ended) {
		transaction->watch = 0;
		end_transaction(transaction);
	}

	// Handled once the transaction is put away, as a failure starts the next
	struct event *event;
	while((event = g_queue_pop_head(&events)) != NULL) receive(event);
	return ended ? G_SOURCE_REMOVE : G_SOURCE_CONTINUE;
}

// The child process: one transaction, then it ends
static void G_GNUC_NORETURN run_transaction(int fd, pid_t parent) {
	// None of gtklock's signal handling: its handlers would act on gtklock's
	// main loop. The transaction ends with gtklock.
	sigset_t none;
	sigemptyset(&none);
	sigprocmask(SIG_SETMASK, &none, NULL);
	signal(SIGTERM, SIG_DFL);
	signal(SIGINT, SIG_DFL);
	signal(SIGHUP, SIG_DFL);
	signal(SIGCHLD, SIG_DFL);
	signal(SIGPIPE, SIG_IGN);
	prctl(PR_SET_PDEATHSIG, SIGTERM);
	if(getppid() != parent) _exit(EXIT_FAILURE);

	// Standard input from /dev/null, as with gtklock's own check, the
	// socket to the lock screen as descriptor 3, and nothing else of
	// gtklock's open
	int null = open("/dev/null", O_RDONLY);
	if(null >= 0 && null != STDIN_FILENO) {
		dup2(null, STDIN_FILENO);
		close(null);
	}
	if(fd != 3) {
		if(dup2(fd, 3) < 0) _exit(EXIT_FAILURE);
		close(fd);
	}
	close_range(4, ~0U, 0);

	int status = conversation_run(LOCK_SERVICE, 3);
	_exit(status == PAM_SUCCESS ? EXIT_SUCCESS : EXIT_FAILURE);
}

static void start_transaction(gboolean automatic) {
	int fds[2];
	if(socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, fds) != 0) {
		g_warning("pam-conversation: no socket for a PAM transaction: %s", g_strerror(errno));
		return;
	}
	pid_t parent = getpid();
	pid_t pid = fork();
	if(pid < 0) {
		g_warning("pam-conversation: can't start a PAM transaction: %s", g_strerror(errno));
		close(fds[0]);
		close(fds[1]);
		return;
	}
	if(pid == 0) {
		close(fds[0]);
		run_transaction(fds[1], parent);
	}
	close(fds[1]);

	struct transaction *transaction = g_new0(struct transaction, 1);
	transaction->pid = pid;
	transaction->fd = fds[0];
	transaction->input = g_byte_array_new();
	transaction->watch = g_unix_fd_add(fds[0], G_IO_IN | G_IO_HUP | G_IO_ERR, child_input, transaction);
	conv.transaction = transaction;
	conv.automatic = automatic;
	conv.asked = FALSE;
	g_child_watch_add(pid, child_exited, NULL);
}

static void end_pause(void) {
	if(conv.pause_source == 0) return;
	g_source_remove(conv.pause_source);
	conv.pause_source = 0;
}

// Start the conversation once the form is there: the session is locked and
// the form isn't hidden
static void start_when_ready(void) {
	if(conv.done || !conv.locked || conv.gtklock->hidden || conv.transaction != NULL) return;
	end_pause();
	start_transaction(FALSE);
}

static gboolean pause_over(gpointer data) {
	conv.pause_source = 0;
	if(!conv.done && conv.transaction == NULL) start_transaction(TRUE);
	return G_SOURCE_REMOVE;
}

static gboolean start_when_locked(gpointer data) {
	start_when_ready();
	return G_SOURCE_REMOVE;
}

// -- the conversation -----------------------------------------------------------

static void answer(char *text) {
	conv.asking = FALSE;
	if(conv.transaction != NULL)
		conversation_send_answer(conv.transaction->fd, text);
	set_busy(TRUE);
	update_form();
}

static void succeed(void) {
	conv.done = TRUE;
	end_pause();
	g_application_quit(G_APPLICATION(conv.gtklock->app));
}

// The attempt failed: the form shows so, keeping its messages, and the
// next one begins
static void fail(void) {
	g_clear_pointer(&conv.question, g_free);
	conv.asking = FALSE;
	conv.failed = TRUE;
	forget(&conv.queued);
	set_busy(FALSE);
	for_each_window(clear_field);
	update_form();

	if(conv.transaction != NULL || conv.pause_source != 0) return;
	if(conv.automatic && !conv.asked)
		conv.pause_source = g_timeout_add_seconds(RETRY_PAUSE_SECONDS, pause_over, NULL);
	else
		start_transaction(TRUE);
}

// The next attempt's first message or question: the failed attempt, its
// notice and messages, leaves the form
static void take_over(void) {
	if(!conv.failed) return;
	conv.failed = FALSE;
	g_ptr_array_set_size(conv.messages, 0);
	for_each_window(show_messages);
	for_each_window(show_form);
}

static void present(struct event *event) {
	switch(event->type) {
		case CONVERSATION_MESSAGE: {
			take_over();
			struct message *message = g_new0(struct message, 1);
			message->style = event->number;
			message->text = g_strdup(event->text);
			g_ptr_array_add(conv.messages, message);
			GArray *windows = conv.gtklock->windows;
			for(guint i = 0; i < windows->len; ++i)
				add_message(g_array_index(windows, struct Window *, i), message);
			break;
		}
		case CONVERSATION_QUESTION:
			take_over();
			conv.asked = TRUE;
			g_free(conv.question);
			// Stray whitespace around the question isn't shown
			conv.question = g_strstrip(g_strdup(event->text));
			conv.echo = event->number == PAM_PROMPT_ECHO_ON;
			conv.asking = TRUE;
			set_busy(FALSE);
			update_form();
			if(conv.queued != NULL) {
				answer(conv.queued);
				forget(&conv.queued);
			}
			break;
		case CONVERSATION_RESULT:
			if(event->number == PAM_SUCCESS) succeed();
			else fail();
			break;
		default:
			fail();
			break;
	}
}

static void receive(struct event *event) {
	if(!conv.done) present(event);
	free_event(event);
}

static void submit(GtkWidget *widget, gpointer data) {
	struct Window *win = data;
	if(conv.busy || conv.done || win->input_field == NULL) return;
	char *text = g_strdup(gtk_entry_get_text(GTK_ENTRY(win->input_field)));
	clear_field(win);
	if(conv.asking) {
		answer(text);
	} else {
		// No question yet: this answers the next one
		forget(&conv.queued);
		conv.queued = g_strdup(text);
		update_form();
		start_when_ready();
	}
	forget(&text);
}

// -- gtklock's module functions ---------------------------------------------------

const gchar *g_module_check_init(GModule *module) {
	// Signal handlers and sources of this module may outlive gtklock's
	// g_module_close at shutdown
	g_module_make_resident(module);
	return NULL;
}

void on_activation(struct GtkLock *gtklock, int id) {
	conv.gtklock = gtklock;
	conv.id = id;
	conv.messages = g_ptr_array_new_with_free_func(free_message);
}

void on_locked(struct GtkLock *gtklock) {
	conv.locked = TRUE;
	// Not here: gtklock -d's first process waits for the lock only so long
	g_idle_add(start_when_locked, NULL);
}

void on_idle_show(struct GtkLock *gtklock) {
	start_when_ready();
}

void on_focus_change(struct GtkLock *gtklock, struct Window *win, struct Window *old) {
	if(conv.messages == NULL) return;
	show_form(win);
	if(!conv.busy) focus_field();
}

// gtklock's own check, connected to the form by its layout
static void disconnect_check(GtkWidget *widget, const char *signal, GType type, struct Window *win) {
	static gpointer check = NULL;
	static gboolean looked_up = FALSE;
	if(!looked_up) {
		GModule *self = g_module_open(NULL, 0);
		if(self == NULL || !g_module_symbol(self, "window_pw_check", &check)) check = NULL;
		looked_up = TRUE;
	}
	if(widget == NULL) return;
	guint id = g_signal_lookup(signal, type);
	guint count = check != NULL
		? g_signal_handlers_disconnect_matched(widget, G_SIGNAL_MATCH_ID | G_SIGNAL_MATCH_FUNC,
			id, 0, NULL, check, NULL)
		: 0;
	// gtklock connects its layout's handlers with the window as their data
	if(count == 0)
		g_signal_handlers_disconnect_matched(widget, G_SIGNAL_MATCH_ID | G_SIGNAL_MATCH_DATA,
			id, 0, NULL, NULL, win);
}

void on_window_create(struct GtkLock *gtklock, struct Window *win) {
	if(conv.messages == NULL) return;
	struct window_data *data = g_new0(struct window_data, 1);
	data->idle_label = g_strdup(win->input_label != NULL
		? gtk_label_get_text(GTK_LABEL(win->input_label)) : "");
	win->module_data[conv.id] = data;

	disconnect_check(win->input_field, "activate", GTK_TYPE_ENTRY, win);
	disconnect_check(win->unlock_button, "clicked", GTK_TYPE_BUTTON, win);
	if(win->input_field != NULL) g_signal_connect(win->input_field, "activate", G_CALLBACK(submit), win);
	if(win->unlock_button != NULL) g_signal_connect(win->unlock_button, "clicked", G_CALLBACK(submit), win);
	g_signal_connect(win->window, "key-press-event", G_CALLBACK(forward_key), win);
	g_signal_connect(win->window, "key-release-event", G_CALLBACK(forward_key), win);

	show_messages(win);
	show_form(win);
}

void on_window_destroy(struct GtkLock *gtklock, struct Window *win) {
	if(conv.messages == NULL || win == NULL) return;
	struct window_data *data = window_data(win);
	if(data == NULL) return;
	g_free(data->idle_label);
	g_free(data);
	win->module_data[conv.id] = NULL;
}
