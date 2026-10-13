# pg-order-lab

PostgreSQLを入口にシステム設計を学ぶための**学習用**リポジトリ。
製品コードではないので、「良くする」判断の基準が普通のプロジェクトと違う。

## 壊してはいけない前提

このリポジトリには、意図的に不完全な部分がある。未完成やバグに見えるが直さないこと。

- **`db/migrations/001_init.sql` に性能用インデックスを足さない**。
  制約のためのインデックス（主キー、一意）だけが入っている状態が正しい。
  遅いクエリを観察する題材であり、インデックスは週2で本人が測りながら足す。
- **`labs/week1-explain` 〜 `labs/week4-design` はSQL・コード・形式が確定している**。
  SQL本体、スクリプトのコード、「予想を書いてから実行する」形式、実測の数字は変えない。
  説明コメントは2026-09-07に初心者向けへ書き直した。用語の補足を足すのはよいが、
  実行した結果がどうなるかは書かない（解答編になる）。
  出力に節の見出しを出す `\echo` は2026-10-13に足した。見出しの文言を直すのもよい
  （書き方は「ラボSQLの約束」）。
  週4の準備 `labs/week4-0-modeling`（正規化。2026-10-13に追加）も同じ扱い。
- **`labs/week5-cache` 〜 `labs/week8-observability` は骨組みのまま置く**。
  READMEに計画とチェックリストだけがある状態が正しい。実装しない。
  実装することが学習の本体なので、代わりに書くと目的が消える。
- **ラボの解答編を作らない**。週1と週2は「予想を書いてから実行する」形式。
  答えが手元にあると形式の意味がなくなる。基準値は `docs/results/` にある。

## ドキュメントの書き方

- **数字は実測値だけ**。推測やベンチマークの相場を書かない。
  数字を書くときは、実際に流して得た値を使う。
- 手順を書いたら、その手順を実行して動くことを確認してから残す。
- コメントは「何をしているか」ではなく「なぜそうしたか」を書く。
  設計判断は `docs/decisions/` にADRとして残す（週5以降は0005から続ける）。
- ADRの見出しは `ADR-0001: タイトル`、文中の参照は
  `[ADR-0001: タイトル](相対パス)` と書く。成果物の配置先を指定するときだけ
  `docs/decisions/0001-example.md` のようにパスで書く。

## ラボSQLの約束

`scripts/psql.sh` は `ON_ERROR_STOP=1` で流す。
意図的に制約違反を起こす例は、そのまま書くとスクリプト全体が止まるので、
DOブロックで受けて `raise notice` にする。

```sql
do $$
begin
  update inventory set quantity = -1 where product_id = 1;
exception when check_violation then
  raise notice '弾かれた: %', sqlerrm;
end $$;
```

`explain analyze` を更新系に使うときは、必ずトランザクションで包んで戻す
（`pnpm explain` 経由なら自動でROLLBACKされる）。

psqlはコメントを表示しないので、SQLファイルの節の見出しは出力に出ない。
どの表がどの節の結果かを読み手が数えずに済むように、psqlで流すラボは
節の頭で見出しを出す。節の中の小分けは `--` で始める。

```sql
\echo '== 2. 大きさを比べる =='
\echo '-- 1-a. total_cents を読む'
```

- 見出しには、SQLのコメントかREADMEにすでにある言葉を使う。結果を書かない
- 単引用符とバッククォートを見出しに入れない（psqlのメタコマンドでは特別な意味になる）
- `pnpm explain` と `pnpm bench` で流すファイルには入れない。ファイル全体を1本のクエリとして読むため

## 環境

```bash
pnpm db:up      # PostgreSQL 17（localhost:55433 / orderlab / orderlab）
pnpm migrate    # スキーマ
pnpm seed       # 注文100万件。約70秒。ORDERS=20000 で小さく試せる
pnpm db:reset   # 全部作り直す
```

Node ネイティブのTypeScript実行を使っている（トランスパイルもビルドも無い）。
パッケージマネージャは pnpm。`pnpm typecheck` で型だけ確認する。

週5以降で使うコンテナは既定では起動しない（compose のプロファイル）。

```bash
docker compose --profile cache up -d redis   # week5
./scripts/replica-up.sh                      # week7
```

## 作業のとき

- 変更したら、該当するラボかスクリプトを実際に流して確認する
- ラボが作る一時オブジェクト（`lab_*`、`orders_part`、`bench_*`、監査トリガ）は
  後片付けまで書く。片付け方は `docs/troubleshooting.md` にまとめてある
- DBを触るスクリプトを足すときは、在庫の整合性
  （`quantity >= 0` かつ `reserved <= quantity`）が保たれることを確認する
