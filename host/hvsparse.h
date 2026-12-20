#ifndef HENGEVM_HVSPARSE_H
#define HENGEVM_HVSPARSE_H

#include <stdint.h>

/* A disk image with its holes left out, for moving one to an iPhone: Finder's
   file sharing copies every byte of a sparse file, holes included.
     "HVSPARSE" magic, u64 logical size, then records {u64 offset, u64 length, data}
     until a record with length 0. Little-endian.
   A backup is the same with each piece compressed ("HVSPARS2", records of struct
   piece in hvsparse.c): as LZMA, the smallest of what iOS and macOS have built in,
   or as it is where that isn't smaller. Pieces are done on all processors. */

/* Pack src (a sparse raw image) into dst. Returns 0 or -1. */
int hv_sparse_pack(const char *src, const char *dst);
/* The same; progress(position, size, opaque) may be NULL. */
/* Reads a packed file of either kind back and compares it with the disk it was made from. 0 if it is whole and the same. */
int hv_sparse_verify(const char *src, const char *packed, void (*progress)(uint64_t done, uint64_t total, void *opaque), void *opaque);
int hv_sparse_pack_progress(const char *src, const char *dst, void (*progress)(uint64_t done, uint64_t total, void *opaque), void *opaque);
/* As hv_sparse_pack_progress, compressed. progress is of the data, not of the disk's size. */
int hv_sparse_pack_small(const char *src, const char *dst, void (*progress)(uint64_t done, uint64_t total, void *opaque), void *opaque);
/* Both: unpack into a sparse file. progress(done, total, opaque) may be NULL. Returns 0 or -1. */
int hv_sparse_unpack(const char *src, const char *dst, void (*progress)(uint64_t done, uint64_t total, void *opaque), void *opaque);

/* How many bytes of disk a packed file of either kind takes once unpacked, or an unpacked disk image takes as it is,
   its holes left out. Reads only the records' headers. 0 if it can't be told (not such a file, or cut short). */
uint64_t hv_sparse_room(const char *packed);
uint64_t hv_sparse_room_raw(const char *src);
/* Copies a raw image to another volume, zeros as holes. progress may be NULL. Returns 0 or -1. */
int hv_sparse_copy(const char *src, const char *dst, void (*progress)(uint64_t done, uint64_t total, void *opaque), void *opaque);

#endif
