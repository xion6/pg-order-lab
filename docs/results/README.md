# 計測結果の置き場

改善を報告できる形で残すための場所。ここに数字が無い改善は、
「速くなった気がする」で終わってしまう。

## 何が溜まるか

| ファイル | 中身 | 作られ方 |
| --- | --- | --- |
| `bench.csv` | 実行時間（cold / min / p50 / p95 / max） | `pnpm bench <file> --label <name>` |
| `<name>.md` | 実行計画のスナップショット | `pnpm explain <file> --save <name>` |
| `recovery.csv` | バックアップと復元の所要時間 | `scripts/backup.sh` / `scripts/restore.sh` |

結果をテーマ別に読める形へまとめたもの。

- [クエリとインデックスの実測](performance.md)
- [長時間トランザクションの実測](long-transaction.md)
- [正規化と非正規化の実測](week4-0-modeling.md)（週4の準備を流し終えてから読む）
- [ADR-0003: 在庫は悲観ロック、注文の取消は楽観ロック](../decisions/0003-locking.md)
- [ADR-0004: バックアップは論理バックアップから始める](../decisions/0004-backup.md)

## 測るときの決まり

1. **改善前を必ず先に測る**。あとから測り直せないことが多い
2. **1回で判断しない**。1回目はディスクから読むので遅い。
   `pnpm bench` は warmup を分けて、cold と p50 の両方を出す
3. **ラベルを付ける**。`before:01-user-orders` のように、何と何を比べたのかが
   あとから分かる名前にする
4. **同じ条件で測る**。他のスクリプトを動かしながら測らない

## 初期状態の実測（注文100万件）

このリポジトリを作った時点での基準値。自分の環境で `pnpm seed` したあと、
同じ数字が出るとは限らない（マシンとキャッシュ状態で変わる）。

| 項目 | 値 |
| --- | --- |
| シード所要 | 69.5秒 |
| orders | 100万行 / 103MB |
| order_items | 199万行 / 235MB |
| payments | 86万行 / 158MB |
| order_status_history | 90万行 / 85MB |
| バックアップ（`pg_dump -Fc`） | 10秒 / 80MB |
| 復元（`pg_restore -j 4`） | 6秒 |

インデックス追加による改善（p50）。

| クエリ | 前 | 後 |
| --- | --- | --- |
| ユーザーの注文履歴20件 | 15.8ms | 0.6ms |
| 期間指定の注文一覧 | 16.7ms | 0.8ms |
| 未処理注文の督促 | 27.4ms | 0.8ms |

インデックスのサイズ比較。

| インデックス | サイズ |
| --- | --- |
| `orders (user_id, ordered_at desc, id desc)` | 39MB |
| `orders (ordered_at)` B-tree | 21MB |
| `orders (ordered_at)` BRIN | 32kB |
| `orders (ordered_at) where status='pending'` 部分 | 2.2MB |
