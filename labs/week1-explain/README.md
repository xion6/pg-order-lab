# week1: SQLと実行計画

目標は「複雑なSQLを書けること」ではなく、**書いたSQLがDBの中でどう処理されるかを説明できること**。
この週の終わりに、次を自分の言葉で言えれば合格。

- なぜこのクエリはSeq Scanになったのか
- なぜこの結合はHash Joinが選ばれたのか
- 推定行数と実際の行数がずれているのはどこか、なぜずれたのか

## 使うコマンド

```bash
pnpm explain labs/week1-explain/01-seq-scan.sql          # 推定と実測を並べて表示
pnpm explain labs/week1-explain/01-seq-scan.sql --text   # psqlと同じ生の実行計画
pnpm explain <file> --no-analyze                         # 実行せずに見積もりだけ見る
pnpm explain <file> --pre "set enable_seqscan = off"     # プランナの選択肢を封じて比べる
pnpm bench  <file> --runs 10                             # 実行時間の分布
```

## 読み方の順番

実行計画は木構造で、**内側（インデントが深い方）から先に実行される**。
上から読むのではなく、いちばん深いノードから読む。

1. **一番時間を使っているノードを探す**
   `actual time` は「そのノードとその子孫の合計」。子の時間を引いて、そのノード自身が
   何msだったかを見る。
2. **推定と実測のズレを探す**（`pnpm explain` は10倍以上ずれた行に `!!` を付ける）
   ズレていたら、その上のノードの選択（結合方法、ソートの有無）は間違った前提で
   決まっている可能性が高い。
3. **どこで行が減ったかを見る**
   `Rows Removed by Filter` が大きいなら、読んでから捨てている。
   本来はインデックスで読む前に絞れるかもしれない。

## 用語

`EXPLAIN` は実行せずに計画だけ出す。`EXPLAIN ANALYZE` は**実際に実行して**実測値を出す。
UPDATEやDELETEに `EXPLAIN ANALYZE` を付けると本当にデータが変わる。
このリポジトリの `pnpm explain` は更新系を検出すると自動でトランザクションに包んで
ROLLBACKするが、psqlで直接打つときは自分で `begin; ... rollback;` すること。

その他の用語は [docs/glossary.md](../../docs/glossary.md) にまとめてある。

## 課題

各ファイルを `pnpm explain` で実行し、**予想を書いてから**結果を見る。

| ファイル | 見るもの |
| --- | --- |
| `01-seq-scan.sql` | 全件走査。何ブロック読んでいるか |
| `02-index-scan.sql` | 主キー検索。Seq Scanとの読み取りブロック数の差 |
| `03-join-nested-loop.sql` | 外側が少ないときのNested Loop |
| `04-join-hash-merge.sql` | 大きい集合同士の結合。Hash JoinとMerge Joinの分かれ目 |
| `05-sort-aggregate.sql` | ソートがメモリに乗るかディスクに落ちるか |
| `06-estimate-gap.sql` | 推定が外れる典型例。相関のある2条件 |
| `07-statistics.sql` | プランナが見ている統計そのもの（pg_stats） |

## 記録する

`docs/results/` に残す。あとでREADMEに書くときの材料になる。

```bash
pnpm explain labs/week1-explain/06-estimate-gap.sql --save week1-estimate-gap
```

## この週で引っかかりやすいところ

- **Seq Scanは悪ではない**。テーブルの大半を読むならSeq Scanのほうが速い。
  ランダムアクセスを何万回もするより、順に読むほうがディスクにもキャッシュにも優しい。
- **実行計画は毎回同じとは限らない**。統計情報とパラメータの値で変わる。
  「昨日は速かったのに今日は遅い」の正体はだいたいこれ。
- **`EXPLAIN ANALYZE` の時間はオーバーヘッドを含む**。各ノードで時刻を取るため、
  行数の多い計画ほど実際より遅く出る。絶対値ではなく比較に使う。
