#include "hvsparse.h"

#include <compression.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHUNK (8u << 20)

static int write_all(int fd, const void *p, size_t n) {
    const uint8_t *b = p;
    while (n) {
        ssize_t w = write(fd, b, n);
        if (w <= 0) return -1;
        b += w, n -= (size_t)w;
    }
    return 0;
}

static int read_all(int fd, void *p, size_t n) {
    uint8_t *b = p;
    while (n) {
        ssize_t r = read(fd, b, n);
        if (r <= 0) return -1;
        b += r, n -= (size_t)r;
    }
    return 0;
}

static int all_zero(const uint8_t *p, size_t n) {
    for (size_t i = 0; i < n; i++)
        if (p[i]) return 0;
    return 1;
}

/* Check the opened files, since different paths can name the same disk image. */
static int open_output(const char *path, const struct stat *input) {
    int fd = open(path, O_WRONLY | O_CREAT, 0644);
    if (fd < 0) return -1;
    struct stat output;
    if (fstat(fd, &output) != 0 ||
        (output.st_dev == input->st_dev && output.st_ino == input->st_ino) ||
        ftruncate(fd, 0) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

int hv_sparse_pack_progress(const char *src, const char *dst, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    int in = open(src, O_RDONLY), out = -1;
    struct stat st;
    uint8_t *buf = malloc(CHUNK);
    int rc = -1;
    if (in < 0 || fstat(in, &st) != 0 || !buf) goto done;
    out = open_output(dst, &st);
    if (out < 0) goto done;
    uint64_t size = (uint64_t)st.st_size;
    if (write_all(out, "HVSPARSE", 8) || write_all(out, &size, 8)) goto done;
    /* Walk the data runs (SEEK_DATA/SEEK_HOLE), and skip zero chunks inside them too. */
    off_t pos = 0;
    while ((uint64_t)pos < size) {
        off_t data = lseek(in, pos, SEEK_DATA);
        if (data < 0) break; /* no more data */
        off_t hole = lseek(in, data, SEEK_HOLE);
        if (hole < 0) hole = (off_t)size;
        for (off_t at = data; at < hole;) {
            size_t n = (size_t)(hole - at < CHUNK ? hole - at : CHUNK);
            if (pread(in, buf, n, at) != (ssize_t)n) goto done;
            if (!all_zero(buf, n)) {
                uint64_t rec[2] = {(uint64_t)at, n};
                if (write_all(out, rec, 16) || write_all(out, buf, n)) goto done;
            }
            at += (off_t)n;
            if (progress) progress((uint64_t)at, size, opaque);
        }
        pos = hole;
    }
    uint64_t end[2] = {0, 0};
    if (write_all(out, end, 16)) goto done;
    if (fsync(out) != 0) goto done;
    rc = 0;
done:
    free(buf);
    if (in >= 0) close(in);
    if (out >= 0 && close(out) != 0) rc = -1;
    return rc;
}

int hv_sparse_pack(const char *src, const char *dst) { return hv_sparse_pack_progress(src, dst, NULL, NULL); }

/* ---- compressed ---- */

struct piece {
    uint64_t offset, raw, stored; /* raw 0: the end */
    uint32_t how;                 /* 0: as it is, 1: LZMA */
    uint32_t sum;                 /* of the raw bytes */
};
_Static_assert(sizeof(struct piece) == 32, "the file's layout");

/* One piece on its way through: read in order, worked on in parallel, written in order. */
struct job {
    struct piece p;
    uint8_t *raw, *packed;
    void *scratch;
    int ok;
};

#define MOST_JOBS 16
struct batch {
    struct job jobs[MOST_JOBS];
    int room, threads, count, next, packing;
    pthread_mutex_t mu;
};

static uint32_t sum_of(const uint8_t *p, size_t n) { /* FNV-1a, by words */
    uint64_t h = 14695981039346656037ull;
    for (; n >= 8; p += 8, n -= 8) {
        uint64_t w;
        memcpy(&w, p, 8);
        h = (h ^ w) * 1099511628211ull;
        h ^= h >> 32;
    }
    while (n--) h = (h ^ *p++) * 1099511628211ull;
    return (uint32_t)(h ^ h >> 32);
}

static void work(struct job *j, int packing) {
    struct piece *p = &j->p;
    if (packing) {
        p->sum = sum_of(j->raw, p->raw);
        p->stored = compression_encode_buffer(j->packed, p->raw, j->raw, p->raw, j->scratch, COMPRESSION_LZMA);
        p->how = p->stored > 0 && p->stored < p->raw;
        if (!p->how) p->stored = p->raw;
        j->ok = 1;
    } else {
        if (p->how) j->ok = compression_decode_buffer(j->raw, p->raw, j->packed, p->stored, j->scratch, COMPRESSION_LZMA) == p->raw;
        else memcpy(j->raw, j->packed, p->raw), j->ok = 1;
        j->ok = j->ok && sum_of(j->raw, p->raw) == p->sum;
    }
}

static void *worker(void *opaque) {
    struct batch *b = opaque;
    for (;;) {
        pthread_mutex_lock(&b->mu);
        int i = b->next < b->count ? b->next++ : -1;
        pthread_mutex_unlock(&b->mu);
        if (i < 0) return NULL;
        work(&b->jobs[i], b->packing);
    }
}

static int batch_run(struct batch *b) {
    pthread_t t[MOST_JOBS];
    int started = 0;
    b->next = 0;
    while (started < b->threads - 1 && started < b->count - 1 && pthread_create(&t[started], NULL, worker, b) == 0) started++;
    worker(b);
    while (started) pthread_join(t[--started], NULL);
    for (int i = 0; i < b->count; i++)
        if (!b->jobs[i].ok) return -1;
    return 0;
}

static void batch_free(struct batch *b) {
    if (!b) return;
    for (int i = 0; i < b->room; i++) free(b->jobs[i].raw), free(b->jobs[i].packed), free(b->jobs[i].scratch);
    pthread_mutex_destroy(&b->mu);
    free(b);
}

static struct batch *batch_new(int packing) {
    struct batch *b = calloc(1, sizeof *b);
    if (!b) return NULL;
    long cores = sysconf(_SC_NPROCESSORS_ONLN);
    b->threads = cores < 1 ? 1 : cores > 8 ? 8 : (int)cores;
    b->room = b->threads * 2;
    b->packing = packing;
    pthread_mutex_init(&b->mu, NULL);
    size_t scratch = packing ? compression_encode_scratch_buffer_size(COMPRESSION_LZMA) : compression_decode_scratch_buffer_size(COMPRESSION_LZMA);
    for (int i = 0; i < b->room; i++) {
        struct job *j = &b->jobs[i];
        j->raw = malloc(CHUNK), j->packed = malloc(CHUNK), j->scratch = malloc(scratch ? scratch : 1);
        if (!j->raw || !j->packed || !j->scratch) return batch_free(b), NULL;
    }
    return b;
}

int hv_sparse_pack_small(const char *src, const char *dst, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    int in = open(src, O_RDONLY), out = -1, rc = -1;
    struct stat st;
    struct batch *b = batch_new(1);
    if (in < 0 || fstat(in, &st) != 0 || !b) goto done;
    out = open_output(dst, &st);
    if (out < 0) goto done;
    uint64_t size = (uint64_t)st.st_size, held = (uint64_t)st.st_blocks * 512, did = 0;
    if (write_all(out, "HVSPARS2", 8) || write_all(out, &size, 8)) goto done;
    off_t pos = 0, at = 0, hole = 0;
    for (int more = 1; more;) {
        b->count = 0;
        while (b->count < b->room) {
            if (at >= hole) { /* on to the next run of data */
                at = (uint64_t)pos < size ? lseek(in, pos, SEEK_DATA) : -1;
                if (at < 0) {
                    more = 0;
                    break;
                }
                hole = lseek(in, at, SEEK_HOLE);
                if (hole < 0) hole = (off_t)size;
                pos = hole;
            }
            size_t n = (size_t)(hole - at < CHUNK ? hole - at : CHUNK);
            struct job *j = &b->jobs[b->count];
            if (pread(in, j->raw, n, at) != (ssize_t)n) goto done;
            did += n;
            if (!all_zero(j->raw, n)) {
                j->p = (struct piece){.offset = (uint64_t)at, .raw = n};
                b->count++;
            }
            at += (off_t)n;
        }
        if (batch_run(b) != 0) goto done;
        for (int i = 0; i < b->count; i++) {
            struct job *j = &b->jobs[i];
            if (write_all(out, &j->p, sizeof j->p) || write_all(out, j->p.how ? j->packed : j->raw, j->p.stored)) goto done;
        }
        if (progress) progress(did < held ? did : held, held, opaque);
    }
    struct piece end = {0};
    if (write_all(out, &end, sizeof end) || fsync(out) != 0) goto done;
    rc = 0;
done:
    batch_free(b);
    if (in >= 0) close(in);
    if (out >= 0 && close(out) != 0) rc = -1;
    return rc;
}

/* Whether a part of the disk the copy left out is empty. */
static int empty_between(int fd, uint64_t from, uint64_t to, uint8_t *buf) {
    while (from < to) {
        off_t data = lseek(fd, (off_t)from, SEEK_DATA);
        if (data < 0 || (uint64_t)data >= to) return 1;
        size_t n = to - (uint64_t)data < CHUNK ? (size_t)(to - (uint64_t)data) : CHUNK;
        if (pread(fd, buf, n, data) != (ssize_t)n || !all_zero(buf, n)) return 0;
        from = (uint64_t)data + n;
    }
    return 1;
}

/* After the magic and the size: takes every piece out, into the file `out`, or to compare with it. */
static int read_small(int in, int out, uint64_t size, int compare, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    struct batch *b = batch_new(0);
    struct stat st;
    uint8_t *other = malloc(CHUNK);
    uint64_t past = 0, did = 16;
    int rc = -1;
    if (!b || !other || fstat(in, &st) != 0) goto done;
    for (int more = 1; more;) {
        for (b->count = 0; b->count < b->room; b->count++) {
            struct job *j = &b->jobs[b->count];
            struct piece *p = &j->p;
            if (read_all(in, p, sizeof *p)) goto done;
            if (!p->raw) {
                more = 0;
                break;
            }
            if (p->raw > CHUNK || p->offset < past || p->offset > size || p->raw > size - p->offset || p->how > 1 ||
                p->stored > p->raw || (!p->how && p->stored != p->raw) || read_all(in, j->packed, p->stored)) goto done;
            if (compare && !empty_between(out, past, p->offset, other)) goto done;
            past = p->offset + p->raw;
            did += sizeof *p + p->stored;
        }
        if (batch_run(b) != 0) goto done;
        for (int i = 0; i < b->count; i++) {
            const struct job *j = &b->jobs[i];
            size_t n = j->p.raw;
            if (compare) {
                if (pread(out, other, n, (off_t)j->p.offset) != (ssize_t)n || memcmp(other, j->raw, n)) goto done;
            } else if (pwrite(out, j->raw, n, (off_t)j->p.offset) != (ssize_t)n) goto done;
        }
        if (progress) progress(did, (uint64_t)st.st_size, opaque);
    }
    rc = compare && !empty_between(out, past, size, other) ? -1 : 0;
done:
    batch_free(b);
    free(other);
    return rc;
}

int hv_sparse_verify(const char *src, const char *packed, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    int disk = open(src, O_RDONLY), in = open(packed, O_RDONLY), rc = -1;
    uint8_t *a = malloc(CHUNK), *b = malloc(CHUNK);
    struct stat st;
    char magic[8];
    uint64_t size, rec[2], past = 0;
    if (disk < 0 || in < 0 || !a || !b || fstat(disk, &st) != 0) goto done;
#ifdef F_NOCACHE
    fcntl(in, F_NOCACHE, 1); /* from the drive, not from what was just written */
#endif
    if (read_all(in, magic, 8) || read_all(in, &size, 8) || size != (uint64_t)st.st_size) goto done;
    if (!memcmp(magic, "HVSPARS2", 8)) {
        rc = read_small(in, disk, size, 1, progress, opaque);
        goto done;
    }
    if (memcmp(magic, "HVSPARSE", 8)) goto done;
    for (;;) {
        if (read_all(in, rec, 16)) goto done;
        if (!rec[1]) break; /* the end marker */
        if (rec[1] > CHUNK || rec[0] < past || rec[0] > size || rec[1] > size - rec[0]) goto done;
        if (read_all(in, a, rec[1]) || pread(disk, b, rec[1], (off_t)rec[0]) != (ssize_t)rec[1] || memcmp(a, b, rec[1])) goto done;
        past = rec[0] + rec[1];
        if (progress) progress(past, size, opaque);
    }
    rc = 0;
done:
    free(a);
    free(b);
    if (disk >= 0) close(disk);
    if (in >= 0) close(in);
    return rc;
}

int hv_sparse_unpack(const char *src, const char *dst, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    int in = open(src, O_RDONLY), out = -1;
    struct stat st;
    uint8_t *buf = malloc(CHUNK);
    int rc = -1;
    char magic[8];
    uint64_t size;
    if (in < 0 || fstat(in, &st) != 0 || !buf || read_all(in, magic, 8) || read_all(in, &size, 8)) goto done;
    int small = !memcmp(magic, "HVSPARS2", 8);
    if (!small && memcmp(magic, "HVSPARSE", 8)) goto done;
    out = open_output(dst, &st);
    if (out < 0) goto done;
    if (ftruncate(out, (off_t)size) != 0) goto done; /* the holes stay holes */
    if (small) {
        rc = read_small(in, out, size, 0, progress, opaque);
        if (rc == 0) rc = fsync(out);
        goto done;
    }
    for (;;) {
        uint64_t rec[2];
        if (read_all(in, rec, 16)) goto done;
        if (!rec[1]) break;
        if (rec[1] > CHUNK || rec[0] + rec[1] > size) goto done;
        if (read_all(in, buf, rec[1]) || pwrite(out, buf, rec[1], (off_t)rec[0]) != (ssize_t)rec[1]) goto done;
        if (progress) progress(rec[0] + rec[1], size, opaque);
    }
    rc = fsync(out);
done:
    free(buf);
    if (in >= 0) close(in);
    if (out >= 0 && close(out) != 0) rc = -1;
    return rc;
}

uint64_t hv_sparse_room(const char *packed) {
    int in = open(packed, O_RDONLY);
    struct stat st;
    char magic[8];
    uint64_t size, room = 0;
    if (in < 0 || fstat(in, &st) != 0 || read_all(in, magic, 8) || read_all(in, &size, 8)) goto bad;
    int small = !memcmp(magic, "HVSPARS2", 8);
    if (!small && memcmp(magic, "HVSPARSE", 8)) goto bad;
    for (uint64_t at = 16;;) {
        uint64_t raw, stored, head;
        if (small) {
            struct piece p;
            if (pread(in, &p, sizeof p, (off_t)at) != (ssize_t)sizeof p) goto bad;
            raw = p.raw, stored = p.stored, head = sizeof p;
        } else {
            uint64_t rec[2];
            if (pread(in, rec, 16, (off_t)at) != 16) goto bad;
            raw = stored = rec[1], head = 16;
        }
        if (!raw) break;
        if (raw > CHUNK || stored > raw) goto bad;
        room += raw;
        at += head + stored;
        if (at > (uint64_t)st.st_size) goto bad;
    }
    close(in);
    return room;
bad:
    if (in >= 0) close(in);
    return 0;
}

uint64_t hv_sparse_room_raw(const char *src) {
    struct stat st;
    if (stat(src, &st) != 0) return 0;
    uint64_t taken = (uint64_t)st.st_blocks * 512;
    return taken && taken < (uint64_t)st.st_size ? taken : (uint64_t)st.st_size;
}

int hv_sparse_copy(const char *src, const char *dst, void (*progress)(uint64_t, uint64_t, void *), void *opaque) {
    int in = open(src, O_RDONLY), out = -1, rc = -1;
    struct stat st;
    uint8_t *buf = malloc(CHUNK);
    if (in < 0 || fstat(in, &st) != 0 || !buf) goto done;
    out = open_output(dst, &st);
    if (out < 0 || ftruncate(out, st.st_size) != 0) goto done;
#ifdef F_NOCACHE
    fcntl(in, F_NOCACHE, 1);
#endif
    const size_t part = 256u << 10; /* zeros are looked for in pieces this big */
    for (off_t at = 0; at < st.st_size;) {
        off_t data = lseek(in, at, SEEK_DATA);
        if (data < 0 && errno == ENXIO) break; /* only a hole is left */
        if (data > at) at = data;              /* a volume without holes says nothing: then all of it is read */
        size_t n = (size_t)(st.st_size - at < (off_t)CHUNK ? st.st_size - at : (off_t)CHUNK);
        if (pread(in, buf, n, at) != (ssize_t)n) goto done;
        for (size_t o = 0; o < n; o += part) {
            size_t k = n - o < part ? n - o : part;
            if (!all_zero(buf + o, k) && pwrite(out, buf + o, k, at + (off_t)o) != (ssize_t)k) goto done;
        }
        at += (off_t)n;
        if (progress) progress((uint64_t)at, (uint64_t)st.st_size, opaque);
    }
    rc = fsync(out);
done:
    free(buf);
    if (in >= 0) close(in);
    if (out >= 0 && close(out) != 0) rc = -1;
    return rc;
}
