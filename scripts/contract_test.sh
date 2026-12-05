#!/usr/bin/env bash
# 契約テスト：PHP 版と Rust 版が同じ API（ステータスコードと JSON のキー）を返すか確かめる。
# id、code、日時の値は比べない（docs/PLAN.md「契約テストで確かめるケース」）。
#
# 使い方:
#   BENCH_TOKEN=xxx scripts/contract_test.sh http://127.0.0.1:8000
#   BASE_URL=http://127.0.0.1:8000 BENCH_TOKEN=xxx scripts/contract_test.sh
#
# 最初に POST /api/bench/reset を呼ぶので、何度でも実行できる。
# 必要なもの: curl, jq
set -u

# Laravel Cloud の WAF はライブラリの既定の User-Agent を弾くことがあるので、明示する
USER_AGENT='ticket-bench-scripts/1.0 (+https://github.com/mt-satak/ticket-bench)'

BASE_URL="${1:-${BASE_URL:-}}"
BASE_URL="${BASE_URL%/}"
if [ -z "$BASE_URL" ] || [ -z "${BENCH_TOKEN:-}" ]; then
  echo "usage: BENCH_TOKEN=xxx $0 <BASE_URL>  (BASE_URL は環境変数でも可)" >&2
  exit 2
fi
for cmd in curl jq; do
  command -v "$cmd" >/dev/null || { echo "$cmd が必要です" >&2; exit 2; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
STATUS=""
CTYPE=""
BODY="$TMP/body"

# request METHOD PATH [JSON_BODY]
# 結果は STATUS、CTYPE、$BODY に入る
request() {
  local method="$1" path="$2" data="${3:-}"
  local args=(-s -o "$BODY" -w '%{http_code} %{content_type}' -X "$method" -A "$USER_AGENT"
    -H 'Accept: application/json' -H "X-Bench-Token: $BENCH_TOKEN")
  if [ -n "$data" ]; then
    args+=(-H 'Content-Type: application/json' --data "$data")
  fi
  local out
  out="$(curl "${args[@]}" "$BASE_URL$path")" || out="000 "
  STATUS="${out%% *}"
  CTYPE="${out#* }"
}

# check NAME EXPECTED_STATUS [JQ_FILTER]
# JQ_FILTER は本文に対して true を返す式（省略時はステータスだけ見る）
check() {
  local name="$1" expected="$2" filter="${3:-}"
  local ok=1 reason=""
  if [ "$STATUS" != "$expected" ]; then
    ok=0
    reason="status $STATUS (expected $expected)"
  elif [ -n "$filter" ] && ! jq -e "$filter" "$BODY" >/dev/null 2>&1; then
    ok=0
    reason="body does not satisfy: $filter"
  fi
  if [ "$ok" = 1 ]; then
    PASS=$((PASS + 1))
    printf 'PASS  %s\n' "$name"
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL  %s: %s\n' "$name" "$reason"
    printf '      body: %s\n' "$(head -c 300 "$BODY" | tr -d '\n')"
  fi
}

EVENT_KEYS='["capacity","id","remaining","starts_at","title","venue"]'
META_KEYS='["current_page","last_page","per_page","total"]'
TICKET_KEYS='["code","event_id","id","qr_url"]'

echo "BASE_URL=$BASE_URL"

request POST /api/bench/reset
check "初期化（POST /api/bench/reset）" 200 '.status == "reset"'

request GET /api/health
check "死活監視" 200 '.status == "ok"'

request GET '/api/events?page=1'
check "一覧（1ページ目）" 200 "
  (keys == [\"data\",\"meta\"])
  and (.data | length == 20)
  and (.meta.total == 52)
  and (.meta | keys == $META_KEYS)
  and (.data | all(keys == $EVENT_KEYS))"

request GET /api/events/2
check "詳細（存在する id）" 200 "
  (keys == [\"data\"])
  and (.data | keys == $EVENT_KEYS)
  and (.data.remaining | type == \"number\")"

request GET /api/events/9999
check "詳細（存在しない id）" 404 '.message == "Not Found"'

EMAIL="contract-$(date +%s)@example.com"
request POST /api/events/2/tickets "{\"name\":\"Contract\",\"email\":\"$EMAIL\"}"
check "申し込み" 201 "
  (keys == [\"data\"])
  and (.data | keys == $TICKET_KEYS)
  and (.data.code | type == \"string\" and length > 0)
  and (.data.qr_url | type == \"string\" and length > 0)"
CODE="$(jq -r '.data.code // empty' "$BODY" 2>/dev/null)"

request POST /api/events/2/tickets "{\"name\":\"Contract\",\"email\":\"$EMAIL\"}"
check "同じ email で再申し込み" 422 '(.message | type == "string") and (.errors.email | type == "array")'

request POST /api/events/2/tickets '{"name":"Contract","email":"not-an-email"}'
check "email が不正" 422 '(.message | type == "string") and (.errors.email | type == "array")'

request POST /api/events/52/tickets "{\"name\":\"Contract\",\"email\":\"sold-$EMAIL\"}"
check "満席のイベント" 409 '.message == "Sold out"'

if [ -n "$CODE" ]; then
  request GET "/api/tickets/$CODE/qr.png"
  if [ "${CTYPE%%;*}" = "image/png" ]; then
    check "QR" 200
  else
    STATUS="$STATUS (content-type: $CTYPE)"
    check "QR" 200
  fi
else
  STATUS="skipped"
  check "QR（申し込みの code がないので実行できない）" 200
fi

echo
echo "passed: $PASS, failed: $FAIL"
[ "$FAIL" = 0 ]
