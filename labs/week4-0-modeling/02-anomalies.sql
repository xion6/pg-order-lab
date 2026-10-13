-- 1枚の表で起きる3つの異常（更新異常・挿入異常・削除異常）を、実際に起こす。
--   ./scripts/psql.sh labs/week4-0-modeling/02-anomalies.sql
--
-- 01-flat.sql で作った lab_flat_orders を使い、最後に消す。
--
-- 異常（anomaly）は、追加・更新・削除をしたときに、データが食い違ったり失われたりすること。
-- 原因は2つしかない。同じ事実が何か所にも書かれていること、と、事実を書く場所が無いこと。
-- 正規化は、この3つの異常を起こさないための手順として作られた。
--
-- どの節も begin ... rollback で包む。試しに書き換えた行は節の終わりで元に戻るので、
-- 節同士は影響しない。

-- 01を流していなければ、ここで止める
do $$
begin
  if to_regclass('lab_flat_orders') is null then
    raise exception 'lab_flat_orders が無い。先に 01-flat.sql を流す';
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1. 更新異常：同じ事実を全部書き換えないと、食い違う
-- ---------------------------------------------------------------------------
\echo '== 1. 更新異常：同じ事実を全部書き換えないと、食い違う =='
-- 題材は商品名の変更。product_id = 1 は、シードでいちばん売れるように偏らせた商品
-- （scripts/seed.ts の power(random(), 3)）。
-- 同じ変更を、分けた表（products）と1枚の表の両方にかける。
-- 「UPDATE」の後ろに出る数字が、書き換えた行数
\timing on
begin;
\echo '-- 商品1の名前を変える（分けた表 products）'
update products set name = name || '（改）' where id = 1;
\echo '-- 商品1の名前を変える（1枚の表 lab_flat_orders）'
update lab_flat_orders set product_name = product_name || '（改）' where product_id = 1;
rollback;
\timing off

-- 書き換えの漏れ。アプリのバグや、条件を付け間違えた手作業のSQLで、一部の行だけが
-- 書き換わったとする。ここでは直近90日の注文の行だけを書き換える
\echo '-- 書き換え漏れ: 直近90日の注文の行だけを書き換える'
begin;
update lab_flat_orders set product_name = product_name || '（改）'
where product_id = 1
  and ordered_at >= (select max(ordered_at) - interval '90 days' from lab_flat_orders);

-- 商品1の名前は、いま何種類あるか
select product_id, product_name, count(*) as "行数"
from lab_flat_orders
where product_id = 1
group by product_id, product_name;
rollback;

-- ---------------------------------------------------------------------------
-- 2. 挿入異常：事実を書く場所が無い
-- ---------------------------------------------------------------------------
\echo '== 2. 挿入異常：事実を書く場所が無い =='
-- まだ1回も注文されていない新商品を登録する。
-- 1枚の表に入れるなら、注文番号（order_id）と明細番号（line_no）が空の行になる。
-- 意図的に失敗する可能性があるので、DOブロック（その場で書く小さなプログラム）で受け止める
\echo '-- まだ注文されていない新商品を、1枚の表に登録する'
begin;
do $$
begin
  insert into lab_flat_orders (product_id, sku, product_name, category, unit_price_cents)
  values (999999, 'SKU-NEW', '新商品', 'misc', 1000);
  raise notice '登録できた';
exception when not_null_violation then
  raise notice '弾かれた: %', sqlerrm;
end $$;
rollback;

-- 同じことは、注文していないユーザーにも起きる。
-- users には居るが、1枚の表には書く場所が無い。01で1枚の表を作った時点で、何人がどうなったか
\echo '-- 注文していないユーザー'
select
  (select count(*) from users)                          as "users の人数",
  (select count(distinct user_id) from lab_flat_orders) as "1枚の表に居る人数";

-- ---------------------------------------------------------------------------
-- 3. 削除異常：ある事実を消すと、別の事実まで消える
-- ---------------------------------------------------------------------------
\echo '== 3. 削除異常：ある事実を消すと、別の事実まで消える =='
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

select :target_user as "選んだユーザー", :target_order as "消す注文";

\echo '-- 選んだ注文を消して、このユーザーがどこに残っているかを見る'
begin;
delete from lab_flat_orders where order_id = :target_order;

-- このユーザーは、どこに残っているか
select 'lab_flat_orders' as "表", count(*) as "このユーザーの行数"
from lab_flat_orders where user_id = :target_user
union all
select 'users', count(*)
from users where id = :target_user;
rollback;

-- 後片付け
\echo '== 後片付け =='
drop table lab_flat_orders;
