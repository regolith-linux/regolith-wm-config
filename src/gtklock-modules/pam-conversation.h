// The PAM side of the sway lock screen's conversation, and the records it
// exchanges with the lock screen.
//
// Each attempt to unlock is one PAM transaction, run by conversation_run in
// a child process of gtklock, connected to the lock screen by a stream
// socket. The transaction's conversation function sends the lock screen
// every message of every call, in order, as a record, and for each question
// waits for the answer before it goes on to the next message: questions
// that arrive together are posed one after another, and messages that
// follow a question are shown once it is answered. The last record is the
// transaction's result.
//
// A record is its type (one byte), a number (the PAM message style, or for
// a result the PAM status; 32 bits) and the length of its text (32 bits),
// both in host byte order, followed by the text. An answer is its length
// (32 bits) followed by its text.

#pragma once

#include <stddef.h>
#include <stdint.h>
#include <security/pam_appl.h>

enum conversation_record {
	CONVERSATION_MESSAGE = 'M',  // an info or error message; number: its style
	CONVERSATION_QUESTION = 'Q', // a question, waiting for an answer; number: its style
	CONVERSATION_RESULT = 'R',   // the end of the transaction; number: its PAM status
};

#define CONVERSATION_HEADER_SIZE 9
// The longest text of a record or an answer
#define CONVERSATION_MAX_TEXT (64 * 1024)

// The socket to the lock screen, for conversation_pam's appdata_ptr, and
// the number of error messages (PAM_ERROR_MSG) it has sent there
struct conversation_channel {
	int fd;
	int errors;
};

// Send a record (text may be NULL for none). 0 on success, -1 on failure.
int conversation_send_record(int fd, char type, int32_t number, const char *text);

// Send an answer. 0 on success, -1 on failure.
int conversation_send_answer(int fd, const char *answer);

// Read the record at the start of buf, len bytes long. Returns 1 and sets
// the record's fields (text points into buf, text_len bytes, not
// terminated) and the number of bytes it takes up when buf starts with a
// whole record, 0 when it doesn't yet, and -1 when it isn't a record.
int conversation_parse_record(const unsigned char *buf, size_t len, char *type,
	int32_t *number, const unsigned char **text, uint32_t *text_len, size_t *size);

// The PAM conversation function, talking to the lock screen through the
// struct conversation_channel in appdata_ptr. A call with a message of a
// style other than the four standard ones fails (PAM_CONV_ERR) when it
// comes to that message, once the messages and questions ahead of it have
// been sent, and the answers given to them are dropped; so does one whose
// answers can't be had.
int conversation_pam(int num_msg, const struct pam_message **msg,
	struct pam_response **resp, void *appdata_ptr);

// Whether the account check's answer (pam_acct_mgmt, after a successful
// authentication) keeps the session locked, explained being whether the
// account modules sent an error message (PAM_ERROR_MSG) during the check:
// 1 for the answers account policies give (PAM_ACCT_EXPIRED,
// PAM_AUTHTOK_EXPIRED, PAM_NEW_AUTHTOK_REQD from pam_unix; PAM_PERM_DENIED
// from pam_access and pam_time) and for any other failure that came with an
// error message, 0 for success and for a failure without one.
//
// The gtklock PAM service has account rules on no distribution, and
// gtklock's own check never asks for them, so its account check is the one
// of the "other" service. On Debian and Ubuntu that is common-account,
// where pam_unix's refusals (an expired account, with "Your account has
// expired") reach the caller as the PAM_AUTH_ERR of the pam_deny that
// follows it. On Fedora it is pam_deny alone, whose PAM_AUTH_ERR turns
// everyone away without a word. A failure without an error message opens
// the session, as gtklock's own check would.
int conversation_account_refuses(int status, int explained);

// Run one transaction of the PAM service for the user this process runs as:
// authentication, then, if it succeeds, the account check, which must not
// refuse (conversation_account_refuses). An account failure that doesn't
// refuse is reported on stderr and lets the session open. Sends the result record and
// returns the PAM status.
int conversation_run(const char *service, int fd);
