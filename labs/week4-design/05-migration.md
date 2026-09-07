# 無停止でスキーマを変える

スキーマとは、テーブルや列、制約の定義のこと。それを変える命令（`alter table` など）を
DDLと呼ぶ。PostgreSQLのDDLはトランザクションに入る（途中で失敗したら全部戻せる）。
ここまでは有名だが、実務で効くのは**どのロックを、どれだけの時間取るか**のほう。

分からない語が出たら [用語集](../../docs/glossary.md) を引く。

## ロックの基本

`alter table` の多くは ACCESS EXCLUSIVE ロックを取る。これはロックの中でいちばん強いもので、
「そのテーブルへの読み書きが全部止まる」という意味。1秒で終わるなら誰も気づかないが、
テーブル全体の書き換えが必要な変更は、行数に比例した時間だけサービスが止まる。

さらに厄介なのは、**ロック待ちの行列**。

```
ALTER TABLE が ACCESS EXCLUSIVE を待つ
  → その後ろに来た SELECT も、ALTER の後ろに並ばされる
    → 実行中の長いクエリが1本あるだけで、全部止まる
```

だから本番のDDLでは必ず次を付ける。

```sql
set lock_timeout = '3s';   -- 3秒で取れなければ諦める（後続を巻き込まない）
alter table orders ...;
```

失敗したらリトライする。「取れるまで待つ」は事故になる。

## テーブルの書き換えが起きるか

「書き換え」とは、テーブルの全行を読んで書き直すこと。行数ぶんの時間がかかり、その間ロックが続く。

| 操作 | 書き換え | 実務での扱い |
| --- | --- | --- |
| `add column`（デフォルト無し / 定数デフォルト） | 起きない | そのまま実行してよい（PG11以降） |
| `add column ... default random()` など、行ごとに値が変わるデフォルト | 起きる | 分割する |
| `drop column` | 起きない（隠すだけ） | 領域は VACUUM FULL まで戻らない |
| `alter column type`（int → bigint） | 起きる | 新列を足して移行する |
| `set not null` | 全行スキャン | `check ... not valid` → `validate` に分ける |
| `add foreign key` | 全行スキャン | `not valid` → `validate` に分ける |
| `create index` | 書き込みが止まる | `concurrently` を使う |

## 手順のひな形: NOT NULL の列を足す

一発で書くとこうなる。これは1億行のテーブルではサービスが止まる。

```sql
alter table orders add column channel text not null default 'web';
```

分ける。各ステップは単独でリリースでき、途中で止めても壊れない。

```sql
-- 1. NULL可で足す（一瞬で終わる）
alter table orders add column channel text;

-- 2. アプリを「書くときは必ず入れる、読むときはNULLを許容する」に更新してデプロイ

-- 3. 既存行を分割して埋める（1回のトランザクションで全行やらない）
--    大きなUPDATEは、長時間トランザクション + 大量のdead tuple + レプリカ遅延を招く
do $$
declare
  updated int;
begin
  loop
    update orders set channel = 'web'
    where id in (select id from orders where channel is null limit 10000);
    get diagnostics updated = row_count;
    exit when updated = 0;
    commit;                    -- PostgreSQL 11以降、DOブロック内でcommitできる
    perform pg_sleep(0.1);     -- 他の処理に譲る
  end loop;
end $$;

-- 4. 制約を検証なしで付ける（ロックは一瞬）
alter table orders add constraint orders_channel_not_null
  check (channel is not null) not valid;

-- 5. 検証する（書き込みは止まらない）
alter table orders validate constraint orders_channel_not_null;

-- 6. 本物のNOT NULLに昇格させる。
--    同じ内容の有効なcheck制約があれば、全行スキャンは省略される（PG12以降）
alter table orders alter column channel set not null;
alter table orders drop constraint orders_channel_not_null;
```

## 手順のひな形: 列名を変える

`rename column` は一瞬で終わるが、**アプリの古いバージョンが動いている間は壊れる**。
デプロイは一斉ではないので、新旧が同時に動く時間帯が必ずある。

1. 新しい列を追加する
2. 両方に書くようにアプリを更新（読むのは古い列）
3. 既存データをコピーする
4. 読むのを新しい列に切り替える
5. 古い列への書き込みをやめる
6. 古い列を削除する

6ステップで、リリースは3回。面倒だが、これが「無停止」の実体。
1回で済ませたいなら、メンテナンス時間を取るほうが正直で安全。

## インデックスを本番で作る

```sql
create index concurrently idx_orders_user_ordered_at
  on orders (user_id, ordered_at desc, id desc);
```

- トランザクション内では使えない（マイグレーションツールの dbmate は既定で
  1ファイルをトランザクションで包むので、`concurrently` を使うファイルでは
  `-- migrate:up transaction:false` を指定する）
- テーブルを2回スキャンするので、通常の倍以上の時間がかかる
- 失敗すると無効なインデックスが残る。放置すると容量だけ食うので、必ず確認する

```sql
select indexrelid::regclass as index, indisvalid
from pg_index where not indisvalid;
-- 無効なものは drop index concurrently して作り直す
```

## マイグレーションを書くときの自己チェック

- [ ] このDDLはテーブルを書き換えるか
- [ ] ACCESS EXCLUSIVE をどれだけの時間持つか
- [ ] `lock_timeout` を設定したか
- [ ] 古いバージョンのアプリが動いていても壊れないか
- [ ] 戻す手順はあるか（ロールバック用のSQLを書いたか）
- [ ] レプリカ（複製先のDB）への影響は（大量更新はレプリケーション遅延を起こす）
- [ ] 実行時間を本番相当のデータ量で測ったか
