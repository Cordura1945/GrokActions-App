/* install: a small stand-in for BSD/GNU install, for makefiles (FFmpeg's
 * "make install") on a device that has none.
 *   install [-cpsCv] [-m mode] [-o owner] [-g group] src dest
 *   install [...] src... dir
 *   install -d [-m mode] dir...
 * -o/-g are accepted and ignored (one user here); -s is accepted and does
 * not strip (a note goes to stderr so it is not a silent skip).
 * Build: cc -w -O1 install.c -o install
 */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

static int mkpath(const char *p, mode_t m) {
  char b[4096]; size_t n = strlen(p);
  if (n >= sizeof b) { errno = ENAMETOOLONG; return -1; }
  memcpy(b, p, n + 1);
  for (char *s = b + 1; *s; s++)
    if (*s == '/') { *s = 0; if (mkdir(b, 0755) < 0 && errno != EEXIST) return -1; *s = '/'; }
  if (mkdir(b, m) < 0 && errno != EEXIST) return -1;
  return chmod(b, m);
}

static int copy(const char *src, const char *dst, mode_t m, int keep) {
  struct stat st;
  int in = open(src, O_RDONLY);
  if (in < 0 || fstat(in, &st) < 0) { fprintf(stderr, "install: %s: %s\n", src, strerror(errno)); if (in >= 0) close(in); return 1; }
  if (S_ISDIR(st.st_mode)) { fprintf(stderr, "install: %s: is a directory\n", src); close(in); return 1; }
  char tmp[4200]; snprintf(tmp, sizeof tmp, "%s.inst%d", dst, (int)getpid());
  int out = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (out < 0) { fprintf(stderr, "install: %s: %s\n", dst, strerror(errno)); close(in); return 1; }
  char buf[65536]; ssize_t r;
  while ((r = read(in, buf, sizeof buf)) > 0)
    for (ssize_t o = 0; o < r;) { ssize_t w = write(out, buf + o, r - o); if (w < 0) { if (errno == EINTR) continue; goto fail; } o += w; }
  if (r < 0) goto fail;
  close(in);
  if (fchmod(out, m) < 0 || close(out) < 0) { out = -1; goto fail2; }
  if (keep) { struct timeval tv[2] = {{st.st_atime, 0}, {st.st_mtime, 0}}; utimes(tmp, tv); }
  if (rename(tmp, dst) < 0) goto fail2;
  return 0;
fail:
  close(in); close(out);
fail2:
  fprintf(stderr, "install: %s: %s\n", dst, strerror(errno)); unlink(tmp); return 1;
}

int main(int argc, char **argv) {
  mode_t m = 0755; int dirs = 0, keep = 0, verbose = 0, strip = 0, c;
  while ((c = getopt(argc, argv, "cCpsvdbm:o:g:")) != -1)
    switch (c) {
    case 'd': dirs = 1; break;
    case 'p': keep = 1; break;
    case 's': strip = 1; break;
    case 'v': verbose = 1; break;
    case 'm': { char *e; m = (mode_t)strtol(optarg, &e, 8);
                if (*e) { fprintf(stderr, "install: mode %s: only octal modes are supported\n", optarg); return 1; } break; }
    case 'c': case 'C': case 'b': case 'o': case 'g': break;
    default: fprintf(stderr, "usage: install [-cps] [-m mode] src dest | src... dir | -d dir...\n"); return 1;
    }
  argc -= optind; argv += optind;
  if (strip) fprintf(stderr, "install: note: -s given, files are copied without stripping\n");
  int rc = 0;
  if (dirs) {
    if (argc < 1) { fprintf(stderr, "install: -d needs a directory\n"); return 1; }
    for (int i = 0; i < argc; i++)
      if (mkpath(argv[i], m) < 0) { fprintf(stderr, "install: %s: %s\n", argv[i], strerror(errno)); rc = 1; }
      else if (verbose) printf("install: created %s\n", argv[i]);
    return rc;
  }
  if (argc < 2) { fprintf(stderr, "install: need a source and a destination\n"); return 1; }
  const char *dest = argv[argc - 1]; struct stat st;
  int isdir = stat(dest, &st) == 0 && S_ISDIR(st.st_mode);
  if (argc > 2 && !isdir) { fprintf(stderr, "install: %s: not a directory\n", dest); return 1; }
  for (int i = 0; i < argc - 1; i++) {
    char to[4096];
    if (isdir) { const char *b = strrchr(argv[i], '/'); b = b ? b + 1 : argv[i]; snprintf(to, sizeof to, "%s/%s", dest, b); }
    else snprintf(to, sizeof to, "%s", dest);
    if (copy(argv[i], to, m, keep)) rc = 1;
    else if (verbose) printf("install: %s -> %s\n", argv[i], to);
  }
  return rc;
}
