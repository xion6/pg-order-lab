-- BRIN（Block Range Index）。時系列データに効く、とても小さいインデックス。
--   ./scripts/psql.sh labs/week2-index/08-brin.sql
--
-- B-tree が「この値はこの行」を全行ぶん持つのに対し、BRIN は
-- 「このブロックのまとまりには、この最小値〜最大値が入っている」だけを持つ。
-- ブロックはテーブルを8kBずつに区切った単位。そのため、
--   - サイズが桁違いに小さい（100万行で数十kB）
--   - 更新コストがほぼ無い
--   - ただし「列の値の順序」と「行がディスクに並んでいる順序」が一致していないと
--     役に立たない。一致していれば「この範囲はこのあたりのブロック」と絞れるが、
--     バラバラだとどのブロックにもありうるので、結局全部読むことになる
--
-- この一致度を相関（correlation）と呼び、-1〜1 で表す。
-- このDBの orders.ordered_at は、シードで時系列順に投入しているので相関が高い。
-- pg_stats.correlation が1に近いことを week1 の 07 で確認済み。
-- 逆に user_id は相関が無いので、BRINにしても効かない。試して確かめる。

\timing on

-- 相関を見る
\echo '== 相関を見る =='
select attname, round(correlation::numeric, 3) as correlation
from pg_stats
where tablename = 'orders' and attname in ('ordered_at', 'user_id', 'id');

-- 比較のためB-treeも作る。pages_per_range は「何ブロックを1まとまりにするか」
\echo '== 準備: 比較用のB-treeとBRINを作る =='
create index if not exists idx_orders_ordered_at_btree on orders (ordered_at);
create index if not exists idx_orders_ordered_at_brin  on orders using brin (ordered_at)
  with (pages_per_range = 32);

analyze orders;

-- サイズの差を見る
\echo '== サイズの差を見る =='
select
  indexrelname as index,
  pg_size_pretty(pg_relation_size(indexrelid)) as size
from pg_stat_user_indexes
where relname = 'orders' and indexrelname like '%ordered_at%';

-- 1か月ぶんの集計。どちらが選ばれるか、実行時間はどうか
\echo '== 1か月ぶんの集計（DBに選ばせる） =='
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders
where ordered_at >= date '2026-06-01' and ordered_at < date '2026-07-01';

-- BRINを強制して比べる（B-tree の使い方を一時的に禁止する。実験用の設定）
\echo '== 1か月ぶんの集計（BRINを強制する） =='
set enable_indexscan = off;
set enable_indexonlyscan = off;
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders
where ordered_at >= date '2026-06-01' and ordered_at < date '2026-07-01';
reset enable_indexscan;
reset enable_indexonlyscan;

-- 1件だけ取るクエリではBRINは不利。範囲が広いほどBRINの相対的な強みが出る
\echo '== 最新の1件を取る =='
explain (analyze, buffers, costs off)
select id from orders where ordered_at = (select max(ordered_at) from orders);

\timing off

-- 判断:
--   ログ、イベント、履歴のような「追記中心・時系列で引く・行数が非常に多い」表はBRINが候補。
--   注文テーブルのように1件だけ引く検索も多い表はB-treeを選ぶ。
--   相関が崩れる（過去分をあとから大量に入れる、UPDATEで行が移動する）とBRINは劣化する。
--   その場合は brin_summarize_new_values() や REINDEX で作り直す。
-- 比較用のB-treeは消す。BRINは indexes-drop.sql で消える
\echo '== 後片付け: 比較用のB-treeを消す =='
drop index if exists idx_orders_ordered_at_btree;
