#include "DjVuCodec.h"

#include <errno.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <time.h>
#include <unistd.h>

#if DEBUG
#include <os/log.h>
static os_log_t raster_log;
#endif

// BookLook supports little-endian arm64. Legacy replies begin with a status.
enum { OK, UNREADABLE, UNAVAILABLE, TIMEOUT };
enum { COUNT = 0, INFO = 1, TEXT = 3, RASTER_BATCH = 4 };
enum { RASTER_VERSION = 1, PAGE_START = 1, RASTER_TILE, PAGE_TERMINAL };
// Keep these in sync with DjVuRasterBatch and DjVuRequest.
enum { MAX_PAGES = 4, MAX_TILES = 64, MAX_PIXEL_BYTES = 16 * 1024 * 1024,
       MAX_TARGET_SIDE = 32768, MAX_TILE_SIDE = 1024,
       MAX_RASTER_WORDS = 5 + 4 * MAX_PAGES + 4 * MAX_TILES };
#if DEBUG
enum { LOW_BUDGET = 1, UNEXPECTED_EXIT, TEST_TIMEOUT, HOLD };
#endif

typedef struct {
    int32_t x, y, width, height;
    size_t bytes;
} RasterTile;

typedef struct {
    int32_t index, width, height, tile_count;
    const RasterTile *tiles;
} RasterPage;

typedef struct {
    int32_t page_count, debug_fault, debug_slot;
    size_t scratch_bytes;
    RasterPage pages[MAX_PAGES];
    RasterTile tiles[MAX_TILES];
} RasterBatch;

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

static int32_t reply_status(BlDjVuStatus state) {
    return state == BL_DJVU_PENDING ? TIMEOUT : state == BL_DJVU_UNAVAILABLE ? UNAVAILABLE : UNREADABLE;
}

static int failure(BlDjVuStatus state) {
    return response(reply_status(state), NULL, 0);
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
    int32_t words[] = {info.width, info.height, info.dpi, info.rotation};
    return response(OK, words, sizeof words);
}

static int parse_word(const char *arg, int32_t *out) {
    char *end;
    errno = 0;
    long word = strtol(arg, &end, 10);
    if (errno || end == arg || *end || word < 0 || word > INT32_MAX) return 0;
    *out = (int32_t)word;
    return 1;
}

static int parse_batch(int count, const char *argv[], RasterBatch *batch) {
    if (count < 5 || count > MAX_RASTER_WORDS) return 0;
    int32_t words[MAX_RASTER_WORDS];
    for (int i = 0; i < count; ++i) {
        if (!parse_word(argv[i], &words[i])) return 0;
    }
    if (words[1] != RASTER_VERSION || words[2] < 1 || words[2] > MAX_PAGES) return 0;
    batch->page_count = words[2];
    batch->debug_fault = words[3];
    batch->debug_slot = words[4];
    if (batch->debug_fault == 0) {
        if (batch->debug_slot != 0) return 0;
    } else {
#if DEBUG
        if (batch->debug_fault > HOLD || batch->debug_slot >= batch->page_count) return 0;
#else
        return 0;
#endif
    }

    int cursor = 5, tiles = 0;
    size_t bytes = 0;
    for (int i = 0; i < batch->page_count; ++i) {
        if (count - cursor < 4) return 0;
        RasterPage *page = &batch->pages[i];
        *page = (RasterPage){words[cursor], words[cursor + 1], words[cursor + 2],
                             words[cursor + 3], &batch->tiles[tiles]};
        cursor += 4;
        if (page->width < 1 || page->width > MAX_TARGET_SIDE ||
            page->height < 1 || page->height > MAX_TARGET_SIDE ||
            page->tile_count < 1 || page->tile_count > MAX_TILES - tiles ||
            count - cursor < 4 * page->tile_count) return 0;
        for (int j = 0; j < i; ++j) {
            if (batch->pages[j].index == page->index) return 0;
        }
        for (int j = 0; j < page->tile_count; ++j) {
            RasterTile *tile = &batch->tiles[tiles++];
            *tile = (RasterTile){words[cursor], words[cursor + 1], words[cursor + 2], words[cursor + 3], 0};
            cursor += 4;
            if (tile->x >= page->width || tile->y >= page->height ||
                tile->width < 1 || tile->width > MAX_TILE_SIDE || tile->width > page->width - tile->x ||
                tile->height < 1 || tile->height > MAX_TILE_SIDE || tile->height > page->height - tile->y) return 0;
            for (int k = 0; k < j; ++k) {
                const RasterTile *prior = &page->tiles[k];
                if (prior->x == tile->x && prior->y == tile->y &&
                    prior->width == tile->width && prior->height == tile->height) return 0;
            }
            tile->bytes = (size_t)tile->width * (size_t)tile->height * 3;
            if (tile->bytes > MAX_PIXEL_BYTES - bytes) return 0;
            bytes += tile->bytes;
            if (tile->bytes > batch->scratch_bytes) batch->scratch_bytes = tile->bytes;
        }
    }
    return cursor == count;
}

static int raster_header(int32_t kind, int32_t index, int32_t value) {
    const int32_t words[] = {RASTER_VERSION, kind, index, value};
    return write_all(words, sizeof words);
}

static int raster_ack(void) {
    uint8_t ack;
    ssize_t count;
    do {
        count = read(STDIN_FILENO, &ack, sizeof ack);
    } while (count < 0 && errno == EINTR);
    return count == 1 && ack == 1;
}

#if DEBUG
static void raster_test_fault(int32_t fault) {
    if (fault == UNEXPECTED_EXIT) raise(SIGKILL);
    if (fault == LOW_BUDGET || fault == TEST_TIMEOUT || fault == HOLD) {
        // Keep the active page intact until the supervisor stops us; alarm() is the backstop.
        for (;;) pause();
    }
}
#endif

// Returns a page status, or -1 if the reply pipe failed.
static int32_t raster_page(BlDjVuDocument *document, const RasterPage *job, uint8_t *pixels,
                           uint64_t deadline, int32_t debug_fault) {
    if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) return TIMEOUT;
    BlDjVuPageInfo info = {0};
    BlDjVuStatus state;
    while ((state = bl_djvu_page_info(document, job->index, &info)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    if (state != BL_DJVU_READY) return reply_status(state);
    if (info.width <= 0 || info.height <= 0 || info.rotation < 0 || info.rotation > 3) return UNREADABLE;
    if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) return TIMEOUT;

    BlDjVuPage *page = bl_djvu_start_page(document, job->index);
    if (!page) return UNREADABLE;
#if DEBUG
    os_log(raster_log, "DjVu raster batch started decode for page %{public}d", job->index);
#else
    (void)debug_fault;
#endif
    while ((state = bl_djvu_page_state(page)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    int32_t result = state == BL_DJVU_READY ? OK : reply_status(state);
    for (int32_t i = 0; result == OK && i < job->tile_count; ++i) {
        const RasterTile *tile = &job->tiles[i];
        if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) {
            result = TIMEOUT;
        } else if (!bl_djvu_render(page, job->width, job->height, tile->x, tile->y,
                                   tile->width, tile->height, pixels, tile->bytes)) {
            result = UNREADABLE;
        } else if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) {
            result = TIMEOUT;
        } else if (!raster_header(RASTER_TILE, job->index, i) || !write_all(pixels, tile->bytes)) {
            result = -1;
        }
#if DEBUG
        else if (i == 0 && debug_fault) {
            if (debug_fault == HOLD) os_log(raster_log, "DjVu raster batch holding page %{public}d", job->index);
            raster_test_fault(debug_fault);
        }
#endif
    }
    bl_djvu_release_page(page);
    if (result == OK && clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline) return TIMEOUT;
    return result;
}

static int run_batch(const RasterBatch *batch) {
    uint64_t deadline = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) + 10000000000ULL;
    BlDjVuDocument *document = bl_djvu_open(3);
    close(3);
    if (!document) return 1;
#if DEBUG
    os_log(raster_log, "DjVu raster batch opened document");
#endif
    BlDjVuStatus state;
    while ((state = bl_djvu_document_state(document)) == BL_DJVU_PENDING &&
           clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) < deadline) usleep(1000);
    uint8_t *pixels = state == BL_DJVU_READY ? malloc(batch->scratch_bytes) : NULL;
    int result = pixels ? 0 : 1;
    for (int i = 0; result == 0 && i < batch->page_count; ++i) {
        const RasterPage *page = &batch->pages[i];
        // Do not advance attribution (or touch the page) without supervisor approval.
        if (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) >= deadline ||
            !raster_header(PAGE_START, page->index, 0) || !raster_ack()) {
            result = 1;
            break;
        }
        int32_t fault = i == batch->debug_slot ? batch->debug_fault : 0;
        int32_t status = raster_page(document, page, pixels, deadline, fault);
        if (status < 0 || !raster_header(PAGE_TERMINAL, page->index, status)) {
            result = 1;
            break;
        }
        if (status == TIMEOUT) break;
    }
    free(pixels);
    bl_djvu_close(document);
    return result;
}

// Only the supervisor starts this executable, with a selected document on fd 3
// and a private reply pipe on stdout. Success is not published before reaping.
int main(int argc, const char *argv[]) {
    alarm(15);
    int32_t opcode;
    if (argc < 2 || !parse_word(argv[1], &opcode)) return 1;
    if (opcode == RASTER_BATCH) {
#if DEBUG
        raster_log = os_log_create("local.booklook", "DjVuRaster");
#endif
        RasterBatch batch = {0};
        return parse_batch(argc - 1, argv + 1, &batch) ? run_batch(&batch) : 1;
    }
    if (argc != 9 || (opcode != COUNT && opcode != INFO && opcode != TEXT)) return 1;
    int32_t args[8];
    for (int i = 0; i < 8; ++i) {
        if (!parse_word(argv[i + 1], &args[i]) || (i >= 2 && args[i] != 0)) return 1;
    }
    if (opcode == COUNT && args[1] != 0) return 1;
    BlDjVuDocument *document = bl_djvu_open(3);
    close(3);
    if (!document) return failure(BL_DJVU_UNREADABLE);
    int result = decode(document, args);
    bl_djvu_close(document);
    return result;
}
