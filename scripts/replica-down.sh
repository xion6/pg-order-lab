#!/usr/bin/env bash
# レプリカを止めて、データも消す（week7）。
#
# プライマリ側の replicator ロールと pg_hba.conf の行はそのまま残す。
# 消したい場合は下のコメントを参照。
set -euo pipefail
cd "$(dirname "$0")/.."

docker compose --profile ha stop db-replica
docker compose --profile ha rm -f db-replica
docker volume rm -f pg-order-lab_pgdata-replica

echo "レプリカを削除した"
echo
echo "プライマリ側に残っているもの:"
echo "  - replicator ロール      削除: drop role replicator;"
echo "  - pg_hba.conf の許可行   削除: 手で消して select pg_reload_conf();"
echo "  - 複製スロット（作っていれば） 確認: select * from pg_replication_slots;"
echo
echo "複製スロットは要注意。レプリカが居なくなっても残り続け、"
echo "そのレプリカが受け取るはずだったWALをプライマリが捨てられなくなる。"
echo "ディスクが埋まる典型的な原因なので、消したら必ず確認する。"
