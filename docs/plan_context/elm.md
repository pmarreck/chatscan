# Interactive README migration

Owner: chatscan. Keep the working Pages release until the optimized Elm
replacement passes the same search, focus and selection tests.

The only page is generated from `site/page.html`. Keep the project root,
`index.html` and `README.html` equivalent. Preserve fragment navigation
(including `#demo`, `#thread`, `#example` and `#install`), history, metadata,
the Markdown-derived examples and the readable script-free fallback.

1. Use the project Nix pin (Elm 0.19.1) for an offline optimized build,
   elm-format 0.8.8, elm-test-rs 3.0.1 and elm-review 2.13.4. First
   confirm the test runner package for 3.0.1 before generating the offline
   package registry with elm2nix 0.4.0. Move the UI in `site/app.js`
   into Elm. Model loading, failures, edits and search results explicitly.
   Validate flags and tagged port messages. Ignore stale results. Keep
   SQLite FTS5 in memory and Ghostty behind small disposable adapters.
   Presets and free input must query the same seven fictional turns.
   Show the supported arguments, result, errors and local-only limits.
   No private logs, shell, storage, remote queries or embedding service.
2. Pin the tested MIT modules in `xattr_stream/web/shared/ghostty/v1` once
   published. The proposed API is not a release. Confirm the SHA, hashes,
   license and second integration in `os_counters` before use. Keep the
   48-character limit and command policy here. Pass raw chunks including
   split escape sequences to `LineEditor.feed`; use `paste`, `snapshot` and
   `position` for insertion, redraw and wrapped cursor placement. Verify
   arrows, history and draft restoration, Home/End, both delete directions,
   paste and Enter in mid-line against the actual submitted search.
3. Use the shared renderer for one cell-local 500 ms fade out and 500 ms
   fade in. Inspect painted pixels at quarter cycles, movement, resize and
   refocus. Check steady blur, hidden tabs and reduced motion, ordinary
   form carets, the focused outline and real scrolled drag-to-copy.
4. Check novel queries against native recall, bad input and recovery,
   init failures and unexpected browser errors. Exercise enabled controls
   and the full license disclosure with pointer, keyboard and touch.
   Inspect 320 px, phone, laptop and 3440 × 1440 layouts, zoom, deep links
   and fallback. Verify both public URLs and report the deployed revision.
