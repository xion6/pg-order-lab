-- 正規化する前の形に戻す。注文・明細・商品・ユーザーを、1枚の表にまとめる。
--   ./scripts/psql.sh labs/week4-0-modeling/01-flat.sql
--
-- 正規化は、同じ商品名やユーザー情報を何度も保存しなくて済むように表を分けること。
-- このリポジトリのスキーマ（db/migrations/001_init.sql）は、最初から分けた状態で始まる。
-- 分けた後の形しか見ていないと、なぜ分けたのかが見えない。そこで一度、
-- 表計算ソフトで注文を管理するときのような「明細1行に全部書く」形に戻してみる。
--
-- 作る表は lab_flat_orders。02-anomalies.sql でも使うので、ここでは消さない。02の最後で消す。
--
-- payments と order_status_history は入れない。どちらも注文1件に対して複数行あるので、
-- 明細と同じ表に入れると「明細の数 × 支払いの数」のように行が掛け算で増え、別の話になる。

\echo '== 準備: 4表を結合して lab_flat_orders を作る =='
\timing on
-- 200万行をまとめて作るので、1文で数秒かかる
set statement_timeout = 0;

drop table if exists lab_flat_orders;

-- 明細1行につき1行。注文・ユーザー・商品の列は、明細の行ごとに書き写される
create table lab_flat_orders as
select
  o.id           as order_id,
  o.ordered_at,
  o.status       as order_status,
  u.id           as user_id,
  u.email        as user_email,
  u.display_name as user_name,
  i.line_no,
  p.id           as product_id,
  p.sku,
  p.name         as product_name,
  p.category,
  i.unit_price_cents,
  i.quantity
from order_items i
join orders   o on o.id = i.order_id
join users    u on u.id = o.user_id
join products p on p.id = i.product_id;

-- 1枚の表でも、行を1つに決めるキーは要る。明細と同じ (order_id, line_no) にする。
-- 主キーにすると、この2列には NOT NULL（空を許さない）も付く
alter table lab_flat_orders add primary key (order_id, line_no);

-- 作った直後は統計情報が無い。この後の集計の計画を外さないために集める
analyze lab_flat_orders;

\timing off
\echo '準備のSELECTの数字は、コピーした明細の行数。ここから下で、表の中身を読む。'

-- ---------------------------------------------------------------------------
-- 1-1. 注文1件の3行を読む
-- ---------------------------------------------------------------------------
\echo '== 1-1. 注文1件の3行を読む =='
-- 明細が3行ある注文を1つ選んで並べる
select order_id, line_no, user_email, product_name, unit_price_cents, quantity
from lab_flat_orders
where order_id = (
  select order_id from lab_flat_orders
  group by order_id having count(*) = 3
  order by order_id limit 1
)
order by line_no;
\echo '読み方: order_idが同じ3行は、注文1件の3明細。line_noが明細を区別する。'
\echo 'user_emailは購入者の情報なので3行とも同じ。quantityは、その明細で買った商品の個数。'

-- ---------------------------------------------------------------------------
-- 1-2. 表の大きさを比べる
-- ---------------------------------------------------------------------------
\echo '== 1-2. 表の大きさを比べる =='
-- pg_table_size はテーブル本体の大きさで、インデックスを含めない。
-- week2で足したインデックスの有無で比較が変わらないように、本体だけで比べる
with t(name) as (values ('users'), ('products'), ('orders'), ('order_items'))
select name as "表", pg_size_pretty(pg_table_size(name::regclass)) as "大きさ"
from t
union all
select '上の4表の合計', pg_size_pretty(sum(pg_table_size(name::regclass))) from t
union all
select 'lab_flat_orders', pg_size_pretty(pg_table_size('lab_flat_orders'));
\echo '読み方: 最後の2行で、元の4表の合計と1枚の表の容量を比べる。インデックスは含めない。'
\echo '商品名やメールを明細ごとに繰り返して保存するため、表を1つにしても容量が小さくなるとは限らない。'

-- ---------------------------------------------------------------------------
-- 1-3. 同じ情報の保存回数を数える
-- ---------------------------------------------------------------------------
\echo '== 1-3. 同じ情報の保存回数を数える =='
-- 分けた表では、商品名は products に、メールアドレスは users に1回ずつ書かれている
\echo '-- [1-3-A] 商品名：書き写された回数が多い上位3件'
select product_id, product_name, count(*) as "書かれている回数"
from lab_flat_orders
group by product_id, product_name
order by count(*) desc
limit 3;
\echo '読み方: 書かれている回数は、この商品を含む明細の行数。商品の個数の合計ではない。'
\echo '例えば1明細で2個買っても、商品名を書いた回数は1回。productsなら同じ商品IDの名前は1行に保存できる。'

\echo '-- [1-3-B] メールアドレス：書き写された回数が多い上位3件'
select user_id, user_email, count(*) as "書かれている回数"
from lab_flat_orders
group by user_id, user_email
order by count(*) desc
limit 3;
\echo '読み方: このユーザーが登場する明細の行数だけ、メールも書き写されている。usersなら1行で済む。'
\echo 'lab_flat_ordersは残してある。続けて02-anomalies.sqlを流し、重複した情報の更新を試す。'

-- lab_flat_orders は残してある。続けて 02-anomalies.sql を流す。
-- 02を流さずにやめるときは、次で消す。
--   ./scripts/psql.sh -c "drop table if exists lab_flat_orders"
