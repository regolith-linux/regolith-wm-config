// The PAM side of the sway lock screen's conversation (see
// pam-conversation.h). This runs in a process forked from gtklock, so it
// uses nothing but the C library and PAM.

#define _GNU_SOURCE

#include <errno.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "pam-conversation.h"

static int send_all(int fd, const void *data, size_t len) {
	const char *p = data;
	while(len > 0) {
		ssize_t sent = send(fd, p, len, MSG_NOSIGNAL);
		if(sent < 0) {
			if(errno == EINTR) continue;
			return -1;
		}
		p += sent;
		len -= (size_t)sent;
	}
	return 0;
}

static int recv_all(int fd, void *data, size_t len) {
	char *p = data;
	while(len > 0) {
		ssize_t got = recv(fd, p, len, 0);
		if(got < 0 && errno == EINTR) continue;
		if(got <= 0) return -1;
		p += got;
		len -= (size_t)got;
	}
	return 0;
}

int conversation_send_record(int fd, char type, int32_t number, const char *text) {
	size_t len = text != NULL ? strlen(text) : 0;
	if(len > CONVERSATION_MAX_TEXT) len = CONVERSATION_MAX_TEXT;
	// One send for the whole record
	unsigned char *record = malloc(CONVERSATION_HEADER_SIZE + len);
	if(record == NULL) return -1;
	uint32_t text_len = (uint32_t)len;
	record[0] = (unsigned char)type;
	memcpy(record + 1, &number, sizeof number);
	memcpy(record + 5, &text_len, sizeof text_len);
	if(len > 0) memcpy(record + CONVERSATION_HEADER_SIZE, text, len);
	int status = send_all(fd, record, CONVERSATION_HEADER_SIZE + len);
	free(record);
	return status;
}

int conversation_send_answer(int fd, const char *answer) {
	size_t len = strlen(answer);
	if(len > CONVERSATION_MAX_TEXT) return -1;
	uint32_t answer_len = (uint32_t)len;
	if(send_all(fd, &answer_len, sizeof answer_len) != 0) return -1;
	return send_all(fd, answer, len);
}

int conversation_parse_record(const unsigned char *buf, size_t len, char *type,
		int32_t *number, const unsigned char **text, uint32_t *text_len, size_t *size) {
	if(len < CONVERSATION_HEADER_SIZE) return 0;
	switch(buf[0]) {
		case CONVERSATION_MESSAGE:
		case CONVERSATION_QUESTION:
		case CONVERSATION_RESULT:
			break;
		default:
			return -1;
	}
	uint32_t n;
	memcpy(number, buf + 1, sizeof *number);
	memcpy(&n, buf + 5, sizeof n);
	if(n > CONVERSATION_MAX_TEXT) return -1;
	if(len - CONVERSATION_HEADER_SIZE < n) return 0;
	*type = (char)buf[0];
	*text = buf + CONVERSATION_HEADER_SIZE;
	*text_len = n;
	*size = CONVERSATION_HEADER_SIZE + n;
	return 1;
}

// The lock screen's answer to the question just sent, or NULL
static char *receive_answer(int fd) {
	uint32_t len;
	if(recv_all(fd, &len, sizeof len) != 0 || len > CONVERSATION_MAX_TEXT) return NULL;
	char *answer = malloc((size_t)len + 1);
	if(answer == NULL) return NULL;
	if(recv_all(fd, answer, len) != 0) {
		free(answer);
		return NULL;
	}
	answer[len] = '\0';
	return answer;
}

static void free_responses(struct pam_response *responses, int count) {
	for(int i = 0; i < count; ++i) {
		if(responses[i].resp == NULL) continue;
		explicit_bzero(responses[i].resp, strlen(responses[i].resp));
		free(responses[i].resp);
	}
	free(responses);
}

int conversation_pam(int num_msg, const struct pam_message **msg,
		struct pam_response **resp, void *appdata_ptr) {
	struct conversation_channel *channel = appdata_ptr;
	*resp = NULL;
	if(num_msg <= 0 || num_msg > PAM_MAX_NUM_MSG) return PAM_CONV_ERR;

	struct pam_response *responses = calloc((size_t)num_msg, sizeof *responses);
	if(responses == NULL) return PAM_BUF_ERR;
	for(int i = 0; i < num_msg; ++i) {
		int style = msg[i]->msg_style;
		const char *text = msg[i]->msg != NULL ? msg[i]->msg : "";
		int question;
		switch(style) {
			case PAM_PROMPT_ECHO_OFF:
			case PAM_PROMPT_ECHO_ON:
				question = 1;
				break;
			case PAM_ERROR_MSG:
			case PAM_TEXT_INFO:
				question = 0;
				break;
			default:
				// The lock screen understands the four standard styles
				// only: the call fails here, what came before it having
				// been shown, and the answers already given are dropped
				goto failed;
		}
		if(conversation_send_record(channel->fd,
				question ? CONVERSATION_QUESTION : CONVERSATION_MESSAGE, style, text) != 0)
			goto failed;
		if(style == PAM_ERROR_MSG) ++channel->errors;
		if(question && (responses[i].resp = receive_answer(channel->fd)) == NULL)
			goto failed;
	}
	*resp = responses;
	return PAM_SUCCESS;

failed:
	free_responses(responses, num_msg);
	return PAM_CONV_ERR;
}

int conversation_account_refuses(int status, int explained) {
	switch(status) {
		case PAM_SUCCESS:
			return 0;
		case PAM_ACCT_EXPIRED:     // pam_unix: the account's expiry date has passed
		case PAM_AUTHTOK_EXPIRED:  // pam_unix: the password expired, and its inactivity period too
		case PAM_NEW_AUTHTOK_REQD: // pam_unix: a new password is required
		case PAM_PERM_DENIED:      // pam_access, pam_time: not allowed from here or now
			return 1;
		default:
			// Debian's common-account turns pam_unix's refusals into
			// pam_deny's PAM_AUTH_ERR, after pam_unix has said why
			return explained;
	}
}

int conversation_run(const char *service, int fd) {
	int status = PAM_USER_UNKNOWN;
	struct passwd *pwd = getpwuid(getuid());
	if(pwd != NULL) {
		struct conversation_channel channel = { .fd = fd, .errors = 0 };
		struct pam_conv conv = { conversation_pam, &channel };
		pam_handle_t *handle = NULL;
		status = pam_start(service, pwd->pw_name, &conv, &handle);
		if(status == PAM_SUCCESS) {
			status = pam_authenticate(handle, 0);
			// The account check, once the user is authenticated (see
			// conversation_account_refuses): an account policy's refusal
			// keeps the session locked, and a demand to change the
			// password is one, as the lock screen changes no passwords.
			// Any other failure opens the session, as gtklock's own check
			// (which asks no account check) would, with a warning.
			if(status == PAM_SUCCESS) {
				int errors = channel.errors;
				int account = pam_acct_mgmt(handle, 0);
				if(conversation_account_refuses(account, channel.errors != errors)) {
					status = account;
				} else if(account != PAM_SUCCESS) {
					fprintf(stderr, "pam-conversation: the account check of the %s PAM service failed"
						" (%s) without a reason, as a service without account rules does where"
						" the \"other\" service is pam_deny: unlocking, as gtklock does\n",
						service, pam_strerror(handle, account));
				}
			}
			if(status == PAM_SUCCESS) pam_setcred(handle, PAM_REFRESH_CRED);
			pam_end(handle, status);
		} else if(handle != NULL) {
			pam_end(handle, status);
		}
	}
	conversation_send_record(fd, CONVERSATION_RESULT, status, NULL);
	return status;
}
