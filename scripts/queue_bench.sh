#!/usr/bin/env bash
# シナリオ 4（キュー）：ジョブを COUNT 件積み、ワーカーが全部処理し終えるまでの秒数を測る
# （docs/PLAN.md「計測用エンドポイント」「k6 シナリオ」）。
#
# 手順: POST /api/bench/reset → POST /api/bench/enqueue → 1 秒ごとに GET /api/bench/queue を見て、
#       pending が 0 になったら終わり。キューワーカーは先に起動しておくこと。
#
# 出力する秒数:
#   enqueue        enqueue のリクエストにかかった時間
#   after_enqueue  enqueue が返ってから pending が 0 になるまで
#   total          enqueue の開始から pending が 0 になるまで（記録用の表にはこれを載せる。
#                  ワーカーは enqueue の途中から処理を始めるため）
#
# 使い方:
#   BENCH_TOKEN=xxx scripts/queue_bench.sh <BASE_URL> [COUNT]
#   BENCH_TOKEN=xxx OUT=results/queue-rust.json scripts/queue_bench.sh https://... 10000
#
# 環境変数: BASE_URL（引数の代わり）、COUNT（既定 10000）、OUT（結果の JSON を書くパス）、
#           TIMEOUT（打ち切るまでの秒数、既定 1800）
# 注意: /api/bench/queue は jobs テーブルの件数だけを返すので、失敗したジョブ（failed_jobs に移る）も
#       「処理済み」に数えてしまう。失敗がないことはワーカーのログか DB で確かめる。
# 必要なもの: curl, jq, perl（ミリ秒の時刻を取るため）
set -u

# Laravel Cloud の WAF はライブラリの既定の User-Agent を弾くことがあるので、明示する
USER_AGENT='ticket-bench-scripts/1.0 (+https://github.com/mt-satak/ticket-bench)'

BASE_URL="${1:-${BASE_URL:-}}"
BASE_URL="${BASE_URL%/}"
COUNT="${2:-${COUNT:-10000}}"
TIMEOUT="${TIMEOUT:-1800}"
STALL_WARN_SECONDS=30

if [ -z "$BASE_URL" ] || [ -z "${BENCH_TOKEN:-}" ]; then
  echo "usage: BENCH_TOKEN=xxx $0 <BASE_URL> [COUNT]" >&2
  exit 2
fi
for cmd in curl jq perl; do
  command -v "$cmd" >/dev/null || { echo "$cmd が必要です" >&2; exit 2; }
done

now() { perl -MTime::HiRes=time -e 'printf "%.3f\n", time'; }
seconds_between() { awk -v a="$1" -v b="$2" 'BEGIN { printf "%.1f", b - a }'; }

api() {
  curl -sS -A "$USER_AGENT" -H "X-Bench-Token: $BENCH_TOKEN" -H 'Accept: application/json' "$@"
}

fail() {
  echo "error: $*" >&2
  exit 1
}

echo "BASE_URL=$BASE_URL COUNT=$COUNT"

status="$(api -o /dev/null -w '%{http_code}' -X POST "$BASE_URL/api/bench/reset")" || fail "reset に失敗"
[ "$status" = 200 ] || fail "POST /api/bench/reset が $status を返した"
echo "reset: OK"

started="$(now)"
response="$(api -w $'\n%{http_code}' -X POST -H 'Content-Type: application/json' \
  --data "{\"count\":$COUNT}" "$BASE_URL/api/bench/enqueue")" || fail "enqueue に失敗"
enqueued="$(now)"
status="${response##*$'\n'}"
[ "$status" = 202 ] || fail "POST /api/bench/enqueue が $status を返した: ${response%$'\n'*}"
echo "enqueue: $COUNT 件 ($(seconds_between "$started" "$enqueued")s)"

last_pending=""
last_change="$enqueued"
warned=0
while :; do
  pending="$(api "$BASE_URL/api/bench/queue" | jq -r '.pending')" || fail "queue の取得に失敗"
  checked="$(now)"
  case "$pending" in
    ''|*[!0-9]*) fail "GET /api/bench/queue の応答が数値でない: $pending" ;;
  esac

  echo "  $(seconds_between "$started" "$checked")s pending=$pending"
  [ "$pending" = 0 ] && break

  if [ "$pending" != "$last_pending" ]; then
    last_pending="$pending"
    last_change="$checked"
    warned=0
  elif [ "$warned" = 0 ] && awk -v a="$last_change" -v b="$checked" -v s="$STALL_WARN_SECONDS" 'BEGIN { exit !(b - a > s) }'; then
    echo "  warning: ${STALL_WARN_SECONDS} 秒以上 pending が減っていません。キューワーカーは動いていますか？" >&2
    warned=1
  fi

  if awk -v a="$started" -v b="$checked" -v t="$TIMEOUT" 'BEGIN { exit !(b - a > t) }'; then
    fail "${TIMEOUT} 秒たっても pending が 0 になりません（pending=${pending}）"
  fi

  sleep 1
done

enqueue_s="$(seconds_between "$started" "$enqueued")"
after_s="$(seconds_between "$enqueued" "$checked")"
total_s="$(seconds_between "$started" "$checked")"

echo
echo "enqueue:        ${enqueue_s}s"
echo "after_enqueue:  ${after_s}s"
echo "total:          ${total_s}s  <- 記録用の表に載せる値"

if [ -n "${OUT:-}" ]; then
  jq -n --arg base_url "$BASE_URL" --argjson count "$COUNT" \
    --argjson enqueue "$enqueue_s" --argjson after "$after_s" --argjson total "$total_s" \
    --arg measured_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{base_url: $base_url, count: $count, enqueue_seconds: $enqueue,
      after_enqueue_seconds: $after, total_seconds: $total, measured_at: $measured_at}' > "$OUT"
  echo "saved: $OUT"
fi
