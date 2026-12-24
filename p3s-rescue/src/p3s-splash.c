// SPDX-License-Identifier: GPL-2.0
/*
 * p3s-splash - boot animation on /dev/fb0 instead of console text.
 *
 * systemd hangs tty1 up before a session starts (TTYVHangup), after which every
 * ioctl on an open fd returns EIO: it is reopened through a kept /dev fd.
 *
 * Ends on: a session taking tty1 (VT_PROCESS, 2 s later, VT mode left alone),
 * SIGTERM (at once, mode left alone), SIGUSR1/SIGINT or 30 s (text console
 * back). Any error at start: exit 0 without touching the screen.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "logo_path.h"

#define FPS		30
#define NSEC		1000000000LL
#define TIMEOUT_NS	(30 * NSEC)
#define LINGER_NS	(2 * NSEC)

/* sweep: everything repeats with SWEEP_PERIOD once t >= SWEEP_FIRST */
#define SWEEP_PERIOD	1.8
#define SWEEP_FIRST	0.45
#define SWEEP_PASS	1.4
#define SWEEP_FADE	0.45
#define SWEEP_BASE	172.0
#define SWEEP_PEAK	252.0
/* draw: breathing repeats with BREATH_PERIOD once t >= DRAW_FILLED */
#define DRAW_TIME	1.2
#define DRAW_FILL_AT	1.05
#define DRAW_FILLED	1.65
#define BREATH_PERIOD	2.6
#define BREATH_HIGH	238.0
#define BREATH_LOW	168.0

#define TAU		6.28318530717958647692
#define NPTS		((int)(sizeof(logo_path) / sizeof(logo_path[0])))

enum style { STYLE_SWEEP, STYLE_DRAW };

struct scene {
	enum style style;
	int width, height, stride;
	/* rows of the screen the animation can ever touch */
	int top, rows;
	/* mark box, x/y on screen; bw * bh masks */
	int bx, by, bw, bh;
	uint8_t *fill;		/* coverage of the mark */
	uint8_t *line;		/* draw: coverage of the outline */
	uint16_t *pos;		/* sweep: band coordinate; draw: arc position */
	uint32_t *lut;		/* sweep: level by band coordinate, 8.8 */
	int nlut;
	/* sweep: the gliding line */
	double track_w, seg_w, thick, line_y;
};

/* ---- maths ------------------------------------------------------------- */

static double clamp01(double v)
{
	return v < 0 ? 0 : v > 1 ? 1 : v;
}

static double smooth(double v)
{
	v = clamp01(v);
	return v * v * v * (v * (v * 6 - 15) + 10);
}

/* Time of the next frame after "now": whole frames from start, late ones skip. */
static int64_t next_frame(int64_t start, int64_t now)
{
	int64_t n = (now - start) * FPS / NSEC + 1;
	int64_t t = start + (n * NSEC + FPS - 1) / FPS;

	return t > now ? t : start + ((n + 1) * NSEC + FPS - 1) / FPS;
}

/* 8x8 ordered dither; fixed in space, so a still picture never shimmers. */
static const uint8_t bayer[8][8] = {
	{  0, 32,  8, 40,  2, 34, 10, 42 }, { 48, 16, 56, 24, 50, 18, 58, 26 },
	{ 12, 44,  4, 36, 14, 46,  6, 38 }, { 60, 28, 52, 20, 62, 30, 54, 22 },
	{  3, 35, 11, 43,  1, 33,  9, 41 }, { 51, 19, 59, 27, 49, 17, 57, 25 },
	{ 15, 47,  7, 39, 13, 45,  5, 37 }, { 63, 31, 55, 23, 61, 29, 53, 21 },
};

/* level is 8.8 fixed point, 0..255*256 */
static inline uint32_t grey(uint32_t level, int x, int y)
{
	return ((level + bayer[y & 7][x & 7] * 4u + 2u) >> 8) * 0x010101u;
}

/* ---- masks ------------------------------------------------------------- */

static int cmp_double(const void *a, const void *b)
{
	double d = *(const double *)a - *(const double *)b;

	return d < 0 ? -1 : d > 0;
}

/* Even-odd fill: 16 sample rows per pixel, exact coverage along x. */
static int fill_mask(uint8_t *mask, int w, int h, double (*p)[2])
{
	float *acc = malloc(w * sizeof(*acc));
	static double cross[NPTS];
	int x, y, s, i, n;

	if (!acc)
		return -1;
	for (y = 0; y < h; y++) {
		memset(acc, 0, w * sizeof(*acc));
		for (s = 0; s < 16; s++) {
			double sy = y + (s + 0.5) / 16;

			for (i = 0, n = 0; i < NPTS; i++) {
				double *a = p[i], *b = p[(i + 1) % NPTS];

				if ((a[1] <= sy) != (b[1] <= sy))
					cross[n++] = a[0] + (sy - a[1]) *
						(b[0] - a[0]) / (b[1] - a[1]);
			}
			qsort(cross, n, sizeof(*cross), cmp_double);
			for (i = 0; i + 1 < n; i += 2) {
				double l = cross[i], r = cross[i + 1];

				for (x = (int)l; x < w && x < r; x++) {
					double c = fmin(r, x + 1) - fmax(l, x);

					if (x >= 0 && c > 0)
						acc[x] += c / 16;
				}
			}
		}
		for (x = 0; x < w; x++)
			mask[y * w + x] = (uint8_t)(clamp01(acc[x]) * 255 + 0.5);
	}
	free(acc);
	return 0;
}

/*
 * Outline of width "lw" with round joins. pos is the arc distance from the
 * apex along the shorter way (0..65535), so it draws down both sides at once.
 */
static int line_mask(uint8_t *mask, uint16_t *pos, int w, int h,
		     double (*p)[2], double lw)
{
	float *best = malloc((size_t)w * h * sizeof(*best));
	double total = 0, run = 0;
	int i, x, y, reach = (int)(lw / 2) + 2;

	if (!best)
		return -1;
	for (i = 0; i < w * h; i++)
		best[i] = 1e9f;
	for (i = 0; i < NPTS; i++)
		total += hypot(p[(i + 1) % NPTS][0] - p[i][0],
			       p[(i + 1) % NPTS][1] - p[i][1]);
	for (i = 0; i < NPTS; i++) {
		double *a = p[i], *b = p[(i + 1) % NPTS];
		double dx = b[0] - a[0], dy = b[1] - a[1];
		double len = hypot(dx, dy);
		int x0 = (int)fmin(a[0], b[0]) - reach, x1 = (int)fmax(a[0], b[0]) + reach;
		int y0 = (int)fmin(a[1], b[1]) - reach, y1 = (int)fmax(a[1], b[1]) + reach;

		for (y = y0 < 0 ? 0 : y0; y <= y1 && y < h; y++) {
			for (x = x0 < 0 ? 0 : x0; x <= x1 && x < w; x++) {
				double px = x + 0.5 - a[0], py = y + 0.5 - a[1];
				double u = len > 0 ? clamp01((px * dx + py * dy) / (len * len)) : 0;
				double d = hypot(px - u * dx, py - u * dy);
				double s;

				if (d >= best[y * w + x])
					continue;
				best[y * w + x] = d;
				s = run + u * len;
				s = fmin(s, total - s) / (total / 2);
				pos[y * w + x] = (uint16_t)(clamp01(s) * 65535);
				mask[y * w + x] = (uint8_t)(clamp01(lw / 2 + 0.5 - d) * 255 + 0.5);
			}
		}
		run += len;
	}
	free(best);
	return 0;
}

static int scene_init(struct scene *s, enum style style, int width, int height,
		      int stride)
{
	static double pts[NPTS][2];
	double unit, size, scale, ox, oy, pad;
	int i, x, y, bottom;

	if (width < 64 || height < 64 || width > 8192 || height > 8192 ||
	    stride < width * 4 || stride > 8192 * 4)
		return -1;
	memset(s, 0, sizeof(*s));
	s->style = style;
	s->width = width;
	s->height = height;
	s->stride = stride;

	unit = fmin(width, height * 9 / 20.0);
	size = unit * 0.36;			/* height of the mark */
	scale = size / LOGO_H;
	pad = ceil(unit * 0.008) + 2;
	ox = width / 2.0 - LOGO_W * scale / 2;
	oy = height * 0.40 - size / 2;
	s->bx = (int)floor(ox - pad);
	s->by = (int)floor(oy - pad);
	s->bw = (int)ceil(ox + LOGO_W * scale + pad) - s->bx;
	s->bh = (int)ceil(oy + size + pad) - s->by;
	if (s->bx < 0 || s->by < 0 || s->bx + s->bw > width || s->by + s->bh > height)
		return -1;
	for (i = 0; i < NPTS; i++) {
		pts[i][0] = (logo_path[i][0] - LOGO_X0) * scale + ox - s->bx;
		pts[i][1] = (logo_path[i][1] - LOGO_Y0) * scale + oy - s->by;
	}

	s->track_w = unit * 0.20;
	s->seg_w = unit * 0.072;
	s->thick = fmax(unit * 0.0048, 2);
	s->line_y = oy + size + unit * 0.135;

	s->top = s->by;
	bottom = s->by + s->bh;
	if (style == STYLE_SWEEP)
		bottom = (int)ceil(s->line_y + s->thick) + 2;
	if (bottom > height)
		return -1;
	s->rows = bottom - s->top;

	s->fill = calloc(s->bw, s->bh);
	s->pos = calloc((size_t)s->bw * s->bh, sizeof(*s->pos));
	if (!s->fill || !s->pos || fill_mask(s->fill, s->bw, s->bh, pts))
		return -1;

	if (style == STYLE_DRAW) {
		s->line = calloc(s->bw, s->bh);
		if (!s->line || line_mask(s->line, s->pos, s->bw, s->bh, pts,
					  fmax(unit * 0.0045, 1.5)))
			return -1;
	} else {
		/* band coordinate in half pixels, tilted 20 degrees */
		double c = cos(TAU / 18), n = sin(TAU / 18);

		for (y = 0; y < s->bh; y++)
			for (x = 0; x < s->bw; x++)
				s->pos[y * s->bw + x] =
					(uint16_t)((x * c + y * n) * 2 + 0.5);
		s->nlut = (int)((s->bw * c + s->bh * n) * 2) + 2;
		s->lut = malloc(s->nlut * sizeof(*s->lut));
		if (!s->lut)
			return -1;
	}
	return 0;
}

/* ---- frames: a pure function of the time since the start --------------- */

/* "buf" holds s->rows rows of the screen, starting at row s->top. */
static uint32_t *row_at(const struct scene *s, uint8_t *buf, int y)
{
	return (uint32_t *)(buf + (size_t)(y - s->top) * s->stride);
}

static void render_sweep(struct scene *s, uint8_t *buf, double t)
{
	double intro = smooth(t / SWEEP_FADE);
	double unit = s->seg_w / 0.072;
	double half = unit * 0.36 * 0.38;	/* half width of the band */
	double span = (s->nlut - 2) / 2.0;
	double phase = fmod(t - SWEEP_FIRST, SWEEP_PERIOD) / SWEEP_PASS;
	double centre = -2 * half, x, mid, y0, y1;
	int i, px, py;

	if (t >= SWEEP_FIRST && phase < 1) {
		/* mostly eased, never quite stopping at the ends */
		double e = 0.5 * phase + 0.5 * (0.5 - 0.5 * cos(TAU / 2 * phase));

		centre = -half + (span + 2 * half) * e;
	}
	for (i = 0; i < s->nlut; i++) {
		double d = fabs(i / 2.0 - centre) / half;
		double w = d < 1 ? 0.5 + 0.5 * cos(TAU / 2 * d) : 0;

		w *= 0.6 + 0.4 * w;	/* softer foot, no visible edge */

		s->lut[i] = (uint32_t)((SWEEP_BASE + (SWEEP_PEAK - SWEEP_BASE) * w) *
				       intro * 256);
	}
	for (py = 0; py < s->bh; py++) {
		uint32_t *out = row_at(s, buf, s->by + py) + s->bx;
		const uint8_t *cov = s->fill + py * s->bw;
		const uint16_t *pos = s->pos + py * s->bw;

		for (px = 0; px < s->bw; px++)
			out[px] = cov[px] ? grey(s->lut[pos[px]] * cov[px] / 255,
						 s->bx + px, s->by + py) : 0;
	}

	/* the gliding line: dim track, bright segment, sub-pixel position */
	x = s->width / 2.0;
	mid = x - cos(TAU * t / SWEEP_PERIOD) * (s->track_w - s->seg_w) / 2;
	y0 = s->line_y - s->thick / 2;
	y1 = s->line_y + s->thick / 2;
	for (py = (int)y0 - 1; py <= (int)y1 + 1; py++) {
		uint32_t *out = row_at(s, buf, py);

		for (px = (int)(x - s->track_w / 2) - 2;
		     px <= (int)(x + s->track_w / 2) + 2; px++) {
			double cx = px + 0.5, cy = py + 0.5, r = s->thick / 2;
			/* distance to a capsule, then coverage */
			double tx = fmax(fabs(cx - x) - (s->track_w / 2 - r), 0);
			double sx = fmax(fabs(cx - mid) - (s->seg_w / 2 - r), 0);
			double dy = cy - s->line_y;
			double track = clamp01(r + 0.5 - sqrt(tx * tx + dy * dy));
			double seg = clamp01(r + 0.5 - sqrt(sx * sx + dy * dy));
			double v = fmax(track * 42, seg * 215);

			out[px] = grey((uint32_t)(v * intro * 256), px, py);
		}
	}
}

static void render_draw(struct scene *s, uint8_t *buf, double t)
{
	const double soft = 0.14;	/* length of the fading pen tip */
	double p = clamp01(t / DRAW_TIME);
	double head = (0.35 * p + 0.65 * (0.5 - 0.5 * cos(TAU / 2 * p))) * (1 + soft);
	double filled = smooth((t - DRAW_FILL_AT) / (DRAW_FILLED - DRAW_FILL_AT));
	double level = BREATH_HIGH, line_level;
	uint32_t fill_level;
	int px, py;

	if (t > DRAW_FILLED)
		level -= (BREATH_HIGH - BREATH_LOW) *
			 (0.5 - 0.5 * cos(TAU * (t - DRAW_FILLED) / BREATH_PERIOD));
	fill_level = (uint32_t)(level * filled * 256);
	line_level = 255 * 256.0 * (1 - filled) * smooth(t / 0.2);

	for (py = 0; py < s->bh; py++) {
		uint32_t *out = row_at(s, buf, s->by + py) + s->bx;
		const uint8_t *cov = s->fill + py * s->bw;
		const uint8_t *line = s->line + py * s->bw;
		const uint16_t *pos = s->pos + py * s->bw;

		for (px = 0; px < s->bw; px++) {
			uint32_t v = cov[px] ? fill_level * cov[px] / 255 : 0;

			if (line[px] && line_level > 0) {
				double a = clamp01((head - pos[px] / 65535.0) / soft);
				uint32_t l = (uint32_t)(a * a * (3 - 2 * a) *
							line_level * line[px] / 255);

				/* the outline melts into the fill */
				if (l > v)
					v = l;
			}
			out[px] = v ? grey(v, s->bx + px, s->by + py) : 0;
		}
	}
}

static void render(struct scene *s, uint8_t *buf, double t)
{
	if (s->style == STYLE_SWEEP)
		render_sweep(s, buf, t);
	else
		render_draw(s, buf, t);
}

/* ---- hardware ----------------------------------------------------------- */

#ifndef SPLASH_STUB
#define DEV_DIR		"/dev"
#define FB_PATH		"/dev/fb0"
#define RUN_DIR		"/run"
#define LIMIT_NS	TIMEOUT_NS

static int hw_geometry(int fb, int *w, int *h, int *stride)
{
	struct fb_var_screeninfo var;
	struct fb_fix_screeninfo fix;

	if (ioctl(fb, FBIOGET_VSCREENINFO, &var) ||
	    ioctl(fb, FBIOGET_FSCREENINFO, &fix) || var.bits_per_pixel != 32)
		return -1;
	*w = var.xres;
	*h = var.yres;
	*stride = fix.line_length;
	return 0;
}

/* relative to the /dev fd, which follows the mount across switch_root */
static int hw_open_tty(int dev)
{
	return openat(dev, "tty1", O_RDWR | O_NOCTTY | O_CLOEXEC);
}

static int hw_kd_get(int tty, int *mode)
{
	return ioctl(tty, KDGETMODE, mode);
}

static int hw_kd_set(int tty, int mode)
{
	return ioctl(tty, KDSETMODE, mode);
}

static int hw_vt_process(int tty, int *process)
{
	struct vt_mode vt;

	if (ioctl(tty, VT_GETMODE, &vt))
		return -1;
	*process = vt.mode == VT_PROCESS;
	return 0;
}

static ssize_t hw_write(int fb, const void *p, size_t n, off_t off)
{
	return pwrite(fb, p, n, off);
}
#else
#include "stub_hw.h"
#endif

static int write_all(int fb, const uint8_t *p, size_t n, off_t off)
{
	while (n) {
		ssize_t done = hw_write(fb, p, n, off);

		if (done < 0 && errno == EINTR)
			continue;
		if (done <= 0)
			return -1;
		p += done;
		off += done;
		n -= done;
	}
	return 0;
}

static int clear_screen(const struct scene *s, int fb)
{
	uint8_t *black = calloc(s->height, s->stride);
	int err;

	if (!black)
		return -1;
	err = write_all(fb, black, (size_t)s->height * s->stride, 0);
	free(black);
	return err;
}

/* Write the band of rows that differ from what is on screen. */
static int present(const struct scene *s, int fb, const uint8_t *cur,
		   uint8_t *shown, int all)
{
	int first = 0, last = s->rows - 1;
	size_t n;

	if (!all) {
		while (first <= last && !memcmp(cur + (size_t)first * s->stride,
						shown + (size_t)first * s->stride,
						s->stride))
			first++;
		while (last > first && !memcmp(cur + (size_t)last * s->stride,
					       shown + (size_t)last * s->stride,
					       s->stride))
			last--;
		if (first > last)
			return 0;
	}
	n = (size_t)(last - first + 1) * s->stride;
	if (write_all(fb, cur + (size_t)first * s->stride, n,
		      (off_t)(s->top + first) * s->stride))
		return -1;
	memcpy(shown + (size_t)first * s->stride, cur + (size_t)first * s->stride, n);
	return 0;
}

static int64_t now_ns(void)
{
	struct timespec ts;

	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec * NSEC + ts.tv_nsec;
}

static void tty_puts(int tty, const char *text)
{
	if (write(tty, text, strlen(text)) < 0)
		return;		/* cosmetic only */
}

/*
 * Who has the VT and in which mode. After a hangup the fd only gives EIO, so
 * open tty1 again. -1: unknown right now, the caller must leave things alone.
 */
static int vt_state(int dev, int *tty, int *process, int *mode)
{
	int again;

	for (again = 0; again < 2; again++) {
		if (*tty >= 0) {
			if (!hw_vt_process(*tty, process) && !hw_kd_get(*tty, mode))
				return 0;
			if (errno != EIO)
				return -1;
			close(*tty);
		}
		*tty = hw_open_tty(dev);
	}
	return -1;
}

/* Text mode and cursor back, unless a session owns the VT. */
static void text_console(int dev, int *tty)
{
	const struct timespec pause = { 0, NSEC / 20 };
	int i, process, mode;

	/* half a second covers a hangup that is still in progress */
	for (i = 0; i < 10; i++) {
		if (!vt_state(dev, tty, &process, &mode)) {
			if (process)
				return;
			if (!hw_kd_set(*tty, KD_TEXT)) {
				tty_puts(*tty, "\033[?25h");
				return;
			}
		}
		nanosleep(&pause, NULL);
	}
}

static int pid_write(int dir)
{
	char text[24];
	int fd, n, ok;

	fd = openat(dir, "p3s-splash.pid", O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
	if (fd < 0)
		return -1;
	n = snprintf(text, sizeof(text), "%d\n", (int)getpid());
	ok = write(fd, text, n) == n;
	close(fd);
	return ok ? 0 : -1;
}

static void run(enum style style)
{
	struct scene s;
	sigset_t set;
	uint8_t *cur, *shown;
	int fb, tty, dev, dir, w, h, stride, mode, process, redraw = 1;
	int64_t start = now_ns(), leave = 0;

	sigemptyset(&set);
	sigaddset(&set, SIGTERM);
	sigaddset(&set, SIGUSR1);
	sigaddset(&set, SIGINT);
	sigprocmask(SIG_BLOCK, &set, NULL);
	signal(SIGHUP, SIG_IGN);
	signal(SIGPIPE, SIG_IGN);

	/* everything that needs a path or memory, before the screen changes */
	fb = open(FB_PATH, O_RDWR | O_CLOEXEC);
	if (fb < 0 || hw_geometry(fb, &w, &h, &stride) ||
	    scene_init(&s, style, w, h, stride))
		return;
	cur = calloc(s.rows, s.stride);
	shown = calloc(s.rows, s.stride);
	dev = open(DEV_DIR, O_PATH | O_DIRECTORY | O_CLOEXEC);
	tty = dev < 0 ? -1 : hw_open_tty(dev);
	if (!cur || !shown || tty < 0 || hw_kd_get(tty, &mode) ||
	    hw_vt_process(tty, &process) || process)
		return;
	dir = open(RUN_DIR, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (dir >= 0)
		pid_write(dir);		/* not fatal: the timeout still ends us */

	tty_puts(tty, "\033[2J\033[H\033[?25l");
	if (hw_kd_set(tty, KD_GRAPHICS))
		goto text;

	/* the animation clock starts with the first visible frame */
	start = now_ns();
	for (;;) {
		struct timespec wait = { 0, 0 };
		int64_t now = now_ns(), due;
		int sig, known;

		sig = sigtimedwait(&set, NULL, &wait);
		if (sig == SIGTERM)
			goto out;
		if (sig > 0)
			goto text;

		known = !vt_state(dev, &tty, &process, &mode);
		if (known && process && !leave)
			leave = now + LINGER_NS;	/* never touch the VT again */
		if (leave && now >= leave)
			goto out;
		if (!leave && now - start >= LIMIT_NS)
			goto text;

		if (known && mode != KD_GRAPHICS) {
			/* a session that gave the VT back wants its text */
			if (leave)
				goto out;
			if (hw_kd_set(tty, KD_GRAPHICS))
				known = 0;	/* hung up just now: next frame */
			redraw = 1;
		}
		/* between a hangup and the reopen the owner is unknown: wait */
		if (!known)
			goto sleep;
		if (redraw && clear_screen(&s, fb))
			goto text;
		render(&s, cur, (now - start) / (double)NSEC);
		if (present(&s, fb, cur, shown, redraw))
			goto text;
		redraw = 0;
sleep:
		now = now_ns();
		due = next_frame(start, now) - now;
		wait.tv_sec = due / NSEC;
		wait.tv_nsec = due % NSEC;
		sig = sigtimedwait(&set, NULL, &wait);
		if (sig == SIGTERM)
			goto out;
		if (sig > 0)
			goto text;
	}
text:
	if (!leave)
		text_console(dev, &tty);
out:
	if (dir >= 0)
		unlinkat(dir, "p3s-splash.pid", 0);
}

/* ---- host mode ---------------------------------------------------------- */

/* PPM frames into a directory, or one PPM stream on stdout for "-". */
static int dump(enum style style, const char *dir, int frames, int w, int h)
{
	struct scene s;
	uint8_t *buf, *rgb;
	FILE *f = stdout;
	int i, x, y;

	if (scene_init(&s, style, w, h, w * 4))
		return 1;
	buf = calloc(s.rows, s.stride);
	rgb = calloc(w, 3);
	if (!buf || !rgb)
		return 1;
	for (i = 0; i < frames; i++) {
		render(&s, buf, (double)i / FPS);
		if (strcmp(dir, "-")) {
			char path[4096];

			snprintf(path, sizeof(path), "%s/frame%04d.ppm", dir, i);
			f = fopen(path, "wb");
			if (!f) {
				perror(path);
				return 1;
			}
		}
		fprintf(f, "P6\n%d %d\n255\n", w, h);
		for (y = 0; y < h; y++) {
			const uint32_t *in = y >= s.top && y < s.top + s.rows ?
					     row_at(&s, buf, y) : NULL;

			for (x = 0; x < w; x++) {
				uint32_t v = in ? in[x] : 0;

				rgb[3 * x] = v >> 16;
				rgb[3 * x + 1] = v >> 8;
				rgb[3 * x + 2] = v;
			}
			if (fwrite(rgb, 3, w, f) != (size_t)w)
				return 1;
		}
		if (f != stdout && fclose(f))
			return 1;
	}
	return fflush(stdout) ? 1 : 0;
}

int main(int argc, char **argv)
{
	enum style style = STYLE_DRAW;
	const char *out = NULL;
	int frames = 180, w = 1440, h = 3200, i, bad = 0;

	for (i = 1; i < argc; i++) {
		const char *a = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;

		if (!strcmp(a, "--style") && v && !strcmp(v, "sweep"))
			style = STYLE_SWEEP, i++;
		else if (!strcmp(a, "--style") && v && !strcmp(v, "draw"))
			style = STYLE_DRAW, i++;
		else if (!strcmp(a, "--dump") && v)
			out = v, i++;
		else if (!strcmp(a, "--frames") && v)
			frames = atoi(v), i++;
		else if (!strcmp(a, "--size") && v && sscanf(v, "%dx%d", &w, &h) == 2)
			i++;
		else
			bad = 1;
	}
	if (bad) {
		fprintf(stderr, "usage: p3s-splash [--style draw|sweep] "
				"[--dump DIR|- [--frames N] [--size WxH]]\n");
		return out ? 2 : 0;	/* at boot every error is silent success */
	}
	if (out)
		return dump(style, out, frames, w, h);
	/* systemd spares processes marked like this when it kills the initramfs */
	if (argc > 0 && argv[0][0])
		argv[0][0] = '@';
	run(style);
	return 0;
}
