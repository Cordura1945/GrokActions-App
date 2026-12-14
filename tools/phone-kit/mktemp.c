/* Small mktemp for Henge's toolkit: honors templates, -d, -u, -q, -t, -p. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <sys/stat.h>

static const char cs[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";

int main(int argc, char **argv) {
    int dir = 0, dry = 0, quiet = 0, i;
    const char *prefix = NULL, *pdir = NULL, *tmpl = NULL;
    for (i = 1; i < argc; i++) {
        char *a = argv[i];
        if (!strcmp(a, "--")) { if (i + 1 < argc) tmpl = argv[++i]; break; }
        if (!strcmp(a, "--directory")) { dir = 1; continue; }
        if (!strcmp(a, "--dry-run")) { dry = 1; continue; }
        if (!strcmp(a, "--quiet")) { quiet = 1; continue; }
        if (!strncmp(a, "--tmpdir", 8)) { pdir = a[8] == '=' ? a + 9 : getenv("TMPDIR"); if (!pdir) pdir = "/tmp"; continue; }
        if (a[0] == '-' && a[1]) {
            for (int j = 1; a[j]; j++) {
                char c = a[j];
                if (c == 'd') dir = 1;
                else if (c == 'u') dry = 1;
                else if (c == 'q') quiet = 1;
                else if (c == 't' || c == 'p') {
                    const char *v = a[j + 1] ? a + j + 1 : (i + 1 < argc ? argv[++i] : NULL);
                    if (!v) { fprintf(stderr, "mktemp: -%c needs a value\n", c); return 1; }
                    if (c == 't') prefix = v; else pdir = v;
                    break;
                } else { fprintf(stderr, "mktemp: unknown option -%c\n", c); return 1; }
            }
            continue;
        }
        tmpl = a;
    }
    const char *base = pdir;
    if (!base || !*base) base = getenv("TMPDIR");
    if (!base || !*base) base = "/tmp";
    char path[4096];
    if (tmpl) {
        if (pdir || prefix) snprintf(path, sizeof path, "%s/%s", base, tmpl);
        else snprintf(path, sizeof path, "%s", tmpl);
    } else if (prefix) {
        snprintf(path, sizeof path, "%s/%s%s", base, prefix, strchr(prefix, 'X') ? "" : ".XXXXXXXXXX");
    } else {
        snprintf(path, sizeof path, "%s/tmp.XXXXXXXXXX", base);
    }
    /* strip a doubled slash from TMPDIR ending in / */
    char *dd; while ((dd = strstr(path, "//"))) memmove(dd, dd + 1, strlen(dd));
    size_t n = strlen(path), x = n;
    while (x > 0 && path[x - 1] == 'X') x--;
    if (n - x < 3) { if (!quiet) fprintf(stderr, "mktemp: too few X's in template '%s'\n", path); return 1; }
    srandom((unsigned)(getpid() ^ (long)&path));
    for (int tries = 0; tries < 1000; tries++) {
        for (size_t k = x; k < n; k++) path[k] = cs[arc4random_uniform(sizeof cs - 1)];
        if (dry) { struct stat st; if (lstat(path, &st) == 0) continue; puts(path); return 0; }
        if (dir) { if (mkdir(path, 0700) == 0) { puts(path); return 0; } }
        else { int fd = open(path, O_CREAT | O_EXCL | O_RDWR, 0600); if (fd >= 0) { close(fd); puts(path); return 0; } }
        if (errno != EEXIST) break;
    }
    if (!quiet) fprintf(stderr, "mktemp: cannot create %s: %s\n", path, strerror(errno));
    return 1;
}
