#include "DjVuCodec.h"

#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

// BookLook supports little-endian arm64. Status precedes the fixed-size payload.
enum { OK, UNREADABLE, UNAVAILABLE, TIMEOUT };
enum { COUNT, INFO, TILE, TEXT };

static int write_all(const void *buffer, size_t size) {
    const uint8_t *next = buffer;
    while (size) {
        ssize_t count = write(STDOUT_FILENO, next, size);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) return 0;
        size -= (size_t)count;
        next += count;
    }
    return 1;
}

static int response(int32_t status, const void *payload, size_t size) {
    return write_all(&status, sizeof status) && (!size || write_all(payload, size)) ? 0 : 1;
}

static int failure(BlDjVuStatus state) {
    return response(state == BL_DJVU_PENDING ? TIMEOUT : state == BL_DJVU_UNAVAILABLE ? UNAVAILABLE : UNREADABLE,
                    NULL, 0);
}

static int decode(BlDjVuDocument *document, const int32_t args[8]) {
    const int32_t op = args[0], index = args[1];
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 10000000000ULL;
    BlDjVuStatus state;
    while ((state = bl_djvu_document_state(document)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    if (state != BL_DJVU_READY) return failure(state);
    int32_t count = bl_djvu_page_count(document);
    if (count <= 0) return failure(BL_DJVU_UNREADABLE);
    if (op == COUNT) return response(OK, &count, sizeof count);
    if (index >= count) return failure(BL_DJVU_UNREADABLE);

    BlDjVuPageInfo info = {0};
    while ((state = bl_djvu_page_info(document, index, &info)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    if (state != BL_DJVU_READY) return failure(state);
    if (info.width <= 0 || info.height <= 0 || info.rotation < 0 || info.rotation > 3)
        return failure(BL_DJVU_UNREADABLE);
    if (op == TEXT) {
        uint8_t *text = malloc(BL_DJVU_TEXT_LIMIT);
        if (!text) return failure(BL_DJVU_UNREADABLE);
        size_t length = 0;
        while ((state = bl_djvu_text(document, index, text, &length)) == BL_DJVU_PENDING &&
               clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
        const int result = state == BL_DJVU_READY ? response(OK, text, length) : failure(state);
        free(text);
        return result;
    }
    if (op == INFO) {
        int32_t words[] = {info.width, info.height, info.dpi, info.rotation};
        return response(OK, words, sizeof words);
    }

    BlDjVuPage *page = bl_djvu_start_page(document, index);
    if (!page) return failure(BL_DJVU_UNREADABLE);
    while ((state = bl_djvu_page_state(page)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    if (state != BL_DJVU_READY) {
        bl_djvu_release_page(page);
        return failure(state);
    }
    size_t size = (size_t)args[6] * (size_t)args[7] * 3;
    uint8_t *pixels = malloc(size);
    const int ok = pixels && bl_djvu_render(page, args[2], args[3], args[4], args[5], args[6], args[7], pixels, size);
    bl_djvu_release_page(page);
    int result = ok ? response(OK, pixels, size) : failure(BL_DJVU_UNREADABLE);
    free(pixels);
    return result;
}

// Only the supervisor starts this executable, with a selected document on fd 3
// and a private reply pipe on stdout. Success is not published before reaping.
int main(int argc, const char *argv[]) {
    alarm(15);
#if DEBUG
    if (argc == 10 && argv[9][0] == '1' && argv[9][1] == '\0') raise(SIGKILL);
#endif
    if (argc != 9) return 1;
    int32_t args[8];
    for (int i = 0; i < 8; ++i) {
        char *end;
        errno = 0;
        long word = strtol(argv[i + 1], &end, 10);
        if (errno || end == argv[i + 1] || *end || word < 0 || word > INT32_MAX) return 1;
        args[i] = (int32_t)word;
    }
    if (args[0] > TEXT) return 1;
    if (args[0] == TILE) {
        int32_t pw = args[2], ph = args[3], x = args[4], y = args[5], w = args[6], h = args[7];
        if (pw > 32768 || ph > 32768 || x >= pw || y >= ph || w == 0 || h == 0 ||
            w > pw - x || h > ph - y || w > 1024 || h > 1024) return 1;
    }
    BlDjVuDocument *document = bl_djvu_open(3);
    close(3);
    if (!document) return failure(BL_DJVU_UNREADABLE);
    int result = decode(document, args);
    bl_djvu_close(document);
    return result;
}
