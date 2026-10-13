# pg-order-lab

PostgreSQLを入口に、データを中心としたシステム設計を身につけるための学習用リポジトリ。
注文管理APIを1つ作り、注文100万件のデータを入れて、遅くする・速くする・壊す・直すを実際にやる。

目標は「SQLに詳しくなる」ことではなく、**データを中心にシステム全体を設計・改善できるようになる**こと。
そのため、教材を読むのではなく、毎回測って記録する形にしている。

目的・全体像・各週で身につくこと（と身につかないこと）は
[docs/curriculum.md](docs/curriculum.md) にまとめてある。

| 困ったとき | 場所 |
| --- | --- |
| 用語が分からない | [docs/glossary.md](docs/glossary.md) |
| 環境が動かない、ラボを片付けたい | [docs/troubleshooting.md](docs/troubleshooting.md) |
| 週の記録を残す | [docs/journal.md](docs/journal.md) |

## 準備

必要なのは Docker と Node（23.6以降）と pnpm。

```bash
pnpm install
pnpm db:up        # PostgreSQL 17 を起動（ポート55433）
pnpm migrate      # スキーマを作る
pnpm seed         # 注文100万件を投入（約70秒）
```

小さく試すなら `ORDERS=20000 pnpm seed`。全部やり直すなら `pnpm db:reset`。

```bash
pnpm dev          # 注文APIを起動（http://localhost:3000）
pnpm sql          # psqlに入る
pnpm peek         # データをざっと目で見る（pnpm peek order 483920 で注文1件を丸ごと）
pnpm stats        # いまDBで何が起きているかを見る
```

### スキーママイグレーション

スキーマはdbmateと手書きSQLで管理する。ORMは使わない。

```bash
pnpm migrate                         # 未適用のマイグレーションを適用
pnpm migrate:status                  # 適用状況を確認
pnpm migrate:new add_shipping_method # タイムスタンプ付きSQLを作成
pnpm migrate:rollback                # 直前の1件を戻す（開発用DBのみ）
```

一度共有DBへ適用したマイグレーションファイルは変更しない。修正が必要なら新しい
マイグレーションを追加する。`migrate:rollback` はSQLに書かれた `migrate:down` を実行する
だけなので、削除済みデータまでは復元できない。本番相当のDBでは前進マイグレーションと
バックアップからの復旧を使う。

各マイグレーションはdbmateによって既定でトランザクションに包まれる。
PostgreSQLのクライアントツールはDocker内に置いているため、dbmateの自動 `schema.sql`
出力は無効にし、`db/migrations/` をスキーマ履歴の正本にする。

## データを目で見る

### `pnpm peek`

SQLを書くほどでもない「とりあえず中身を見たい」とき。

```bash
pnpm peek                                    # 全テーブルの件数・サイズと先頭3行ずつ
pnpm peek orders 5                           # orders を5行
pnpm peek orders 3 --where "status = 'cancelled'"
pnpm peek order 483920                       # 注文1件を、明細・支払い・履歴までまとめて
pnpm peek user 42                            # ユーザー1人と、その注文＋ステータス別集計
```

### psql（`pnpm sql`）

本格的に見るならこちら。ページャを設定してあるので、横に長い結果も矢印キーで動かせる。

```sql
\dt                  -- テーブル一覧
\d+ orders           -- 列・制約・インデックスをまとめて見る
\di+                 -- インデックス一覧とサイズ
\x                   -- 縦表示に切り替え。列が多いテーブルはこれにしないと読めない
\timing on           -- 実行時間を毎回表示する
\e                   -- エディタを開いて長いSQLを書く
\q                   -- 抜ける
```

ファイルを流すこともできる。

```bash
./scripts/psql.sh labs/week1-explain/07-statistics.sql
./scripts/psql.sh -c "select count(*) from orders"
```

### GUIツール

インストールされていれば、次の接続先で見られる。

| 項目 | 値 |
| --- | --- |
| Host / Port | localhost / 55433 |
| User / Password | orderlab / orderlab |
| Database | orderlab |

ポートが5432ではないのは、他のローカルPostgreSQLと衝突させないため
（`docker-compose.yml` で変更している）。
macOSなら `brew install --cask tableplus` あたりが軽い。

## 何が入っているか

```
db/migrations/     dbmate用SQL（性能用インデックスはweek2で自分で足す）
server/            注文管理API（Hono + pg）
scripts/           計測とデータ投入のツール
labs/week1-explain      実行計画
labs/week2-index        インデックス
labs/week3-transaction  トランザクションとロック（同時実行を実際に起こす）
labs/week4-0-modeling   正規化（週4の準備）
labs/week4-design       テーブル設計
labs/week5-cache        キャッシュ            ← 骨組みのみ。中身は自分で作る
labs/week6-async        非同期処理            ← 同上
labs/week7-availability 可用性・レプリカ      ← 同上（インフラは動作確認済み）
labs/week8-observability 監視・障害対応       ← 同上
labs/week9-vector       ベクトル検索（任意）  ← 同上。AI応用への入口
docs/decisions/    設計判断の記録（ADR）
docs/results/      計測結果の置き場
```

週1〜4（週4の準備を含む）は完成品で、そのまま流せる。週5〜8は計画とチェックリストだけを置いてあり、
実装が学習の本体になる。詳細は [docs/curriculum.md](docs/curriculum.md)。

週5以降で使う追加コンテナは、既定では起動しない。

```bash
docker compose --profile cache up -d redis   # week5用のRedis（localhost:56380）
./scripts/replica-up.sh                      # week7用の読み取りレプリカ（localhost:55434）
./scripts/replica-down.sh                    # 消す
```

### 計測ツール

```bash
pnpm explain <file.sql>              # 実行計画。推定と実測が10倍以上ずれた行に印が付く
pnpm explain <file.sql> --save name  # docs/results/ に保存
pnpm bench <file.sql> --label before # 実行時間の分布。docs/results/bench.csv に追記
pnpm stats queries|indexes|tables|locks
pnpm load                            # APIに同時注文を投げる
```

`pnpm explain` は更新系SQLを検出したら自動でトランザクションに包んでROLLBACKする。
`EXPLAIN ANALYZE` は実際にクエリを実行するため、そのまま流すとデータが変わってしまうため。

## なぜこのテーブル構造にしたか

まず、テーブル同士のつながりだけを見る。矢印は親から子を指し、ラベルは
「親1件に対して子が何件あるか」を表す。削除時の動作は図に混ぜず、直下の表で確認する。

```mermaid
flowchart LR
    users -->|1 : N| orders
    products -->|1 : 1| inventory
    products -->|1 : N| order_items
    orders -->|1 : N| order_items
    orders -->|1 : N| payments
    orders -->|1 : N| order_status_history
```

キーの詳細は次のとおり。

| テーブル | 主キー | 外部キー |
| --- | --- | --- |
| users | `id` | — |
| products | `id` | — |
| inventory | `product_id` | `product_id` → `products.id` |
| orders | `id` | `user_id` → `users.id` |
| order_items | (`order_id`, `line_no`) | `order_id` → `orders.id`、`product_id` → `products.id` |
| payments | `id` | `order_id` → `orders.id` |
| order_status_history | `id` | `order_id` → `orders.id` |

外部キーの削除時の挙動は、テーブルの性質で変えている。

| 参照 | on delete | 理由 |
| --- | --- | --- |
| order_items → orders | cascade | 明細は注文に存在従属する。単体で意味を持たない |
| order_status_history → orders | cascade | 同上 |
| payments → orders | no action | 支払いは会計上の記録。注文を消しても残す必要がある |
| orders → users | no action | 退会しても注文履歴は残す（だから users は論理削除） |
| order_items → products | no action | 商品を消しても過去の明細は残す（だから products は論理削除） |

この違いは週4で効いてくる。「1日ぶんの注文を消す」だけで、
cascadeの2テーブルは自動で消えるが、payments は先に自分で消さないと親を消せない。

判断の理由は
[ADR-0001: テーブル構造をこうした理由](docs/decisions/0001-schema.md) に書いた。要点だけ。

| 判断 | 選んだもの | 理由 |
| --- | --- | --- |
| 主キー | `bigint identity` | UUIDより小さく、挿入がB-treeの末尾に集まる |
| 金額 | 最小単位の整数 | floatは誤差が出る。numericより速い（[ADR-0002: 金額を整数で持つ](docs/decisions/0002-money.md)） |
| 明細のキー | `(order_id, line_no)` | 所有関係がキーに出る。注文単位の取得がそのまま効く |
| 商品価格 | 注文時にコピー | 値上げしても過去の注文金額が変わらない |
| 在庫 | 商品と別テーブル | 更新頻度が違う。ロック範囲を在庫に閉じ込められる |
| 注文合計 | `orders.total_cents` に非正規化 | 一覧で毎回集計すると数百万行を触ることになる |
| 削除 | 論理削除（users / products のみ） | 注文から参照され続けるので物理削除できない |

一意制約は部分インデックスにしている。
`users_email_active_key` は `where deleted_at is null` 付きなので、
退会したユーザーと同じメールアドレスで再登録できる。

## 実測した成果

主要な結果だけを抜き出す。測定条件や設計判断を含む詳細は、表のリンク先にある。

| テーマ | 結果 | 詳細 |
| --- | --- | --- |
| 注文履歴 | 複合インデックスで15.8ms → 0.6ms | [クエリとインデックスの実測](docs/results/performance.md) |
| 未処理注文 | 部分インデックスで27.4ms → 0.8ms | [クエリとインデックスの実測](docs/results/performance.md) |
| 在庫競合 | ロックなしの43件の売り越しを、行ロックで0件にした | [ADR-0003: 在庫は悲観ロック、注文の取消は楽観ロック](docs/decisions/0003-locking.md) |
| デッドロック | ロック順の統一で87件 → 0件 | [ADR-0003: 在庫は悲観ロック、注文の取消は楽観ロック](docs/decisions/0003-locking.md) |
| 復元 | 約600MBを並列度1の11秒から並列度4の6秒へ短縮 | [ADR-0004: バックアップは論理バックアップから始める](docs/decisions/0004-backup.md) |

整合性はアプリだけに任せず、在庫のcheck制約、支払いの部分一意インデックス、
冪等キーの一意制約でも守っている。分離レベルは Read Committed のまま、必要な箇所だけ
行ロック・楽観ロック・再試行を使う。長時間トランザクションがVACUUMを妨げる様子も
[実測した](docs/results/long-transaction.md)。

計測ファイルの読み方と初期状態の基準値は
[計測結果の置き場](docs/results/README.md) にまとめてある。

## この先

5週目以降（キャッシュ、非同期処理、可用性、監視）の進め方は
[docs/curriculum.md](docs/curriculum.md) の後半にある。
