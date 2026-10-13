-- 1枚の表で起きる3つの異常（更新異常・挿入異常・削除異常）を、実際に起こす。
--   ./scripts/psql.sh labs/week4-0-modeling/02-anomalies.sql
--
-- 01-flat.sql で作った lab_flat_orders を使い、最後に消す。
--
-- 異常（anomaly）は、追加・更新・削除をしたときに、データが食い違ったり失われたりすること。
-- この表では、同じ商品名が複数の明細に書かれ、商品やユーザーだけを保存する行が無い。
-- そのため、商品名の更新漏れや、注文の追加・削除に巻き込まれる情報が生じる。
--
-- どの節も begin ... rollback で包む。試しに書き換えた行は節の終わりで元に戻るので、
-- 節同士は影響しない。
-- 出力の [2-1-A] などの目印は、READMEの「2. 3つの異常」の説明と対応する。

\echo '== 出力の読み方 =='
\echo 'UPDATE / DELETE の後ろの数字 = 書き換えた / 消した明細などの行数。'
\echo '(N rows) = SELECTで表示した表の行数。UPDATE / DELETE の行数とは別。'
\echo 'BEGIN = 試しの変更を開始、ROLLBACK = 変更を取り消す。結果は取り消す前に表示する。'

-- 01を流していなければ、ここで止める
do $$
begin
  if to_regclass('lab_flat_orders') is null then
    raise exception 'lab_flat_orders が無い。先に 01-flat.sql を流す';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 2-1. 更新異常
-- ---------------------------------------------------------------------------
\echo '== 2-1. 更新異常 =='
-- 題材は商品名の変更。product_id = 1 は、シードで注文によく登場するように偏らせた商品
-- （scripts/seed.ts の power(random(), 3)）。
-- 同じ変更を、分けた表（products）と1枚の表の両方にかける。
-- 2-1-Aは全行を正しく更新する場合の手間。ここではまだ名前は食い違わない。
begin;
\echo '-- [2-1-A] 分けた表 products：商品1の名前を変える'
\timing on
update products set name = name || '（改）' where id = 1;
\timing off
\echo '-- [2-1-A] 1枚の表 lab_flat_orders：商品1が登場する明細を全部変える'
\timing on
update lab_flat_orders set product_name = product_name || '（改）' where product_id = 1;
\timing off
\echo '読み方: 各UPDATEの数字が変更した行数、TimeがそのUPDATEの時間。'
\echo 'productsは1行。1枚の表では商品1を含む明細の数だけ変更が必要。'
rollback;

-- 書き換えの漏れ。アプリのバグや、条件を付け間違えた手作業のSQLで、一部の行だけが
-- 書き換わったとする。ここでは直近90日の注文の行だけを書き換える
begin;
\echo '-- [2-1-B 変更前] 商品1の名前ごとに、明細が何行あるか'
select product_id, product_name, count(*) as "行数"
from lab_flat_orders
where product_id = 1
group by product_id, product_name
order by product_name;

\echo '-- [2-1-B 操作] 最新の注文日時から90日以内の明細だけ名前を変える（更新漏れ）'
update lab_flat_orders set product_name = product_name || '（改）'
where product_id = 1
  and ordered_at >= (select max(ordered_at) - interval '90 days' from lab_flat_orders);

-- 商品1の名前は、いま何種類あるか
\echo '-- [2-1-B 変更後] 同じ商品IDに、違う名前が残っていないか'
select product_id, product_name, count(*) as "行数"
from lab_flat_orders
where product_id = 1
group by product_id, product_name
order by product_name;
\echo '読み方: 商品IDは同じなのに名前が2種類あれば、更新異常が起きた。'
\echo '行数は各名前を持つ明細の数。商品が2個に増えた、という意味ではない。'
rollback;

-- ---------------------------------------------------------------------------
-- 2-2. 挿入異常
-- ---------------------------------------------------------------------------
\echo '== 2-2. 挿入異常 =='
-- まだ1回も注文されていない新商品を登録する。
-- 1枚の表に入れるなら、注文番号（order_id）と明細番号（line_no）が空の行になる。
-- 意図的に失敗する可能性があるので、DOブロック（その場で書く小さなプログラム）で受け止める
\echo '-- [2-2-A] 注文番号・明細番号を指定せず、新商品の情報だけを登録する'
begin;
do $$
begin
  insert into lab_flat_orders (product_id, sku, product_name, category, unit_price_cents)
  values (999999, 'SKU-NEW', '新商品', 'misc', 1000);
  raise notice '登録できた（01で作った表の主キーがあれば、ここには到達しない）';
exception when not_null_violation then
  raise notice '登録できない: 注文番号・明細番号を空にできないため。';
  raise notice 'DBの理由: %', sqlerrm;
end $$;
\echo '読み方: このNOTICEは意図した登録失敗。実験はこのまま続く。'
\echo '商品の登録なのに注文の情報まで必要になる。productsなら商品だけで1行を作れる。'
rollback;

-- 同じことは、注文していないユーザーにも起きる。
-- users には居るが、1枚の表には書く場所が無い。01で1枚の表を作った時点で、何人がどうなったか
\echo '-- [2-2-B] 元のusersにいる人数と、注文明細に登場する人数を比べる'
with counts as (
  select
    (select count(*) from users)                          as all_users,
    (select count(distinct user_id) from lab_flat_orders) as flat_users
)
select all_users as "users の人数",
       flat_users as "1枚の表に居る人数",
       all_users - flat_users as "1枚の表に居ない人数"
from counts;
\echo '読み方: 最後の列は、元のusersにはいるが1枚の表には載っていない人数。'
\echo 'usersから消えたのではない。注文明細がないと、1枚の表に情報を載せられない。'

-- ---------------------------------------------------------------------------
-- 2-3. 削除異常
-- ---------------------------------------------------------------------------
\echo '== 2-3. 削除異常 =='
-- 注文が1件しかないユーザーを1人選び、その注文を消す（取り消された注文の掃除、など）。
-- 消したいのは注文だけで、ユーザーを退会させたいわけではない。
-- \gset は、結果の列を psql の変数（:target_user など）に入れる命令
select user_id as target_user, min(order_id) as target_order
from lab_flat_orders
group by user_id
having count(distinct order_id) = 1
order by user_id
limit 1
\gset

\echo '-- [2-3 対象] 注文が1件だけのユーザーと、その注文'
select :target_user as "選んだユーザー", :target_order as "消す注文";

begin;
\echo '-- [2-3 変更前] このユーザーの情報は、それぞれの表に何行あるか'
select 'lab_flat_orders' as "表", count(*) as "このユーザーの行数"
from lab_flat_orders where user_id = :target_user
union all
select 'users', count(*)
from users where id = :target_user;

\echo '-- [2-3 操作] 1枚の表から注文の明細を全部消す。元のordersとusersは削除しない'
delete from lab_flat_orders where order_id = :target_order;
\echo '読み方: DELETEの数字は消した明細の行数。注文1件でも明細が複数あれば複数行。'

-- このユーザーは、どこに残っているか
\echo '-- [2-3 変更後] 注文を消した後、ユーザー情報が残っているか'
select 'lab_flat_orders' as "表", count(*) as "このユーザーの行数"
from lab_flat_orders where user_id = :target_user
union all
select 'users', count(*)
from users where id = :target_user;
\echo '読み方: 1枚の表が0行になると、ここからはメールアドレスも名前も取得できない。'
\echo '分けたusersには1行残る。ユーザー情報を注文と別に保存しているため。'
rollback;

-- 後片付け
\echo '== 後片付け =='
drop table lab_flat_orders;
