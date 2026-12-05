#!/usr/bin/env bash
# ステップ 7：1 つの構成に対して、計測シナリオ 1〜4 を順に流し、結果を results/ に保存する。
#
# 使い方:
#   BENCH_TOKEN=xxx scripts/measure.sh <構成名> <BASE_URL> <データベース名> [シナリオ...]
#   例) BENCH_TOKEN=$(cat ~/.ticket-bench-token) scripts/measure.sh rust https://... ticket_rust
#       BENCH_TOKEN=$(cat ~/.ticket-bench-token) scripts/measure.sh rust-blocking https://... ticket_rust qr
#
# シナリオ（省略時は read rush qr queue の順に全部）
#   read   k6/01_read.js                  -> results/read-<構成名>.json と .txt
#   rush   k6/02_rush.js と定員の確認      -> results/rush-<構成名>.json と .txt、results/capacity-<構成名>.txt
#   qr     k6/03_qr.js                    -> results/qr-<構成名>.json と .txt
#   queue  scripts/queue_bench.sh 10000   -> results/queue-<構成名>.json と .txt
# シナリオの開始・終了の時刻（UTC）は results/timeline-<構成名>.tsv に追記する（Cloud のメトリクスと突き合わせるため）。
#
# Linux では k6 のマシンの CPU（vmstat）も results/loadgen-<シナリオ>-<構成名>.txt に記録する。
#
# k6 を EC2 などから流す場合（cloud CLI がないマシン）は、定員の確認が飛ばされる。
# qr と queue は最初にデータを初期化するので、次のように分けて実行する:
#   1. k6 のマシンで: scripts/measure.sh rust https://... ticket_rust read rush
#   2. cloud CLI のあるマシンで: scripts/cloud_check_capacity.sh ticket_rust > results/capacity-rust.txt
#   3. k6 のマシンで: scripts/measure.sh rust https://... ticket_rust qr queue
#
# 環境変数: COOLDOWN（シナリオの間に待つ秒数、既定 60）、QUEUE_COUNT（既定 10000）
#           k6 のシナリオの設定も環境変数で上書きできる（k6 run は既定でシステムの環境変数をスクリプトに渡す）
#           例) MAX_RATE=2000 MAX_VUS=2000 BUCKET=50 scripts/measure.sh rust-2000 https://... ticket_rust qr
# 保存したファイルの中の BASE_URL は <BASE_URL> に置き換える（公開リポジトリに URL を載せないため）
set -u

NAME="${1:-}"
BASE_URL="${2:-}"
DB="${3:-}"
if [ -z "$NAME" ] || [ -z "$BASE_URL" ] || [ -z "$DB" ] || [ -z "${BENCH_TOKEN:-}" ]; then
  echo "usage: BENCH_TOKEN=xxx $0 <name> <BASE_URL> <database> [read rush qr queue]" >&2
  exit 2
fi
shift 3
SCENARIOS="${*:-read rush qr queue}"
COOLDOWN="${COOLDOWN:-60}"
QUEUE_COUNT="${QUEUE_COUNT:-10000}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$DIR/results"
TIMELINE="$OUT/timeline-$NAME.tsv"
mkdir -p "$OUT"

# 結果のファイルに URL が残らないようにする（公開リポジトリに載せないため）
redact() {
  local file
  for file in "$@"; do
    # -i.bak は macOS（BSD）と Linux（GNU）の sed の両方で動く書き方
    [ -f "$file" ] && sed -i.bak -e "s#${BASE_URL%/}#<BASE_URL>#g" -e "s#${DIR}#.#g" "$file" && rm -f "$file.bak"
  done
}

mark() {
  printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" | tee -a "$TIMELINE"
}

run_k6() {
  local scenario="$1" script="$2" vmstat_pid="" status
  mark "$scenario" start
  # 負荷をかける側が詰まっていないことを示すため、Linux では k6 のマシンの CPU も 5 秒ごとに記録する
  if command -v vmstat >/dev/null; then
    vmstat -t 5 > "$OUT/loadgen-$scenario-$NAME.txt" &
    vmstat_pid=$!
  fi
  k6 run -e BASE_URL="$BASE_URL" -e BENCH_TOKEN="$BENCH_TOKEN" \
    --summary-export "$OUT/$scenario-$NAME.json" "$DIR/k6/$script" > "$OUT/$scenario-$NAME.txt" 2>&1
  status=$?
  [ -n "$vmstat_pid" ] && kill "$vmstat_pid" 2>/dev/null
  mark "$scenario" "end exit=$status"
  redact "$OUT/$scenario-$NAME.json" "$OUT/$scenario-$NAME.txt"
}

first=1
for scenario in $SCENARIOS; do
  if [ "$first" = 0 ]; then
    sleep "$COOLDOWN"
  fi
  first=0

  case "$scenario" in
    read) run_k6 read 01_read.js ;;
    rush)
      run_k6 rush 02_rush.js
      if command -v cloud >/dev/null; then
        "$DIR/scripts/cloud_check_capacity.sh" "$DB" > "$OUT/capacity-$NAME.txt" 2>&1
        mark capacity "exit=$? $(head -1 "$OUT/capacity-$NAME.txt")"
      else
        # qr と queue は最初にデータを初期化するので、定員の確認はそれより前に別のマシンで行う
        mark capacity "skipped (cloud CLI がないので、qr の前に scripts/cloud_check_capacity.sh $DB を別のマシンで実行する)"
      fi
      ;;
    qr) run_k6 qr 03_qr.js ;;
    queue)
      mark queue start
      OUT="$OUT/queue-$NAME.json" "$DIR/scripts/queue_bench.sh" "$BASE_URL" "$QUEUE_COUNT" > "$OUT/queue-$NAME.txt" 2>&1
      mark queue "end exit=$?"
      redact "$OUT/queue-$NAME.json" "$OUT/queue-$NAME.txt"
      ;;
    *) echo "unknown scenario: $scenario" >&2; exit 2 ;;
  esac
done
