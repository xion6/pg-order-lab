-- インデックスを増やすと書き込みがどれだけ遅くなるかを実測する。
--   ./scripts/psql.sh labs/week2-index/06-write-cost.sql
--
-- インデックスの議論は「速くなった」で終わりがちだが、代償は必ずある。
--   - INSERT/UPDATE/DELETE のたびに全インデックスを更新する
--   - その更新もWALに書かれる（＝ディスクI/Oとレプリケーション帯域が増える）
--   - HOT更新（インデックスを更新せずに済む最適化）が効かなくなる
--
-- ここでは同じ20万行を、インデックス0本の表と5本の表に入れて比べる。

\timing on
set statement_timeout = 0;

drop table if exists bench_noidx, bench_idx;

-- インデックス無しの表
create table bench_noidx (like orders including defaults);

-- 同じ構造にインデックスを5本
create table bench_idx (like orders including defaults);
create index on bench_idx (user_id, ordered_at desc);
create index on bench_idx (ordered_at desc);
create index on bench_idx (status);
create index on bench_idx (total_cents);
create index on bench_idx (user_id, status, ordered_at desc);

-- 計測1: インデックス無し
insert into bench_noidx (id, user_id, status, total_cents, ordered_at, updated_at, version)
select id, user_id, status, total_cents, ordered_at, updated_at, version
from orders limit 200000;

-- 計測2: インデックス5本
insert into bench_idx (id, user_id, status, total_cents, ordered_at, updated_at, version)
select id, user_id, status, total_cents, ordered_at, updated_at, version
from orders limit 200000;

-- 計測3: UPDATE。インデックス列を更新しない場合（HOT更新が効きうる）
update bench_noidx set updated_at = now() where id % 10 = 0;
update bench_idx   set updated_at = now() where id % 10 = 0;

-- 計測4: UPDATE。インデックス列を更新する場合（全インデックスの更新が必要）
update bench_noidx set status = 'shipped' where id % 10 = 1;
update bench_idx   set status = 'shipped' where id % 10 = 1;

\timing off

-- サイズの比較。インデックスはテーブル本体より大きくなることも珍しくない
select
  relname as table,
  pg_size_pretty(pg_table_size(relid))    as heap,
  pg_size_pretty(pg_indexes_size(relid))  as indexes,
  pg_size_pretty(pg_total_relation_size(relid)) as total
from pg_stat_user_tables
where relname in ('bench_noidx', 'bench_idx');

-- HOT更新がどれだけ効いたか。n_tup_hot_upd が大きいほどインデックス更新を省けている
select
  relname as table,
  n_tup_upd     as updates,
  n_tup_hot_upd as hot_updates,
  n_dead_tup    as dead_tuples
from pg_stat_user_tables
where relname in ('bench_noidx', 'bench_idx');

-- 後片付け
drop table bench_noidx, bench_idx;
