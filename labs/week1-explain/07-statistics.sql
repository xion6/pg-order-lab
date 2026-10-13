-- DBが実行計画を立てるときに見ている統計そのものを見る。
-- これは実行計画ではなくカタログ（DBが自分の中身を管理している表）なので、
-- explain ではなく psql で実行する:
--
--   ./scripts/psql.sh labs/week1-explain/07-statistics.sql
--
-- 実行計画の推定行数は、この統計から計算されている。
-- 「なぜこの推定になったのか」が分からないときは、まずここを見る。
--
-- 列の意味:
--   n_distinct        値の種類数。マイナスの場合は「行数に対する比率」
--                     （-1 なら全行が異なる値＝一意）
--   most_common_vals  よく出る値のトップN（MCV と略す）
--   most_common_freqs その出現比率。ここに載っている値は正確に推定できる
--   histogram_bounds  MCV以外の値の分布。値を小さい順に並べて等分した境界のリストで、
--                     範囲検索の推定に使う
--   correlation       列の値の順序と、行がディスクに並んでいる順序の一致度（-1〜1）。
--                     1に近いほどインデックス経由の範囲検索が安く済む。
--                     このDBでは ordered_at が1に近く、user_id は0に近いはず。
--                     その差がそのままインデックスの効きの差になる（week2）。
\pset format aligned

\echo '== orders の列ごとの統計 =='
select
  attname                            as column,
  n_distinct,
  round(correlation::numeric, 3)     as correlation,
  left(most_common_vals::text, 60)   as most_common_vals,
  left(most_common_freqs::text, 40)  as most_common_freqs
from pg_stats
where schemaname = 'public' and tablename = 'orders'
order by attname;

-- 統計をどれくらい細かく取るかは列ごとに変えられる。
-- 既定は100（MCVとヒストグラムを100個ずつ持つ）。偏りの大きい列は増やすと推定が当たる。
--   alter table orders alter column user_id set statistics 1000;
--   analyze orders;
-- 増やすほどANALYZEは重くなるので、効果を測ってから決める。

-- ヒストグラムの実物。範囲検索の推定は、この境界値の間を等間隔とみなして計算される。
-- histogram_bounds の型は anyarray（どの型の配列でも入る特殊な型）で、text[] へは
-- 直接キャストできない。一度 text にしてから text[] に読み直す。
\echo '== ヒストグラムの境界値の数 =='
select
  tablename,
  attname,
  array_length(histogram_bounds::text::text[], 1) as histogram_buckets
from pg_stats
where schemaname = 'public'
  and tablename in ('orders', 'order_items', 'products')
  and histogram_bounds is not null
order by tablename, attname;

-- 統計がいつ更新されたか。大量投入の直後にANALYZEしていないと、
-- DBは「行が0件のテーブル」を前提に計画を立ててしまう
\echo '== 統計がいつ更新されたか =='
select
  relname as table,
  n_live_tup,
  n_mod_since_analyze as 更新された行数,
  to_char(last_analyze,     'MM-DD HH24:MI') as last_analyze,
  to_char(last_autoanalyze, 'MM-DD HH24:MI') as last_autoanalyze
from pg_stat_user_tables
order by n_live_tup desc;
