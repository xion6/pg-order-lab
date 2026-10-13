-- インデックスが「あるのに使われない」条件を、全部その場で確かめる。
--   ./scripts/psql.sh labs/week2-index/04-not-used.sql
--
-- 前提: indexes-add.sql を流して idx_orders_user_ordered_at がある状態。
-- 各ケースで Index Scan / Bitmap Heap Scan / Seq Scan のどれになるかを見る。
--   Index Scan        索引で場所を引いて、本体から1行ずつ読む
--   Bitmap Heap Scan  索引で場所を集めてから、本体をページ順にまとめて読む（中くらいの件数向き）
--   Seq Scan          索引を使わず、本体を頭から全部読む
-- 「使われない＝バグ」ではない。DBのほうが正しいことも多い。どちらなのかを毎回考える。

\timing on

-- ケース0: 素直に書いた場合（これが基準）
\echo '== ケース0: user_id = 42（基準） =='
explain (analyze, buffers, costs off)
select id from orders where user_id = 42;

-- ケース1: 列を計算に通している。
-- インデックスは user_id の値で並んでいる。user_id + 0 の値では並んでいないし、
-- その統計も無い。だから全件見るしかなくなる
\echo '== ケース1: user_id + 0 = 42 =='
explain (analyze, buffers, costs off)
select id from orders where user_id + 0 = 42;

-- ケース2: 日付を関数に通している。よくある書き方だが、理由はケース1と同じ。
-- ordered_at のインデックスがあっても使えない
\echo '== ケース2: date(ordered_at) で1日分を探す =='
explain (analyze, buffers, costs off)
select id from orders where date(ordered_at) = date '2026-07-01';

-- ケース2の修正版: 列はそのままにして、範囲で書く。
-- 「開始以上、翌日未満」の形にすると、時刻の切り捨てもタイムゾーンの端数も気にしなくてよい
\echo '== ケース2の修正版: ordered_at を範囲で探す =='
explain (analyze, buffers, costs off)
select id from orders
where ordered_at >= date '2026-07-01' and ordered_at < date '2026-07-02';

-- ケース3: 該当する行が多すぎる。status = 'paid' は全体の7割。
-- 7割の行を索引経由で飛び飛びに読むより、本体を頭から順に読むほうが速い。
-- DBはそう判断して、インデックスがあっても使わない。これは正しい判断
\echo '== ケース3: status = paid（全体の7割が該当） =='
explain (analyze, buffers, costs off)
select count(*) from orders where status = 'paid';

-- ケース4: 型の不一致。文字列（text）の列に数値を渡すと、DBが黙って型を変換する。
-- 変換を挟んだ列はケース1と同じ扱いになる。ここでは products.sku (text) を対象にする
\echo '== ケース4: products を sku で探す =='
explain (analyze, buffers, costs off)
select id from products where sku = 'SKU-0000042';

-- ケース5: OR でつないでいる。条件ごとに別のインデックスが必要になる。
-- 両方にあれば BitmapOr（それぞれの索引で場所を集めて合わせる）でまとめられるが、
-- 片方に無ければ全体が全件走査になる
\echo '== ケース5: user_id = 42 or total_cents > 4900000 =='
explain (analyze, buffers, costs off)
select id from orders where user_id = 42 or total_cents > 4900000;

-- ケース5の修正版: union all（2つの結果をつなげる）に分ける。それぞれが自分のインデックスを使える
\echo '== ケース5の修正版: union all に分ける =='
explain (analyze, buffers, costs off)
select id from orders where user_id = 42
union all
select id from orders where total_cents > 4900000 and user_id <> 42;

-- ケース6: 複合インデックスの2列目だけで検索している。
-- (user_id, ordered_at desc, id desc) は user_id の順に並んでいて、その中で ordered_at 順。
-- 先頭の user_id を指定しないと、ordered_at で絞る入口が無い。原則として使えない。
-- ただしテーブル本体よりインデックスのほうが小さければ、インデックスを端から端まで
-- 舐める Index Only Scan を選ぶことがある（それでも本来の使い方ではない）
\echo '== ケース6: 複合インデックスの2列目 ordered_at だけで探す =='
explain (analyze, buffers, costs off)
select id from orders where ordered_at >= now() - interval '1 day';

-- ケース7: NULL。deleted_at is null は行の99%が該当するので、絞れていない（ケース3と同じ）。
-- 「生きている行だけ」を速く引きたいなら、03 の部分インデックスにする
\echo '== ケース7: users を deleted_at is null で数える =='
explain (analyze, buffers, costs off)
select count(*) from users where deleted_at is null;

\echo '== ケース7: users を deleted_at is not null で数える =='
explain (analyze, buffers, costs off)
select count(*) from users where deleted_at is not null;

\timing off
