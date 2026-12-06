# Design

## Context

The earlier candidate already reads EPUB cover metadata within a 250 ms preparation deadline and asks for a size using a 1000 × 720 point content envelope. DjVu uses an independent fixed 720-point page envelope. Finder honored per-file hints before a manual resize and kept the manually chosen panel size afterward. The user’s screenshots on a 1,117-point-tall Retina display show a stock PDF outer window around 1,015 points high and the EPUB around 765 points high, including Finder’s toolbar.

## Goals / Non-Goals

**Goals:** Compute a common, screen-aware initial size from each reader’s metadata and actual chrome, without additional decode or delaying foreground opening.

**Non-Goals:** Choosing Finder’s window position, overriding manual resize, forcing a full-cover fit, following XHTML cover wrappers, or changing standalone and snapshot sizes.

## Decisions

1. **Keep aspect-ratio acquisition format-specific.** EPUB uses the existing parser’s selected local cover, retaining the 4 MiB raster and 128 KiB SVG caps, validated isolated entry read, orientation-aware ImageIO property lookup, and bounded SVG dimensions or `viewBox` parsing. Do not inspect wrapper documents or load embedded links. DjVu reuses the current sandboxed first-page metadata request; its dimensions are already in display orientation and need neither rotation again nor DPI conversion. Neither path rasterizes or waits for rendering to determine size.
2. **Capture one display estimate in the Quick Look adapter.** On the main actor, use the attached preview window’s screen when available; otherwise use the best available AppKit screen (`NSScreen.main`, then the primary screen). Read `frame` and `visibleFrame` in points. Do not rely on the pointer location to determine where keyboard-driven Finder previews open. Capture geometry once for each preparation; do not listen for screen changes or resubmit when the view attaches. A pre-attachment screen estimate may differ from Finder’s final choice; verify the actual host behavior separately, especially on multiple monitors.
3. **Share one pure size calculation.** The adapter passes the measured geometry to a shared BookLookKit helper. Its outer height budget is the lesser of 90% of the full display height and usable height minus a modest edge inset (initially 16 points at each edge). Subtract a nominal 40 points for Finder’s toolbar to form the content height budget; this is an allowance, not a measurement of Finder chrome. Bound width by usable width minus the same edge insets. Fit the artwork inside both budgets without stretching it, treating the sidebar and reader margins as consumed space. EPUB supplies a 205-point sidebar and `16px max(18px, 4vw)` nominal padding at initial zoom; DjVu supplies its 126-point sidebar, 1-point spacing, 26-point footer, and native page margins. Reader-specific minimum usable dimensions can reject extreme ratios or reserve blank space without stretching the artwork. A wide document can be width-limited and shorter than 90%; do not increase width beyond the available display to force height.
4. **Preserve safe fallbacks and lifecycle.** When EPUB metadata is absent, late, or unusable, fit the default 2:3 reading pane into the screen budget. DjVu continues without a preference when usable first-page geometry is unavailable. If screen geometry is missing or invalid, preserve the preceding fixed envelopes through the shared sizing path: EPUB’s 1000 × 720 content envelope and 685 × 720 default, and DjVu’s 720-point nominal page envelope. Never enlarge a hint beyond a known display budget just to meet a minimum. Retain the existing 250 ms absolute deadline, cancellation, foreground independence, and preparation identity checks. Clear obsolete hints and publish at most one final preference for the current file; Finder controls all actual sizes.

**Finder follow-up:** Apply EPUB’s existing default-zoom chapter width (`49rem`) plus the sidebar as an additional cap on the screen-aware width budget, before fitting the ratio. This avoids requesting space that would show only wider gutters. Use the same width constant as the chapter CSS; do not change the CSS behavior, the no-display fixed policy, or DjVu’s sizing.

## Risks / Trade-offs

- **Cover art does not determine the actual opening layout.** → Treat it only as a size preference; do not touch page targets, CSS, or rendering. Use a known illustrated EPUB to observe the benefit separately from request verification.
- **Cover inspection can add latency or contend with EPUB reads.** → Bound bytes and elapsed time, keep foreground startup independent, and compare cold first-pixel and preparation timing with the fixed-hint build.
- **Finder can ignore or clamp the preference.** → Verify actual panel size separately from the adapter. Cover a small display and, where available, a secondary display; report a screen selection limitation rather than calling the estimate authoritative.
- **A larger Retina surface can increase compositor and render cost.** → Compare first pixels and native footprint against the installed fixed-envelope build at routine and larger viewports; record short-lived graphics peaks separately. Do not change reader memory policy to force a larger panel.

## Migration Plan

No persisted settings or registration changes. Use the usual signed whole-bundle install and retain the previous app bundle for rollback.
