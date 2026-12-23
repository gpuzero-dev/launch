#!/usr/bin/env bash
# Ask GPU Zero to launch a run, with the token GitHub signs for this job.
set -euo pipefail

# An answer from GitHub or the API is printed on one line: a line of its own
# that began with "::" would be read by the runner as a command.
say() { printf '%s' "$1" | tr '\r\n' '  '; echo; }
fail() { printf '::error title=GPU Zero::'; say "$1"; exit 1; }

api="${INPUT_API_URL%/}"

if [ -z "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ] || [ -z "${ACTIONS_ID_TOKEN_REQUEST_TOKEN:-}" ]; then
  fail "This job cannot prove to GPU Zero which repository it is. Add 'permissions: { id-token: write }' to it."
fi

body=$(jq -n '
  def lines: split("\n") | map(gsub("^\\s+|\\s+$"; "")) | map(select(. != ""));
  def number($what): (tonumber? // error($what + " is not a number."));
  env as $e
  | { kind: $e.INPUT_KIND, script: $e.INPUT_SCRIPT, on_running: $e.INPUT_ON_RUNNING }
  + (if $e.INPUT_RUN != "" then { run: $e.INPUT_RUN } else {} end)
  + (if $e.INPUT_FROM_STEP != "" then { from_step: ($e.INPUT_FROM_STEP | number("from-step")) } else {} end)
  + (if $e.INPUT_NAME != "" then { name: $e.INPUT_NAME } else {} end)
  + (if $e.INPUT_GPU != "" then { gpu: $e.INPUT_GPU } else {} end)
  + (if $e.INPUT_GPUS != "" then { gpus: ($e.INPUT_GPUS | number("gpus")) } else {} end)
  + (if ($e.INPUT_PARAMS | test("\\S")) then
       { params: ($e.INPUT_PARAMS | (fromjson? // error("params is not JSON."))
                  | if type == "object" then . else error("params is not a JSON object.") end) }
     else {} end)
  + (if ($e.INPUT_SECRETS | test("\\S")) then { secrets: ($e.INPUT_SECRETS | lines) } else {} end)
  + (if ($e.INPUT_DEPENDS_ON | test("\\S")) then
       { depends_on: ($e.INPUT_DEPENDS_ON | lines | map({ entry: . })) }
     else {} end)
  + (if $e.INPUT_WORKSPACE != "" then { workspace: $e.INPUT_WORKSPACE } else {} end)
  + (if $e.INPUT_PROJECT != "" then { project: $e.INPUT_PROJECT } else {} end)
' 2>&1) || fail "${body#jq: error (at <unknown>): }"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The headers go through a file, so that no token is among a process's arguments.
(umask 077; printf 'Authorization: bearer %s\n' "$ACTIONS_ID_TOKEN_REQUEST_TOKEN" > "$work/github")
token=$(curl -sSf --retry 3 --max-time 30 -G -H @"$work/github" --data-urlencode "audience=$api" \
  "$ACTIONS_ID_TOKEN_REQUEST_URL" | jq -er .value) || fail "GitHub did not give this job its token. Run it again."
echo "::add-mask::$token"
(umask 077; printf 'Authorization: Bearer %s\n' "$token" > "$work/gpuzero")

# The same token at every try: GPU Zero launches once for each, so a launch
# whose answer was lost is found again and not paid twice.
for try in 1 2 3; do
  status=$(printf '%s' "$body" | curl -sS --max-time 90 -o "$work/answer" -w '%{http_code}' \
    -H @"$work/gpuzero" -H 'Content-Type: application/json' --data-binary @- "$api/api/github/launch") || status=000
  case "$status" in
    000 | 429 | 5??) [ "$try" = 3 ] || sleep "$((try * ${RETRY_SECONDS:-5}))" ;;
    *) break ;;
  esac
done

if [ "$status" != 200 ]; then
  # A refusal is one sentence, or the list of what is wrong with the request.
  why=$(jq -r '.detail | if type == "array" then map("\(.loc[1:] | join(".")): \(.msg)") | join("; ") else . // empty end' \
    "$work/answer" 2> /dev/null) || why=""
  fail "${why:-GPU Zero did not answer. Run this job again.}"
fi

run=$(jq -r '.run // "" | gsub("[\r\n]"; "")' "$work/answer")
state=$(jq -r '.state // "" | gsub("[\r\n]"; "")' "$work/answer")
printf 'run=%s\nstate=%s\n' "$run" "$state" >> "$GITHUB_OUTPUT"
say "$run: $state. $(jq -r '.message // ""' "$work/answer")"
