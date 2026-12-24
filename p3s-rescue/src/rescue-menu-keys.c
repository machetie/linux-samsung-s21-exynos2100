/* SPDX-License-Identifier: GPL-2.0 */
/*
 * rescue-menu-keys - input front end for the p3s rescue boot menu.
 *
 * Reads gpio-keys evdev devices and the USB ACM serial line simultaneously.
 * Selection (first match wins):
 *   KEY_VOLUMEDOWN held at start        -> rescue (volume up and power held
 *                                          are ignored: power is held at power-on)
 *   EV_KEY press 114 (KEY_VOLUMEDOWN)   -> rescue (stay in initramfs)
 *   EV_KEY press 115 (KEY_VOLUMEUP)     -> rootfs
 *   EV_KEY press 116 (KEY_POWER)        -> rootfs
 *   serial line "telnet" + Enter        -> telnet
 *   serial line "rescue"/"ssh" + Enter  -> rescue
 *   serial line "rootfs"/"boot"/Enter   -> rootfs
 *   timeout                             -> rootfs (boot Debian p3s-root; 20 s rescue fallback)
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define MAX_FDS 64
#define MAX_LINE 128

static double now_s(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void feedback(const char *msg)
{
	fprintf(stderr, "rescue-menu: %s\n", msg);
	fflush(stderr);
	if (access("/dev/console", W_OK) == 0) {
		FILE *c = fopen("/dev/console", "w");

		if (c) {
			fprintf(c, "rescue-menu: %s\n", msg);
			fclose(c);
		}
	}
}

static char *trim(char *s)
{
	size_t n;
	char *p = s;

	while (*p == ' ' || *p == '\t')
		p++;
	n = strlen(p);
	while (n > 0 && (p[n - 1] == ' ' || p[n - 1] == '\t' ||
			 p[n - 1] == '\r' || p[n - 1] == '\n'))
		n--;
	p[n] = '\0';
	return p;
}

static int line_is(const char *line, const char *word)
{
	size_t i;

	if (strlen(line) != strlen(word))
		return 0;
	for (i = 0; word[i]; i++) {
		if (tolower((unsigned char)line[i]) !=
		    tolower((unsigned char)word[i]))
			return 0;
	}
	return 1;
}

static int voldown_held(int fd)
{
	unsigned char keys[KEY_MAX / 8 + 1];

	memset(keys, 0, sizeof(keys));
	if (ioctl(fd, EVIOCGKEY(sizeof(keys)), keys) < 0)
		return 0;
	return (keys[KEY_VOLUMEDOWN / 8] >> (KEY_VOLUMEDOWN % 8)) & 1;
}

int main(int argc, char **argv)
{
	double timeout = 5.0, drain = 0.4;
	const char *evdevs[MAX_FDS];
	const char *ttys[MAX_FDS];
	int nev = 0, ntt = 0, nfds = 0;
	int i, argi;
	int held = 0;

	for (argi = 1; argi < argc; argi++) {
		const char *a = argv[argi];

		if (!strcmp(a, "--timeout") && argi + 1 < argc) {
			timeout = atof(argv[++argi]);
		} else if (!strcmp(a, "--drain") && argi + 1 < argc) {
			drain = atof(argv[++argi]);
		} else if (!strcmp(a, "--tty") && argi + 1 < argc) {
			if (ntt < MAX_FDS)
				ttys[ntt++] = argv[++argi];
		} else if (a[0] == '-' && a[1]) {
			fprintf(stderr, "rescue-menu-keys: unknown option %s\n", a);
			return 2;
		} else if (nev < MAX_FDS) {
			evdevs[nev++] = a;
		}
	}
	if (timeout <= 0)
		timeout = 5.0;
	if (drain < 0)
		drain = 0;

	struct pollfd pfd[MAX_FDS];
	char kind[MAX_FDS];
	struct termios saved[MAX_FDS];
	int have_tc[MAX_FDS];

	char banner[512];
	int banner_len;

	banner_len = snprintf(banner, sizeof(banner),
		"p3s boot menu (timeout %.1fs)\r\n"
		"  default / timeout         : boot Debian rootfs (userdata p3s-root)\r\n"
		"  vol-up / power / 'rootfs' : boot Debian rootfs (userdata p3s-root)\r\n"
		"  hold vol-down or rescue   : rescue mode (stay in initramfs)\r\n"
		"  type telnet               : rescue + USB telnet (DEBUG)\r\n",
		timeout);
	if (banner_len < 0)
		banner_len = 0;
	if (banner_len >= (int)sizeof(banner))
		banner_len = (int)sizeof(banner) - 1;

	for (i = 0; i < ntt && nfds < MAX_FDS; i++) {
		int fd = open(ttys[i], O_RDWR | O_NONBLOCK);

		if (fd < 0)
			fd = open(ttys[i], O_RDONLY | O_NONBLOCK);
		if (fd < 0) {
			fprintf(stderr, "rescue-menu-keys: tty %s: %s\n",
				ttys[i], strerror(errno));
			continue;
		}
		have_tc[nfds] = 0;
		if (isatty(fd)) {
			struct termios t;

			if (tcgetattr(fd, &t) == 0) {
				saved[nfds] = t;
				cfmakeraw(&t);
				t.c_lflag &= ~(ECHO | ECHONL | ICANON | ISIG);
				tcsetattr(fd, TCSANOW, &t);
				tcflush(fd, TCIFLUSH);
				have_tc[nfds] = 1;
			}
			if (write(fd, banner, banner_len) < 0) {
				/* non-fatal */
			}
		}
		pfd[nfds].fd = fd;
		pfd[nfds].events = POLLIN;
		kind[nfds] = 't';
		nfds++;
	}
	for (i = 0; i < nev && nfds < MAX_FDS; i++) {
		int fd = open(evdevs[i], O_RDONLY | O_NONBLOCK);

		if (fd < 0) {
			fprintf(stderr, "rescue-menu-keys: evdev %s: %s\n",
				evdevs[i], strerror(errno));
			continue;
		}
		if (voldown_held(fd))
			held = 1;
		pfd[nfds].fd = fd;
		pfd[nfds].events = POLLIN;
		kind[nfds] = 'e';
		nfds++;
	}
	if (nfds == 0) {
		feedback("no input device opened; default rootfs");
		printf("rootfs\n");
		return 0;
	}

	double start = now_s();
	double drain_end = start + drain;
	double deadline = start + timeout;
	const char *mode = NULL;
	char line[MAX_LINE];
	int line_len = 0;

	if (held) {
		mode = "rescue";
		feedback("volume down held -> rescue (stay in initramfs)");
	}

	while (!mode) {
		double left = deadline - now_s();
		int wait_ms;
		int r;

		if (left <= 0)
			break;
		wait_ms = (int)(left * 1000.0) + 1;
		if (wait_ms > 250)
			wait_ms = 250;
		r = poll(pfd, nfds, wait_ms);
		if (r < 0) {
			if (errno == EINTR)
				continue;
			break;
		}
		if (r == 0)
			continue;
		for (i = 0; i < nfds && !mode; i++) {
			if (pfd[i].revents & (POLLHUP | POLLERR | POLLNVAL)) {
				if (!(pfd[i].revents & POLLIN)) {
					usleep(50000);
					continue;
				}
			}
			if (!(pfd[i].revents & POLLIN))
				continue;
			if (kind[i] == 'e') {
				struct input_event ev[64];
				ssize_t n;

				while (!mode &&
				       (n = read(pfd[i].fd, ev, sizeof(ev))) > 0) {
					size_t off;

					for (off = 0;
					     off + sizeof(ev[0]) <= (size_t)n;
					     off += sizeof(ev[0])) {
						struct input_event *e =
							(struct input_event *)
							((char *)ev + off);
						if (e->type != EV_KEY || e->value != 1)
							continue;
						if (e->code == 114) {
							mode = "rescue";
							feedback("volume down -> rescue (stay in initramfs)");
						} else if (e->code == 115) {
							mode = "rootfs";
							feedback("volume up -> boot rootfs");
						} else if (e->code == 116) {
							mode = "rootfs";
							feedback("power -> boot rootfs");
						}
						if (mode)
							break;
					}
				}
			} else {
				char buf[256];
				ssize_t n;

				while (!mode &&
				       (n = read(pfd[i].fd, buf, sizeof(buf))) > 0) {
					ssize_t k;

					for (k = 0; k < n && !mode; k++) {
						char c = buf[k];

						if (c == '\r' || c == '\n') {
							char *cmd;

							line[line_len] = '\0';
							cmd = trim(line);
							line_len = 0;
							if (now_s() < drain_end)
								continue;
							if (line_is(cmd, "telnet")) {
								mode = "telnet";
								feedback("serial 'telnet' -> telnet (USB only, explicit)");
							} else if (line_is(cmd, "rescue") ||
								   line_is(cmd, "ssh")) {
								mode = "rescue";
								feedback("serial 'rescue' -> rescue mode");
							} else if (line_is(cmd, "rootfs") ||
								   line_is(cmd, "boot") ||
								   cmd[0] == '\0') {
								mode = "rootfs";
								feedback("serial enter/rootfs -> boot rootfs");
							} else {
								char msg[160];

								snprintf(msg, sizeof(msg),
									"serial line '%s' ignored", cmd);
								feedback(msg);
							}
							if (mode)
								break;
							continue;
						}
						if (line_len < (int)sizeof(line) - 1)
							line[line_len++] = c;
					}
				}
			}
		}
	}

	for (i = 0; i < nfds; i++) {
		if (have_tc[i])
			tcsetattr(pfd[i].fd, TCSANOW, &saved[i]);
		close(pfd[i].fd);
	}

	if (!mode) {
		mode = "rootfs";
		feedback("timeout; default rootfs mode (boot userdata p3s-root)");
	}
	printf("%s\n", mode);
	return 0;
}
