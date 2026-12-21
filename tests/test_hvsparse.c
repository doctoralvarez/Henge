/* Packed disks: both kinds go there and back, and a damaged or different one is not taken for a good one. */
#include "hvsparse.h"

#include <assert.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static uint64_t last, calls;
static void progress(uint64_t done, uint64_t total, void *opaque) {
    (void)opaque;
    assert(done <= total && done >= last);
    last = done, calls++;
}

static long size_of(const char *path) {
    struct stat st;
    assert(stat(path, &st) == 0);
    return (long)st.st_size;
}

static void flip(const char *path, long at) {
    int fd = open(path, O_RDWR);
    char c;
    assert(fd >= 0 && pread(fd, &c, 1, at) == 1);
    c ^= 0x10;
    assert(pwrite(fd, &c, 1, at) == 1);
    close(fd);
}

int main(void) {
    char dir[] = "/tmp/hvsparse.XXXXXX", disk[64], packed[64], back[64];
    assert(mkdtemp(dir));
    snprintf(disk, sizeof disk, "%s/disk", dir);
    snprintf(packed, sizeof packed, "%s/packed", dir);
    snprintf(back, sizeof back, "%s/back", dir);

    /* 600 MB: text, noise, zeros written out, holes, and an odd end. */
    const long full = 600l << 20, piece = 8 << 20;
    int fd = open(disk, O_RDWR | O_CREAT, 0600);
    assert(fd >= 0 && ftruncate(fd, full) == 0);
    char *buf = malloc((size_t)piece);
    for (int i = 0; i < 24; i++) {
        for (long k = 0; k < piece; k++) buf[k] = i % 3 == 0 ? (char)rand() : i % 3 == 1 ? "let henge = Mac(name: \"x\")\n"[(k + k / 977) % 28] : 0;
        assert(pwrite(fd, buf, (size_t)piece, (off_t)i * (20l << 20) + 4096 * i) == piece);
    }
    assert(pwrite(fd, "end", 3, full - 3) == 3);
    close(fd);

    /* A copy to another volume: the same, with the zeros left out, and what it takes is known before. */
    last = calls = 0;
    assert(hv_sparse_copy(disk, back, progress, NULL) == 0 && calls && size_of(back) == full);
    snprintf(buf, 200, "cmp '%s' '%s'", disk, back);
    assert(system(buf) == 0);
    assert(hv_sparse_room_raw(back) <= hv_sparse_room_raw(disk) && hv_sparse_room_raw(back) < 250ull << 20);
    assert(hv_sparse_room(disk) == 0 && hv_sparse_copy(disk, disk, NULL, NULL) != 0);

    for (int small = 0; small < 2; small++) {
        last = calls = 0;
        assert((small ? hv_sparse_pack_small : hv_sparse_pack_progress)(disk, packed, progress, NULL) == 0 && calls);
        printf("%s: %ld bytes\n", small ? "compressed" : "packed", size_of(packed));
        last = 0;
        assert(hv_sparse_verify(disk, packed, progress, NULL) == 0);
        last = 0;
        assert(hv_sparse_unpack(packed, back, progress, NULL) == 0);
        uint64_t room = hv_sparse_room(packed);
        /* What the disk holds, from the headers alone. What the unpacked copy takes on disk depends on the volume (how it
           allocates a file written in pieces), so it is only checked against the whole size. */
        assert(room && room <= (uint64_t)full && hv_sparse_room_raw(back) <= (uint64_t)full);
        assert(size_of(back) == full && hv_sparse_verify(back, packed, NULL, NULL) == 0);
        char cmd[200];
        snprintf(cmd, sizeof cmd, "cmp '%s' '%s'", disk, back);
        assert(system(cmd) == 0);

        /* One bit wrong, anywhere; a byte of the disk that the copy says is empty; a copy cut short. */
        long n = size_of(packed);
        for (int i = 1; i < 12; i++) {
            flip(packed, n * i / 12);
            assert(hv_sparse_verify(disk, packed, NULL, NULL) != 0);
            if (small) assert(hv_sparse_unpack(packed, back, NULL, NULL) != 0);
            flip(packed, n * i / 12);
        }
        if (small) {
            fd = open(disk, O_RDWR);
            assert(pwrite(fd, "x", 1, 595l << 20) == 1);
            assert(hv_sparse_verify(disk, packed, NULL, NULL) != 0);
            assert(pwrite(fd, "", 1, 595l << 20) == 1);
            close(fd);
        }
        assert(hv_sparse_verify(disk, packed, NULL, NULL) == 0);
        assert(truncate(packed, n - 40) == 0);
        assert(hv_sparse_room(packed) == 0);
        assert(hv_sparse_verify(disk, packed, NULL, NULL) != 0 && hv_sparse_unpack(packed, back, NULL, NULL) != 0);
    }
    unlink(disk), unlink(packed), unlink(back), rmdir(dir);
    free(buf);
    puts("packed disks ok");
}
