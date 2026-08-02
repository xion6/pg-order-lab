-- BRIN（Block Range Index）。時系列データに効く軽量インデックス。
--   ./scripts/psql.sh labs/week2-index/08-brin.sql
--
-- B-treeが「値→行の位置」を全行ぶん持つのに対し、BRINは
-- 「このブロック範囲には、この最小値〜最大値が入っている」だけを持つ。
-- そのため、
--   - サイズが桁違いに小さい（100万行で数十kB）
--   - 更新コストがほぼ無い
--   - ただし「列の値の順序と、行の物理的な並び順」が一致していないと役に立たない
--
-- このDBの orders.ordered_at は、シードで時系列順に投入しているので相関が高い。
-- pg_stats.correlation が1に近いことを week1 の 07 で確認済み。
-- 逆に user_id は相関が無いので、BRINにしても効かない。試して確かめる。

\timing on

select attname, round(correlation::numeric, 3) as correlation
from pg_stats
where tablename = 'orders' and attname in ('ordered_at', 'user_id', 'id');

-- 比較のためB-treeも作る
create index if not exists idx_orders_ordered_at_btree on orders (ordered_at);
create index if not exists idx_orders_ordered_at_brin  on orders using brin (ordered_at)
  with (pages_per_range = 32);

analyze orders;

-- サイズの差を見る
select
  indexrelname as index,
  pg_size_pretty(pg_relation_size(indexrelid)) as size
from pg_stat_user_indexes
where relname = 'orders' and indexrelname like '%ordered_at%';

-- 1か月ぶんの集計。どちらが選ばれるか、実行時間はどうか
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders
where ordered_at >= date '2026-06-01' and ordered_at < date '2026-07-01';

-- BRINを強制して比べる
set enable_indexscan = off;
set enable_indexonlyscan = off;
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders
where ordered_at >= date '2026-06-01' and ordered_at < date '2026-07-01';
reset enable_indexscan;
reset enable_indexonlyscan;

-- 1件だけ取るクエリではBRINは不利。範囲が広いほどBRINの相対的な強みが出る
explain (analyze, buffers, costs off)
select id from orders where ordered_at = (select max(ordered_at) from orders);

\timing off

-- 判断:
--   ログ、イベント、履歴のような「追記中心・時系列で引く・行数が非常に多い」表はBRINが候補。
--   注文テーブルのように単一行検索も多い表はB-treeを選ぶ。
--   相関が崩れる（過去分をあとから大量に入れる、UPDATEで行が移動する）とBRINは劣化する。
--   その場合は brin_summarize_new_values() や REINDEX で作り直す。
drop index if exists idx_orders_ordered_at_btree;
