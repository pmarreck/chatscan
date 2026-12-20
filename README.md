# chatscan

[![Mechatron Prime CI](https://img.shields.io/endpoint?url=https%3A%2F%2Fthelio-nixos.tail66c90.ts.net%2Fbadges%2Fchatscan.json&style=for-the-badge)](https://thelio-nixos.tail66c90.ts.net/mechatron-prime/)
[![Build](https://github.com/pmarreck/chatscan/actions/workflows/build.yml/badge.svg?branch=yolo)](https://github.com/pmarreck/chatscan/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)

Find the chat that explains a code change, then read the turns around it. The chatscan CLI searches Claude Code, Codex, Gemini CLI and Grok Build by keyword or meaning. Here’s the decision behind a payment retry in the fictional Orbit session:

```console
$ chatscan recall idempotency --session orbit | jq -r '.results[] | "\(.session_id):\(.locator.line) \(.role): \(.excerpt.text)"'
orbit:5 user: Use one idempotency key per order, not per attempt.
```

[Search the Orbit conversation in your browser](https://pmarreck.github.io/chatscan/README.html) · Fictional data only. No installation or sign-in.

## Quick start

```bash
nix profile install github:pmarreck/chatscan
chatscan index --all-llms
chatscan "payment retry" --mode lexical
chatscan "payment retry" --all --role user
```

Search starts in the current project. Use `--all` for every indexed project, or `--project orbit` for a partial path. Re-run `index` to catch changes or start `chatscan watch --all-llms` (30-minute idle timeout by default).

The SQLite index contains conversation text. Keep it private. Keyword search works without a model. Indexing can send text to the configured embedding service (local Ollama by default); check `chatscan config` before using a remote endpoint.

## Read the surrounding turns

```bash
ref=$(chatscan recall "payment retry" --project-exact "$PWD" --max-bytes 12000 |
  jq -er '.results[0].ref // empty') &&
  chatscan expand "$ref" --before 2 --after 3 --max-bytes 16000
```

`recall` checks each excerpt against the original transcript. `expand` returns nearby visible turns in order. Both limit the final JSON by bytes. These commands support Claude, Codex and Gemini; Grok supports ordinary search only. Missing or changed records can leave gaps. A match alone doesn't establish what you decided.

## Build and test

```bash
git clone https://github.com/pmarreck/chatscan.git
cd chatscan
./build
./zig-out/package/bin/chatscan --help
./test
```

Nix pins Zig and SQLite. Run `nix build .#pages -o zig-out/pages` to open `zig-out/pages/README.html` locally. [Reproduce the example](site/README.md) or see the [command reference](docs/reference.md) for filters, configuration, project renames and the recall contract.

[MIT](LICENSE)
