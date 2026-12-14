#!/usr/bin/env bash
# End-to-end checks of the running stack through its public entry points only:
# the app (Frontend + API) and the short link host. Needs bash, curl and jq.
#
#   APP_URL=http://localhost:8080 SHORT_URL_BASE=http://localhost:8081 ./tests/e2e.sh
#
# Every run creates its own user and links, so it can be repeated on the same stack.
set -uo pipefail

APP=${APP_URL:-http://localhost:8080}
SHORT=${SHORT_URL_BASE:-http://localhost:8081}
RUN=$(date +%s)$RANDOM          # unique suffix for usernames and short codes
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

passed=0
failed=0
ok()   { passed=$((passed + 1)); printf '  \033[32mPASS\033[0m %s\n' "$1"; }
fail() { failed=$((failed + 1)); printf '  \033[31mFAIL\033[0m %s\n' "$1"; [[ -n "${2:-}" ]] && printf '       %s\n' "$2"; }
check() { # check "name" actual expected
  if [[ "$2" == "$3" ]]; then ok "$1"; else fail "$1" "got '$2', want '$3'"; fi
}
section() { printf '\n%s\n' "$1"; }

# visit [curl args...] URL -> "status location"; the body is saved to $TMP/body.
visit() {
  curl -s -o "$TMP/body" -w '%{http_code} %{redirect_url}' "$@"
}

api() { # api METHOD PATH [JSON] -> status; the body is saved to $TMP/api.json
  local method=$1 path=$2 data=${3:-}
  local args=(-s -o "$TMP/api.json" -w '%{http_code}' -X "$method" -H "Authorization: Bearer $TOKEN")
  [[ -n "$data" ]] && args+=(-H 'Content-Type: application/json' --data "$data")
  curl "${args[@]}" "$APP$path"
}

create_link() { # create_link JSON -> link id; fails the run if not created
  local status
  status=$(api POST /api/v1/links "$1")
  if [[ "$status" != 201 ]]; then
    fail "create link $1" "status $status: $(head -c 300 "$TMP/api.json")"
    return 1
  fi
  jq -r .id "$TMP/api.json"
}

section "Entry points"
check "app is served"                "$(curl -s -o /dev/null -w '%{http_code}' "$APP/")" 200
check "redirect service paths are closed" "$(curl -s -o /dev/null -w '%{http_code}' "$SHORT/_/metrics")" 404
status=$(curl -s -o "$TMP/internal" -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data '{}' "$APP/internal/links/x/authorize")
if [[ "$status" == 2* ]] && jq -e '.link_id? // .code?' "$TMP/internal" >/dev/null 2>&1; then
  fail "Link internal API is not reachable from the app host" "status $status"
else
  ok "Link internal API is not reachable from the app host"
fi

section "Account (Auth)"
# Auth checks CSRF like a browser would send it: exact Origin and X-CSRF-Protection.
BROWSER=(-H "Origin: $APP" -H 'X-CSRF-Protection: 1')
user="e2e_$RUN"
password="e2e-password-$RUN-long"
status=$(curl -s -o "$TMP/register.json" -w '%{http_code}' "${BROWSER[@]}" -H 'Content-Type: application/json' \
  --data "{\"username\":\"$user\",\"password\":\"$password\"}" "$APP/api/v1/auth/register")
check "register a user" "$status" 201
status=$(curl -s -o "$TMP/login.json" -w '%{http_code}' "${BROWSER[@]}" -H 'Content-Type: application/json' \
  --data "{\"username\":\"$user\",\"password\":\"$password\"}" "$APP/api/v1/auth/login")
check "log in" "$status" 200
TOKEN=$(jq -r '.access_token // empty' "$TMP/login.json")
if [[ -z "$TOKEN" ]]; then
  fail "access token issued" "$(head -c 300 "$TMP/login.json")"
  printf '\n%d passed, %d failed\n' "$passed" "$failed"
  exit 1
fi
ok "access token issued"

section "Links (Link) and redirects (Redirect)"
code="Docs$RUN"
id=$(create_link "{\"original_url\":\"https://example.com/docs\",\"short_code\":\"$code\"}") || exit 1
check "short_url points to the short link host" "$(jq -r .short_url "$TMP/api.json")" "$SHORT/$code"
check "active link redirects with 302" "$(visit "$SHORT/$code")" "302 https://example.com/docs"
check "HEAD is not allowed"             "$(visit -I "$SHORT/$code" | cut -d' ' -f1)" 405
check "unknown code gives 404"          "$(visit "$SHORT/Nope$RUN" | cut -d' ' -f1)" 404

section "Password"
pcode="Pass$RUN"
create_link "{\"original_url\":\"https://example.com/secret\",\"short_code\":\"$pcode\",\"password\":\"open-sesame\"}" >/dev/null || exit 1
result=$(visit "$SHORT/$pcode")
if grep -q 'name="password"' "$TMP/body"; then
  check "protected link shows the form" "$result" "200 "
else
  fail "protected link shows the form" "$result"
fi
check "wrong password gives 401"        "$(visit -d password=wrong "$SHORT/$pcode/unlock" | cut -d' ' -f1)" 401
check "correct password redirects"     "$(visit -d password=open-sesame "$SHORT/$pcode/unlock")" "302 https://example.com/secret"

section "Revocation and usage limit"
rcode="Rev$RUN"
rid=$(create_link "{\"original_url\":\"https://example.com/rev\",\"short_code\":\"$rcode\"}") || exit 1
check "before revoke: 302"              "$(visit "$SHORT/$rcode" | cut -d' ' -f1)" 302
check "revoke"                          "$(api POST "/api/v1/links/$rid/revoke")" 200
check "right after revoke: 410"         "$(visit "$SHORT/$rcode" | cut -d' ' -f1)" 410

ccode="Race$RUN"
cid=$(create_link "{\"original_url\":\"https://example.com/race\",\"short_code\":\"$ccode\",\"max_uses\":5}") || exit 1
seq 40 | xargs -P 40 -I{} curl -s -o /dev/null -w '%{http_code}\n' "$SHORT/$ccode" > "$TMP/race"
check "max_uses=5 under 40 parallel visits: exactly 5 redirects" "$(grep -c '^302$' "$TMP/race")" 5
check "the other 35 visits get 410"     "$(grep -c '^410$' "$TMP/race")" 35

section "Brute-force protection"
bcode="Brute$RUN"
create_link "{\"original_url\":\"https://example.com/b\",\"short_code\":\"$bcode\",\"password\":\"right-password\"}" >/dev/null || exit 1
for i in 1 2 3 4; do visit -d "password=bad$i" "$SHORT/$bcode/unlock" >/dev/null; done
check "5th wrong password blocks with 429" "$(visit -d password=bad5 "$SHORT/$bcode/unlock" | cut -d' ' -f1)" 429
check "blocked even with the right password" "$(visit -d password=right-password "$SHORT/$bcode/unlock" | cut -d' ' -f1)" 429

section "Statistics (Redirect -> RabbitMQ -> Link)"
# One visit of $code above, five of $ccode. Events are asynchronous.
total=""
for _ in $(seq 1 30); do
  api GET "/api/v1/links/$cid/analytics?period=7d" >/dev/null
  total=$(jq -r '.total_visits // empty' "$TMP/api.json")
  [[ "$total" == 5 ]] && break
  sleep 1
done
check "5 visits of the limited link counted in analytics" "$total" 5
api GET "/api/v1/links/$id/analytics?period=7d" >/dev/null
check "1 visit of the first link counted" "$(jq -r .total_visits "$TMP/api.json")" 1
check "use_count matches" "$(api GET "/api/v1/links/$cid" >/dev/null; jq -r .use_count "$TMP/api.json")" 5

printf '\n%d passed, %d failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
