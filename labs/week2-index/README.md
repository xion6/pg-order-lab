# week2: インデックス

目標は「インデックスを付けると速くなる」から**設計判断できる**に変えること。
判断とは、次の3つを同時に見て決めること。

1. そのクエリはどれだけ速くなるか（実測）
2. 書き込みはどれだけ遅くなるか（実測）
3. そのインデックスは本当に使われるか（`pg_stat_user_indexes`。使われた回数をDBが数えている表）

week1の状態では、性能のためのインデックスはまだ1つも無い。ここで自分で足していく。

分からない語が出たら [用語集](../../docs/glossary.md) を引く。
各ファイルの冒頭コメントは、だいたい「仕組み → 手順 → 予想 → 見るポイント → 判断」の順に書いてある。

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

`pnpm explain` の既定の表示は要点だけに絞ってある。`Heap Fetches` のように
既定では出ない項目を見たいときは `--text` を付けると、psql と同じ生の実行計画が出る。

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
複合インデックスとは、複数の列をまとめて1本にしたインデックス。
`(a, b)` は `where a = ?`、`where a = ? and b = ?`、`where a = ? order by b` に効く。
`where b = ?` だけには効かない。電話帳が名字→名前の順で並んでいるのに、
名前だけでは探せないのと同じ。等値（`=`）で絞る列を左に、範囲や並び替えに使う列を右に置く。

**インデックスが効かない代表例**（04で全部実測する）
- 列を関数や計算に通している: `where date(ordered_at) = ...`、`where user_id + 0 = ...`
- 前方一致でないLIKE: `where name like '%キー%'`
- 型が合わず、DBが黙って型変換している
- 該当する行が多すぎる: 全体の3割が該当するなら、全件読み（Seq Scan）のほうが速い
- `or` でつないでいる（条件ごとに別のインデックスが要り、片方に無ければ諦められる）
- NULLの扱い: `where col <> 'x'` はNULL行を返さないが、インデックスも使いにくい

**追加する前に確認すること**
- 既存のインデックスの左端部分で代用できないか（`(a,b)` があれば `(a)` は要らない）
- そのクエリは1日に何回走るのか。夜間バッチ1回のために書き込みを毎回遅くする価値はあるか
- 書き込みが多いテーブルか、読み取りが多いテーブルか

## 本番でインデックスを追加するとき

```sql
create index concurrently idx_name on orders (user_id, ordered_at desc);
```

`concurrently` を付けないと、作成中そのテーブルへの書き込みが止まる。
読み取りは止まらないが、INSERT/UPDATE/DELETE は作成が終わるまで待たされる。
100万行なら数秒だが、1億行なら数十分止まる。
代わりに `concurrently` はトランザクションの中では使えず、途中で失敗すると
壊れたインデックスが残る（`pg_index.indisvalid = false` で見分ける）ので、後始末が要る。
week4のマイグレーションで扱う。
