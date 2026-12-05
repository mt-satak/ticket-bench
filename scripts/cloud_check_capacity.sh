#!/usr/bin/env bash
# Laravel Cloud の MySQL に scripts/check_capacity.sql を流す（定員超過と reserved_count の食い違い）。
# 0 行なら正常で終了コード 0、1 行以上あれば行を出して終了コード 1。
#
# 使い方: scripts/cloud_check_capacity.sh <データベース名> [クラスタ名（既定 ticket_bench）]
# 前提: cloud auth で認証済み、クラスタの public endpoint が有効、mysql クライアント、jq
# 接続情報は Cloud CLI から取り、パスワードは画面やコマンドラインに出さない（MYSQL_PWD で渡す）。
set -u

DB="${1:-}"
CLUSTER="${2:-ticket_bench}"
SQL="$(dirname "$0")/check_capacity.sql"

if [ -z "$DB" ]; then
  echo "usage: $0 <database> [cluster]" >&2
  exit 2
fi
for cmd in cloud jq mysql; do
  command -v "$cmd" >/dev/null || { echo "$cmd が必要です" >&2; exit 2; }
done

json="$(cloud database-cluster:get "$CLUSTER" --json --show-sensitive -n 2>/dev/null)" || {
  echo "クラスタ $CLUSTER の情報を取れません（cloud auth は済んでいますか）" >&2
  exit 2
}
host="$(printf '%s' "$json" | jq -r '.connection.hostname')"
port="$(printf '%s' "$json" | jq -r '.connection.port')"
user="$(printf '%s' "$json" | jq -r '.connection.username')"
MYSQL_PWD="$(printf '%s' "$json" | jq -r '.connection.password')"
export MYSQL_PWD
unset json

rows="$(mysql --connect-timeout=10 --ssl-mode=REQUIRED -h "$host" -P "$port" -u "$user" -N "$DB" < "$SQL")" || exit 2
unset MYSQL_PWD

if [ -z "$rows" ]; then
  echo "$DB: 0 rows (OK)"
  exit 0
fi

echo "$DB: 定員超過または食い違いがあります（id capacity reserved_count sold）"
echo "$rows"
exit 1
