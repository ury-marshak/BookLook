#include "DjVuCodec.h"
#include "DjVuLibre/ddjvuapi.h"
#include "DjVuLibre/miniexp.h"

#include <cstring>
#include <new>

// This private constructor bypasses both the upstream pathname and push-stream modes.
extern "C" ddjvu_document_t *booklook_ddjvu_create_fd(ddjvu_context_t *context, int fd);
extern "C" int booklook_ddjvu_is_blank(ddjvu_page_t *page);

struct BlDjVuDocument {
    ddjvu_context_t *context = nullptr;
    ddjvu_document_t *document = nullptr;
    char error[512]{};
    ~BlDjVuDocument() {
        if (document) ddjvu_document_release(document);
        if (context) ddjvu_context_release(context);
    }
};

struct BlDjVuPage {
    BlDjVuDocument *owner;
    ddjvu_page_t *page = nullptr;
    ~BlDjVuPage() { if (page) ddjvu_page_release(page); }
};

namespace {
BlDjVuStatus status(ddjvu_status_t value) {
    if (value == DDJVU_JOB_OK) return BL_DJVU_READY;
    if (value >= DDJVU_JOB_FAILED) return BL_DJVU_UNREADABLE;
    return BL_DJVU_PENDING;
}

void drain(BlDjVuDocument *session) {
    while (auto *message = ddjvu_message_peek(session->context)) {
        if (message->m_any.tag == DDJVU_ERROR && message->m_error.message)
            strlcpy(session->error, message->m_error.message, sizeof session->error);
        ddjvu_message_pop(session->context);
    }
}

bool validIndex(BlDjVuDocument *session, int index) {
    return index >= 0 && index < ddjvu_document_get_pagenum(session->document);
}
struct TextWriter {
    uint8_t *out;
    size_t remaining;
    int cells = 32768;
    int line = 0;
    int previousLine = -1;

    bool take(miniexp_t &list, miniexp_t &head) {
        if (--cells < 0 || !miniexp_consp(list)) return false;
        head = miniexp_car(list);
        list = miniexp_cdr(list);
        return true;
    }

    bool zone(miniexp_t list, int parent) {
        const char *types[] = {"page", "column", "region", "para", "line", "word"};
        miniexp_t head;
        if (!take(list, head) || !miniexp_symbolp(head)) return false;
        int type = 0;
        while (type < 6 && strcmp(miniexp_to_name(head), types[type]) != 0) ++type;
        if (type == 6 || type <= parent || (parent < 0 && type != 0)) return false;
        if (type <= 4) ++line;
        int32_t record[6] = {};
        for (int i = 0; i < 4; ++i) {
            if (!take(list, head) || !miniexp_numberp(head)) return false;
            record[i] = miniexp_to_int(head);
        }
        if (list == miniexp_nil) return true;
        if (!take(list, head)) return false;
        if (miniexp_stringp(head)) {
            if (list != miniexp_nil) return false;
            const char *text = nullptr;
            const size_t n = miniexp_to_lstr(head, &text);
            if (!n || record[0] >= record[2] || record[1] >= record[3]) return true;
            if (remaining < sizeof(record) || n > remaining - sizeof(record)) return false;
            record[4] = previousLine == line ? 0 : 1;
            record[5] = static_cast<int32_t>(n);
            memcpy(out, record, sizeof(record));
            memcpy(out + sizeof(record), text, n);
            out += sizeof(record) + n;
            remaining -= sizeof(record) + n;
            previousLine = line;
            return true;
        }
        do {
            if (!zone(head, type)) return false;
        } while (list != miniexp_nil && take(list, head));
        return list == miniexp_nil;
    }
};
}

const char *bl_djvu_version(void) { return ddjvu_get_version_string(); }

BlDjVuDocument *bl_djvu_open(int fd) {
    auto *session = new (std::nothrow) BlDjVuDocument;
    if (!session) return nullptr;
    try {
        session->context = ddjvu_context_create(nullptr);
        if (session->context) {
            ddjvu_cache_set_size(session->context, 0);
            session->document = booklook_ddjvu_create_fd(session->context, fd);
            if (session->document) return session;
        }
    } catch (...) { }
    delete session;
    return nullptr;
}

void bl_djvu_close(BlDjVuDocument *session) { delete session; }

const char *bl_djvu_error(const BlDjVuDocument *session) { return session->error; }

BlDjVuStatus bl_djvu_document_state(BlDjVuDocument *session) {
    try {
        drain(session);
        return status(ddjvu_document_decoding_status(session->document));
    } catch (...) { return BL_DJVU_UNREADABLE; }
}

int bl_djvu_page_count(BlDjVuDocument *session) {
    if (bl_djvu_document_state(session) != BL_DJVU_READY) return 0;
    try { return ddjvu_document_get_pagenum(session->document); }
    catch (...) { return 0; }
}

BlDjVuStatus bl_djvu_page_info(BlDjVuDocument *session, int index, BlDjVuPageInfo *info) {
    try {
        const auto state = bl_djvu_document_state(session);
        if (state != BL_DJVU_READY) return state;
        if (!validIndex(session, index)) return BL_DJVU_UNREADABLE;
        if (ddjvu_document_get_type(session->document) == DDJVU_DOCTYPE_INDIRECT)
            return BL_DJVU_UNAVAILABLE;
        ddjvu_pageinfo_t data{};
        const auto result = status(ddjvu_document_get_pageinfo(session->document, index, &data));
        if (result == BL_DJVU_READY) *info = {data.width, data.height, data.dpi, data.rotation};
        return result;
    } catch (...) { return BL_DJVU_UNREADABLE; }
}

BlDjVuStatus bl_djvu_text(BlDjVuDocument *session, int index, uint8_t *buffer, size_t *size) {
    try {
        drain(session);
        if (!validIndex(session, index)) return BL_DJVU_UNREADABLE;
        if (ddjvu_document_get_type(session->document) == DDJVU_DOCTYPE_INDIRECT) return BL_DJVU_UNAVAILABLE;
        const auto expr = ddjvu_document_get_pagetext(session->document, index, "word");
        if (expr == miniexp_dummy) return BL_DJVU_PENDING;
        if (expr == miniexp_nil) { *size = 0; return BL_DJVU_READY; }
        struct Release {
            ddjvu_document_t *document;
            miniexp_t value;
            ~Release() { ddjvu_miniexp_release(document, value); }
        } release{session->document, expr};
        TextWriter writer{buffer, BL_DJVU_TEXT_LIMIT};
        if (!writer.zone(expr, -1)) return BL_DJVU_UNREADABLE;
        *size = BL_DJVU_TEXT_LIMIT - writer.remaining;
        return BL_DJVU_READY;
    } catch (...) { return BL_DJVU_UNREADABLE; }
}

BlDjVuPage *bl_djvu_start_page(BlDjVuDocument *session, int index) {
    BlDjVuPageInfo info{};
    if (bl_djvu_page_info(session, index, &info) != BL_DJVU_READY) return nullptr;
    auto *page = new (std::nothrow) BlDjVuPage{session};
    if (!page) return nullptr;
    try {
        page->page = ddjvu_page_create_by_pageno(session->document, index);
        if (page->page) return page;
    } catch (...) { }
    delete page;
    return nullptr;
}

BlDjVuStatus bl_djvu_page_state(BlDjVuPage *page) {
    try {
        drain(page->owner);
        return status(ddjvu_page_decoding_status(page->page));
    } catch (...) { return BL_DJVU_UNREADABLE; }
}

void bl_djvu_release_page(BlDjVuPage *page) { delete page; }

int bl_djvu_render(BlDjVuPage *page, int page_width, int page_height,
                   int x, int y, int width, int height, uint8_t *buffer, size_t capacity) {
    if (!buffer || page_width <= 0 || page_height <= 0 || page_width > 32768 || page_height > 32768 ||
        x < 0 || y < 0 || width <= 0 || height <= 0 || width > page_width - x || height > page_height - y)
        return 0;
    const auto stride = static_cast<size_t>(width) * 3;
    if (static_cast<size_t>(height) > capacity / stride ||
        static_cast<size_t>(height) > (16 * 1024 * 1024) / stride)
        return 0;
    ddjvu_format_t *format = nullptr;
    try {
        format = ddjvu_format_create(DDJVU_FORMAT_RGB24, 0, nullptr);
        if (!format) return 0;
        ddjvu_format_set_row_order(format, 1);
        ddjvu_format_set_y_direction(format, 1);
        const ddjvu_rect_t page_rect{0, 0, static_cast<unsigned>(page_width), static_cast<unsigned>(page_height)};
        const ddjvu_rect_t tile{x, y, static_cast<unsigned>(width), static_cast<unsigned>(height)};
        const auto ok = ddjvu_page_render(page->page, DDJVU_RENDER_COLOR, &page_rect, &tile,
                                          format, stride, reinterpret_cast<char *>(buffer));
        ddjvu_format_release(format);
        if (!ok && booklook_ddjvu_is_blank(page->page)) {
            std::memset(buffer, 255, stride * static_cast<size_t>(height));
            return 1;
        }
        return ok;
    } catch (...) {
        if (format) ddjvu_format_release(format);
        return 0;
    }
}
