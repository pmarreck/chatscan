# Reproduce the Orbit example

Run `nix build .#pages -o zig-out/pages` from the project root. Open
`zig-out/pages/README.html` in a browser. No web server is needed.
The root page is the same document. All fragments share a preview card.

The [build](default.nix) gives the real CLI a private database and only
[one fabricated Codex session](rollout-orbit.jsonl). It indexes that file,
runs the README query, checks its jq output and expands the reference.
Line 4 is deliberately hidden. Only the visible lines, roles and message
text go into the browser. No opaque references or local paths are exported.

Try `retry`, then **Next match**, **More context**, and **Reset**.
The search box and Ghostty prompt use the same SQLite FTS5 query.
This small demo supports words and digits, not the full CLI or shell.
The page works as a static example with scripting off.

Changes to Markdown, the CLI or the page trigger the Pages workflow.
Only the generated site is deployed. The revision in the HTML metadata
identifies the source commit when clean Git history is available.
