# week3: トランザクションとロック

目標は「トランザクションを付ければ安全」から、
**同時に何が起きるかを説明できる**に変えること。

この週のスクリプトは、複数のコネクションを同時に張って競合を実際に起こす。
読むだけでは身につかないので、必ず実行して出力を見る。

```bash
node labs/week3-transaction/01-isolation.ts          # 分離レベルごとの見え方
node labs/week3-transaction/02-contention.ts         # 同時注文による在庫競合
node labs/week3-transaction/03-deadlock.ts           # デッドロックの再現と対策
node labs/week3-transaction/04-long-transaction.ts   # 長時間トランザクションの害
```

2つのターミナルを並べて手で動かしたいときは
[manual-two-terminals.md](manual-two-terminals.md) を使う。
自動化されたスクリプトより、こちらのほうが「待たされている」感覚は掴める。

## 押さえる順番

### 1. MVCCの前提

PostgreSQLは行を上書きしない。UPDATEは「古い行に終了マークを付けて、新しい行を追加する」。
だから読み手は書き手を待たないし、書き手も読み手を待たない。
この仕組みから、次が全部つながって出てくる。

- 分離レベルの違い = **どの時点のスナップショットを見るか**の違い
- 不要になった古い行（dead tuple）を回収するのがVACUUM
- 古いトランザクションが生きている間は、そのトランザクションから見える可能性があるので回収できない
  （= 長時間トランザクションがテーブルを肥大させる理由）

### 2. 分離レベル

| レベル | 何が防げるか | 代償 |
| --- | --- | --- |
| Read Committed（既定） | 未コミットのデータは見えない | 同じトランザクション内でも、2回読むと結果が変わる |
| Repeatable Read | トランザクション開始時点のスナップショットで一貫して見える | 更新が競合すると40001で失敗する。アプリに再試行が要る |
| Serializable | 直列実行と同じ結果を保証する | 競合検出のオーバーヘッドと、失敗率の上昇 |

PostgreSQLの Read Committed は**文単位**でスナップショットを取り直す。
つまり「1つのトランザクションの中でも、SELECTするたびに世界が更新される」。
`01-isolation.ts` でこれを目で見る。

### 3. ロック

- 行ロック: `select ... for update`（排他）、`for share`（共有）、`for no key update`
- ロックは「取る」より**「取る順番」**が問題になる。順番がバラバラだとデッドロックする
- 外部キーは、参照先の行に暗黙の `FOR KEY SHARE` を取る。
  これが原因で、無関係に見える2つの更新がぶつかることがある

### 4. 楽観ロックと悲観ロック

| | 悲観ロック | 楽観ロック |
| --- | --- | --- |
| やり方 | `select ... for update` で先に押さえる | `where version = ?` で更新時に検出 |
| 向く場面 | 競合が多い、処理が短い（在庫引当） | 競合が少ない、人が画面を開いている間 |
| 失敗の形 | 待たされる／デッドロック | 更新0件（あとから気づく） |

このプロジェクトでは、在庫引当は悲観ロック（`server/routes/orders.ts` の `POST /orders`）、
注文の取消は楽観ロック（`POST /orders/:id/cancel`）で実装している。理由は
[docs/decisions/0003-locking.md](../../docs/decisions/0003-locking.md) に書いた。

## 課題

- `02-contention.ts` を読んで、**なぜ「ロックなし」で在庫が売り越すのか**を1文で説明する
- `03-deadlock.ts` のデッドロックを、ロック順序以外の方法で回避できないか考える
  （ヒント: 1文のUPDATEで済ませる、キューに直列化する、リトライで済ませる）
- 自分のプロダクトのコードで、`select` してから `update` している箇所を1つ探し、
  その間に他のトランザクションが入ったら何が起きるか書き出す

## 観察に使うSQL

```bash
pnpm stats locks      # いま誰が誰を待たせているか
```

```sql
-- 実行中のトランザクションとその年齢
select pid, state, now() - xact_start as age, left(query, 60)
from pg_stat_activity where xact_start is not null order by xact_start;

-- 誰がどのロックを持っているか
select l.pid, l.locktype, l.mode, l.granted, c.relname
from pg_locks l left join pg_class c on c.oid = l.relation
where l.pid <> pg_backend_pid();

-- デッドロックの発生回数（サーバ起動以降の累積）
select datname, deadlocks, xact_commit, xact_rollback from pg_stat_database where datname = 'orderlab';
```
