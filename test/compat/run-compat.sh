#!/usr/bin/env bash
# Compatibility + behaviour check: boot a REAL dsh of a given version with this
# plugin installed as a profile bundle, drive it with a scripted mock model, and
# assert the resulting trajectory.
#
# No GPU and no real model are needed: test/compat/mock-llm.py speaks enough of
# the OpenAI streaming protocol to script the agent's tool calls.
#
# Two scenarios:
#   1. the same `bash` call repeated REPEATS times — the action-identity cap must
#      deny everything after the first CAP-1 attempts;
#   2. a LOCAL-ADDRESS loop (a different path each turn, so only `site:127.0.0.1`
#      accumulates). There is no answerer in this profile, so the default
#      `localHosts: ask` must degrade to a DENIAL — and must not hang.
#
# Usage:
#   DSH_PREFIX=/tmp/dsh-compat
#   mkdir -p "$DSH_PREFIX" && cd "$DSH_PREFIX"
#   # `npm init -y` refuses a dot-named directory ("Invalid name: .rtb-compat-020"), and the
#   # default prefix is dot-named on purpose, so write the manifest directly.
#   printf '{"name":"dsh-compat","private":true}\n' > package.json
#   npm install --no-audit --no-fund @deepseek-ai/dsh@0.2.0-rc.2
#   DSH_PREFIX=$DSH_PREFIX ./test/compat/run-compat.sh
#
# TARGET: dsh 0.3.x — that is the only line this plugin is tested against now; 0.1.5, 0.1.7 and
# 0.2.x are historical. The version gate below refuses a mismatch rather than silently measuring
# the wrong dsh, and COMPAT_ALLOW_ANY_VERSION=1 overrides it for a deliberate historical check.
#
# Environment:
#   DSH_PREFIX   npm prefix holding node_modules/@deepseek-ai/dsh
#                (default: .rtb-compat-030 beside this repo, named for the target so a stale
#                0.2.x tree cannot be mistaken for it)
#   DSH_BIN      dsh executable (default: $DSH_PREFIX/node_modules/.bin/dsh)
#   COMPAT_HOME  throwaway DSH_HOME (default: $DSH_PREFIX/home)
#   MOCK_PORT    port for the mock model (default: 18999)
#   MOCK_REPEATS identical calls in scenario 1 (default: 4)
#   PLUGIN_SPEC  what to install into the profile (default: this checkout's path)
#
# Exits non-zero on the first failed assertion.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
PLUGIN_DIR=$(cd "$HERE/../.." && pwd)
# The dsh-under-test install lives in a throwaway prefix BESIDE this repo, so a
# ~300 MB node_modules tree never lands inside the working tree and `git status`
# stays clean. Point DSH_PREFIX somewhere else to reuse or replace it.
DSH_PREFIX=${DSH_PREFIX:-$(cd "$PLUGIN_DIR/.." && pwd)/.rtb-compat-020}
DSH_BIN=${DSH_BIN:-$DSH_PREFIX/node_modules/.bin/dsh}

# --- the target gate ---------------------------------------------------------------------------
# A version-agnostic prefix plus a version-agnostic script is how you end up reporting a 0.1.7
# measurement as "0.2.0 compatibility". Pin it.
COMPAT_TARGET=${COMPAT_TARGET:-0.3}
if [[ -x "$DSH_BIN" ]]; then
  DSH_VERSION=$("$DSH_BIN" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' | head -1 || true)
  if [[ "$DSH_VERSION" != "$COMPAT_TARGET".* ]]; then
    if [[ "${COMPAT_ALLOW_ANY_VERSION:-0}" == "1" ]]; then
      echo "warning: dsh ${DSH_VERSION:-unknown} is outside the ${COMPAT_TARGET}.x target; continuing because COMPAT_ALLOW_ANY_VERSION=1" >&2
    else
      echo "REFUSING: this suite targets dsh ${COMPAT_TARGET}.x, found ${DSH_VERSION:-unknown} in $DSH_PREFIX." >&2
      echo "          0.1.x is historical. Install the target (npm install @deepseek-ai/dsh@latest)" >&2
      echo "          or set COMPAT_ALLOW_ANY_VERSION=1 for a deliberate historical run." >&2
      exit 2
    fi
  fi
fi
COMPAT_HOME=${COMPAT_HOME:-$DSH_PREFIX/home}
MOCK_PORT=${MOCK_PORT:-18999}
# Scenario 1's repeat count is derived from the cap further down, once the plugin's
# own defaults have been read — see `MOCK_REPEATS=${MOCK_REPEATS:-$((CAP - 1))}`.
PLUGIN_SPEC=${PLUGIN_SPEC:-$PLUGIN_DIR}
ENDPOINT="http://127.0.0.1:${MOCK_PORT}/v1"

# Stable path on purpose: a `mktemp -d` log is gone by the time anyone asks why a
# scenario failed, and "the mock died mid-run" is the one failure this file explains.
LOG=${COMPAT_LOG:-$DSH_PREFIX/compat-mock.log}
MOCK_PID=''

cleanup() { [[ -n "$MOCK_PID" ]] && kill "$MOCK_PID" 2>/dev/null || true; }
trap cleanup EXIT

start_mock() {
  [[ -n "$MOCK_PID" ]] && kill "$MOCK_PID" 2>/dev/null || true
  # shellcheck disable=SC2086
  env "$@" python3 "$HERE/mock-llm.py" "$MOCK_PORT" > "$LOG" 2>&1 &
  MOCK_PID=$!
  sleep 2
  if ! curl -sf -o /dev/null "${ENDPOINT}/models"; then
    echo "FAIL: the mock model did not start on ${ENDPOINT} (see $LOG)" >&2
    cat "$LOG" >&2
    exit 1
  fi
}

# $1 label, $2 expected executed count, $3 expected total; rest: mock env pairs
run_scenario() {
  local label=$1 expected_executed=$2 expected_total=$3
  shift 3
  start_mock "$@"
  echo "=== $label ==="
  rm -rf "$COMPAT_HOME/sessions"
  # Restore the base patch, then append this scenario's extension when it gave one. A scenario
  # that turns on the curl backend must not change what the NEXT scenario's backend is.
  cp "$COMPAT_HOME/probe-patch-base.yml" "$COMPAT_HOME/profiles/probe/cordis.patch.yml"
  # dsh IMPORTS a hand-written settings.yaml once and renames it to settings.yaml.imported, so the
  # mock provider it declares exists for the FIRST scenario only. Measured here: scenario 2 died on
  # `NO_ADAPTER: no adapter registered for provider "mock"`. Put the file back and clear the marker
  # so each scenario imports it afresh.
  cp "$COMPAT_HOME/probe-settings-base.yaml" "$COMPAT_HOME/settings.yaml"
  rm -f "$COMPAT_HOME/settings.yaml.imported"
  if [[ -n "${EXTRA_PATCH:-}" ]]; then
    printf '%s\n' "$EXTRA_PATCH" >> "$COMPAT_HOME/profiles/probe/cordis.patch.yml"
  fi
  DSH_HOME="$COMPAT_HOME" MOCK_API_KEY=mock timeout 600 "$DSH_BIN" --profile probe "compat check" 2>&1 | tail -3
  COMPAT_HOME="$COMPAT_HOME" EXPECT_EXECUTED="$expected_executed" EXPECT_TOTAL="$expected_total" \
    LABEL="$label" EXPECT_ADVISORY="${EXPECT_ADVISORY:-}" EXPECT_DENIAL="${EXPECT_DENIAL:-}" \
    EXPECT_TEXT="${EXPECT_TEXT:-}" EXPECT_FILE="${EXPECT_FILE:-}" EXPECT_ANY_ERROR="${EXPECT_ANY_ERROR:-}" \
    MOCK_LOG="$LOG" python3 - <<'PY'
import glob, json, os, subprocess, sys

home = os.environ['COMPAT_HOME']
expected_executed = int(os.environ['EXPECT_EXECUTED'])
expected_total = int(os.environ['EXPECT_TOTAL'])

files = glob.glob(f'{home}/sessions/**/session*.jsonl.zstd', recursive=True)
if not files:
    sys.exit('FAIL: no session was written')

results = []
whole_log = ''
for path in files:
    raw = subprocess.run(['zstd', '-dc', path], capture_output=True, text=True).stdout
    whole_log += raw
    for line in raw.splitlines():
        try:
            event = json.loads(line)
        except Exception:
            continue
        if event.get('type') != 'tool/result':
            continue
        message = event['data']['message']
        # The payload shape MOVED in session format 4 (dsh 0.1.7):
        #   v3  message.content[] -> {type:'tool-result', isError, content:[{type:'text'}]}
        #   v4  the message IS the result: {role:'tool', toolCallId, isError, content:[{type:'text'}]}
        # Accepting only the nested shape silently yielded ZERO results on 0.1.7 while the
        # run itself was fine, and the failure then read as if the plugin had hung.
        blocks = [b for b in message.get('content', []) if b.get('type') == 'tool-result']
        if blocks:
            for block in blocks:
                text = '\n'.join(x.get('text', '') for x in block.get('content', []) if isinstance(x, dict))
                results.append((bool(block.get('isError')), text))
        elif message.get('role') == 'tool':
            text = '\n'.join(x.get('text', '') for x in message.get('content', []) if isinstance(x, dict))
            results.append((bool(message.get('isError')), text))

for i, (is_error, text) in enumerate(results, start=1):
    print(f'  attempt {i}: isError={is_error} | {text.splitlines()[0][:90]}')

if len(results) != expected_total:
    mock_log = os.environ.get('MOCK_LOG', '')
    provider_failures = whole_log.count('"TRANSPORT"') + whole_log.count('"kind":"error"')
    if provider_failures:
        why = (f'{provider_failures} provider failure(s) are recorded in the session, so no tool '
               f'call could ever happen: the model endpoint was unreachable, not the plugin. '
               f'Mock log: {mock_log}')
    else:
        why = f'no provider failure was recorded, so the run died before issuing calls. Mock log: {mock_log}'
    sys.exit(f'FAIL: expected {expected_total} tool results, saw {len(results)}.\n  {why}')
executed = [r for r in results if not r[0]]
denied = [r for r in results if r[0]]
if len(executed) != expected_executed:
    sys.exit(f'FAIL: expected {expected_executed} executed attempts, saw {len(executed)}')
if len(denied) != expected_total - expected_executed:
    sys.exit(f'FAIL: expected {expected_total - expected_executed} denied attempts, saw {len(denied)}')
expect_text = os.environ.get('EXPECT_TEXT', '')
if expect_text and not any(expect_text in text for _, text in results):
    sys.exit(f'FAIL: no executed result carried {expect_text!r}; the tool did not do its job.\n  '
             + repr([t[:160] for _, t in results]))
expect_file = os.environ.get('EXPECT_FILE', '')
if expect_file:
    written = glob.glob(expect_file, recursive=True)
    if not written:
        sys.exit(f'FAIL: {expect_file} was never written')
    sizes = [(p, os.path.getsize(p)) for p in written]
    if all(size == 0 for _, size in sizes):
        sys.exit(f'FAIL: {expect_file} exists but every match is empty: {sizes}')
    print('  wrote: ' + ', '.join(f'{p} ({size}B)' for p, size in sizes))

denial = os.environ.get('EXPECT_DENIAL', '')
if denial:
    if denial not in whole_log:
        sys.exit(f'FAIL: the denial text {denial!r} never reached the model')
    print(f'  -> denial carried: {denial!r}')

advisory = os.environ.get('EXPECT_ADVISORY', '')
if advisory:
    # The advisory is a plugin notice: it reaches the model as its own user-role
    # message (`source.kind: 'plugin'`), not inside the tool result text. Search the
    # whole log rather than the results.
    if advisory not in whole_log:
        sys.exit(f'FAIL: the session never carried the expected advisory {advisory!r}')
    print(f'  -> advisory delivered: {advisory!r}')

# Both markers are the breaker's own: the escalation gate's repeat denial and the
# shell HTTP block's refusal. Either means the model was told WHY it was stopped.
markers = ('REPEAT_TOOL_BLOCKED', 'SHELL_HTTP_BLOCKED')
breaker = [t for _, t in denied if any(m in t for m in markers)]
if denied and not breaker and os.environ.get('EXPECT_ANY_ERROR', '') != '1':
    sys.exit('FAIL: no denied attempt carried the breaker\'s own message: '
             + repr([t[:120] for _, t in denied]))
print(f'  -> {len(executed)} executed, {len(denied)} denied, '
      f'{len(breaker)} with the breaker\'s own message')
PY
}

echo "=== dsh under test ==="
DSH_VERSION_UNDER_TEST=$("$DSH_BIN" --version 2>&1 | tail -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+[^[:space:]]*' | head -1)
"$DSH_BIN" --version 2>&1 | tail -1

rm -rf "$COMPAT_HOME"
mkdir -p "$COMPAT_HOME/profiles/probe"
cat > "$COMPAT_HOME/settings.yaml" <<YAML
llm-pi-ai:
  providers:
    mock:
      apiKeyEnv: MOCK_API_KEY
      api: openai-completions
      baseURL: ${ENDPOINT}
      models:
        - id: mock-model
          contextWindow: 65536
          maxTokens: 4096
          input: [ text ]
agent-default-model: { provider: mock, model: mock-model }
YAML

# The plugin is mounted the way a user would: as a bundle, so its own
# cordis.patch.yml provides the row (this also exercises the dsh.bundle path).
cat > "$COMPAT_HOME/profiles/probe/package.json" <<'JSON'
{
  "name": "dsh-profile-probe",
  "private": true,
  "dependencies": {},
  "dsh": {
    "profile": {
      "bundles": ["@deepseek-ai/dsh-base", "@deepseek-ai/dsh-headless", "dsh-repeat-tool-breaker"]
    }
  }
}
JSON

cat > "$COMPAT_HOME/profiles/probe/cordis.patch.yml" <<'YAML'
- id: agent-default-model
  config:
    provider: mock
    model: mock-model
YAML

( cd "$COMPAT_HOME/profiles/probe" && npm install --no-audit --no-fund --loglevel=error "$PLUGIN_SPEC" >/dev/null )

# The base patch and the home settings, kept aside so a scenario can add to one without
# leaking into the next one.
cp "$COMPAT_HOME/profiles/probe/cordis.patch.yml" "$COMPAT_HOME/probe-patch-base.yml"
cp "$COMPAT_HOME/settings.yaml" "$COMPAT_HOME/probe-settings-base.yaml"

  # dsh 0.2.1 refuses to mount a plugin whose peer range does not admit the running runtime
  # ("skipping profile bundle ... is incompatible with dsh"), which is a SAFE skip rather than a
  # crash. Running the suite against such a dsh would then fail at "the bundle did not mount" for a
  # reason that has nothing to do with the behaviour under test. COMPAT_EXEMPT writes the
  # profile-local exact-version grant that lets the mount proceed, so the suite measures BEHAVIOUR
  # and the peer range is judged separately — by reading the manifest, and by the release process.
  if [[ -n "${COMPAT_EXEMPT:-}" ]]; then
    printf '{\n  "%s": ["%s"]\n}\n' "$COMPAT_EXEMPT" "$DSH_VERSION_UNDER_TEST" \
      > "$COMPAT_HOME/profiles/probe/compatibility.json"
  fi

echo "=== bundle mounts? ==="
if ! DSH_HOME="$COMPAT_HOME" "$DSH_BIN" --profile probe --dump-config 2>&1 | grep -q "dsh-repeat-tool-breaker"; then
  echo "FAIL: the bundle did not mount" >&2
  exit 1
fi
echo ok

# NB: capture into a variable rather than `read` — the node one-liner writes no
# trailing newline, and `read` reports EOF (non-zero) for an unterminated line,
# which `set -e` turns into an exit.
DEFAULTS=$(node --input-type=module -e "
  const m = await import('$COMPAT_HOME/profiles/probe/node_modules/dsh-repeat-tool-breaker/lib/defaults.js')
  process.stdout.write(String(m.DEFAULTS.limits.exact) + ' ' + m.DEFAULTS.localHosts)
")
CAP=${DEFAULTS% *}
POLICY=${DEFAULTS#* }
# Scenario 1 must make MORE than CAP identical calls, so the cap-th and everything
# after it is actually DENIED. This used to default to CAP-1 — exactly the number of
# allowed attempts — which meant the scenario exercised only the allow path while its
# header comment claimed it denied everything after CAP-1. Deriving both numbers from
# the cap is what makes the harness survive a retune.
MOCK_REPEATS=${MOCK_REPEATS:-$((CAP + 1))}
echo "=== shipped defaults under test: cap=$CAP localHosts=$POLICY ==="

# Scenario 1 — identical repeats: attempts 1..cap-1 run, the rest are denied.
run_scenario "identical repeats (cap $CAP)" "$((CAP - 1))" "$MOCK_REPEATS" \
  MOCK_REPEATS="$MOCK_REPEATS"

# Scenario 2 — a local-address loop with NO answerer. The same path every turn
# with a different command, so `net:` accumulates while `exact:`/`cmd:` do not;
# the cap-th call trips it and, with nobody to ask, `ask` must deny rather than
# stall.
run_scenario "local loop on one path, no answerer (localHosts=$POLICY)" "$((CAP - 1))" "$((CAP + 2))" \
  MOCK_REPEATS="$((CAP + 2))" MOCK_LOCAL_PATH=/health

# Scenario 3 — PAGINATION. Different pages of one endpoint are different
# resources, so nothing may be blocked however many pages are fetched. This is
# the regression test for the 0.3.2 fix: `net:` used to discard the query, which
# merged every page into one resource.
run_scenario "pagination of one endpoint (must never block)" 8 8 \
  MOCK_REPEATS=8 MOCK_PAGE_BASE=http://127.0.0.1:9/repos/o/r/commits

echo

# Scenario 4 — the FAILURE track. The same command fails every turn; the failure
# gate must stop it after `failLimit` consecutive failures, which is well before
# the occurrence cap. `|| true` is deliberately NOT used: here the failure IS the
# subject.
FAIL_WARN=$(node --input-type=module -e "
  const m = await import('$COMPAT_HOME/profiles/probe/node_modules/dsh-repeat-tool-breaker/lib/defaults.js')
  process.stdout.write(String(m.DEFAULTS.failWarnAt))
")
FAIL_LIMIT=$(node --input-type=module -e "
  const m = await import('$COMPAT_HOME/profiles/probe/node_modules/dsh-repeat-tool-breaker/lib/defaults.js')
  process.stdout.write(String(m.DEFAULTS.failLimit))
")
echo "=== failure track: warn at $FAIL_WARN, block after $FAIL_LIMIT ==="
EXPECT_ADVISORY="has failed $FAIL_WARN times in a row" \
  run_scenario "consecutive failures (limit $FAIL_LIMIT)" "$FAIL_LIMIT" "$((FAIL_LIMIT + 3))" \
  MOCK_REPEATS="$((FAIL_LIMIT + 3))" \
  MOCK_COMMAND="curl -s --max-time 3 http://127.0.0.1:9/missing-endpoint"


# Scenario 5 — the SHELL HTTP BLOCK. A remote fetch from the shell is refused on the
# first call, never asks, and the denial tells the model what to use instead. The URL
# is remote on purpose: local addresses are exempt from the block, and whether the fetch
# tool may reach them is the tool's own `allowPrivateHosts` policy (dsh 0.2.2 no longer
# supplies an SSRF guard of its own).
echo "=== shell HTTP block (remote fetch refused, tool named) ==="
EXPECT_DENIAL="SHELL_HTTP_BLOCKED" \
  run_scenario "remote curl is refused" 0 2 \
  MOCK_REPEATS=2 MOCK_COMMAND="curl -s https://weather.gc.ca/historical_data/search_historic_data_e.html"

# Scenario 6 — WEB_FETCH_FILE, the tool every denial above points at. The network-free half
# asserts this plugin's OWN host policy with the platform backend selected: the call is
# EXECUTED, never refused by the breaker, and refused by `allowPrivateHosts: false` with the
# plugin's own wording. That is the end-to-end proof the tool still registers and still reaches
# ctx.web, on every dsh line.
#
# It used to assert dsh's SSRF wording ("non-public IP address"). That guard is GONE in dsh
# 0.2.2: 0.2.1's provider resolved the hostname and refused non-public addresses, while 0.2.2's
# `requestOnce` calls undici directly with no resolution check and no connection pinning. An
# assertion on it would now measure dsh rather than this plugin — and it fails.
echo "=== web_fetch_file end to end (the tool the block redirects to) ==="
rm -rf "$PWD/fetched"
# The platform backend is NOT the default any more, so this scenario has to ask for it: with
# curl the same loopback URL would simply be fetched, which is the point of the switch.
EXTRA_PATCH=$'- id: web-fetch-file\n  config:\n    fetchWithCurl: false\n    allowPrivateHosts: false' \
EXPECT_ANY_ERROR=1 EXPECT_TEXT='allowPrivateHosts' \
  run_scenario "web_fetch_file is executed and applies its own private-host policy" 0 1 \
  MOCK_REPEATS=1 MOCK_TOOL=web_fetch_file MOCK_TOOL_ARGS="{\"url\": \"http://127.0.0.1:9/x\"}"

# …and the succeeding half needs the open internet. DNS, not HTTP: a shell fetch is the thing
# this plugin refuses, so the probe must not use one. A skipped half is reported as skipped.
if getent hosts example.com >/dev/null 2>&1; then
  FETCHED_GLOB="$PWD/fetched/**/*"
  rm -rf "$PWD/fetched"
  EXPECT_TEXT='Fetched (HTTP 200)' EXPECT_FILE="$FETCHED_GLOB" \
    run_scenario "web_fetch_file fetches a public page and writes it" 1 1 \
    MOCK_REPEATS=1 MOCK_TOOL=web_fetch_file MOCK_TOOL_ARGS="{\"url\": \"https://example.com/\"}"
else
  echo "  SKIPPED: no DNS for example.com, so the successful-fetch half cannot run here"
fi

# Scenario 7 — a PUBLIC PDF with the curl backend on. This is the case the backend exists for:
# the platform service refuses `application/pdf` (and cancels the body) while this plugin's own
# block refuses the shell, so before `fetchWithCurl` the pair left no way to download a binary at
# all. A `.pdf` on disk with a byte count is the whole assertion.
#
# The URL is the W3C's long-standing dummy PDF: public, tiny, stable, and nothing to do with
# anyone's data. Gated on DNS so the suite never fails merely for lack of a network.
echo "=== a public PDF, with the curl backend ==="
if getent hosts www.w3.org >/dev/null 2>&1; then
  PDF_URL="https://www.w3.org/WAI/ER/tests/xhtml/testfiles/resources/pdf/dummy.pdf"
  rm -rf "$PWD/fetched"
  # No EXTRA_PATCH: curl is the DEFAULT, and this scenario is what says so out loud. If a future
  # release flips the default back, this stops producing a .pdf.
  EXPECT_TEXT='Fetched (HTTP 200)' EXPECT_FILE="$PWD/fetched/**/*.pdf" \
    run_scenario "a public PDF lands as a .pdf file" 1 1 \
    MOCK_REPEATS=1 MOCK_TOOL=web_fetch_file MOCK_TOOL_ARGS="{\"url\": \"$PDF_URL\"}"
else
  echo "  SKIPPED: no DNS for www.w3.org, so the PDF half cannot run here"
fi

echo "COMPAT: PASS"
