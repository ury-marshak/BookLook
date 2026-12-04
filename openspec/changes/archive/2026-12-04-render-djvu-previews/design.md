# Design

## Context

`BookLookPreview` and the host harness currently instantiate `EPUBPreviewController` directly; DjVu is not connected to either UI yet. BookLook targets macOS 15 on arm64 and uses a 100 MiB development target for the preview process. The local bundled sample is 544 pages (about 6.5 MiB on disk), with mixed codecs, shared dictionaries, and embedded text. The descriptor prototype demonstrated bounded random-access reads, but a valid 4,200 × 4,200 JPEG layer used 104.5 MiB of peak native footprint even for a 240 × 320 output. The separate Quick Look probe (including Finder) confirmed that an ad-hoc-signed nested XPC service can kill and reap its worker and render another page in the same preview. A worker reached 1,027 MiB in the follow-up trial on macOS 26.5.2 before a deliberate kill; that is not an OS kill threshold or a macOS 15 runtime result.

## Goals / Non-Goals

- Share format routing and reader lifecycle between Quick Look and the harness, without forcing EPUB's reflow or snapshot model on DjVu.
- Bound input reads, native jobs, and retained UI buffers independently. Prove single-file access and isolated worker recovery before building the reader around the decoder.
- No additional Quick Look extension, privilege expansion, Homebrew dependency, OCR, network access, cross-file document assembly, or distribution work. Text selection is page-local. Finder file thumbnails and the legacy `--thumbnail` command are unchanged.

## Decisions

### Reuse a single preview extension and the installed DjVu type

`UTType(filenameExtension:)` resolves both `.djvu` and `.djv` to declared `org.djvuzone.djvulibre.djvu`; Launch Services identifies DjView as its exporter. `mdls` did not return metadata for the sample. Add the same identifier to `QLSupportedContentTypes` in `Config/Preview-Info.plist`. Import that identifier in the host for machines without DjView, with both extensions, MIME `image/vnd.djvu`, and `public.image` / `public.data` conformance. An imported fallback avoids inventing a competing UTI and does not replace an installed app's export. Do not add a broad `public.image` preview claim or change the default opening app.

Use a shared, extension-safe format selector in `BookLookKit` to choose the reader; it can recognize the two suffixes case-insensitively for the harness even without a Launch Services match. Keep EPUB ZIP and directory-package behavior. Mount the chosen child full-size without taking ownership of panel sizing; on a new request or disappearance, stop the old reader and invalidate its session before publishing new results. Return a loading surface promptly and do not await the decoder in Quick Look preparation.

### Gate implementation on a source-built, single-file decoder

The local SwiftPM package pins DjVuLibre 3.5.30 (`https://downloads.sourceforge.net/djvu/djvulibre-3.5.30.tar.gz`; expected SHA-256 `ee5e457d4cfebe566f94b99e5e3d3cc7f5c79ddb741c2ac2ba2e456f00329644`) and its static JPEG dependency for legacy layers. Preserve upstream codec coverage, the Darwin configuration, source provenance, patches, and GPL-2.0-or-later notices. Statically link the package into the decoder worker through `project.yml` instead of linking it into the production `BookLookKit` framework. The worker's C shim hides C++ types, contains exceptions, and owns handle lifetimes. Verify arm64/macOS 15 deployment, inside-out ad-hoc signing, and system-only dylib dependencies.

Use a seekable reader backed only by an open handle to the selected file. Audit the pinned upstream path and, if needed, carry a small documented patch in the SwiftPM source to bind the decoder's source pool to that handle and refuse any auxiliary open. The public filename constructor alone can open related files; the public push-stream constructor can accumulate the entire compressed file even when fed in chunks. Neither is an acceptable drop-in. Verify bundled shared dictionaries still resolve within the selected file and that indirect or malformed component references cannot cause cross-file reads, even in the harness where multiple staged files might be readable. Keep the document index and mark missing dependent pages unavailable when the index is readable. If a bounded, single-file adapter cannot be demonstrated, stop and report the blocker; do not fall back to whole-file buffering or sandbox-dependent path opens.

### Isolate native decoding and recover at the numbered page

The preview and the interactive harness open only the selected file and pass a read-only descriptor to their bundled, sandboxed XPC supervisor. Only the supervisor spawns and reaps a sandbox-inheriting worker; it forwards the descriptor, never a pathname. Keep document identity, known page count and geometry, scroll anchor, and the bounded window of UI images in the preview. Pass typed page metadata, bounded raster tiles and text runs back, not decoder objects or an entire book. Use a single active decoder worker per host and serialize the requests so a stop can be attributed to a single numbered page. Coalesce superseded work and do not let rapid preview replacement accumulate workers. Use the same client and supervisor logic in both hosts.

The initial worker memory budget is **512 MiB**, separate from the **100 MiB preview-process development target**. The supervisor enforces the worker budget independently of progress in the decoder, using a process-memory measurement verified to work with the packaged sandbox. Prefer physical footprint if measurable from the supervisor; otherwise validate and record the available resident-memory metric and report it by name. Monitor from launch, terminate and reap a worker observed over budget, and record the measured size and cause before publishing the page failure. The worker's budget is a supervised threshold, not an allocator hard limit or a promise that the OS cannot kill the worker or preview first. Keep the supervisor small and measure it separately.

On an observed memory-budget stop, show **Page too big** in the affected page's slot, with the explanation that it needs more memory to render. Keep the document position and numbered sidebar intact, do not retry the same page automatically during the preview, and use a fresh worker for another page. A timeout, decode failure, or child death of unknown cause is a distinct page-local failure, not evidence that the page is too big. If the index is unreadable, use the document-level error instead. Tag replies by document and layout generation; stale or cancelled requests do not set an error on the current document.

### Prioritize a window of page work

Inside the worker, serialize decoder ownership and pump `ddjvuapi` messages with deadlines. Treat `ddjvu_job_stop` as best effort, not a join; the supervisor can terminate and reap a stuck child. Cancellation and deadline handling are separate from the memory-budget result. Never wait on the main actor for decoder completion.

Use a native `NSScrollView` with a tiled document view. Keep the exact page count and lightweight page geometry, reserve space for unmeasured pages using an initial size estimate, and refine on demand in bounded batches. Anchor the viewport to page index and position within the page when layout changes. Once a viewport jump is requested, schedule its page and visible tiles first; fill nearby pages afterward and process visible sidebar cells at lower priority. Sidebar rows stay navigable while their images are pending; update the sidebar selection without triggering a second jump.

Limit native decode concurrency, decoder cache, raster dimensions and byte arithmetic, and total retained bytes for backing images, sidebar images, and text. Evict distant items and cancel or coalesce outdated work; do not allocate a full zoomed page when only a tile is visible. `ddjvu_page_render` takes a target page rectangle and a smaller render rectangle; set row order and origin explicitly. Reuse provisional images during a gesture, then replace them with tiles at the settled display scale (up to source detail). Tiling limits output allocation, not peak decoder-internal work; reject unsafe dimensions or other demonstrably unsupported workloads cleanly rather than imposing a page-count cutoff.

### Keep scan and text in the same coordinate space

Read embedded text for visible or selected pages only. Parse bounded MiniExp trees into ordered text runs with boxes (word granularity when available, line or coarser when necessary), copy data before releasing the decoder expression, and treat pending, absent, and failed text results separately. Convert unrotated bottom-left text coordinates through the decoder's page orientation and the same scaling and offsets as the image. Use the actual scan dimensions; text bounds need not match the image header. Draw the selection in the page view and use standard Copy for its Unicode text. Validate rotation, zoom, and copied order with known text, not only hits on unrotated pages.

### Use the same render path for harness validation

The harness keeps its existing commands and measures the preview, supervisor, and worker separately for DjVu. `--page-count` reads the exact count without rendering the book. `--snapshot` requests the numbered page rendered to fit the default canvas without the sidebar; it returns a diagnostic and no PNG if the page exceeds the worker budget or cannot be rendered for another reason. Use the same production client and worker lifecycle rather than a separate CLI decoder. Keep EPUB estimates and directory-package input support intact.

## Risks / Trade-offs

- **Peak memory can be dominated by a native decode, and a sampled threshold can overshoot.** Bound dimensions, output byte counts, IPC payloads, and active work as well as monitoring process memory. Verify real measurements with a deterministic budget-crossing test that recovers in the same preview without inducing system-wide pressure. Test a larger input, cold far jumps, repeated passes, and rapid replacement. Check per-process footprint and work-window diagnostics together.
- **Page-size estimates shift distant offsets.** Resolve the requested page before settling a jump and preserve the current page and intra-page anchor as estimates elsewhere are corrected.
- **Some encodings or damaged components may be unrenderable.** Preserve upstream codec coverage where available; isolate a page-level error when possible. Fixture coverage includes shared dictionaries, JPEG layers, truncation, and indirect components.
- **DjView has a legacy Quick Look registration on the development Mac.** Check Quick Look registration and test Finder selection explicitly. If a competitor wins, record that separately; harness success is not a Finder pass. Test type recognition with the imported declaration on a system without a DjVu exporter, without changing the user's installed apps to simulate it.

## Migration Plan

Regenerate the Xcode project, install and launch the rebuilt host, and verify a single BookLook preview extension serves both formats and no file-thumbnail extension is present. There are no persisted DjVu settings or caches to migrate. Reinstalling the previous preview-only EPUB build rolls back the new reader and type declaration.
