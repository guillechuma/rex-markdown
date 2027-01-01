#!/usr/bin/env bash
# Tests the block on a Rex server of its own, so your sessions are not touched.
# Needs rex and jq. Takes about 15 seconds.
set -uo pipefail
unset REX_BLOCK REX_SESSION REX_SERVER REX_CONFIG

repo=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d)
server="unix:///tmp/rex-markdown-test-$$.sock"
failed=0 passed=0

r() { rex -S "$server" "$@"; }
trap 'r server stop >/dev/null 2>&1; rm -rf "$dir"' EXIT

mkdir -p "$dir/config/markdown" "$dir/files"
cp "$repo"/*.lua "$dir/config/markdown/"
cp "$repo"/examples/*.md "$dir/files/"
echo 'rex.plugin({ name = "com.guillechuma.markdown", module = "markdown" })' > "$dir/config/init.lua"
echo "return { folder = \"$dir/files\", width = 50, nonsense = 1 }" > "$dir/config/markdown_settings.lua"

r server start --state-dir "$dir/state" --restore=false --config "$dir/config/init.lua" --json > "$dir/server.json" \
  || { cat "$dir/server.json"; exit 1; }
session=$(r new test --json | jq -r .session_id)

open() {
  block=$(r block new -s "$session" com.guillechuma.markdown.viewer "$1") || exit 1
  r block call -s "$session" -b "$block" resize '{"columns":70,"rows":16}' >/dev/null
}
text() { r send -s "$session" -b "$block" "$1"; }
key() { r send-key -s "$session" -b "$block" "$@"; }
screen() { r capture -s "$session" -b "$block" --trim; }

# expect NAME TEXT: waits up to 5 seconds for TEXT to be on the screen.
expect() {
  for _ in $(seq 25); do
    if screen | grep -qF -- "$2"; then passed=$((passed + 1)); return; fi
    sleep 0.2
  done
  failed=$((failed + 1))
  printf 'FAILED: %s\n  expected to see: %s\n' "$1" "$2"
  screen | sed 's/^/  | /'
}
# first NAME TEXT: like expect, for the first line of the page.
first() {
  for _ in $(seq 25); do
    if screen | sed -n 3p | grep -qF -- "$2"; then passed=$((passed + 1)); return; fi
    sleep 0.2
  done
  failed=$((failed + 1))
  printf 'FAILED: %s\n  expected at the top: %s\n' "$1" "$2"
  screen | sed 's/^/  | /'
}

result=$(r do -s "$session" "$repo/tests/render_test.lua" repo="$repo" sample="$repo/examples/sample.md" --json)
if ! jq -e .checks >/dev/null 2>&1 <<< "$result"; then
  echo "FAILED: render tests did not run: $result"
  failed=$((failed + 1))
else
  passed=$((passed + $(jq '.checks - (.failures | length)' <<< "$result")))
  failed=$((failed + $(jq '.failures | length' <<< "$result")))
  jq -r '.failures | if type == "array" then .[] else empty end | "FAILED: " + .' <<< "$result"
fi

open "{\"path\":\"$dir/files/sample.md\"}"
first "opens a file" "Aurora 2.0"
text "]"; first "] goes to the next section" "What changed"
text "["; first "[ goes back a section" "Aurora 2.0"
text "2]"; first "counts" "Checklist"
text "gg"; first "gg goes to the start" "Aurora 2.0"
text "11G"; first "a count with G goes to a line of the file" "Startup is"
text "gg/SHIP"; expect "capitals matter when typed" "0/0"
key esc; text "/ship"; expect "search counts matches" "1/3"
key enter; text "n"; expect "n goes to the next match" "2/3"
text "N"; expect "N goes back" "1/3"
key esc; text "gg"; key tab; expect "tab selects a link" "follow"
key enter; first "enter follows it" "Rollout plan"
key ctrl+o; first "ctrl+o goes back" "Aurora 2.0"
key esc tab tab enter; first "links to sections" "Checklist"
text "gg"; sed 's/Aurora 2.0/Borealis 3.0/' "$repo/examples/sample.md" > "$dir/files/sample.md"
first "the page updates when the file changes" "Borealis 3.0"
text "l"; expect "l lists the files" "plan.md"
text "/plan"; key enter enter; first "opens a file from the list" "Rollout plan"

open '{}'
expect "lists the folder in the settings" "sample.md"
echo "return { folder = \"$dir/files/other\" }" > "$dir/config/markdown_settings.lua"
mkdir "$dir/files/other" && echo hi > "$dir/files/other/new.md"
open '{}'
expect "changed settings apply to the next pane" "new.md"
rm "$dir/config/markdown_settings.lua"
open "{\"path\":\"$dir/files/missing.md\"}"
expect "missing file" "does not exist"

cat > "$dir/files/table.md" <<'MD'
| Name | Notes |
|---|---|
| first | these words wrap inside the cell because there are many of them, and the needle phrase ends it |
| second | another needle phrase |
MD
open "{\"path\":\"$dir/files/table.md\"}"
text "/because there are many of them, and"; expect "search crosses lines inside a cell" "1/1"
key ctrl+u; text "needle phrase"; expect "search finds every cell" "1/2"
mkdir "$dir/files/many"; (cd "$dir/files/many" && for i in $(seq 1500); do echo "$i" > "$i.md"; done)
open "{\"path\":\"$dir/files/many\"}"
expect "lists more than 300 files" "1/1500"

log=$(jq -r .log_path "$dir/server.json")
if grep -q 'no setting called nonsense' "$log"; then passed=$((passed + 1)); else
  failed=$((failed + 1)); echo "FAILED: an unknown setting is reported in the log"
fi
if grep -E 'level=(WARN|ERROR)|was ignored' "$log"; then
  failed=$((failed + 1)); echo "FAILED: the log has warnings"
fi

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
