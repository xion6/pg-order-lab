#!/bin/sh
# レプリカ用の起動スクリプト（docker-compose の db-replica から呼ばれる）。
#
# データディレクトリが空なら、プライマリから pg_basebackup で丸ごとコピーしてくる。
# これが物理レプリケーションの実体で、論理的な「テーブルのコピー」ではなく
# データファイルとWALをそのまま複製している。だからバージョンもアーキテクチャも
# 揃っている必要がある。
set -e

DATA=/var/lib/postgresql/data
mkdir -p "$DATA"
chown -R postgres "$DATA"

if [ ! -s "$DATA/PG_VERSION" ]; then
  echo "レプリカを初期化する: pg_basebackup from db:5432"
  # -X stream : バックアップ中に生成されたWALも同時に受け取る（これが無いと復旧できない）
  # -R        : standby.signal と primary_conninfo を自動で書く（PostgreSQL 12以降）
  gosu postgres pg_basebackup \
    --host=db --port=5432 --username=replicator \
    --pgdata="$DATA" --format=plain --wal-method=stream --write-recovery-conf --progress
  chmod 700 "$DATA"
  echo "初期化が完了した"
fi

# hot_standby=on でレプリカへの読み取りクエリを許可する。
# 既定でonだが、明示しておく（week7で「読み取りをレプリカへ逃がす」を試すため）
exec gosu postgres postgres -c hot_standby=on
