{ pkgs, cli, revision, count }:
let
  ghostty = pkgs.fetchurl {
    url = "https://registry.npmjs.org/ghostty-web/-/ghostty-web-0.4.0.tgz";
    hash = "sha256-kL9HO2x/Q6teUu6Y2CleBPscawe5KOl5VInfHoy4gC4=";
  };
  sqlite = pkgs.fetchurl {
    url = "https://registry.npmjs.org/@sqlite.org/sqlite-wasm/-/sqlite-wasm-3.45.3-build1.tgz";
    hash = "sha256-BTEcw+GRrpMY7Xms7gwG+HG9mlWSqvw5IIMcnkEUAks=";
  };
  emscripten = pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/emscripten-core/emscripten/3.1.30/LICENSE";
    hash = "sha256-Ygp4CE/HypfAtd6pq/iR8//K39vzBSdvCZycThL8HYY=";
  };
in pkgs.runCommand "chatscan-pages" {
  nativeBuildInputs = [ cli pkgs.nodejs pkgs.jq pkgs.resvg ];
  inherit revision count;
  disallowedReferences = [ cli ];
} ''
  mkdir -p "$out" sessions/2026/05/08
  export XDG_CONFIG_HOME="$TMPDIR/config" CHATSCAN_LLM=codex
  export CHATSCAN_DB="$TMPDIR/orbit.sqlite3" CHATSCAN_CONVERSATION_DIR="$PWD/sessions"
  cp ${./rollout-orbit.jsonl} sessions/2026/05/08/rollout-orbit.jsonl
  chatscan index --embedding-url http://127.0.0.1:1
  chatscan recall idempotency --session orbit > hit.json
  chatscan expand "$(jq -er '.results[0].ref' hit.json)" --before 8 --after 8 > window.json
  tar xf ${ghostty} package/LICENSE package/dist/ghostty-web.umd.cjs
  tar xf ${sqlite} package/sqlite-wasm/jswasm
  cp ${emscripten} emscripten.txt
  cp ${../README.md} README.md
  cp ${../LICENSE} LICENSE
  resvg --width 32 ${./mark.svg} "$out/icon.png"
  resvg --width 180 ${./mark.svg} "$out/touch.png"
  resvg --skip-system-fonts --use-font-file ${pkgs.dejavu_fonts}/share/fonts/truetype/DejaVuSans-Bold.ttf ${./card.svg} "$out/card.png"
  node ${./.}/generate.mjs
  SITE="$out" SITE_SOURCE=${./.} node ${../tests/readme.mjs}
''
