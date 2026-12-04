// Exercises the actual linked BookLook decoder outside AppKit/Quick Look.
#include "DjVuCodec.h"

#include <fcntl.h>
#include <libproc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static int probe(BlDjVuDocument *document, int page_number, int expect_unavailable) {
    BlDjVuStatus state;
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 15000000000ULL;
    while ((state = bl_djvu_document_state(document)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    if (state != BL_DJVU_READY) {
        fprintf(stderr, "Document state %d: %s\n", state, bl_djvu_error(document));
        return 1;
    }
    const int count = bl_djvu_page_count(document);
    if (page_number == 0) page_number = count;
    if (page_number < 1 || page_number > count) return 1;
    BlDjVuPageInfo info = {0};
    state = bl_djvu_page_info(document, page_number - 1, &info);
    if (state == BL_DJVU_UNAVAILABLE) {
        printf("page=%d/%d unavailable\n", page_number, count);
        return expect_unavailable && !bl_djvu_start_page(document, page_number - 1) ? 0 : 1;
    }
    if (expect_unavailable || state != BL_DJVU_READY) return 1;
    BlDjVuPage *page = bl_djvu_start_page(document, page_number - 1);
    if (!page) return 1;
    deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 15000000000ULL;
    while ((state = bl_djvu_page_state(page)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    // This deliberately measures a small result from a potentially large source.
    unsigned char pixels[240 * 320 * 3] = {0};
    int rendered = state == BL_DJVU_READY &&
        bl_djvu_render(page, 240, 320, 0, 0, 240, 320, pixels, sizeof pixels);
    printf("page=%d/%d source=%dx%d render=%s\n", page_number, count, info.width, info.height,
           rendered ? "240x320" : "failed");
    bl_djvu_release_page(page);
    return rendered ? 0 : 1;
}

int main(int argc, char **argv) {
    const int expect_unavailable = argc == 4 && strcmp(argv[3], "--unavailable") == 0;
    if (argc != 3 && !expect_unavailable) {
        fprintf(stderr, "usage: %s <file> <one-based-page, or 0 for last> [--unavailable]\n", argv[0]);
        return 2;
    }
    alarm(35);
    char *end;
    long page = strtol(argv[2], &end, 10);
    if (end == argv[2] || *end || page < 0 || page > INT32_MAX) return 2;
    int fd = open(argv[1], O_RDONLY | O_CLOEXEC);
    if (fd < 0) { perror("open"); return 1; }
    BlDjVuDocument *document = bl_djvu_open(fd);
    close(fd);
    if (!document) return 1;
    int result = probe(document, (int)page, expect_unavailable);
    bl_djvu_close(document);
    struct rusage_info_v4 usage = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&usage) != 0) return 1;
    const uint64_t peak = usage.ri_lifetime_max_phys_footprint;
    printf("peak=%.2f MiB (standalone decoder)\n", peak / 1048576.0);
    return result;
}
