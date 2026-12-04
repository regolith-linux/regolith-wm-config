// Checks of the PAM side of the lock screen's conversation: the records the
// conversation function sends, the answers it hands PAM, and its refusals.
// The lock screen's end of the socket is played here: answers are sent
// ahead, and the records read afterwards.

#define _GNU_SOURCE

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "pam-conversation.h"

static int failures;

#define CHECK(cond, ...) do { \
	if(!(cond)) { \
		fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
		fprintf(stderr, __VA_ARGS__); \
		fputc('\n', stderr); \
		++failures; \
	} \
} while(0)

static void channel(int fds[2]) {
	if(socketpair(AF_UNIX, SOCK_STREAM, 0, fds) != 0) {
		perror("socketpair");
		exit(2);
	}
}

// Read the next record from the lock screen's end and check it
static void expect_record(int fd, char type, int number, const char *text) {
	static unsigned char buf[CONVERSATION_HEADER_SIZE + CONVERSATION_MAX_TEXT];
	static size_t len;
	for(;;) {
		char got_type;
		int32_t got_number;
		const unsigned char *got_text;
		uint32_t got_len;
		size_t size;
		int parsed = conversation_parse_record(buf, len, &got_type, &got_number, &got_text, &got_len, &size);
		CHECK(parsed >= 0, "malformed record");
		if(parsed < 0) return;
		if(parsed == 1) {
			CHECK(got_type == type, "record type %c, expected %c", got_type, type);
			CHECK(got_number == number, "record number %d, expected %d", got_number, number);
			CHECK(got_len == strlen(text) && memcmp(got_text, text, got_len) == 0,
				"record text '%.*s', expected '%s'", (int)got_len, got_text, text);
			memmove(buf, buf + size, len - size);
			len -= size;
			return;
		}
		ssize_t got = recv(fd, buf + len, sizeof buf - len, MSG_DONTWAIT);
		CHECK(got > 0, "no record %c '%s'", type, text);
		if(got <= 0) return;
		len += (size_t)got;
	}
}

static void expect_nothing(int fd) {
	char c;
	ssize_t got = recv(fd, &c, 1, MSG_DONTWAIT);
	CHECK(got < 0 && errno == EAGAIN, "unexpected data from the conversation");
}

static void free_responses(struct pam_response *resp, int count) {
	if(resp == NULL) return;
	for(int i = 0; i < count; ++i) free(resp[i].resp);
	free(resp);
}

// Questions and messages in one call: posed one at a time, in order, each
// answer with its own question, verbatim
static void test_bundle(void) {
	int fds[2];
	channel(fds);
	struct conversation_channel ch = { .fd = fds[1] };
	const struct pam_message m[] = {
		{ PAM_TEXT_INFO, "opening <b>message</b> & café" },
		{ PAM_PROMPT_ECHO_ON, "Account PIN:" },
		{ PAM_ERROR_MSG, "  between, with spaces  " },
		{ PAM_PROMPT_ECHO_OFF, "Secret phrase:" },
		{ PAM_PROMPT_ECHO_ON, "Empty:" },
		{ PAM_PROMPT_ECHO_ON, "Spaces:" },
	};
	const struct pam_message *msgs[] = { &m[0], &m[1], &m[2], &m[3], &m[4], &m[5] };
	CHECK(conversation_send_answer(fds[0], "pin456") == 0, "answer not sent");
	CHECK(conversation_send_answer(fds[0], "pw123") == 0, "answer not sent");
	CHECK(conversation_send_answer(fds[0], "") == 0, "answer not sent");
	CHECK(conversation_send_answer(fds[0], " pw! 123 ") == 0, "answer not sent");
	struct pam_response *resp = NULL;
	int status = conversation_pam(6, msgs, &resp, &ch);
	CHECK(status == PAM_SUCCESS, "bundle: status %d", status);
	expect_record(fds[0], CONVERSATION_MESSAGE, PAM_TEXT_INFO, "opening <b>message</b> & café");
	expect_record(fds[0], CONVERSATION_QUESTION, PAM_PROMPT_ECHO_ON, "Account PIN:");
	expect_record(fds[0], CONVERSATION_MESSAGE, PAM_ERROR_MSG, "  between, with spaces  ");
	expect_record(fds[0], CONVERSATION_QUESTION, PAM_PROMPT_ECHO_OFF, "Secret phrase:");
	expect_record(fds[0], CONVERSATION_QUESTION, PAM_PROMPT_ECHO_ON, "Empty:");
	expect_record(fds[0], CONVERSATION_QUESTION, PAM_PROMPT_ECHO_ON, "Spaces:");
	expect_nothing(fds[0]);
	CHECK(resp != NULL, "bundle: no responses");
	if(resp != NULL) {
		CHECK(resp[0].resp == NULL && resp[2].resp == NULL, "bundle: a message got an answer");
		CHECK(resp[1].resp && strcmp(resp[1].resp, "pin456") == 0, "bundle: first answer");
		CHECK(resp[3].resp && strcmp(resp[3].resp, "pw123") == 0, "bundle: second answer");
		CHECK(resp[4].resp && strcmp(resp[4].resp, "") == 0, "bundle: empty answer");
		CHECK(resp[5].resp && strcmp(resp[5].resp, " pw! 123 ") == 0, "bundle: answer with spaces");
	}
	free_responses(resp, 6);
	close(fds[0]);
	close(fds[1]);
}

// A style outside the four standard ones fails the call there: the
// messages ahead of it are shown, in order, nothing after it is, and no
// answer is handed to PAM
static void test_unknown_style(void) {
	int fds[2];
	channel(fds);
	struct conversation_channel ch = { .fd = fds[1] };
	const struct pam_message m[] = {
		{ PAM_TEXT_INFO, "before" },
		{ PAM_ERROR_MSG, "also before" },
		{ 99, "unknown" },
		{ PAM_TEXT_INFO, "after" },
	};
	const struct pam_message *msgs[] = { &m[0], &m[1], &m[2], &m[3] };
	struct pam_response *resp = NULL;
	int status = conversation_pam(4, msgs, &resp, &ch);
	CHECK(status == PAM_CONV_ERR, "unknown style: status %d", status);
	CHECK(resp == NULL, "unknown style: responses");
	expect_record(fds[0], CONVERSATION_MESSAGE, PAM_TEXT_INFO, "before");
	expect_record(fds[0], CONVERSATION_MESSAGE, PAM_ERROR_MSG, "also before");
	expect_nothing(fds[0]);
	close(fds[0]);
	close(fds[1]);

	// After a question: it is asked, and its answer dropped
	channel(fds);
	ch.fd = fds[1];
	const struct pam_message q[] = { { PAM_PROMPT_ECHO_OFF, "Password:" }, { -1, "unknown" } };
	const struct pam_message *qmsgs[] = { &q[0], &q[1] };
	CHECK(conversation_send_answer(fds[0], "pw123") == 0, "answer not sent");
	status = conversation_pam(2, qmsgs, &resp, &ch);
	CHECK(status == PAM_CONV_ERR, "unknown style after a question: status %d", status);
	CHECK(resp == NULL, "unknown style after a question: responses");
	expect_record(fds[0], CONVERSATION_QUESTION, PAM_PROMPT_ECHO_OFF, "Password:");
	expect_nothing(fds[0]);
	close(fds[0]);
	close(fds[1]);
}

// No answer to be had: the call fails
static void test_lock_screen_gone(void) {
	int fds[2];
	channel(fds);
	struct conversation_channel ch = { .fd = fds[1] };
	const struct pam_message m = { PAM_PROMPT_ECHO_OFF, "Password:" };
	const struct pam_message *msgs[] = { &m };
	CHECK(conversation_send_answer(fds[0], "") == 0, "answer not sent");
	shutdown(fds[0], SHUT_WR);
	const struct pam_message m2[] = { { PAM_PROMPT_ECHO_OFF, "First:" }, { PAM_PROMPT_ECHO_OFF, "Second:" } };
	const struct pam_message *msgs2[] = { &m2[0], &m2[1] };
	struct pam_response *resp = NULL;
	int status = conversation_pam(2, msgs2, &resp, &ch);
	CHECK(status == PAM_CONV_ERR, "lock screen gone: status %d", status);
	CHECK(resp == NULL, "lock screen gone: responses");
	status = conversation_pam(1, msgs, &resp, &ch);
	CHECK(status == PAM_CONV_ERR, "lock screen gone: status %d", status);
	close(fds[0]);
	close(fds[1]);
}

static void test_no_messages(void) {
	struct conversation_channel ch = { .fd = -1 };
	struct pam_response *resp = NULL;
	CHECK(conversation_pam(0, NULL, &resp, &ch) == PAM_CONV_ERR, "no messages accepted");
}

static void test_parse(void) {
	unsigned char buf[32] = { 'M' };
	int32_t number = PAM_TEXT_INFO;
	uint32_t len = 3;
	memcpy(buf + 1, &number, sizeof number);
	memcpy(buf + 5, &len, sizeof len);
	memcpy(buf + 9, "abcR", 4);
	char type;
	int32_t got_number;
	const unsigned char *text;
	uint32_t text_len;
	size_t size;
	CHECK(conversation_parse_record(buf, 5, &type, &got_number, &text, &text_len, &size) == 0,
		"partial header parsed");
	CHECK(conversation_parse_record(buf, 11, &type, &got_number, &text, &text_len, &size) == 0,
		"partial text parsed");
	CHECK(conversation_parse_record(buf, 13, &type, &got_number, &text, &text_len, &size) == 1
		&& type == 'M' && got_number == PAM_TEXT_INFO && text_len == 3 && size == 12
		&& memcmp(text, "abc", 3) == 0, "whole record not parsed");
	buf[0] = 'X';
	CHECK(conversation_parse_record(buf, 13, &type, &got_number, &text, &text_len, &size) < 0,
		"unknown record type parsed");
	buf[0] = 'Q';
	len = CONVERSATION_MAX_TEXT + 1;
	memcpy(buf + 5, &len, sizeof len);
	CHECK(conversation_parse_record(buf, 13, &type, &got_number, &text, &text_len, &size) < 0,
		"oversized record parsed");
}

int main(void) {
	test_bundle();
	test_unknown_style();
	test_lock_screen_gone();
	test_no_messages();
	test_parse();
	if(failures) {
		fprintf(stderr, "%d failures\n", failures);
		return 1;
	}
	printf("ok\n");
	return 0;
}
