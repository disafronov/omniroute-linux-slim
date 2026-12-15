#!/bin/bash
# OmniRoute slim image smoke test.
#
# Runs against an already running OmniRoute server. The server must be started
# with REQUIRE_API_KEY=true so the negative-auth checks are meaningful, and with
# OMNIROUTE_SELF_HOSTED_PROVIDERS(_FILE) pointing at the deterministic mock
# provider (tests/mock-provider.mjs) so routing and streaming can be exercised
# offline.
#
# Usage: tests/smoke.sh [BASE_URL]
#   BASE_URL  default http://127.0.0.1:20128
#
# Environment:
#   SMOKE_KEY_FILE  when set, the created API key is written to this file so a
#                   caller can verify persistence across a restart.
set -uo pipefail

BASE_URL=${1:-http://127.0.0.1:20128}
BASE_URL=${BASE_URL%/}
fail=0
pass=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
no() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

# check NAME EXPECTED_STATUS ACTUAL_STATUS
check() {
  local name=$1 want=$2 got=$3
  if [ "$got" = "$want" ]; then ok "$name"; else no "$name (want $want got $got)"; fi
}

status() { curl -s -o "$TMP/body" -w '%{http_code}' --max-time 30 "$@" || true; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "== lifecycle =="
check "healthz" 200 "$(status "$BASE_URL/healthz")"
grep -q '^ok' "$TMP/body" && ok "healthz body" || no "healthz body"

echo "== dashboard and docs =="
check "root redirect" 307 "$(status "$BASE_URL/")"
check "dashboard" 200 "$(status "$BASE_URL/dashboard")"
grep -qi '<html' "$TMP/body" && ok "dashboard html" || no "dashboard html"
asset=$(grep -oE '/_next/static/[^" ]+\.(js|css)' "$TMP/body" | head -1)
if [ -n "$asset" ]; then
  check "static asset" 200 "$(status "$BASE_URL$asset")"
else
  no "static asset (not referenced in dashboard html)"
fi
check "docs" 200 "$(status "$BASE_URL/docs")"
check "docs localized" 200 "$(status "$BASE_URL/docs/pt-BR")"
check "monitoring health" 200 "$(status "$BASE_URL/api/monitoring/health")"

echo "== auth =="
check "models anonymous" 401 "$(status "$BASE_URL/v1/models")"
check "models bad key" 401 "$(status -H 'Authorization: Bearer sk-invalid' "$BASE_URL/v1/models")"
check "chat anonymous" 401 "$(status -H 'Content-Type: application/json' \
  -d '{"model":"mock-model","messages":[{"role":"user","content":"hi"}]}' "$BASE_URL/v1/chat/completions")"
check "management config anonymous" 401 "$(status "$BASE_URL/api/v0/management/config")"

check "create api key" 201 "$(status -H 'Content-Type: application/json' -d '{"name":"smoke"}' "$BASE_URL/api/keys")"
KEY=$(sed -n 's/.*"key":"\([^"]*\)".*/\1/p' "$TMP/body")
if [ -n "$KEY" ]; then
  ok "api key returned"
  [ -n "${SMOKE_KEY_FILE:-}" ] && printf '%s' "$KEY" > "$SMOKE_KEY_FILE"
else
  no "api key returned"
fi
check "models with key" 200 "$(status -H "Authorization: Bearer $KEY" "$BASE_URL/v1/models")"

echo "== routing and streaming through the mock provider =="
check "chat completion" 200 "$(status -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"model":"mock/mock-model","messages":[{"role":"user","content":"hi"}]}' "$BASE_URL/v1/chat/completions")"
grep -q 'MOCK_OK' "$TMP/body" && ok "chat content" || no "chat content"
check "chat stream" 200 "$(status -N -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' \
  -d '{"model":"mock/mock-model","stream":true,"messages":[{"role":"user","content":"hi"}]}' "$BASE_URL/v1/chat/completions")"
grep -q 'MOCK_STREAM_OK' "$TMP/body" && ok "stream content" || no "stream content"
grep -q '\[DONE\]' "$TMP/body" && ok "stream terminator" || no "stream terminator"

echo "== persistence (same process) =="
check "key listed" 200 "$(status "$BASE_URL/api/keys")"
if [ -n "$KEY" ]; then
  grep -q "${KEY:0:10}" "$TMP/body" && ok "created key persisted in list" || no "created key persisted in list"
fi

# The slim image drops the optional ML/browser packs. These endpoints must
# still answer: the engine catalog loads, memory keeps working on its SQLite
# backends, and the on-demand LLMLingua sidecar installer stays reachable.
echo "== optional pack degradation =="
check "compression engines" 200 "$(status -H "Authorization: Bearer $KEY" "$BASE_URL/api/compression/engines")"
grep -q '"llmlingua"' "$TMP/body" && ok "llmlingua engine catalogued" || no "llmlingua engine catalogued"
check "memory health" 200 "$(status -H "Authorization: Bearer $KEY" "$BASE_URL/api/memory/health")"
grep -q '"working":true' "$TMP/body" && ok "memory backend working" || no "memory backend working"
check "memory engine status" 200 "$(status -H "Authorization: Bearer $KEY" "$BASE_URL/api/memory/engine-status")"
check "llmlingua installer status" 200 "$(status -H "Authorization: Bearer $KEY" "$BASE_URL/api/services/llmlingua/status")"

echo
echo "passed: $pass  failed: $fail"
[ "$fail" = 0 ]
