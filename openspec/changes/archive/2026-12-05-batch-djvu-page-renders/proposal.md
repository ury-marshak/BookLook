# Proposal

## Why

DjVu pages visibly fill in a tile at a time. The current reader starts a new worker for every missing tile, so tiles from the same scan repeat process startup, document open, and page decode work.

## What Changes

- Keep viewport tiles, but render all missing tiles selected for one page together from one decoded page. Present the finished tile group together rather than publishing individual tile replies from separate processes.
- Make the render request a bounded, ordered array of page jobs for one selected file. Implement and test the multi-page path end to end now, but have production callers submit arrays of exactly one page. A later scheduling change can choose several pages without redesigning the client, IPC, or worker.
- Keep the sandboxed disposable worker, descriptor-only access, cancellation and reaping, and the 512 MiB monitored worker budget. A failed page must not poison unrelated pages or cause retries of a known over-budget page.
- Compare time to first visible pixels and to a fully rendered viewport against the current signed build, while checking the 100 MiB preview target.

Out of scope: enabling multi-page batches in production, prefetching, concurrent or persistent workers, changing budgets, and changes to EPUB or Finder registration.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `djvu-reading`: Publish a page's requested viewport tiles together, reuse one page decode per render job, and retain page-local recovery when the render pipeline accepts an array of pages.

## Impact

Changes the DjVu render scheduler and cache insertion in `BookLookKit`, render request and reply validation in `Sources/DjVuIPC`, and serial page execution in the existing supervisor and worker. Sidebar and snapshot rendering use the same singleton page-array contract; page-count, metadata, and text commands keep their existing behavior. No new dependencies, entitlements, bundle targets, file claims, or deployment changes.
