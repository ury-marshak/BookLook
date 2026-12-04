#ifndef BOOKLOOK_DJVU_CODEC_H
#define BOOKLOOK_DJVU_CODEC_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

const char *bl_djvu_version(void);

typedef struct BlDjVuDocument BlDjVuDocument;
typedef struct BlDjVuPage BlDjVuPage;

typedef enum BlDjVuStatus {
    BL_DJVU_PENDING,
    BL_DJVU_READY,
    BL_DJVU_UNREADABLE,
    BL_DJVU_UNAVAILABLE,
} BlDjVuStatus;

typedef struct BlDjVuPageInfo {
    int width;
    int height;
    int dpi;
    int rotation;
} BlDjVuPageInfo;

// Caller owns the input descriptor; the document keeps a duplicate.
// Call only from one worker and release page handles before their document.
BlDjVuDocument *bl_djvu_open(int fd);
void bl_djvu_close(BlDjVuDocument *document);
BlDjVuStatus bl_djvu_document_state(BlDjVuDocument *document);
const char *bl_djvu_error(const BlDjVuDocument *document);
int bl_djvu_page_count(BlDjVuDocument *document);
BlDjVuStatus bl_djvu_page_info(BlDjVuDocument *document, int index, BlDjVuPageInfo *info);
BlDjVuPage *bl_djvu_start_page(BlDjVuDocument *document, int index);
BlDjVuStatus bl_djvu_page_state(BlDjVuPage *page);
void bl_djvu_release_page(BlDjVuPage *page);

// Top-left, row-major packed RGB. The caller owns the output buffer.
int bl_djvu_render(BlDjVuPage *page, int page_width, int page_height,
                   int x, int y, int width, int height, uint8_t *buffer, size_t capacity);

#ifdef __cplusplus
}
#endif

#endif
