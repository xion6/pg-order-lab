# week1: SQLと実行計画

書いたSQLが、DBの中でどう処理されるかを説明できるようにする週。
SQLの前に `EXPLAIN` を付けると、DBが選んだ処理の手順（実行計画）が見られる。これを7本のSQLで読む。

## 最初にやること

リポジトリのルート（`pg-order-lab/`）で、DBを起動して注文の件数を表示する。

```bash
pnpm db:up
./scripts/psql.sh -c "select count(*) from orders"
```

件数が出たら準備完了。下の「実行計画の読み方」を読んでから「1. 全件走査」へ進む。

件数が出ないときは、[ルートのREADME](../../README.md#準備) で環境を作る
（Docker、Node.js 23.6以降、pnpm が要る）。
week1は、性能のためのインデックスを足す前の状態で進める。week2を始めた後に流すと、別の実行計画になることがある。

## この週の流れ

| 順 | ファイル | テーマ |
| --- | --- | --- |
| 1 | [01-seq-scan.sql](01-seq-scan.sql) | 全件走査（Seq Scan） |
| 2 | [02-index-scan.sql](02-index-scan.sql) | 主キーで1行取る（Index Scan） |
| 3 | [03-join-nested-loop.sql](03-join-nested-loop.sql) | 少ない行の結合（Nested Loop） |
| 4 | [04-join-hash-merge.sql](04-join-hash-merge.sql) | 大きい集合同士の結合（Hash Join と Merge Join） |
| 5 | [05-sort-aggregate.sql](05-sort-aggregate.sql) | 並べ替えと集約、メモリの上限 |
| 6 | [06-estimate-gap.sql](06-estimate-gap.sql) | 推定行数と実際の行数のずれ |
| 7 | [07-statistics.sql](07-statistics.sql) | DBが見積もりに使う統計 |

どのコマンドも、1回の実行は約1秒以内で終わる（2026-10-12に注文100万件のDBで実測）。

1〜7は、どれも同じ4手順で進める。

1. 「予想する」を読み、予想を1行メモする（「分からない」でもよい）
2. コマンドを実行する
3. 「見る」に挙げた出力の行を探し、予想と比べる
4. 「説明できれば次へ」に自分の言葉で答える。詰まったら [実行した後に読む説明](after-run.md) を読む（7はpsqlで流すファイルなので、説明はSQLファイルの中のコメントにある）

このREADMEには実行結果を書いていない。先に答えを読むと予想の意味がなくなるため。
分からない語が出たら [用語集](../../docs/glossary.md) を引く。

## 実行計画の読み方

この週によく出る言葉。

- 実行計画: DBが「このSQLをどういう手順で処理するか」を決めたもの。木の形をしている
- ノード: 実行計画の1つの処理（1行）。インデントが深いノードから先に実行される
- プランナ: 実行計画を選ぶ、DBの中の部品。統計をもとにコストを見積もり、いちばん安そうな計画を選ぶ
- ブロック: テーブルをディスク上で8kBずつに区切った単位。読んだブロック数が少ないほど軽い

`pnpm explain` の出力は、1ノードが1行になっている。

| 表示 | 意味 |
| --- | --- |
| `Seq Scan on orders` などの名前 | ノードの種類と、読んだテーブル |
| `est=` | 実行前にDBが見込んだ行数（推定） |
| `actual=` | 実際に流れた行数 |
| `x` の数字 | 推定と実際の差の倍率。`!!` は10倍以上ずれた印 |
| 右端の `ms` | そのノードと、その下のノードを合わせた時間 |
| `- Buffers: hit= read=` | 読んだブロック数。`hit` は共有バッファ（PostgreSQLのメモリ）にあった数、`read` は無かったのでOSに頼んで読んだ数（ディスクからとは限らない） |
| `- Rows Removed by Filter:` | 読んだあとで、条件に合わず捨てた行数 |

計画の下に出る `execution:` が実行時間。ずれが大きいノードは、末尾の「気になる点」にも出る。

読む順番は3つ。

1. 一番時間を使っているノードを探す。右端の時間は下のノードを含むので、子の時間を引いて、そのノード自身の時間を見る
2. 推定と実際のずれ（`!!`）を探す。ずれたノードの上では、間違った前提で結合方法や並べ替えが選ばれている可能性がある
3. どこで行が減ったかを見る。`Rows Removed by Filter` が大きいなら、読んでから捨てている

`EXPLAIN` は実行せずに計画だけ出す。`EXPLAIN ANALYZE` は実際に実行して実測値を出す。
UPDATEやDELETEに `EXPLAIN ANALYZE` を付けると、本当にデータが変わる。
`pnpm explain` は更新系を見つけると自動でトランザクションに包んで取り消す（ROLLBACK）が、
psqlで直接打つときは自分で `begin; ... rollback;` で包む。

## 1. 全件走査：01-seq-scan.sql

`status` が `cancelled` の注文を数え、金額を合計するクエリ。
DBがテーブルを頭から全部読む読み方（Seq Scan）で、どれだけ読み、どれだけ捨てたかを数える。

予想する:

- `cancelled` の注文は何件か。`orders` 全体の何%か
- 何ブロック読むか。テーブルの大きさは `./scripts/psql.sh -c "\dt+ orders"` で見られる。8kBで割ると、だいたいのブロック数になる

```bash
pnpm explain labs/week1-explain/01-seq-scan.sql
```

見る（予想と同じ順）:

- 件数: `Seq Scan on orders` の行の `actual=`
- 全体の何%か: その下の `Rows Removed by Filter`（読んでから捨てた行数）。`actual=` と足すと、読んだ行の合計になる
- ブロック数: `Seq Scan on orders` の下の `Buffers` の `hit` と `read` を足した数

同じコマンドを、何も変えずにもう1回流す。

見る: 1回目と2回目の `read` と `execution:`。

説明できれば次へ:

- DBがこのクエリを Seq Scan で処理したのはなぜか
- 2回目で速さが変わったなら、インデックスとキャッシュのどちらの効果か。week2では、インデックスを足す前と後で速さを比べる。そのときにこの区別が要る

## 2. 主キーで1行取る：02-index-scan.sql

主キーの `id` には、重複を防ぐためのインデックスが最初から付いている。
インデックス（B-tree）は、値の大小で枝を選びながら根から葉へ降りる木の形をしている。

予想する: 100万行から1行を取るのに、何ブロック読むか。01と比べてどうか。

```bash
pnpm explain labs/week1-explain/02-index-scan.sql
pnpm explain labs/week1-explain/02-index-scan.sql --pre "set enable_indexscan = off" --pre "set enable_bitmapscan = off"
```

2本目は「インデックスが無かったら」を再現する。
`--pre` は実行前に設定を変えるオプションで、ここではインデックスを使う読み方を禁止している。

見る: 2本の `Buffers` と `execution:`。

説明できれば次へ: 2本の差を、B-treeの形を使って説明する。この差を記録しておく。インデックスの価値の実測値になる。

## 3. 少ない行の結合：03-join-nested-loop.sql

結合（join）は、2つの表を突き合わせる処理。Nested Loop はその方式の1つで、
外側の表から1行ずつ取り、その行ごとに内側の表を引く。

予想する: `id` が500000〜500020の注文について明細と商品名を取るとき、内側のノードは何回繰り返されるか。

```bash
pnpm explain labs/week1-explain/03-join-nested-loop.sql --text
```

`--text` を付けるのは、繰り返した回数 `loops` を見るため（既定の表示には出ない）。

見る: 内側のノードの `loops=` と、外側のノードの `rows=`。
`--text` の表示では、`rows` と `actual time` は1回あたりの値。`loops` を掛けると合計になる。

説明できれば次へ: 外側の行数の推定が大きく外れたら、Nested Loop は何が困るか。

## 4. 大きい集合同士の結合：04-join-hash-merge.sql

明細（`order_items`）全体を商品と結合して、カテゴリ別に集計する。結合の方式は3つある。

- Hash Join: 片方の表からメモリ上に「キー→行」の対応表を作り、もう片方を流しながら突き合わせる
- Merge Join: 両方を同じキーで並べ替えてから、順に突き合わせる
- Nested Loop: 外側の行ごとに内側を探す（3で見た方式）

予想する: DBはどの方式を選ぶか。4パターンを比べると、いちばん速いのはどれか。

まず通常どおり流して、DBが選ぶ方式を見る。

```bash
pnpm explain labs/week1-explain/04-join-hash-merge.sql
```

次に、他の方式を禁止して4パターンを比べる。

```bash
# Hash Join
pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_mergejoin = off" --pre "set enable_nestloop = off"
# Merge Join
pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_nestloop = off"
# Nested Loop + Memoize（内側の結果を覚えて使い回す仕組み）
pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_mergejoin = off" --pre "set enable_memoize = on"
# Nested Loop（Memoize なし）
pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_mergejoin = off" --pre "set enable_memoize = off"
```

`enable_*` は本番で使う設定ではなく、比べるための道具。

見る: 結合のノード名（`Hash Join` など）と `execution:`。各パターンを数回流し、中央値で比べる。

説明できれば次へ: DBが通常の実行で選んだ方式は、4パターンを比べた結果と合っていたか。

## 5. 並べ替えと集約：05-sort-aggregate.sql

`work_mem` は、1つの並べ替えや集約に使ってよいメモリの上限。

予想する: `work_mem` を64kBに絞ると、並べ替えの方法は変わるか。256MBに増やすとどうか。

```bash
pnpm explain labs/week1-explain/05-sort-aggregate.sql
pnpm explain labs/week1-explain/05-sort-aggregate.sql --pre "set work_mem = '64kB'"
pnpm explain labs/week1-explain/05-sort-aggregate.sql --pre "set work_mem = '256MB'"
```

見る: `- Sort:` の行（並べ替えの方法と使ったメモリ）、集約のノード名（`HashAggregate` か `GroupAggregate` か）、`execution:`。

集約のノード名は、既定の表示では `Aggregate` としか出ない。
`HashAggregate` か `GroupAggregate` かを見るときは、同じコマンドに `--text` を付けて流す（並べ替えの方法は `Sort Method:` の行に出る）。

名前の意味:

- `quicksort`: 全部をメモリの中で並べ替えた
- `top-N heapsort`: `limit` の件数ぶんだけ覚えておけばよいので、上位N件だけをメモリに持って並べ替えた
- `external merge`: メモリに収まらず、一時ファイルに書き出しながら並べ替えた
- `HashAggregate`: グループごとの途中結果を、メモリ上の表に持ってまとめる
- `GroupAggregate`: 先に並べ替えてから、同じ値が続くあいだをまとめる

説明できれば次へ: 遅いからといって `work_mem` を大きくすると、何が困るか。同時に何本も実行される場合を考える。

## 6. 推定のずれ：06-estimate-gap.sql

DBは実行前に「この条件なら何行残るか」を、列ごとの統計から見積もる。

予想する: `extract(year from ordered_at) = 2026` の推定行数と実際の行数は、どれくらいずれるか。
列をそのまま比べる形に書き換えた [06-estimate-gap-fixed.sql](06-estimate-gap-fixed.sql) ではどうか。

```bash
pnpm explain labs/week1-explain/06-estimate-gap.sql       --save week1-gap-before
pnpm explain labs/week1-explain/06-estimate-gap-fixed.sql --save week1-gap-after
```

`--save` を付けると、出力が `docs/results/` に保存される。

見る: 2本の `est=`、`actual=`、`x` の倍率と `!!` の有無。

説明できれば次へ: 推定がずれると、その上のノードの選び方にどう響くか。

## 7. 統計を見る：07-statistics.sql

これは実行計画ではなく、DBが自分の中身を管理している表（カタログ）を見る。そのため `pnpm explain` ではなくpsqlで流す。

予想する: `orders` の `ordered_at` と `user_id` で、`correlation` が1に近いのはどちらか。
`correlation` は、列の値の順序と、行がディスクに並んでいる順序の一致度（-1〜1）。

```bash
./scripts/psql.sh labs/week1-explain/07-statistics.sql
```

見る: 1つ目の表の `n_distinct` と `correlation`、最後の表の `last_analyze` と `last_autoanalyze`。
各列の意味は、SQLファイル冒頭のコメントにある。

説明できれば次へ: 6で推定がずれた理由を、この統計を使って説明する。

## 記録と完了条件

各SQLについて、手元のメモに3行残す。残したい実行計画は `--save <名前>` で `docs/results/` に保存する。

```text
予想：どうなると思ったか
結果：どの出力から、何が起きたと分かったか
理由：計画の形や、推定と実際の行数を使って説明する
```

次の3つを自分の言葉で説明できたら、この週は完了。

- 01のクエリが Seq Scan で処理された理由
- 04で、DBが通常の実行で選んだ結合方式と、それが選ばれた理由
- 推定行数と実際の行数がずれたのはどこか、なぜずれたのか

週のまとめは [学習ログのweek1欄](../../docs/journal.md#week1-sqlと実行計画) に残す。

## この週で引っかかりやすいところ

- Seq Scanは悪ではない。テーブルの大半を読むなら、インデックス経由で飛び飛びに読むより、頭から順に読むほうが速い
- 実行計画は毎回同じとは限らない。統計とパラメータの値で変わる
- `EXPLAIN ANALYZE` の時間には、計測そのものの負担が入る。行数の多い計画ほど実際より遅く出るので、絶対値ではなく比較に使う

## 使うコマンドの一覧

```bash
pnpm explain <file>                                  # 推定と実測を並べて表示
pnpm explain <file> --text                           # psqlと同じ生の実行計画
pnpm explain <file> --no-analyze                     # 実行せずに見積もりだけ見る
pnpm explain <file> --pre "set enable_seqscan = off" # プランナの選択肢を封じて比べる
pnpm explain <file> --save <名前>                    # docs/results/<名前>.md に保存
pnpm bench   <file> --runs 10                        # 実行時間の分布
```
