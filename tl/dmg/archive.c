/* The other ways Mac apps come: a .zip (stored or deflated, zip64 too) and an installer .pkg (a XAR archive whose
   Payload files are cpio archives, gzipped or in pbzx chunks of xz). Both are unpacked into a folder, every path
   kept inside it: no "..", no absolute path, no folder reached through a symbolic link. */
#include <compression.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

#include "tl_dmg.h"
#include "tl_dmg_private.h"

#define MAX_TOTAL (8ULL << 30) /* bytes written, all files together */
#define MAX_ENTRIES 200000
#define CHUNK (256u << 10)

static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static uint64_t le64(const uint8_t *p) { return le32(p) | (uint64_t)le32(p + 4) << 32; }
static uint16_t be16(const uint8_t *p) { return (uint16_t)(p[0] << 8 | p[1]); }
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3]; }
static uint64_t be64(const uint8_t *p) { return (uint64_t)be32(p) << 32 | be32(p + 4); }

/* ---- byte streams, one on top of another ---- */
typedef struct Rd {
    ssize_t (*fn)(struct Rd *, uint8_t *, size_t);
    struct Rd *src;
    int fd;
    uint64_t off, left;                /* a range of a file */
    z_stream z;                        /* zlib, gzip or raw deflate */
    int zinit, zend;
    uint8_t *ibuf, *obuf;              /* pbzx: a chunk in, a chunk out */
    size_t ocap, olen, opos;
    uint64_t pflags;
    uint8_t pre[8];                    /* bytes already read, given first */
    size_t plen, ppos;
} Rd;

static ssize_t range_read(Rd *r, uint8_t *buf, size_t n) {
    if (n > r->left) n = (size_t)r->left;
    if (!n) return 0;
    ssize_t k = pread(r->fd, buf, n, (off_t)r->off);
    if (k <= 0) return -1;
    r->off += (uint64_t)k, r->left -= (uint64_t)k;
    return k;
}

static ssize_t rd_full(Rd *r, uint8_t *buf, size_t n) {
    size_t got = 0;
    while (got < n) {
        ssize_t k = r->fn(r, buf + got, n - got);
        if (k < 0) return -1;
        if (!k) break;
        got += (size_t)k;
    }
    return (ssize_t)got;
}

static ssize_t z_read(Rd *r, uint8_t *buf, size_t n) {
    if (r->zend || !n) return 0;
    if (n > (1u << 30)) n = 1u << 30;
    r->z.next_out = buf, r->z.avail_out = (uInt)n;
    while (r->z.avail_out) {
        if (!r->z.avail_in) {
            ssize_t k = r->src->fn(r->src, r->ibuf, CHUNK);
            if (k < 0) return -1;
            if (!k) return n - r->z.avail_out ? (ssize_t)(n - r->z.avail_out) : -1; /* cut short */
            r->z.next_in = r->ibuf, r->z.avail_in = (uInt)k;
        }
        int e = inflate(&r->z, Z_NO_FLUSH);
        if (e == Z_STREAM_END) {
            r->zend = 1;
            break;
        }
        if (e != Z_OK && e != Z_BUF_ERROR) return -1;
    }
    return (ssize_t)(n - r->z.avail_out);
}

/* windowBits: -15 raw deflate, 15+32 zlib or gzip. */
static int z_open(Rd *r, Rd *src, int bits) {
    memset(r, 0, sizeof *r);
    r->fn = z_read, r->src = src;
    if (!(r->ibuf = malloc(CHUNK))) return -1;
    if (inflateInit2(&r->z, bits) != Z_OK) return -1;
    r->zinit = 1;
    return 0;
}

static ssize_t prefix_read(Rd *r, uint8_t *buf, size_t n) {
    if (r->ppos < r->plen) {
        size_t k = r->plen - r->ppos;
        if (k > n) k = n;
        memcpy(buf, r->pre + r->ppos, k);
        r->ppos += k;
        return (ssize_t)k;
    }
    return r->src->fn(r->src, buf, n);
}

/* pbzx: "pbzx", a flags word, then chunks of (flags, length, bytes); each chunk is xz or, when not, plain. Bit 24 of
   the flags says another chunk follows. */
#define PBZX_MAX (64u << 20)
static ssize_t pbzx_read(Rd *r, uint8_t *buf, size_t n) {
    size_t got = 0;
    while (got < n) {
        if (r->opos == r->olen) {
            if (!(r->pflags & (1u << 24))) break;
            uint8_t h[16];
            if (rd_full(r->src, h, 16) != 16) return -1;
            r->pflags = be64(h);
            uint64_t len = be64(h + 8);
            if (len > PBZX_MAX) return -1;
            if (!r->ibuf && !(r->ibuf = malloc(PBZX_MAX))) return -1;
            if (!r->obuf && !(r->obuf = malloc(r->ocap = PBZX_MAX))) return -1;
            if (rd_full(r->src, r->ibuf, (size_t)len) != (ssize_t)len) return -1;
            static const uint8_t xz[6] = {0xfd, '7', 'z', 'X', 'Z', 0};
            if (len >= 6 && !memcmp(r->ibuf, xz, 6)) {
                size_t d = compression_decode_buffer(r->obuf, r->ocap, r->ibuf, (size_t)len, NULL, COMPRESSION_LZMA);
                if (!d) return -1;
                r->olen = d;
            } else {
                memcpy(r->obuf, r->ibuf, (size_t)len);
                r->olen = (size_t)len;
            }
            r->opos = 0;
            continue;
        }
        size_t k = r->olen - r->opos;
        if (k > n - got) k = n - got;
        memcpy(buf + got, r->obuf + r->opos, k);
        r->opos += k, got += k;
    }
    return (ssize_t)got;
}

static void rd_free(Rd *r) {
    if (r->zinit) inflateEnd(&r->z);
    free(r->ibuf), free(r->obuf);
    r->zinit = 0, r->ibuf = r->obuf = NULL;
}

/* ---- writing inside the folder ---- */
typedef struct Out {
    int root;
    uint64_t total;
    unsigned entries;
    char *err;
    size_t errlen;
} Out;

/* The folder that will hold rel's last part (created as needed, never through a link), and that part. Returns its
   descriptor, -2 for a name to pass over (the top folder itself), or -1 with a reason. */
static int open_parent(Out *o, const char *rel, char *buf, size_t buflen, const char **leaf) {
    size_t n = strlen(rel);
    if (rel[0] == '/') {
        tl_set_err(o->err, o->errlen, "The archive has a path outside its folder: %s", rel);
        return -1;
    }
    if (n >= buflen) {
        tl_set_err(o->err, o->errlen, "The archive has a path too long: %.200s", rel);
        return -1;
    }
    memcpy(buf, rel, n + 1);
    while (n && buf[n - 1] == '/') buf[--n] = 0;
    int fd = dup(o->root);
    if (fd < 0) return -1;
    char *p = buf;
    for (;;) {
        char *slash = strchr(p, '/');
        if (slash) *slash = 0;
        if (!strcmp(p, "..")) {
            close(fd);
            tl_set_err(o->err, o->errlen, "The archive has a path outside its folder: %s", rel);
            return -1;
        }
        if (!*p || !strcmp(p, ".")) {
            if (!slash) {
                close(fd);
                return -2;
            }
            p = slash + 1;
            continue;
        }
        if (!slash) {
            *leaf = p;
            return fd;
        }
        int sub = openat(fd, p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        if (sub < 0 && errno == ENOENT && mkdirat(fd, p, 0755) == 0) sub = openat(fd, p, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
        close(fd);
        if (sub < 0) {
            tl_set_err(o->err, o->errlen, "Could not make the folder for %s: %s", rel, strerror(errno));
            return -1;
        }
        fd = sub;
        p = slash + 1;
    }
}

static int counted(Out *o) {
    if (++o->entries > MAX_ENTRIES) {
        tl_set_err(o->err, o->errlen, "The archive has too many files (over %d).", MAX_ENTRIES);
        return -1;
    }
    return 0;
}

static int out_dir(Out *o, const char *rel, mode_t mode) {
    char buf[2048];
    const char *leaf;
    int pfd = open_parent(o, rel, buf, sizeof buf, &leaf);
    if (pfd == -2) return 0;
    if (pfd < 0) return -1;
    struct stat st;
    int r = 0;
    if (fstatat(pfd, leaf, &st, AT_SYMLINK_NOFOLLOW) == 0) {
        if (!S_ISDIR(st.st_mode)) r = -1;
    } else if (mkdirat(pfd, leaf, (mode & 0777) | 0700) != 0) r = -1;
    if (r) tl_set_err(o->err, o->errlen, "Could not make the folder %s.", rel);
    close(pfd);
    return r;
}

/* A new file at rel (replacing a file or link there): its descriptor, or -1. */
static int out_file(Out *o, const char *rel, mode_t mode) {
    char buf[2048];
    const char *leaf;
    int pfd = open_parent(o, rel, buf, sizeof buf, &leaf);
    if (pfd == -2) {
        tl_set_err(o->err, o->errlen, "The archive has a file without a name.");
        return -1;
    }
    if (pfd < 0) return -1;
    mode = (mode & 0777) | 0600;
    int fd = openat(pfd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode);
    if (fd < 0 && (errno == ELOOP || errno == EEXIST) && unlinkat(pfd, leaf, 0) == 0)
        fd = openat(pfd, leaf, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode);
    if (fd < 0) tl_set_err(o->err, o->errlen, "Could not write %s: %s", rel, strerror(errno));
    else fchmod(fd, mode);
    close(pfd);
    return fd;
}

static int out_link(Out *o, const char *rel, const char *target) {
    char buf[2048];
    const char *leaf;
    int pfd = open_parent(o, rel, buf, sizeof buf, &leaf);
    if (pfd == -2) return 0;
    if (pfd < 0) return -1;
    unlinkat(pfd, leaf, 0);
    int r = symlinkat(target, pfd, leaf);
    if (r) tl_set_err(o->err, o->errlen, "Could not make the link %s: %s", rel, strerror(errno));
    close(pfd);
    return r;
}

/* rel as a second name for the file already at first. */
static int out_hardlink(Out *o, const char *rel, const char *first) {
    char buf[2048];
    const char *leaf;
    int pfd = open_parent(o, rel, buf, sizeof buf, &leaf);
    if (pfd == -2) return 0;
    if (pfd < 0) return -1;
    unlinkat(pfd, leaf, 0);
    int r = linkat(o->root, first, pfd, leaf, 0);
    if (r) tl_set_err(o->err, o->errlen, "Could not link %s: %s", rel, strerror(errno));
    close(pfd);
    return r;
}

/* Everything r gives (up to limit bytes) into fd; the count, or -1. */
static int64_t pump(Out *o, Rd *r, int fd, uint64_t limit, uint32_t *crc) {
    static __thread uint8_t *buf;
    if (!buf && !(buf = malloc(CHUNK))) return -1;
    uint64_t done = 0;
    for (;;) {
        size_t want = CHUNK;
        if (limit - done < want) want = (size_t)(limit - done);
        if (!want) break;
        ssize_t k = r->fn(r, buf, want);
        if (k < 0) {
            tl_set_err(o->err, o->errlen, "The archive is damaged (its data could not be read).");
            return -1;
        }
        if (!k) break;
        if ((o->total += (uint64_t)k) > MAX_TOTAL) {
            tl_set_err(o->err, o->errlen, "The archive unpacks to more than 8 GB.");
            return -1;
        }
        if (crc) *crc = (uint32_t)crc32(*crc, buf, (uInt)k);
        for (ssize_t w = 0; w < k;) {
            ssize_t m = fd >= 0 ? write(fd, buf + w, (size_t)(k - w)) : k - w;
            if (m <= 0) {
                tl_set_err(o->err, o->errlen, "Could not write a file: %s", strerror(errno));
                return -1;
            }
            w += m;
        }
        done += (uint64_t)k;
    }
    return (int64_t)done;
}

static int out_open(Out *o, const char *dest, char *err, size_t errlen) {
    memset(o, 0, sizeof *o);
    o->err = err, o->errlen = errlen;
    mkdir(dest, 0755);
    o->root = open(dest, O_RDONLY | O_DIRECTORY);
    if (o->root < 0) {
        tl_set_err(err, errlen, "Could not open the folder %s: %s", dest, strerror(errno));
        return -1;
    }
    return 0;
}

/* ---- .zip ---- */
int tl_zip_unpack(const char *zip, const char *dest, char *err, size_t errlen) {
    int fd = open(zip, O_RDONLY);
    if (fd < 0) {
        tl_set_err(err, errlen, "Could not open %s: %s", zip, strerror(errno));
        return -1;
    }
    struct stat st;
    fstat(fd, &st);
    uint64_t size = (uint64_t)st.st_size;
    size_t tail = size < 65557 ? (size_t)size : 65557;
    uint8_t *t = malloc(tail ? tail : 1), *cd = NULL;
    Out o = {.root = -1};
    int rc = -1;
    if (!t || pread(fd, t, tail, (off_t)(size - tail)) != (ssize_t)tail) goto bad;
    ssize_t e = -1;
    for (ssize_t i = (ssize_t)tail - 22; i >= 0; i--)
        if (le32(t + i) == 0x06054b50) {
            e = i;
            break;
        }
    if (e < 0) {
        tl_set_err(err, errlen, "This is not a zip archive (no end record).");
        goto out;
    }
    uint64_t count = le16(t + e + 10), cd_size = le32(t + e + 12), cd_off = le32(t + e + 16);
    if (count == 0xffff || cd_size == 0xffffffff || cd_off == 0xffffffff) {
        uint64_t epos = size - tail + (uint64_t)e;
        uint8_t loc[20], z64[56];
        if (epos < 20 || pread(fd, loc, 20, (off_t)(epos - 20)) != 20 || le32(loc) != 0x07064b50) goto bad;
        if (pread(fd, z64, 56, (off_t)le64(loc + 8)) != 56 || le32(z64) != 0x06064b50) goto bad;
        count = le64(z64 + 32), cd_size = le64(z64 + 40), cd_off = le64(z64 + 48);
    }
    if (cd_size > (512u << 20) || cd_off + cd_size > size) goto bad;
    if (!(cd = malloc(cd_size ? (size_t)cd_size : 1)) || pread(fd, cd, (size_t)cd_size, (off_t)cd_off) != (ssize_t)cd_size) goto bad;
    if (out_open(&o, dest, err, errlen)) goto out;
    size_t at = 0;
    for (uint64_t i = 0; i < count; i++) {
        if (at + 46 > cd_size || le32(cd + at) != 0x02014b50) goto bad;
        const uint8_t *h = cd + at;
        unsigned made_by = le16(h + 4), flags = le16(h + 8), method = le16(h + 10);
        uint32_t crc = le32(h + 16), extattr = le32(h + 38);
        uint64_t csize = le32(h + 20), usize = le32(h + 24), lho = le32(h + 42);
        size_t nlen = le16(h + 28), xlen = le16(h + 30), clen = le16(h + 32);
        if (at + 46 + nlen + xlen + clen > cd_size || nlen == 0 || nlen > 1023) goto bad;
        char name[1024];
        memcpy(name, h + 46, nlen);
        name[nlen] = 0;
        for (const uint8_t *x = h + 46 + nlen, *xe = x + xlen; x + 4 <= xe;) {
            unsigned id = le16(x), len = le16(x + 2);
            const uint8_t *v = x + 4, *ve = v + len;
            if (ve > xe) break;
            if (id == 1) {
                if (usize == 0xffffffff && v + 8 <= ve) usize = le64(v), v += 8;
                if (csize == 0xffffffff && v + 8 <= ve) csize = le64(v), v += 8;
                if (lho == 0xffffffff && v + 8 <= ve) lho = le64(v), v += 8;
            }
            x = ve;
        }
        at += 46 + nlen + xlen + clen;
        if (memchr(name, 0, nlen)) goto bad;
        if (!strncmp(name, "__MACOSX/", 9)) continue; /* Finder's resource forks, not files */
        if (counted(&o)) goto out;
        mode_t mode = (made_by >> 8) == 3 && (extattr >> 16) ? (mode_t)(extattr >> 16) : 0;
        int isdir = name[nlen - 1] == '/' || S_ISDIR(mode);
        if (isdir) {
            if (out_dir(&o, name, mode ? mode : 0755)) goto out;
            continue;
        }
        if (flags & 1) {
            tl_set_err(err, errlen, "The zip archive is encrypted (%s); Henge cannot open it.", name);
            goto out;
        }
        if (method != 0 && method != 8) {
            tl_set_err(err, errlen, "The zip archive uses a compression Henge does not know (method %u, %s).", method, name);
            goto out;
        }
        uint8_t lh[30];
        if (lho + 30 > size || pread(fd, lh, 30, (off_t)lho) != 30 || le32(lh) != 0x04034b50) goto bad;
        uint64_t data = lho + 30 + le16(lh + 26) + le16(lh + 28);
        if (data + csize > size) goto bad;
        Rd range = {.fn = range_read, .fd = fd, .off = data, .left = csize}, z, *r = &range;
        memset(&z, 0, sizeof z);
        if (method == 8) {
            if (z_open(&z, &range, -15)) {
                rd_free(&z);
                goto bad;
            }
            r = &z;
        }
        uint32_t got_crc = (uint32_t)crc32(0, NULL, 0);
        int ok;
        if (S_ISLNK(mode)) {
            char target[1025];
            ssize_t k = usize <= 1024 ? rd_full(r, (uint8_t *)target, (size_t)usize) : -1;
            ok = k == (ssize_t)usize;
            if (ok) {
                target[k] = 0;
                got_crc = (uint32_t)crc32(got_crc, (const uint8_t *)target, (uInt)k);
                ok = got_crc == crc && !memchr(target, 0, (size_t)k) && out_link(&o, name, target) == 0;
            }
            if (!ok && !o.err[0]) tl_set_err(err, errlen, "The zip archive has a damaged link: %s", name);
        } else {
            int ofd = out_file(&o, name, mode ? mode : 0644);
            ok = ofd >= 0;
            if (ok) {
                int64_t n = pump(&o, r, ofd, usize, &got_crc);
                if (n >= 0 && ((uint64_t)n != usize || got_crc != crc)) {
                    tl_set_err(err, errlen, "The zip archive is damaged: %s does not match its checksum.", name);
                    n = -1;
                }
                ok = n >= 0;
                close(ofd);
            }
        }
        rd_free(&z);
        if (!ok) goto out;
    }
    rc = (int)o.entries;
    goto out;
bad:
    tl_set_err(err, errlen, "The zip archive is damaged or not a zip archive.");
out:
    free(t), free(cd);
    if (o.root >= 0) close(o.root);
    close(fd);
    return rc;
}

/* ---- cpio (a .pkg's Payload) ---- */
typedef struct Link {
    uint64_t dev, ino;
    char *path;
    int has_data;
} Link;

static uint64_t num(const uint8_t *p, size_t n, int base) {
    uint64_t v = 0;
    for (size_t i = 0; i < n; i++) {
        int c = p[i], d;
        if (c >= '0' && c <= '9') d = c - '0';
        else if (base == 16 && c >= 'a' && c <= 'f') d = c - 'a' + 10;
        else if (base == 16 && c >= 'A' && c <= 'F') d = c - 'A' + 10;
        else return UINT64_MAX;
        if (d >= base) return UINT64_MAX;
        v = v * (uint64_t)base + (uint64_t)d;
    }
    return v;
}

static int skip(Out *o, Rd *r, uint64_t n) { return pump(o, r, -1, n, NULL) == (int64_t)n ? 0 : -1; }

static int cpio_unpack(Out *o, Rd *r) {
    Link *links = NULL;
    size_t nlinks = 0;
    int rc = -1;
    char *name = malloc(4096);
    if (!name) return -1;
    for (;;) {
        uint8_t h[110];
        if (rd_full(r, h, 6) != 6) goto bad;
        int odc = !memcmp(h, "070707", 6), newc = !memcmp(h, "070701", 6) || !memcmp(h, "070702", 6);
        uint64_t dev, ino, mode, nlink, namesize, filesize;
        size_t hlen;
        if (odc) {
            hlen = 76;
            if (rd_full(r, h + 6, 70) != 70) goto bad;
            dev = num(h + 6, 6, 8), ino = num(h + 12, 6, 8), mode = num(h + 18, 6, 8), nlink = num(h + 42, 6, 8);
            namesize = num(h + 59, 6, 8), filesize = num(h + 65, 11, 8);
        } else if (newc) {
            hlen = 110;
            if (rd_full(r, h + 6, 104) != 104) goto bad;
            ino = num(h + 6, 8, 16), mode = num(h + 14, 8, 16), nlink = num(h + 38, 8, 16), filesize = num(h + 54, 8, 16);
            dev = num(h + 62, 8, 16) << 32 | num(h + 70, 8, 16), namesize = num(h + 94, 8, 16);
        } else goto bad;
        if (mode == UINT64_MAX || namesize == UINT64_MAX || filesize == UINT64_MAX || namesize < 1 || namesize > 4096) goto bad;
        if (rd_full(r, (uint8_t *)name, (size_t)namesize) != (ssize_t)namesize) goto bad;
        name[namesize - 1] = 0;
        if (newc && skip(o, r, (4 - (hlen + namesize) % 4) % 4)) goto bad;
        uint64_t pad = newc ? (4 - filesize % 4) % 4 : 0;
        if (!strcmp(name, "TRAILER!!!")) break;
        if (counted(o)) goto out;
        mode_t type = (mode_t)mode & S_IFMT;
        if (type == S_IFDIR) {
            if (out_dir(o, name, (mode_t)mode)) goto out;
            if (skip(o, r, filesize + pad)) goto bad;
        } else if (type == S_IFLNK) {
            char target[1025];
            if (filesize > 1024 || rd_full(r, (uint8_t *)target, (size_t)filesize) != (ssize_t)filesize) goto bad;
            target[filesize] = 0;
            if (out_link(o, name, target) || skip(o, r, pad)) goto out;
        } else if (type == S_IFREG) {
            Link *seen = NULL;
            if (nlink > 1)
                for (size_t i = 0; i < nlinks; i++)
                    if (links[i].dev == dev && links[i].ino == ino) seen = &links[i];
            if (seen && seen->has_data && !filesize) {
                if (out_hardlink(o, name, seen->path)) goto out;
            } else {
                int fd = out_file(o, name, (mode_t)mode);
                if (fd < 0) goto out;
                int64_t n = pump(o, r, fd, filesize, NULL);
                close(fd);
                if (n < 0) goto out;
                if ((uint64_t)n != filesize) goto bad;
                if (skip(o, r, pad)) goto bad;
                if (seen && !seen->has_data && filesize) {
                    /* newc keeps a hard link's bytes with its last name: the earlier, empty names become links to it */
                    out_hardlink(o, seen->path, name);
                    free(seen->path);
                    seen->path = strdup(name), seen->has_data = 1;
                } else if (nlink > 1 && !seen) {
                    Link *more = realloc(links, sizeof *links * (nlinks + 1));
                    if (!more) goto out;
                    links = more;
                    links[nlinks++] = (Link){dev, ino, strdup(name), filesize > 0};
                }
            }
        } else if (skip(o, r, filesize + pad)) goto bad; /* devices and pipes: not for an app */
    }
    rc = 0;
    goto out;
bad:
    if (!o->err[0]) tl_set_err(o->err, o->errlen, "The package's payload is damaged.");
out:
    for (size_t i = 0; i < nlinks; i++) free(links[i].path);
    free(links), free(name);
    return rc;
}

/* ---- .pkg (XAR) ---- */
typedef struct Payload {
    uint64_t off, len;
    int enc; /* 0 none, 1 zlib/gzip, 2 something else */
} Payload;

typedef struct Frame {
    char name[256];
    uint64_t off, len;
    int enc, has;
} Frame;

/* Every file named Payload in the table of contents (sub-packages' too), where its bytes are in the heap. */
static int toc_payloads(const char *x, size_t n, Payload **out) {
    char tags[64][24];
    int depth = 0, nf = 0, np = 0;
    Frame fr[64];
    Payload *ps = NULL;
    const char *text = x, *end = x + n;
    for (const char *p = x; p < end; p++) {
        if (*p != '<') continue;
        const char *lt = p, *gt = memchr(p, '>', (size_t)(end - p));
        if (!gt) break;
        p = gt;
        if (lt[1] == '?' || lt[1] == '!') {
            if (!strncmp(lt, "<!--", 4)) {
                const char *c = NULL;
                for (const char *q = lt + 4; q + 3 <= end; q++)
                    if (!memcmp(q, "-->", 3)) {
                        c = q;
                        break;
                    }
                if (!c) break;
                p = c + 2;
            }
            text = p + 1;
            continue;
        }
        int closing = lt[1] == '/', selfclose = gt[-1] == '/';
        const char *t = lt + 1 + closing;
        size_t tl = 0;
        while (t + tl < gt && t[tl] != ' ' && t[tl] != '\t' && t[tl] != '\n' && t[tl] != '\r' && t[tl] != '/') tl++;
        char tag[24] = "";
        if (tl < sizeof tag) memcpy(tag, t, tl), tag[tl] = 0;
        const char *parent = depth >= 1 ? tags[depth - 1] : "", *grand = depth >= 2 ? tags[depth - 2] : "";
        if (!closing) {
            if (!strcmp(tag, "file") && !selfclose && nf < 64) memset(&fr[nf++], 0, sizeof(Frame));
            if (!strcmp(tag, "encoding") && !strcmp(parent, "data") && !strcmp(grand, "file") && nf) {
                const char *s = NULL;
                for (const char *q = t; q + 6 < gt; q++)
                    if (!memcmp(q, "style=", 6)) {
                        s = q + 7;
                        break;
                    }
                if (s) {
                    size_t sl = (size_t)(gt - s);
                    if (memmem(s, sl, "octet-stream", 12)) fr[nf - 1].enc = 0;
                    else if (memmem(s, sl, "gzip", 4)) fr[nf - 1].enc = 1;
                    else fr[nf - 1].enc = 2;
                }
            }
            if (!selfclose) {
                if (depth < 64) strcpy(tags[depth], tag);
                depth++;
            }
        } else {
            /* the text of the element closing here, when it is one we want */
            const char *pp = depth >= 2 ? tags[depth - 2] : "", *gp = depth >= 3 ? tags[depth - 3] : "";
            size_t len = (size_t)(lt - text);
            if (nf && !strcmp(tag, "name") && !strcmp(pp, "file") && len < 256) {
                memcpy(fr[nf - 1].name, text, len);
                fr[nf - 1].name[len] = 0;
            }
            if (nf && (!strcmp(tag, "offset") || !strcmp(tag, "length")) && !strcmp(pp, "data") && !strcmp(gp, "file")) {
                char v[32];
                if (len < sizeof v) {
                    memcpy(v, text, len), v[len] = 0;
                    uint64_t val = strtoull(v, NULL, 10);
                    if (tag[0] == 'o') fr[nf - 1].off = val;
                    else fr[nf - 1].len = val;
                    fr[nf - 1].has = 1;
                }
            }
            if (!strcmp(tag, "file") && nf) {
                Frame *f = &fr[--nf];
                if (f->has && !strcmp(f->name, "Payload")) {
                    Payload *more = realloc(ps, sizeof *ps * (size_t)(np + 1));
                    if (!more) break;
                    ps = more;
                    ps[np++] = (Payload){f->off, f->len, f->enc};
                }
            }
            if (depth) depth--;
        }
        text = p + 1;
    }
    *out = ps;
    return np;
}

int tl_pkg_unpack(const char *pkg, const char *dest, char *err, size_t errlen) {
    int fd = open(pkg, O_RDONLY);
    if (fd < 0) {
        tl_set_err(err, errlen, "Could not open %s: %s", pkg, strerror(errno));
        return -1;
    }
    struct stat st;
    fstat(fd, &st);
    uint8_t h[28], *ztoc = NULL;
    char *toc = NULL;
    Payload *ps = NULL;
    Out o = {.root = -1};
    int rc = -1;
    if (S_ISDIR(st.st_mode)) {
        tl_set_err(err, errlen, "This is an old folder-style package; Henge reads only flat .pkg files.");
        goto out;
    }
    if (pread(fd, h, 28, 0) != 28 || be32(h) != 0x78617221) {
        tl_set_err(err, errlen, "This is not an installer package (no XAR header).");
        goto out;
    }
    uint64_t hsize = be16(h + 4), clen = be64(h + 8), ulen = be64(h + 16);
    if (hsize < 28 || clen > (64u << 20) || ulen > (64u << 20) || hsize + clen > (uint64_t)st.st_size) goto bad;
    if (!(ztoc = malloc(clen ? clen : 1)) || !(toc = malloc(ulen + 1))) goto bad;
    if (pread(fd, ztoc, (size_t)clen, (off_t)hsize) != (ssize_t)clen) goto bad;
    if (tl_inflate(ztoc, (size_t)clen, (uint8_t *)toc, (size_t)ulen, 0)) goto bad;
    toc[ulen] = 0;
    uint64_t heap = hsize + clen;
    int np = toc_payloads(toc, (size_t)ulen, &ps);
    if (!np) {
        tl_set_err(err, errlen, "The package installs nothing (it has no Payload); it may only run scripts.");
        goto out;
    }
    if (out_open(&o, dest, err, errlen)) goto out;
    for (int i = 0; i < np; i++) {
        if (ps[i].enc == 2) {
            tl_set_err(err, errlen, "The package stores its payload in a way Henge does not know.");
            goto out;
        }
        if (heap + ps[i].off + ps[i].len > (uint64_t)st.st_size) goto bad;
        Rd range = {.fn = range_read, .fd = fd, .off = heap + ps[i].off, .left = ps[i].len}, xz, inner, pre;
        memset(&xz, 0, sizeof xz), memset(&inner, 0, sizeof inner), memset(&pre, 0, sizeof pre);
        Rd *r = &range;
        int ok = 0;
        if (ps[i].enc == 1) {
            if (z_open(&xz, &range, 15 + 32)) goto next;
            r = &xz;
        }
        uint8_t magic[4];
        if (rd_full(r, magic, 4) != 4) goto next;
        if (!memcmp(magic, "pbzx", 4)) {
            uint8_t f[8];
            if (rd_full(r, f, 8) != 8) goto next;
            inner.fn = pbzx_read, inner.src = r, inner.pflags = be64(f);
            r = &inner;
        } else {
            pre.fn = prefix_read, pre.src = r, pre.plen = 4;
            memcpy(pre.pre, magic, 4);
            r = &pre;
            if (magic[0] == 0x1f && magic[1] == 0x8b) {
                if (z_open(&inner, &pre, 15 + 32)) goto next;
                r = &inner;
            }
        }
        ok = cpio_unpack(&o, r) == 0;
    next:
        rd_free(&inner), rd_free(&xz);
        if (!ok) {
            if (!err[0]) tl_set_err(err, errlen, "The package's payload could not be read.");
            goto out;
        }
    }
    rc = (int)o.entries;
    goto out;
bad:
    tl_set_err(err, errlen, "The package is damaged or not an installer package.");
out:
    free(ztoc), free(toc), free(ps);
    if (o.root >= 0) close(o.root);
    close(fd);
    return rc;
}
