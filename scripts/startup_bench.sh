#!/usr/bin/env bash
# シナリオ 5（休止からの起動）：アプリが休止（scale to zero）したのを Cloud のメトリクスで確かめてから
# GET /api/health を 1 回送り、最初のレスポンスまでの時間を測る。これを ROUNDS 回くり返す。
#
# 使い方:
#   scripts/startup_bench.sh <構成名> <BASE_URL> <ENV_ID> [ROUNDS（既定 3）]
#   例) scripts/startup_bench.sh rust https://... env-xxxx 3
#
# 前提:
#   - アプリが Flex で、scale to zero が有効になっていて、その設定で再デプロイ済み（docs/DEPLOY.md の手順 7）
#   - cloud auth で認証済み。curl と jq
#   - 計測中はほかの誰もそのアプリにリクエストを送らない（1 件でも届くと休止の待ち時間がやり直しになる）
#
# 休止の判定: `cloud environment:metrics` の replicaCount の最新の点が 0 で、その時刻が最後に送った
#             リクエストより後なら「休止した」とみなす（ダッシュボードや API に休止の状態の表示はなかった）。
#
# 1 回ごとに、休止から起こす 1 件（cold）のあと、起きている状態で新しい接続のリクエストを 3 件（warm）送る。
# どちらも新しい接続なので、TLS の接続確立（入口の Cloudflare までで、自宅からはぶれが大きい）を除いた
# 「TLS が終わってから最初のバイトまで」（ttfb - tls）を比べ、cold の中央値から warm の中央値を引いた値を
# 「起動にかかった時間」とする。
#
# 出力: results/startup-<構成名>.tsv（1 リクエスト 1 行）と results/startup-<構成名>.json（まとめ）
# SUMMARY_ONLY=1 を付けると、計測せずに既存の TSV からまとめだけを作り直す。
set -u

USER_AGENT='ticket-bench-scripts/1.0 (+https://github.com/mt-satak/ticket-bench)'

NAME="${1:-}"
BASE_URL="${2:-}"
BASE_URL="${BASE_URL%/}"
ENV_ID="${3:-}"
ROUNDS="${4:-3}"
SLEEP_WAIT_TIMEOUT="${SLEEP_WAIT_TIMEOUT:-900}"
DIR="$(cd "$(dirname "$0")/.." && pwd)"
TSV="$DIR/results/startup-$NAME.tsv"
JSON="$DIR/results/startup-$NAME.json"

if [ -z "$NAME" ] || [ -z "$BASE_URL" ] || [ -z "$ENV_ID" ]; then
  echo "usage: $0 <name> <BASE_URL> <ENV_ID> [ROUNDS]" >&2
  exit 2
fi
for cmd in cloud curl jq; do
  command -v "$cmd" >/dev/null || { echo "$cmd が必要です" >&2; exit 2; }
done
mkdir -p "$DIR/results"

# 最新の replicaCount の「時刻（epoch 秒） 値」
latest_replicas() {
  cloud environment:metrics "$ENV_ID" --period=1h --json -n 2>/dev/null |
    jq -r '.replicaCount.data | last | "\(.x | sub("\\.[0-9]+Z$"; "Z") | fromdate) \(.y[0])"'
}

wait_until_asleep() {
  local since="$1" deadline=$(( $(date +%s) + SLEEP_WAIT_TIMEOUT )) at value
  while [ "$(date +%s)" -lt "$deadline" ]; do
    read -r at value <<< "$(latest_replicas)"
    if [ "${value:-}" = 0 ] && [ "${at:-0}" -gt "$since" ]; then
      echo "  asleep (replicaCount=0 at $(date -u -r "$at" +%H:%M:%SZ 2>/dev/null || date -u -d "@$at" +%H:%M:%SZ))"
      return 0
    fi
    sleep 20
  done
  return 1
}

# 新しい接続で 1 件送り、TSV に 1 行足す
request() {
  local round="$1" kind="$2" w
  w="$(curl -4 -s -o /dev/null -m 60 -A "$USER_AGENT" \
    -w '%{http_code}\t%{time_connect}\t%{time_appconnect}\t%{time_starttransfer}\t%{time_total}' \
    "$BASE_URL/api/health")"
  printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$round" "$kind" "$w" | tee -a "$TSV"
}

if [ "${SUMMARY_ONLY:-0}" != 1 ]; then
  printf 'time\tround\tkind\tstatus\tconnect_s\ttls_s\tttfb_s\ttotal_s\n' > "$TSV"
  # 1 回目は、まだリクエストを送っていないので、すでに休止していればそのまま測る
  last_request=0
  for round in $(seq 1 "$ROUNDS"); do
    echo "round $round: 休止を待っています（最大 ${SLEEP_WAIT_TIMEOUT} 秒）"
    if ! wait_until_asleep "$last_request"; then
      echo "error: ${SLEEP_WAIT_TIMEOUT} 秒たっても replicaCount が 0 になりません" >&2
      exit 1
    fi
    request "$round" cold
    for _ in 1 2 3; do request "$round" warm; done
    last_request="$(date +%s)"
  done
fi

# まとめ（秒）: TLS のあとから最初のバイトまで（ttfb - tls）の、cold と warm の中央値と、その差
jq -R -s --arg name "$NAME" '
  def median: sort | if length == 0 then null else .[(length - 1) / 2 | floor] end;
  def ms: . * 1000 | round / 1000;
  [split("\n")[1:][] | select(length > 0) | split("\t")
   | {round: (.[1] | tonumber), kind: .[2], status: (.[3] | tonumber),
      after_tls: ((.[6] | tonumber) - (.[5] | tonumber))}] as $rows
  | ($rows | map(select(.kind == "cold") | .after_tls | ms)) as $cold
  | ($rows | map(select(.kind == "warm") | .after_tls | ms)) as $warm
  | {config: $name, rounds: ($cold | length),
     statuses_ok: ($rows | all(.status == 200)),
     cold_after_tls_seconds: $cold, warm_after_tls_seconds: $warm,
     cold_median: ($cold | median), warm_median: ($warm | median),
     wake_seconds_median: (($cold | median) - ($warm | median) | ms)}' "$TSV" > "$JSON"
cat "$JSON"
