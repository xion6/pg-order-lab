# week2: インデックス

目標は「インデックスを付けると速くなる」から**設計判断できる**に変えること。
判断とは、次の3つを同時に見て決めること。

1. そのクエリはどれだけ速くなるか（実測）
2. 書き込みはどれだけ遅くなるか（実測）
3. そのインデックスは本当に使われるか（`pg_stat_user_indexes`）

week1の状態では、性能用のインデックスはまだ1つも無い。ここで自分で足していく。

## 進め方

必ず「前」を測ってから足す。前を測っていない改善は、報告できない。

```bash
# 1. 改善前を記録
pnpm bench   labs/week2-index/01-user-orders.sql --label before
pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-before

# 2. インデックスを足す
./scripts/psql.sh labs/week2-index/indexes-add.sql

# 3. 改善後を記録
pnpm bench   labs/week2-index/01-user-orders.sql --label after
pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-after

# 4. 差分を見る（docs/results/bench.csv に追記されている）
cat docs/results/bench.csv
```

戻すときは `./scripts/psql.sh labs/week2-index/indexes-drop.sql`。

## 課題

| ファイル | テーマ |
| --- | --- |
| `01-user-orders.sql` | 複合インデックスの列順。`(user_id, ordered_at)` と `(ordered_at, user_id)` の差 |
| `02-covering.sql` | カバリングインデックス（INCLUDE）とIndex Only Scan |
| `03-partial.sql` | 部分インデックス。「未処理の注文」だけを対象にする |
| `04-not-used.sql` | インデックスが使われない条件の一覧 |
| `05-like-search.sql` | 中間一致検索。B-treeが効かない理由とpg_trgm |
| `06-write-cost.sql` | インデックスを増やすと書き込みがどれだけ遅くなるか |
| `07-unused.sql` | 使われていないインデックスの特定と削除判断 |
| `08-brin.sql` | 時系列列にBRIN。B-treeの1/100のサイズで済む条件 |

## 覚えておく判断基準

**複合インデックスの列順**
`(a, b)` は `where a = ?`、`where a = ? and b = ?`、`where a = ? order by b` に効く。
`where b = ?` だけには効かない。等値で絞る列を左に、範囲・並び替えに使う列を右に置く。

**インデックスが効かない代表例**（04で全部実測する）
- 列を関数や演算に通している: `where date(ordered_at) = ...`、`where user_id + 0 = ...`
- 前方一致でないLIKE: `where name like '%キー%'`
- 型が合わずに暗黙変換されている
- 選択率が悪い: 全体の3割が該当するなら、Seq Scanのほうが速い
- `or` でつないでいる（インデックスが分かれているとBitmap Orになるか諦められる）
- NULLの扱い: `where col <> 'x'` はNULL行を返さないが、インデックスも使いにくい

**追加する前に確認すること**
- 既存のインデックスの左端部分で代用できないか（`(a,b)` があれば `(a)` は要らない）
- そのクエリは1日に何回走るのか。夜間バッチ1回のために書き込みを毎回遅くする価値はあるか
- 書き込みテーブルか読み取りテーブルか

## 本番でインデックスを追加するとき

```sql
create index concurrently idx_name on orders (user_id, ordered_at desc);
```

`concurrently` を付けないと、作成中そのテーブルへの書き込みが止まる（ACCESS EXCLUSIVEではなく
SHAREロックだが、INSERT/UPDATE/DELETEは待たされる）。100万行なら数秒だが、
1億行なら数十分止まる。代わりに `concurrently` はトランザクション内で使えず、
失敗すると無効なインデックスが残る（`pg_index.indisvalid = false`）ので、後始末が要る。
week4のマイグレーションで扱う。
