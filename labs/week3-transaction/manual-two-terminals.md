# 2つのターミナルで手を動かす

スクリプトは一瞬で終わってしまうので、「待たされている」感覚が掴めない。
ターミナルを2枚開いて、片方が止まるのを自分の目で見る。

両方で接続する。

```bash
./scripts/psql.sh     # ターミナル1（セッションA）
./scripts/psql.sh     # ターミナル2（セッションB）
```

自分の接続のプロセスID（DB側で接続ごとに付く番号）を控えておくと、
誰が誰を待たせているかを追いやすい。

```sql
select pg_backend_pid();
```

## 1. 行ロックで待たされる

`for update` は「この行をこれから更新するので、他は待って」というロック。
`begin` の後にこれを実行すると、`commit` か `rollback` までロックを持ち続ける。

**A**
```sql
begin;
select quantity from inventory where product_id = 1 for update;
-- ここで止めておく
```

**B**
```sql
begin;
select quantity from inventory where product_id = 1 for update;
-- ← 返ってこない。Aがコミットするまで待つ
```

**C（3枚目、あるいは別ターミナルで）** 誰が誰を待たせているかを見る。

```bash
pnpm stats locks
```

**A** で `commit;` すると、Bのプロンプトが返ってくる。
`for update` を `for share`（読むだけの相手は通すロック）に変えると、両方通る。
読み取り同士は競合しない。

## 2. デッドロック

互いに相手の持つ行を待って、両方とも進めなくなる状態を作る。

**A**
```sql
begin;
update inventory set reserved = reserved + 1 where product_id = 1;
```

**B**
```sql
begin;
update inventory set reserved = reserved + 1 where product_id = 2;
```

**A**
```sql
update inventory set reserved = reserved + 1 where product_id = 2;  -- 待つ
```

**B**
```sql
update inventory set reserved = reserved + 1 where product_id = 1;  -- ここで詰む
```

1秒（`deadlock_timeout`。DBがデッドロックの検出を始めるまでの待ち時間）後に、
どちらかが強制終了される。

```
ERROR:  deadlock detected
DETAIL:  Process 123 waits for ShareLock on transaction 456; blocked by process 789.
```

生き残ったほうで `commit;`、殺されたほうで `rollback;`。
サーバログにも同じ内容が出る。

```bash
docker compose logs db | grep -A5 deadlock
```

## 3. 分離レベルを体感する

分離レベルは「他のトランザクションの変更が、自分からどこまで見えるか」の設定。
`begin isolation level repeatable read` は、開始時点の状態を最後まで見続ける設定。

**A**
```sql
begin isolation level repeatable read;
select count(*) from orders where status = 'pending';
```

**B**
```sql
insert into orders (user_id, status, total_cents) values (1, 'pending', 100);
```

**A**（もう一度）
```sql
select count(*) from orders where status = 'pending';   -- 増えていない
commit;
select count(*) from orders where status = 'pending';   -- 増えている
```

`begin;`（= read committed。既定の設定）でやり直すと、2回目の時点で増えている。

## 4. 待ちを諦める

無限に待たせない書き方も知っておく。

```sql
-- 待たずに即座に失敗する
select * from inventory where product_id = 1 for update nowait;

-- ロックが取れた行だけ処理する（キューの取り出しで使う）
select * from inventory where product_id in (1,2,3) for update skip locked;

-- このセッションのロック待ちの上限を決める
set lock_timeout = '3s';
```

`skip locked` は、ジョブキュー（順番に処理する仕事の待ち行列）をDBで作るときの定番。
複数のワーカーが同じテーブルから取り合っても、互いに待たずに別の行を掴める。

## 後片付け

```sql
update inventory set reserved = 0 where product_id in (1, 2);
```
