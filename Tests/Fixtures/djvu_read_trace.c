// Test-only Mach-O interposer for the pinned descriptor backend.
#include <fcntl.h>
#include <inttypes.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <unistd.h>

static _Atomic uint64_t bytes;
static _Atomic int64_t furthest;

static ssize_t traced_pread(int fd, void *buf, size_t size, off_t offset) {
    ssize_t got = pread(fd, buf, size, offset);
    if (got > 0) {
        atomic_fetch_add(&bytes, (uint64_t)got);
        const int64_t end = offset + got;
        int64_t prior = atomic_load(&furthest);
        while (end > prior && !atomic_compare_exchange_weak(&furthest, &prior, end)) { }
    }
    return got;
}

static int traced_open(const char *path, int flags, ...) {
    fprintf(stderr, "open(%s)\n", path);
    if (!(flags & O_CREAT)) return open(path, flags);
    va_list args;
    va_start(args, flags);
    int mode = va_arg(args, int);
    va_end(args);
    return open(path, flags, mode);
}

static FILE *traced_fopen(const char *path, const char *mode) {
    fprintf(stderr, "fopen(%s)\n", path);
    return fopen(path, mode);
}

__attribute__((destructor)) static void report(void) {
    fprintf(stderr, "pread-bytes=%" PRIu64 " end-offset=%" PRId64 "\n",
            atomic_load(&bytes), atomic_load(&furthest));
}

__attribute__((used, section("__DATA,__interpose")))
static const struct { const void *replacement, *original; } hooks[] = {
    {(const void *)traced_pread, (const void *)pread},
    {(const void *)traced_open, (const void *)open},
    {(const void *)traced_fopen, (const void *)fopen},
};
