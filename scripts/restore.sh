#!/usr/bin/env bash
# バックアップから復元し、かかった時間を測る。
#
#   ./scripts/restore.sh orderlab-nightly.dump
#   JOBS=4 ./scripts/restore.sh orderlab-nightly.dump   # 並列復元
#
# 「バックアップを取っている」ことに意味はない。「復元できる」ことに意味がある。
# 復元時間を測っていないバックアップは、RTO（復旧目標時間）を答えられない。
set -euo pipefail
cd "$(dirname "$0")/.."

FILE="${1:-}"
JOBS="${JOBS:-2}"
if [ -z "$FILE" ]; then
  echo "usage: ./scripts/restore.sh <dumpfile>   (backups/ 内のファイル名)"
  ls -1 backups/*.dump 2>/dev/null | sed 's|backups/|  |' || echo "  (バックアップがない)"
  exit 1
fi

echo "!! orderlab データベースを削除して ${FILE} から作り直す"
# 復旧手順は「慌てている人間が実行するもの」なので、既定では必ず確認を挟む。
# 訓練やCIで自動実行したいときだけ FORCE=1 で飛ばす
if [ "${FORCE:-}" != "1" ]; then
  read -r -p "続ける? [y/N] " answer
  [ "$answer" = "y" ] || { echo "中止"; exit 1; }
fi

started=$(date +%s)

# 復元先を作り直す。接続が残っていると DROP DATABASE は失敗するので FORCE を使う
# （PostgreSQL 13以降）。本番なら、まずアプリを止めるか接続を切り離す手順が先に来る。
docker compose exec -T db psql -U orderlab -d postgres -v ON_ERROR_STOP=1 \
  -c "drop database if exists orderlab with (force)" \
  -c "create database orderlab owner orderlab"

# -j: 並列復元。インデックス作成が並ぶので効きやすい。
# --no-owner: 所有者の差異でこけないようにする（ローカル復元では邪魔になりがち）
docker compose exec -T db pg_restore -U orderlab -d orderlab -j "$JOBS" --no-owner "/backups/${FILE}"

elapsed=$(( $(date +%s) - started ))
echo "restore: ${FILE}  ${elapsed}s (jobs=${JOBS})"

# 復元できたことを、件数を数えて確かめる。ダンプが壊れていても
# pg_restore が黙って終わることがあるため、必ず中身を見る
docker compose exec -T db psql -U orderlab -d orderlab -c "
  select 'orders' as t, count(*) from orders
  union all select 'order_items', count(*) from order_items
  union all select 'payments', count(*) from payments
  union all select 'users', count(*) from users"

echo "$(date -u +%Y-%m-%dT%H:%M:%SZ),restore,${FILE},jobs=${JOBS},${elapsed}s" >> docs/results/recovery.csv
