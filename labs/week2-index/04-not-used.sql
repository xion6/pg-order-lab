-- インデックスが「あるのに使われない」条件を、全部その場で確認する。
--   ./scripts/psql.sh labs/week2-index/04-not-used.sql
--
-- 前提: indexes-add.sql を実行して idx_orders_user_ordered_at がある状態。
-- 各ケースで Index Scan / Bitmap Heap Scan / Seq Scan のどれになるかを見る。

\timing on

-- ケース0: 素直に書いた場合（これが基準）
explain (analyze, buffers, costs off)
select id from orders where user_id = 42;

-- ケース1: 列を計算に通している
-- user_id + 0 の統計もインデックスも存在しないので、全件見るしかなくなる
explain (analyze, buffers, costs off)
select id from orders where user_id + 0 = 42;

-- ケース2: 日付を関数に通している。よくある書き方だが、ordered_at のインデックスは使えない
explain (analyze, buffers, costs off)
select id from orders where date(ordered_at) = date '2026-07-01';

-- ケース2の修正版: 範囲で書く。半開区間 [開始, 翌日) にすると、
-- 時刻の切り捨てもタイムゾーンの端数も気にしなくてよい
explain (analyze, buffers, costs off)
select id from orders
where ordered_at >= date '2026-07-01' and ordered_at < date '2026-07-02';

-- ケース3: 選択率が悪い。status = 'paid' は全体の7割。
-- インデックスがあっても、7割の行にランダムアクセスするより全件順に読むほうが速い。
-- 「インデックスが使われない」＝「バグ」ではない。プランナが正しく判断していることも多い
explain (analyze, buffers, costs off)
select count(*) from orders where status = 'paid';

-- ケース4: 型の不一致。text の列に数値を渡すと暗黙変換が入る。
-- ここでは products.sku (text) を対象にする
explain (analyze, buffers, costs off)
select id from products where sku = 'SKU-0000042';

-- ケース5: OR。条件ごとに別のインデックスが必要になる。
-- BitmapOr でまとめられることもあるが、片方にインデックスが無ければ全体が全件走査になる
explain (analyze, buffers, costs off)
select id from orders where user_id = 42 or total_cents > 4900000;

-- ケース5の修正版: union all に分ける。それぞれが自分のインデックスを使える
explain (analyze, buffers, costs off)
select id from orders where user_id = 42
union all
select id from orders where total_cents > 4900000 and user_id <> 42;

-- ケース6: 複合インデックスの2列目だけで検索している。
-- (user_id, ordered_at desc, id desc) の先頭 user_id を指定していないので、
-- 原則としてこのインデックスは使えない。
-- ただしテーブルよりインデックスのほうが小さければ、全体を舐める
-- Index Only Scan を選ぶことがある（それでも本来の使い方ではない）
explain (analyze, buffers, costs off)
select id from orders where ordered_at >= now() - interval '1 day';

-- ケース7: NULL。deleted_at is null は行の99%が該当するので絞れない。
-- 「生きている行だけ」を高速に引きたいなら、部分インデックスにする
explain (analyze, buffers, costs off)
select count(*) from users where deleted_at is null;

explain (analyze, buffers, costs off)
select count(*) from users where deleted_at is not null;

\timing off
