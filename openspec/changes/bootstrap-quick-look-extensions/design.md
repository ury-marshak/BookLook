# Design

## Context

BookLook starts with a roadmap but no app, generated project, tests, or EPUB fixtures. See [proposal.md](proposal.md) for motivation and the [integration](specs/quick-look-integration/spec.md) and [harness](specs/preview-harness/spec.md) specs for behavior. The design targets macOS 14+, Swift, and code-built UI; an arm64-only build is acceptable.

## Goals / Non-Goals

**Goals:** Exercise the installed extension packaging and use the same rendering paths from the host so harness results help isolate Quick Look failures.

**Non-Goals:** Establish exact Quick Look process limits or design the APIs for future document pagination and rendering.

## Decisions

1. **Generate one app bundle hosting both extensions.** Define the `BookLook`, `BookLookKit`, `BookLookPreview`, and `BookLookThumbnail` targets in `project.yml`. Use explicit extension point metadata and `org.idpf.epub-container`, package both `.appex` bundles under the host's `Contents/PlugIns`, and embed the shared framework under `Contents/Frameworks` with runpaths that resolve from the app and both extensions. Use App Sandbox, ad-hoc signing (`CODE_SIGN_IDENTITY="-"`), and `local.booklook` bundle IDs. Verify the installed layout rather than relying on a successful compile. Separate host apps or copies of the shared framework would add packaging variation without testing anything Phase 0 needs.
2. **Use thin Quick Look adapters and shared placeholder rendering.** The view-based `QLPreviewingController` installs the same AppKit preview controller that `--open` hosts; the `QLThumbnailProvider` and harness use the same drawing routine. Only read file metadata, not the EPUB body. The thumbnail renderer scales to the request's drawing bounds and avoids a full-size intermediate bitmap. Compared with generating independent harness screenshots or a static preview reply, this tests the view-based integration intended for Phase 1 while keeping the test path representative.
3. **Run the harness in the host executable.** Dispatch CLI modes before presenting the normal setup window. `--snapshot` lays out and captures the shared view (page 1 only during Phase 0); `--thumbnail` draws into a bitmap within the requested pixel bounds. Reject invalid sizes or sizes whose bitmap allocation would be unsafe before drawing. Open and write only accessible caller-specified paths. Use a permitted test location if App Sandbox denies a path; do not remove the sandbox or broaden entitlements to make testing easier. A separate tool would make it easier to drift from the installed host's rendering and sandbox behavior.
4. **Use process peak physical footprint for the harness guardrail.** Read the lifetime peak from Darwin process resource usage rather than relying on one end-of-run sample. Use a documented preview budget near the roadmap's 100 MB working estimate and a lower thumbnail budget, measured separately in fresh invocations. These budgets are development guardrails, not claims about macOS limits; the host's baseline counts toward its peak. Log mode, peak, budget, and result, and fail PNG invocations that exceed budget.

## Risks / Trade-offs

- `pluginkit` can list an extension without Finder choosing it → Treat registration and Finder invocation as separate checks. Identify competing EPUB extensions or consult logs if the placeholder does not appear. `qlmanage` is best-effort only.
- The filename and file size cannot be legible at every thumbnail size → Keep tiny outputs visually identifiable; verify full text at larger sizes.
- No smoke-test EPUB is currently checked in → Obtain one readable `.epub` in `samples/` for harness and Finder verification. Do not require large, malformed, or directory-package reader fixtures for this placeholder phase.

## Migration Plan

No data migration. Build the host, replace any previous development copy of `~/Applications/BookLook.app`, and launch it once. To roll back, disable the extensions in System Settings or remove the development app.
