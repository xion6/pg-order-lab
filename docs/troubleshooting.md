# 詰まったとき

学習が止まる原因は、内容より環境のことが多い。よくあるものだけ。

## 環境

### DBに繋がらない

```bash
docker compose ps          # db が healthy になっているか
docker compose logs db | tail -30
```

コンテナが動いていないなら、Docker Desktop 自体が起動しているかを先に見る。

### ポートが使われている

このプロジェクトが使うポート。

| ポート | 何 | いつ |
| --- | --- | --- |
| 55433 | PostgreSQL | 常時 |
| 3000 | API | `pnpm dev` |
| 56380 | Redis | week5（`--profile cache`） |
| 55434 | レプリカ | week7 |

`Bind for 0.0.0.0:55433 failed` が出たら、他のものが掴んでいる。

```bash
lsof -i :55433
```

変えるなら `docker-compose.yml` のポートと、`server/db.ts` の既定の接続文字列、
または環境変数 `DATABASE_URL` を合わせる。

### `pnpm db:up` が終わらない

初回はイメージのダウンロードで時間がかかる。2回目以降で終わらないなら
`docker compose logs db` を見る。データディレクトリが壊れている場合は作り直す。

```bash
docker compose down -v     # -v はボリュームごと消す。データは全部消える
pnpm db:up && pnpm migrate && pnpm seed
```

### `node` でエラーが出る

TypeScriptをそのまま実行しているので、Node 23.6以降が要る。

```bash
node --version
```

## データ

### シードが途中で失敗した

途中で止まると中途半端なデータが残る。`pnpm seed` は毎回 truncate から始まるので、
そのまま流し直せばよい。

```bash
ORDERS=20000 pnpm seed     # 小さく試して原因を切り分ける
```

`canceling statement due to statement timeout` が出るなら、
`PG_STATEMENT_TIMEOUT_MS` を上げるか、`ORDERS` を減らす。

### 全部やり直したい

```bash
pnpm db:reset              # down -v → up → migrate → seed。約2分
```

### ラボで作ったものを片付けたい

各ラボは後片付けまで含めて書いてあるが、途中で止めると残る。

```bash
# week2 で足したインデックス
./scripts/psql.sh labs/week2-index/indexes-drop.sql

# ラボが作る一時テーブル（lab_ で始まる）とパーティション
./scripts/psql.sh -c "drop table if exists lab_bloat, lab_payments, lab_products_large, lab_deferred, lab_flat_orders"
./scripts/psql.sh -c "drop table if exists orders_part cascade"
./scripts/psql.sh -c "drop table if exists bench_noidx, bench_idx"

# week4 の監査トリガ
./scripts/psql.sh -c "drop trigger if exists trg_orders_audit on orders"
./scripts/psql.sh -c "drop table if exists order_audit"

# week5 / week7 の追加コンテナ
docker compose --profile cache down
./scripts/replica-down.sh
```

### 在庫がおかしくなった

week3のラボは在庫を書き換える。スクリプトは最後に戻すが、途中で止めると残る。

```bash
./scripts/psql.sh -c "update inventory set reserved = 0 where reserved > 0"
./scripts/psql.sh -c "select count(*) from inventory where quantity < 0 or reserved > quantity"
```

最後のクエリが0以外を返したら、データが壊れている。`pnpm seed` で作り直す。

## ロックとトランザクション

### ラボが途中で止まって、クエリが返ってこない

自分でデッドロックやロック待ちを起こす以上、必ず一度は踏む。
まず誰が誰を待たせているかを見る。

```bash
pnpm stats locks
```

### 止まっているセッションを切る

```sql
-- 5分以上動いているトランザクションを探す
select pid, state, now() - xact_start as age, left(query, 60)
from pg_stat_activity
where xact_start is not null and state <> 'idle'
order by xact_start;

-- 実行中のクエリだけ中断する（トランザクションは残る）
select pg_cancel_backend(12345);

-- 接続ごと切る（最後の手段）
select pg_terminate_backend(12345);
```

`idle in transaction` のまま放置されているものは `pg_terminate_backend` で切る。
これを放置すると、VACUUMが効かなくなる（week3の04で見たとおり）。

### スクリプトを Ctrl-C で止めた後

Nodeのプロセスが死ぬとコネクションも切れるので、トランザクションは自動でロールバックされる。
ロックが残って見えるときは、切れるまで数秒待つか、上の `pg_terminate_backend` を使う。

## 容量

### ディスクが減らない

VACUUMは領域を再利用可能にするだけで、OSには返さない。

```bash
pnpm stats tables          # dead が多いテーブルを探す
```

本当に縮めたいなら、テーブルを書き直す。実行中はそのテーブルを誰も読み書きできない。

```sql
vacuum full orders;        -- ACCESS EXCLUSIVE ロックを取る。本番では使わない
```

Docker のボリュームごと消すのが早いこともある（`pnpm db:reset`）。

### バックアップが溜まった

`backups/` は gitignore してあるが、ディスクは食う。

```bash
ls -lh backups/
rm backups/orderlab-古いもの.dump
```

## それでも分からないとき

サーバログに答えが書いてあることが多い。
このプロジェクトは200ms超のSQL、ロック待ち、デッドロックを全部ログに出す設定にしてある。

```bash
docker compose logs db | tail -50
docker compose logs db | grep -iE "deadlock|lock wait|duration"
```
