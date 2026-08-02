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
db/migrations/     スキーマ（性能用インデックスは意図的に入れていない。week2で自分で足す）
server/            注文管理API（Hono + pg）
scripts/           計測とデータ投入のツール
labs/week1-explain      実行計画
labs/week2-index        インデックス
labs/week3-transaction  トランザクションとロック（同時実行を実際に起こす）
labs/week4-design       テーブル設計
labs/week5-cache        キャッシュ            ← 骨組みのみ。中身は自分で作る
labs/week6-async        非同期処理            ← 同上
labs/week7-availability 可用性・レプリカ      ← 同上（インフラは動作確認済み）
labs/week8-observability 監視・障害対応       ← 同上
labs/week9-vector       ベクトル検索（任意）  ← 同上。AI応用への入口
docs/decisions/    設計判断の記録（ADR）
docs/results/      計測結果の置き場
```

週1〜4は完成品で、そのまま流せる。週5〜8は計画とチェックリストだけを置いてあり、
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

```mermaid
erDiagram
    users ||--o{ orders : ""
    orders ||--o{ order_items : ""
    orders ||--o{ payments : ""
    orders ||--o{ order_status_history : ""
    products ||--o{ order_items : ""
    products ||--|| inventory : ""

    users {
        bigint id PK
        text email "生存行だけの部分一意"
        timestamptz deleted_at "論理削除"
    }
    products {
        bigint id PK
        text sku "生存行だけの部分一意"
        integer price_cents "現在の価格。単位は円"
        timestamptz deleted_at "論理削除"
    }
    inventory {
        bigint product_id PK "products と1対1"
        integer quantity "0以上をcheckで保証"
        integer reserved "quantity以下"
    }
    orders {
        bigint id PK
        bigint user_id FK
        text status "pending/paid/shipped/cancelled"
        bigint total_cents "明細から非正規化。単位は円"
        integer version "楽観ロック"
    }
    order_items {
        bigint order_id PK "orders への外部キーでもある"
        integer line_no PK "注文内の明細番号"
        bigint product_id FK
        integer unit_price_cents "注文時の価格をコピー。単位は円"
    }
    payments {
        bigint id PK
        bigint order_id FK
        text idempotency_key "一意"
        text status "有効な支払いは1注文1件"
    }
    order_status_history {
        bigint id PK
        bigint order_id FK
        text from_status
        text to_status
    }
```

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

## なぜこのインデックスを付けたか

最初のスキーマには、制約のためのインデックスしか入れていない。
遅いクエリを観察する題材を残すためで、性能用のインデックスは測ってから足す。

| インデックス | 対象クエリ | サイズ |
| --- | --- | --- |
| `orders (user_id, ordered_at desc, id desc)` | ユーザーの注文履歴（APIで最も多い） | 39MB |
| `orders (ordered_at) where status = 'pending'` | 未処理注文の督促バッチ | 2.2MB |
| `order_items (product_id)` | 外部キーの参照元。商品削除時の全件走査を防ぐ | 13MB |
| `payments (order_id)` | 注文から支払いを引く | 19MB |

列順は「等値で絞る列を左、範囲と並び替えに使う列を右」。
`(user_id, ordered_at)` は `where user_id = ? order by ordered_at desc` に効くが、
逆順の `(ordered_at, user_id)` は同じクエリに効かない。

部分インデックスにした `idx_orders_pending_old` は、
同じ列の全体インデックス（21MB）に対して2.2MBで済んでいる。
対象がpendingの5%だけなので、書き込み時の更新コストも同じ比率で小さい。

## どのクエリが遅かったか、どの程度改善したか

注文100万件・明細199万件での実測（p50、10回実行）。

| クエリ | 改善前 | 改善後 | 倍率 | 何をしたか |
| --- | --- | --- | --- | --- |
| ユーザーの注文履歴20件 | 15.8ms | 0.6ms | 26倍 | 複合インデックス |
| 期間指定の注文一覧 | 16.7ms | 0.8ms | 21倍 | 同上 |
| 未処理注文の督促 | 27.4ms | 0.8ms | 34倍 | 部分インデックス |
| 商品名の中間一致（30万行） | 31.2ms | 9.2ms | 3.4倍 | pg_trgm + GIN |

改善前はいずれも Seq Scan で、100万行を読んでから条件で捨てていた
（`Rows Removed by Filter: 950k` のような形で実行計画に出る）。

### 推定が外れると何が起きるか

```
where extract(year from ordered_at) = 2026     推定 6.2k 行 → 実際 540.4k 行（86倍のズレ）
where ordered_at >= '2026-01-01'
  and ordered_at <  '2027-01-01'               推定 676.4k 行 → 実際 540.4k 行（1.3倍）
```

列を関数に通すと、プランナはその列の統計を使えなくなり、既定値（0.5%）で見積もる。
この見積もりを前提に上位のノードが結合方法を決めるので、
「5000行のつもりでNested Loopを選んだら実際は50万行だった」という壊れ方をする。

### インデックスを足した代償

20万行の投入と更新で測った（`labs/week2-index/06-write-cost.sql`）。

| 操作 | インデックス0本 | インデックス5本 | 倍率 |
| --- | --- | --- | --- |
| INSERT 20万行 | 120ms | 1211ms | 10倍 |
| UPDATE（インデックス列以外） | 28ms | 197ms | 7倍 |
| UPDATE（インデックス列） | 23ms | 161ms | 7倍 |

読み取りが26倍速くなる代わりに、書き込みが10倍遅くなる。
どちらを取るかは、そのテーブルが読み中心か書き中心かで決まる。
「とりあえず付けておく」が成立しないのはこのため。

## 整合性と性能のどちらを優先したか

**整合性を優先した**。性能はインデックスとクエリの書き方で取り返せるが、
壊れたデータは取り返せないため。判断の詳細は
[ADR-0003: 在庫は悲観ロック、注文の取消は楽観ロック](docs/decisions/0003-locking.md)。

在庫10個の商品に50件の注文を同時に投げた実測
（`labs/week3-transaction/02-contention.ts`）。

| 実装 | 成功 | 実際に減った在庫 | 所要 |
| --- | --- | --- | --- |
| ロックなし（読んで書く） | 50 | 7 | 57ms |
| `select ... for update` | 10 | 10 | 24ms |
| 条件付きUPDATE1文 | 10 | 10 | 6ms |
| Serializable + 再試行 | 10 | 10 | 77ms |

ロックなしの実装は、最も速いが43件を売り越した。
APIでは `select ... for update` を使い、`product_id` の昇順でロックを取っている。

ロック順序を揃えるかどうかで、デッドロックの発生はこれだけ変わる
（`labs/week3-transaction/03-deadlock.ts`、3商品を同時に扱う注文を30本）。

| ロックの取り方 | 成功 | デッドロック | 所要 |
| --- | --- | --- | --- |
| バラバラ | 17/30 | 87件 | 32.6秒 |
| product_id 昇順 | 30/30 | 0件 | 0.6秒 |

そのうえで、アプリのロジックが漏れても壊れないように、DB側に最後の砦を置いている。

- `inventory.quantity >= 0` の check制約
- `payments_order_active_key`（1注文に有効な支払いは1件だけ）
- `payments_idempotency_key`（同じリクエストの再送を1回として扱う）

「SELECTして無ければINSERT」がアプリのコードだけでは守れないことは、
書き込みスキューの実験（`01-isolation.ts`）で確認した。
Repeatable Readでは二重決済が成立し、Serializableは検出するが再試行が要る。
一意制約なら、どの分離レベルでも、どの経路から来ても効く。

分離レベルは既定の Read Committed のまま。上げると全経路に再試行が必要になり、
得られる保証はいまの制約設計で足りているため。

## 障害時にどう復旧するか

手順と実測は
[ADR-0004: バックアップは論理バックアップから始める](docs/decisions/0004-backup.md)。

```bash
./scripts/backup.sh nightly              # pg_dump -Fc
FORCE=1 JOBS=4 ./scripts/restore.sh orderlab-nightly.dump
```

注文100万件・約600MBのDBでの実測。

| 操作 | 所要 | 備考 |
| --- | --- | --- |
| バックアップ | 10秒 | 出力80MB |
| 復元（並列度1） | 11秒 | |
| 復元（並列度4） | 6秒 | インデックス再作成が並列化される |

復元後は必ず件数を確認する。バックアップ後に入れた行が失われていることも確認済みで、
**これがこの方式のRPOの実体**（前回のダンプ以降のデータは戻らない）。
任意の時点に戻したいならPITR（物理バックアップ + WALアーカイブ）が要る。

長時間トランザクションを放置したときの影響も測ってある
（`labs/week3-transaction/04-long-transaction.ts`）。
20万行のテーブルを3回更新する間、トランザクションを1つ開けたままにすると、
VACUUMが1行も回収できず、テーブルは17MBから65MBに膨らんだ。
そのトランザクションをコミットした瞬間に回収できるようになる。
`idle_in_transaction_session_timeout` を設定する理由がこれ。

## この先

5週目以降（キャッシュ、非同期処理、可用性、監視）の進め方は
[docs/curriculum.md](docs/curriculum.md) の後半にある。
