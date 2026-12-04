# Design

## Context

`DjVuPreviewController` schedules individual missing raster tiles and inserts each completion into the cache. `DjVuRequest` currently represents one operation with eight integers; its raster reply has one exact pixel length. `WorkerProcess` opens a pipe, launches a decoder, and waits for both the reply and reap. The worker opens fd 3 and calls `bl_djvu_start_page` per tile request. The C shim can render several rectangles against the same page handle, so no codec replacement is needed.

## Goals / Non-Goals

**Goals:** One document open per batch, one decode per page job, one UI publication per successful page job, and an end-to-end ordered list interface that requires no protocol rewrite to raise the production batch size later. Retain the existing process isolation, watchdog and memory accounting.

**Non-Goals:** Keeping decoder handles between requests, speculative rendering, merging OCR or metadata into raster jobs, introducing parallel workers, or replacing viewport tiles with full-resolution page buffers.

## Decisions

### One bounded request type for raster work

Use an internal raster operation containing an ordered array of `{pageIndex, targetSize, rectangles}` for one read-only document descriptor. Indices are distinct and zero-based; rectangle order defines pixel result order. Route interactive, sidebar and snapshot raster calls through the same batch client. The latter two request one rectangle on one page. Keep count, info and text as their existing standalone operations. A separate singleton raster wire format would leave the future scheduler change untested at the transport boundary.

Start with bounds of 4 page jobs, 64 rectangles total, and 16 MiB of aggregate packed RGB per request, in addition to the existing 1,024 pixel tile and 32,768 pixel target dimensions. This is protocol capacity, not the production scheduling limit of 1. Validate lengths, counts, unique indices and rectangles, geometry, exact payload sizes, and checked byte sums at each relevant boundary, before allocating from them. Pass bounded numeric request data to the child, not a URL or document path. Version the raster frame format and reject unknown or trailing data.

### Open once, decode and release one page at a time

Within the worker, open the descriptor once and follow the page array serially. Start a page once, reuse its handle for all its rectangles, and release it before starting the next. Keep only a bounded document cache and one tile-sized RGB scratch buffer in the worker, writing checked frames instead of building a second full reply in memory. Preserve the 512 MiB sampled budget for the entire worker, the existing whole-job deadlines and kill/reap behavior, and one active worker plus one pending supervisor job. A persistent worker or decoding several pages simultaneously would complicate cancellation, ownership and memory control.

### Commit complete page outcomes, not partial pixels

Use ordered, validated page-start and page-terminal records with exact-length tile frames in between. Coordinate page starts with the supervisor so attribution cannot advance to the wrong page while earlier output is still in the pipe (for example, acknowledge a validated start before decoding). The supervisor accumulates bounded complete page outcomes and returns a page-indexed result after reap. Keep fully framed earlier outcomes when a later page stops the worker; drop incomplete pixels. A recoverable decoder error is a terminal result for that page and can allow the next job to run. A crash, timeout, or verified budget stop ends the worker; report an error only for an attributable active page and leave untouched jobs eligible for a later request. If attribution is uncertain, return a generic batch failure without inventing a page-level budget cause. Only an observed threshold crossing and confirmed supervisor kill/reap can produce **Page too big**. Caller cancellation or generation replacement discards the entire stale batch, including its completed prefix.

A pre-start worker failure on a singleton request can show the generic error in its only requested slot, without implying a page decode or budget overrun occurred. For a multi-page request with no attributable active page, report the batch failure without marking every page failed or immediately resubmitting the same batch.

### Schedule by page; keep tile-sized storage and in-flight limits

Build the current viewport's prioritized list of missing tile keys, bounded by the existing cache allowance and the request limits. Send the highest-priority page's selected keys as a singleton array. Keep a pending job while its page, scale and tile work are still useful; cancel it when obsolete. Match replies against the document generation, request identity and current tile keys. Insert the whole successful group before invalidating that page; retain cached provisional imagery until replacement. Keep visible raster ahead of OCR and sidebar work. Account for the reply, image conversion and eviction together; don't retain the IPC buffer in image objects or charge only the final retained cache. Full-page raster buffers would remove tile seams but make zoom memory depend on page size rather than the viewport.

## Risks / Trade-offs

- [Atomic publication can delay the first new pixels] → Keep the old image where available; compare cold first-pixel latency as well as time to the complete viewport. Verify process starts and page decodes fall from one per missing tile to one per completed page job.
- [Larger IPC payloads can raise peak preview memory] → Bound aggregate bytes and headers, reuse worker scratch, avoid unnecessary supervisor/preview copies, and measure each process on signed long-document and high-density viewport runs. Keep the 16 MiB retained tile cap and 100 MiB preview target.
- [Batch termination can hide correct work or mislabel the failed page] → Test a three-page batch interrupted on the middle page, ordinary unavailable pages, malformed replies, and generation supersession. Test the same execution path the singleton uses.

## Migration Plan

Ship the app, extension, supervisor and worker together in one signed build; the private IPC format has no persisted state or external consumers. Benchmark against the current per-tile baseline before replacing it. Roll back by reinstalling the prior whole bundle. Enabling more than one page per production request is a separate scheduling decision and requires its own latency and memory evaluation.
