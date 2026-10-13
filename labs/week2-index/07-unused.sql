-- 使われていないインデックスを見つける。
--   ./scripts/psql.sh labs/week2-index/07-unused.sql
--
-- 増やす判断より、消す判断のほうが難しい。根拠になるのは統計だけ。
-- ここで見る pg_stat_user_indexes は、各インデックスが何回使われたかを
-- PostgreSQL が数えている表。idx_scan がその回数。
--
-- 注意: idx_scan はサーバ起動時（または pg_stat_reset 以降）からの累積。
-- 「月次バッチでしか使わないインデックス」を週の途中で消さないよう、
-- 最低でも1か月ぶんの統計を見てから判断する。

-- 1. 一度も使われていないインデックス。主キーと一意制約は除外する
--    （これらは検索に使われなくても、重複を防ぐという正しさのために必要）
\echo '== 1. 一度も使われていないインデックス =='
select
  s.relname          as table,
  s.indexrelname     as index,
  pg_size_pretty(pg_relation_size(s.indexrelid)) as size,
  s.idx_scan         as scans,
  pg_get_indexdef(s.indexrelid) as definition
from pg_stat_user_indexes s
join pg_index i on i.indexrelid = s.indexrelid
where s.idx_scan = 0
  and not i.indisunique
  and not i.indisprimary
order by pg_relation_size(s.indexrelid) desc;

-- 2. 重複しているインデックス。
--    (a) があり (a, b) もあるなら、(a, b) の先頭部分が (a) の代わりになるので、
--    (a) は消せることが多い。ここでは列の並びの前方一致で候補を出す
\echo '== 2. 重複しているインデックス =='
select
  a.indrelid::regclass as table,
  ai.relname           as redundant_index,
  bi.relname           as covered_by,
  pg_size_pretty(pg_relation_size(a.indexrelid)) as redundant_size
from pg_index a
join pg_index b
  on a.indrelid = b.indrelid
 and a.indexrelid <> b.indexrelid
 and array_to_string(b.indkey, ' ') like array_to_string(a.indkey, ' ') || '%'
join pg_class ai on ai.oid = a.indexrelid
join pg_class bi on bi.oid = b.indexrelid
where not a.indisprimary
  and not a.indisunique
  and ai.relnamespace = 'public'::regnamespace;

-- 3. インデックスの費用対効果。scans が少ないのにサイズが大きいものが候補
\echo '== 3. インデックスの費用対効果 =='
select
  s.relname      as table,
  s.indexrelname as index,
  s.idx_scan     as scans,
  s.idx_tup_read as tuples_read,
  pg_size_pretty(pg_relation_size(s.indexrelid)) as size
from pg_stat_user_indexes s
order by s.idx_scan asc, pg_relation_size(s.indexrelid) desc
limit 20;

-- 4. テーブル側から見た「インデックスが足りていない」兆候。
--    行数が多いのに seq_scan（全件読みの回数）が多いテーブルは、検索条件に合うインデックスが無い
\echo '== 4. テーブル側から見た「インデックスが足りていない」兆候 =='
select
  relname   as table,
  n_live_tup,
  seq_scan,
  seq_tup_read,
  idx_scan,
  case when seq_scan > 0 then seq_tup_read / seq_scan else 0 end as avg_rows_per_seq_scan
from pg_stat_user_tables
where n_live_tup > 10000
order by seq_tup_read desc;

-- 消す前に、本番では必ずこの手順を踏む:
--   1. 消す候補の作成文を控える（pg_get_indexdef の出力を保存する）
--   2. PostgreSQL にはインデックスを「一時的に無効にする」機能が無い。
--      いきなり本番で消さず、レプリカや検証環境で drop して影響を見る
--   3. drop index concurrently で落とす（テーブルへの書き込みを止めないため）
--   4. 戻せるようにしておく（作り直しに何分かかるかも測っておく）
