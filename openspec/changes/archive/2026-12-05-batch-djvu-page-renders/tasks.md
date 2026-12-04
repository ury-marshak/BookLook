# Tasks

## 1. Baseline and batch protocol

- [x] 1.1 Capture a repeatable signed per-tile baseline on the current build, using a cold multi-tile page, a far jump, and settled zoom. Record time to first visible pixels and full viewport, worker starts, page decodes, and separate process peaks for comparison.
- [x] 1.2 Add the bounded ordered raster request and page-indexed reply contract. Add wire round-trip tests for singleton and nonconsecutive multi-page jobs, and rejection tests for empty, duplicate, truncated, oversized, invalid-geometry, out-of-order or mismatched records and pixel lengths. Keep count, info and text tests passing.

## 2. Worker and supervisor

- [x] 2.1 Execute the raster array using one document handle and one page handle at a time, with bounded scratch and validated results. Use a signed fixture to verify several tiles on one page and distinct pages in one worker: one document open, one decode per requested page, correct order, and matching pixels including a rotated page.
- [x] 2.2 Carry completed page outcomes through the supervisor's framed collection and reaping. Test an ordinary unavailable page, verified budget stop and unexpected exit on the middle page of three, as well as timeout and cancellation. Verify the completed prefix survives a worker failure, interrupted pixels are discarded, the last page can render in a fresh worker, cancellation publishes nothing, and no replacement worker overlaps an unreaped one. Keep test injection Debug-only.

## 3. Production client and reader

- [x] 3.1 Switch interactive, sidebar and snapshot raster calls to the common batch path; make production send exactly one page per request. In a signed multi-tile fixture verify one raster worker and one decode for the page job, one visible group update, and correct snapshots and thumbnails. Verify visible raster retains priority and count, info and OCR still work.
- [x] 3.2 Make cache insertion and generation handling page-aware. Test rapid scroll, zoom, close and file replacement during a batch; verify obsolete tiles cannot overwrite the current view, provisional imagery stays visible where available, retained tile bytes stay within 16 MiB, and page-local errors and no automatic retry of known budget stops are preserved.

## 4. Integration and comparison

- [x] 4.1 Run the full build and test suite, inspect signed DjVu and EPUB sample snapshots, and repeat the baseline plus long-document and high-density viewport checks. Record first-pixel and complete-viewport timings, worker and decode counts, and separately measured UI, supervisor and worker peaks in `roadmap.md`. Verify the one-worker-per-page-job reduction, compare latency including any first-pixel trade-off, and check the 100 MiB preview target and 512 MiB sampled worker limit. Investigate regressions before closing the change.
- [x] 4.2 Install the signed build and verify the existing preview registration and nested worker. Try `qlmanage`, then ask for a Finder visual check of page loading, settled zoom, and page-local recovery. Record actual Finder observations separately from harness evidence.
