#!/usr/bin/env bash
# 読み取り用レプリカを立ち上げる（week7）。
#
#   ./scripts/replica-up.sh        # 起動
#   ./scripts/replica-down.sh      # 削除
#
# compose の up 一発にしていないのは、レプリケーションの準備そのものが教材だから。
# 「レプリカを増やす」は、実際には次の3つをやることを意味する。
#   1. プライマリに複製専用のロールを作る
#   2. プライマリの pg_hba.conf に複製接続を許可する行を足す
#   3. プライマリからデータを丸ごとコピーして、追いかけ再生を始める
set -euo pipefail
cd "$(dirname "$0")/.."

PRIMARY=(docker compose exec -T db)

echo "1. 複製用ロールを作る"
# replication 属性を持つが、テーブルは読めない専用ロール。
# アプリ用のロールを使い回さないのは、権限を分けておくため
"${PRIMARY[@]}" psql -U orderlab -d orderlab -v ON_ERROR_STOP=1 -c "
  do \$\$
  begin
    if not exists (select from pg_roles where rolname = 'replicator') then
      create role replicator with replication login password 'replicator';
    end if;
  end \$\$;"

echo "2. pg_hba.conf に複製接続を許可する行を足す"
# 既定の pg_hba.conf は、ローカルからの複製しか許可していない。
# 別コンテナから繋ぐには明示的に足す必要がある（本番では接続元を絞る）
"${PRIMARY[@]}" sh -c '
  HBA=/var/lib/postgresql/data/pg_hba.conf
  grep -q "^host replication replicator" "$HBA" ||
    echo "host replication replicator all scram-sha-256" >> "$HBA"'
"${PRIMARY[@]}" psql -U orderlab -d orderlab -c "select pg_reload_conf()" > /dev/null

echo "3. レプリカを起動する（初回はデータのコピーに時間がかかる）"
docker compose --profile ha up -d db-replica

echo "   起動を待っている..."
for _ in $(seq 1 60); do
  if docker compose exec -T db-replica pg_isready -U orderlab -d orderlab > /dev/null 2>&1; then
    break
  fi
  sleep 2
done

echo
echo "== プライマリから見た複製の状態"
"${PRIMARY[@]}" psql -U orderlab -d orderlab -c "
  select client_addr, state, sync_state,
         pg_wal_lsn_diff(sent_lsn, replay_lsn) as 遅延バイト数
  from pg_stat_replication"

echo "== レプリカ側の確認（読み取り専用になっているか）"
docker compose exec -T db-replica psql -U orderlab -d orderlab -c "
  select pg_is_in_recovery() as レプリカか,
         (select count(*) from orders) as 注文件数"

echo
echo "レプリカ: postgres://orderlab:orderlab@localhost:55434/orderlab"
echo "アプリから使うには DATABASE_URL_REPLICA を設定する（week7で実装する）"
