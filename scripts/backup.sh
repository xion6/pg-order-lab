#!/usr/bin/env bash
# 論理バックアップを取る。
#
#   ./scripts/backup.sh            # backups/orderlab-<日時>.dump
#   ./scripts/backup.sh nightly    # backups/orderlab-nightly.dump（名前固定）
#
# 形式は custom (-Fc) を使う。理由:
#   - 圧縮される
#   - pg_restore で「テーブル単位の復元」「並列復元(-j)」ができる
#   - プレーンSQLと違い、復元時にインデックス作成を後回しにできる
#
# 注意: pg_dump が取るのは開始時点の一貫したスナップショット（1つのトランザクション
# から読む）であって、実行が終わった時点のデータではない。実行中の更新は入らない。
# また、これはPITR（任意時点への復旧）ではない。前回のダンプ以降の更新は失われる。
set -euo pipefail
cd "$(dirname "$0")/.."

NAME="${1:-$(date +%Y%m%d-%H%M%S)}"
FILE="orderlab-${NAME}.dump"

started=$(date +%s)
docker compose exec -T db pg_dump -U orderlab -d orderlab -Fc -f "/backups/${FILE}"
elapsed=$(( $(date +%s) - started ))

size=$(du -h "backups/${FILE}" | cut -f1)
echo "backup: backups/${FILE}  size=${size}  ${elapsed}s"

# 復旧目標を語るなら、この数字を記録しておくこと（docs/results/recovery.md）
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ),backup,${FILE},${size},${elapsed}s" >> docs/results/recovery.csv
