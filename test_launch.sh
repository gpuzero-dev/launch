#!/usr/bin/env bash
# launch.sh against a server that answers as GitHub and as GPU Zero.
# In a container: docker run --rm -v "$PWD:/a:ro" -w /a ubuntu:24.04 bash -c \
#   'apt-get -qq update && apt-get -qq install -y curl jq python3 shellcheck > /dev/null && bash test_launch.sh'
set -euo pipefail
cd "$(dirname "$0")"
shellcheck launch.sh test_launch.sh

dir=$(mktemp -d)
cat > "$dir/server.py" <<'PY'
import json, sys, pathlib
from http.server import BaseHTTPRequestHandler, HTTPServer
work = pathlib.Path(sys.argv[1])
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def reply(self, status, body):
        self.send_response(status); self.end_headers(); self.wfile.write(json.dumps(body).encode())
    def do_GET(self):
        with open(work / "asked", "a") as f: f.write(self.path + "\n")
        self.reply(200, {"value": "the.secret.token"})
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        with open(work / "posts", "a") as f:
            f.write(json.dumps({"path": self.path, "auth": self.headers["Authorization"], "body": json.loads(body)}) + "\n")
        answers = json.loads((work / "answers").read_text())
        status, answer = answers.pop(0)
        (work / "answers").write_text(json.dumps(answers))
        self.reply(status, answer)
server = HTTPServer(("127.0.0.1", 0), Handler)
(work / "port").write_text(str(server.server_port))
server.serve_forever()
PY
python3 "$dir/server.py" "$dir" &
server=$!
trap 'kill "$server"; rm -rf "$dir"' EXIT
until [ -s "$dir/port" ]; do sleep 0.1; done
url="http://127.0.0.1:$(cat "$dir/port")"

# launch <answers> [NAME=value ...]: its output in $out, its exit code in $code.
launch() {
  printf '%s' "$1" > "$dir/answers"; shift
  rm -f "$dir/posts" "$dir/asked" "$dir/output"; touch "$dir/posts" "$dir/output"
  code=0
  out=$(env INPUT_KIND=run INPUT_SCRIPT=train.py INPUT_RUN= INPUT_FROM_STEP= INPUT_NAME= INPUT_GPU= INPUT_GPUS= \
    INPUT_PARAMS= INPUT_SECRETS= INPUT_DEPENDS_ON= INPUT_ON_RUNNING=queue INPUT_WORKSPACE= INPUT_PROJECT= \
    INPUT_API_URL="$url/" RETRY_SECONDS=0 GITHUB_OUTPUT="$dir/output" \
    ACTIONS_ID_TOKEN_REQUEST_URL="$url/token?api-version=2" ACTIONS_ID_TOKEN_REQUEST_TOKEN=asker \
    "$@" bash launch.sh 2>&1) || code=$?
}
is() { [ "$1" = "$2" ] || { echo "line ${BASH_LINENO[0]}: got '$1', wanted '$2'"; echo "$out"; exit 1; }; }
has() { [[ "$out" == *"$1"* ]] || { echo "line ${BASH_LINENO[0]}: no '$1' in: $out"; exit 1; }; }
posts() { wc -l < "$dir/posts" | tr -d ' '; }
sent() { jq -c "$1" "$dir/posts"; }

ok='[[200, {"run": "a-001", "state": "queued", "message": null}]]'

launch "$ok"
is "$code" 0
is "$(sent .body)" '{"kind":"run","script":"train.py","on_running":"queue"}'
is "$(sent .path)" '"/api/github/launch"'
is "$(sent .auth)" '"Bearer the.secret.token"'
is "$(cat "$dir/output")" $'run=a-001\nstate=queued'
grep -qi 'audience=http%3A%2F%2F127.0.0.1%3A[0-9]*$' "$dir/asked"
# The token is masked and is nowhere else in the log.
is "$(grep -c 'the.secret.token' <<< "$out")" 1
has '::add-mask::the.secret.token'

# Every input, and values a shell or a JSON written by hand would break.
nasty=$(cat <<'END'
a "quoted" $(touch /tmp/pwned) `id` second line
END
)
launch "$ok" INPUT_KIND=fork INPUT_RUN=base-001 INPUT_FROM_STEP=200 INPUT_NAME="$nasty" INPUT_GPU=H100 INPUT_GPUS=2 \
  INPUT_PARAMS='{"lr": 0.001, "note": "it'"'"'s"}' INPUT_SECRETS=$'HF_TOKEN\n  WANDB_KEY \n\n' \
  INPUT_DEPENDS_ON=$'tokenizer\ncorpus' INPUT_ON_RUNNING=cancel INPUT_WORKSPACE=ada INPUT_PROJECT=trainer
is "$code" 0
is "$(sent 'del(.body.name).body')" '{"kind":"fork","script":"train.py","on_running":"cancel","run":"base-001","from_step":200,"gpu":"H100","gpus":2,"params":{"lr":0.001,"note":"it'"'"'s"},"secrets":["HF_TOKEN","WANDB_KEY"],"depends_on":[{"entry":"tokenizer"},{"entry":"corpus"}],"workspace":"ada","project":"trainer"}'
is "$(jq -j .body.name "$dir/posts"; echo x)" "${nasty}x"
[ ! -e /tmp/pwned ]

# What cannot be sent is said before anything is.
launch "$ok" INPUT_PARAMS='{lr: 1}';  is "$code" 1; is "$(posts)" 0; has 'params is not JSON'
launch "$ok" INPUT_PARAMS='[1]';      is "$code" 1; is "$(posts)" 0; has 'not a JSON object'
launch "$ok" INPUT_GPUS=two;          is "$code" 1; is "$(posts)" 0; has 'gpus is not a number'
launch "$ok" ACTIONS_ID_TOKEN_REQUEST_URL=; is "$code" 1; is "$(posts)" 0; has 'id-token: write'

# A refusal is final, in the backend's words, and cannot give the runner a command.
launch '[[403, {"detail": "Not connected.\n::set-output name=x::y"}]]'
is "$code" 1; is "$(posts)" 1; has '::error title=GPU Zero::Not connected. ::set-output'
is "$(grep -c '^::set-output' <<< "$out" || true)" 0
launch '[[422, {"detail": [{"loc": ["body", "gpus"], "msg": "too many"}]}]]'
is "$code" 1; has 'gpus: too many'

# No answer is tried again, with the same token.
launch '[[503, {}], [429, {}], [200, {"run": "a-002", "state": "waiting", "message": "Waiting."}]]'
is "$code" 0; is "$(posts)" 3; is "$(sent .auth | sort -u | wc -l | tr -d ' ')" 1; is "$(wc -l < "$dir/asked" | tr -d ' ')" 1
is "$(cat "$dir/output")" $'run=a-002\nstate=waiting'
launch '[[502, {}], [502, {}], [503, {"detail": "Try again in a minute."}]]'
is "$code" 1; is "$(posts)" 3; has 'Try again in a minute.'

echo "launch.sh: ok"
