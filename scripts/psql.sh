#!/usr/bin/env bash
# コンテナ内のpsqlにホスト側のSQLファイルを流す。
#
#   ./scripts/psql.sh                                  # 対話シェル
#   ./scripts/psql.sh labs/week1-explain/01-scan.sql   # ファイルを実行
#   ./scripts/psql.sh -c "select count(*) from orders"
#
# ホストにpsqlを入れていなくても使えるようにするための薄いラッパ。
set -euo pipefail
cd "$(dirname "$0")/.."

PSQL=(docker compose exec -T db psql -U orderlab -d orderlab -v ON_ERROR_STOP=1)

if [ $# -eq 0 ]; then
  # 対話時だけ -T を外す（TTYを渡す）
  exec docker compose exec -e PAGER=less -e LESS=-SRX db psql -U orderlab -d orderlab
fi

if [ -f "$1" ]; then
  echo "-- $1"
  "${PSQL[@]}" -f - < "$1"
else
  "${PSQL[@]}" "$@"
fi
