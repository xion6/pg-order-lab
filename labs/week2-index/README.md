# week2: インデックス

インデックスを「付けると速くなる」で終わらせず、付けるかどうかを判断できるようにする週。
判断とは、次の3つを測ってから決めること。

1. そのクエリはどれだけ速くなるか
2. 書き込みはどれだけ遅くなるか
3. そのインデックスは本当に使われるか（`pg_stat_user_indexes`。インデックスが使われた回数をDBが数えている表）

week1の状態では、性能のためのインデックスは1つも無い。この週で自分で足していく。

## 最初にやること

リポジトリのルート（`pg-order-lab/`）で、DBを起動して、今あるインデックスを表示する。

```bash
pnpm db:up
./scripts/psql.sh -c "\di idx_*"
```

- `Did not find any relation named "idx_*".` と出たら、まだ何も足していない状態。「1. 複合インデックス」から始める
- 一覧が出たら、途中まで進んでいる。続きの節から進める
- 最初からやり直すときは `./scripts/psql.sh labs/week2-index/indexes-drop.sql` で全部外す

環境が無いときは、[ルートのREADME](../../README.md#準備) で作る（Docker、Node.js 23.6以降、pnpm が要る）。

## この週の流れ

| 順 | ファイル | テーマ |
| --- | --- | --- |
| 1 | [01-user-orders.sql](01-user-orders.sql) | 複合インデックスと列の順番 |
| 2 | [02-covering.sql](02-covering.sql) | カバリングインデックス（INCLUDE） |
| 3 | [03-partial.sql](03-partial.sql) | 部分インデックス |
| 4 | [04-not-used.sql](04-not-used.sql) | あるのに使われないインデックス |
| 5 | [05-like-search.sql](05-like-search.sql) | 中間一致検索と pg_trgm |
| 6 | [06-write-cost.sql](06-write-cost.sql) | インデックスが書き込みに払わせるもの |
| 7 | [07-unused.sql](07-unused.sql) | 使われていないインデックスの見つけ方 |
| 8 | [08-brin.sql](08-brin.sql) | 時系列の列に向く BRIN |

どのコマンドも、1回の実行は約2秒以内で終わる（2026-10-12に注文100万件のDBで実測）。

1〜8は、どれも同じ4手順で進める。

1. 「予想する」を読み、予想を1行メモする（「分からない」でもよい）
2. コマンドを実行する
3. 「見る」に挙げた出力の行を探し、予想と比べる
4. 「説明できれば次へ」に自分の言葉で答える。詰まったら [実行した後に読む説明](after-run.md) を読む（4〜8はpsqlで流すファイルなので、説明はSQLファイルの中のコメントにある）

psqlで流す4〜8は、出力に `== ケース0: user_id = 42（基準） ==` のような見出しが出る。
「見る」に挙げた表や実行計画は、その見出しの下を探す。`準備` と `後片付け` の下は結果ではない。

このREADMEには実行結果を書いていない。先に答えを読むと予想の意味がなくなるため。
実行計画の読み方は [week1のREADME](../week1-explain/README.md#実行計画の読み方) にある。
分からない語が出たら [用語集](../../docs/glossary.md) を引く。

測るときの決まり: 必ず「前」を測ってから足す。前を測っていない改善は、報告できない。
`--label` を付けた `pnpm bench` は `docs/results/bench.csv` に、`--save` を付けた `pnpm explain` は `docs/results/` に記録が残る。

## 1. 複合インデックスと列の順番：01-user-orders.sql

複合インデックスは、複数の列をまとめて1本にしたインデックス。
題材は「あるユーザーの注文履歴を新しい順に20件」。

予想する:

- 今（インデックス無し）の実行計画はどんな形か。何ブロック読むか
- インデックスを足したあと、読むブロック数（`Buffers`）はどれくらい減るか
- 列の順番を逆にした `(ordered_at desc, user_id)` でも、同じくらい効くか

まず前を測り、インデックスを足して、後を測る。

```bash
pnpm bench   labs/week2-index/01-user-orders.sql --label before
pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-before
./scripts/psql.sh labs/week2-index/indexes-add.sql
pnpm bench   labs/week2-index/01-user-orders.sql --label after
pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-after
```

`indexes-add.sql` は、01のインデックスに加えて、03の部分インデックスと結合用の3本もまとめて作る。
03の「前」は、3の節で測り直せる。

次に、列の順番を逆にしたインデックスで比べる。最後の2行で元に戻す。

```bash
./scripts/psql.sh -c "drop index idx_orders_user_ordered_at"
./scripts/psql.sh -c "create index idx_orders_ordered_at_user on orders (ordered_at desc, user_id)"
pnpm explain labs/week2-index/01-user-orders.sql
./scripts/psql.sh -c "drop index idx_orders_ordered_at_user"
./scripts/psql.sh labs/week2-index/indexes-add.sql
```

`user_id = 42` は、シードでわざと注文を多くしたユーザー。注文の少ないユーザーでも試す。

```bash
pnpm explain -c "select o.id, o.status, o.total_cents, o.ordered_at from orders o where o.user_id = 99000 order by o.ordered_at desc, o.id desc limit 20"
```

見る: 使われたインデックスの名前（`using ...`）、`Buffers`、`execution:`。`pnpm bench` の `p50`（真ん中の実行時間）。

説明できれば次へ: 列の順番で結果が違ったなら、その理由をインデックスの並び方で説明する。

## 2. カバリングインデックス：02-covering.sql

カバリングインデックスは、欲しい列をインデックスにも持たせ、テーブル本体を読まずに答える形。
`INCLUDE` で、検索には使わず持ち運ぶだけの列を指定する。
1で作った `idx_orders_user_ordered_at` がある状態が「前」。

予想する:

- 今の計画は Index Scan か Index Only Scan か
- カバリングを足したら、2本あるうちどちらのインデックスが選ばれるか
- `Buffers` の `hit`（読んだブロック数）は増えるか減るか

```bash
pnpm explain labs/week2-index/02-covering.sql --text --save week2-02-before
pnpm bench   labs/week2-index/02-covering.sql --label before:02-covering
./scripts/psql.sh -c "create index idx_orders_user_at_covering on orders (user_id, ordered_at desc) include (total_cents, status)"
pnpm explain labs/week2-index/02-covering.sql --text --save week2-02-after
pnpm bench   labs/week2-index/02-covering.sql --label after:02-covering
```

`--text` を付けるのは、既定の表示に出ない `Heap Fetches`（テーブル本体まで確かめに行った行数）を見るため。

見る: ノード名（`Index Scan` か `Index Only Scan` か）、`Heap Fetches`、`Buffers`。

説明できれば次へ: 1のインデックスとカバリングのどちらを残すか。
サイズ（`./scripts/psql.sh -c "\di+ idx_orders_*"`）と計画を見て決める。

余裕があれば、カバリングを足した状態で、行の更新と `vacuum` が `Heap Fetches` を変えるかを試す。

予想する: 1行目の更新の後と、3行目の `vacuum` の後で、`Heap Fetches` はそれぞれどうなるか。

```bash
./scripts/psql.sh -c "update orders set updated_at = now() where user_id = 42"
pnpm explain labs/week2-index/02-covering.sql --text
./scripts/psql.sh -c "vacuum orders"
pnpm explain labs/week2-index/02-covering.sql --text
```

1行目は `user_id = 42` の注文の `updated_at` を書き換える（取り消さない）。

見る: 2本の `Heap Fetches`。

## 3. 部分インデックス：03-partial.sql

部分インデックスは、`where` を付けて、条件に合う行だけを入れたインデックス。
題材は、未決済（`pending`）のまま1日以上たった注文を拾う督促バッチ。
`indexes-add.sql` が作る部分インデックスは、次の形。

```sql
create index idx_orders_pending_old
  on orders (ordered_at)
  where status = 'pending';
```

予想する:

- インデックス無しだと、100万行のうち何行を読んでから捨てることになるか
- 部分インデックスを足したあとの計画で、`Filter` は残るか消えるか

```bash
./scripts/psql.sh -c "drop index if exists idx_orders_pending_old"
pnpm explain labs/week2-index/03-partial.sql --save week2-03-before
pnpm bench   labs/week2-index/03-partial.sql --label before:03-partial
./scripts/psql.sh labs/week2-index/indexes-add.sql
pnpm explain labs/week2-index/03-partial.sql --save week2-03-after
pnpm bench   labs/week2-index/03-partial.sql --label after:03-partial
```

1行目は、1でまとめて作られた部分インデックスを一度外して「前」を測るため。
4行目で作り直す（`indexes-add.sql` は、作成済みのインデックスを飛ばす）。

見る: `Rows Removed by Filter`、`- Filter:` の行があるか、`Buffers`。

説明できれば次へ: 全行に張るインデックスと比べた、部分インデックスの得と損。
どんな書き方のクエリだと使われなくなるかは、[実行した後に読む説明](after-run.md#3-部分インデックス) にある。

## 4. あるのに使われないインデックス：04-not-used.sql

`indexes-add.sql` を流した後の状態で進める。

予想する: 次のそれぞれで、インデックスは使われるか。`Index Scan`、`Bitmap Heap Scan`、`Seq Scan` のどれになるか。

| ケース | 書き方 |
| --- | --- |
| 0 | `where user_id = 42`（基準） |
| 1 | `where user_id + 0 = 42` |
| 2 | `where date(ordered_at) = date '2026-07-01'` と、範囲で書いた修正版 |
| 3 | `where status = 'paid'`（全体の7割が該当） |
| 4 | `products` を `sku = 'SKU-0000042'` で探す |
| 5 | `where user_id = 42 or total_cents > 4900000` と、`union all` に分けた修正版 |
| 6 | 複合インデックスの2列目の `ordered_at` だけで探す |
| 7 | `users` を `deleted_at is null` と `deleted_at is not null` で数える |

- `Index Scan`: インデックスで場所を引き、本体から1行ずつ読む
- `Bitmap Heap Scan`: インデックスで場所を集めてから、本体をページ順にまとめて読む
- `Seq Scan`: インデックスを使わず、本体を頭から全部読む

```bash
./scripts/psql.sh labs/week2-index/04-not-used.sql
```

見る: 各ケースの計画のいちばん上のノード名と、`Execution Time`。

説明できれば次へ: インデックスが使われなかったケースを、「DBの判断が正しいもの」と「書き方を直すべきもの」に分ける。

## 5. 中間一致検索：05-like-search.sql

中間一致は、`like '%スピーカー%'` のように、文字列の途中に含まれるかを調べる検索。
`pg_trgm` は、文字列を3文字ずつの組に分けて索引を作る拡張機能。GIN はその索引を入れるインデックスの種類。

予想する:

- 5000行の `products` に中間一致をかけると、どれくらい時間がかかるか
- 60倍の30万行に増やした表で、前方一致用のB-treeと `pg_trgm` + GIN は、それぞれどの検索に効くか
- GINインデックスは、B-treeと比べて大きいか小さいか

```bash
./scripts/psql.sh labs/week2-index/05-like-search.sql
```

このSQLは `pg_trgm` を有効にする（DBに残る）。作業用の `lab_products_large` は最後に削除する。

見る: 各 `explain` のいちばん上のノード名と `Execution Time`、「4. 代償を確認する」のサイズの表。

説明できれば次へ: 中間一致検索のためにGINを入れるかどうかを、何を見て決めるか。

## 6. 書き込みの代償：06-write-cost.sql

同じ20万行を、インデックス0本の表と5本の表に入れて比べる。
HOT更新は、インデックスに入っていない列だけを更新したとき、インデックスの書き換えを省ける仕組み。

予想する:

- 20万行を入れる時間は、0本と5本で何倍違うか
- 更新する列がインデックスに入っているかどうかで、その差は変わるか

```bash
./scripts/psql.sh labs/week2-index/06-write-cost.sql
```

作業用の `bench_noidx` と `bench_idx` は最後に削除する。

見る: 各 `insert` と `update` の後に出る `Time:`、サイズの表（`heap` と `indexes`）、`hot_updates`。

説明できれば次へ: インデックスを1本足すとき、書き込みの側で何を払うか。

## 7. 使われていないインデックス：07-unused.sql

`pg_stat_user_indexes` の `idx_scan` は、インデックスが使われた回数。
統計をリセットしてからの累積なので、数日分では判断しない。

予想する: 今のDBで、一度も使われていないインデックスはあるか。それはどれか。

```bash
./scripts/psql.sh labs/week2-index/07-unused.sql
```

見る: 1つ目の表（一度も使われていないもの）と、2つ目の表（他のインデックスで代わりが利くもの）。

説明できれば次へ: 一度も使われていないインデックスを、すぐ消してよいか。消す前に何を確かめるか（SQLファイルの末尾に手順がある）。

## 8. BRIN：08-brin.sql

BRINは、ブロックのまとまりごとに最小値と最大値だけを持つ、小さいインデックス。
列の値の順序と、行がディスクに並ぶ順序の一致度（相関、`correlation`）が効き目を左右する。week1の07で見た値。

予想する:

- `ordered_at` のB-treeとBRINで、サイズは何倍違うか
- 1か月分の集計で、DBはどちらを選ぶか。BRINを強制すると時間はどうなるか
- 最新の1件を取るクエリでは、BRINは向くか

```bash
./scripts/psql.sh labs/week2-index/08-brin.sql
```

比較用のB-treeは最後に削除する。BRIN（`idx_orders_ordered_at_brin`）はDBに残り、`indexes-drop.sql` で消える。

見る: 相関の表、サイズの表、各 `explain` のノード名と `Execution Time`。

説明できれば次へ: BRINが向く表と向かない表を、相関を使って説明する。

## 記録と完了条件

各SQLについて、手元のメモに3行残す。

```text
予想：どうなると思ったか
結果：どの出力から、何が起きたと分かったか
理由：計画の形や、読んだブロック数を使って説明する
```

足したインデックスの1本について、冒頭の3つ（速くなる量、書き込みの代償、使われるか）を
実測値で答えられたら、この週は完了。

週のまとめは [学習ログのweek2欄](../../docs/journal.md#week2-インデックス) に残す。

## 足す前に確かめること

- 既存のインデックスの左端部分で代わりが利かないか（`(a, b)` があれば `(a)` は要らないことが多い）
- そのクエリは1日に何回流れるか。夜間バッチ1回のために、書き込みを毎回遅くする価値はあるか
- 書き込みが多いテーブルか、読み取りが多いテーブルか

## 本番でインデックスを足すとき

```sql
create index concurrently idx_name on orders (user_id, ordered_at desc);
```

`concurrently` を付けないと、作成中はそのテーブルへの INSERT・UPDATE・DELETE が待たされる（読み取りは止まらない）。
待たされる時間は作成にかかる時間と同じで、行数が増えるほど長くなる。
このDB（注文100万件）では、`indexes-add.sql` の `idx_orders_user_ordered_at` の作成に0.3秒かかった（実測）。

代わりに、`concurrently` はトランザクションの中では使えない。途中で失敗すると無効なインデックスが残るので、後始末が要る
（`pg_index.indisvalid = false` で見分ける）。詳しくは week4の [05-migration.md](../week4-design/05-migration.md) で扱う。
