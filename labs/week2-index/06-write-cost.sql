-- インデックスを増やすと書き込みがどれだけ遅くなるかを実測する。
--   ./scripts/psql.sh labs/week2-index/06-write-cost.sql
--
-- インデックスの話は「速くなった」で終わりがちだが、代償は必ずある。
--   - INSERT/UPDATE/DELETE のたびに、その表の全インデックスも書き換える
--   - その書き換えもWAL（変更を先に書き留めておくログ。障害復旧と複製の元になる）に
--     書かれる。つまりディスクへの書き込みも、レプリカへ送る量も増える
--   - HOT更新が効かなくなる。HOT更新とは、インデックスに入っていない列だけを
--     更新したときに、インデックスの書き換えを省略できる仕組み。
--     インデックスが多いほど「入っていない列」が減り、この省略が使えなくなる
--
-- ここでは同じ20万行を、インデックス0本の表と5本の表に入れて比べる。
-- \timing on にしてあるので、各文の所要時間が表示される。それを見比べる。

\echo '== 準備: インデックス0本の表と5本の表を作る =='
\timing on
set statement_timeout = 0;

drop table if exists bench_noidx, bench_idx;

-- インデックス無しの表。orders と同じ列構成で空の表を作る
create table bench_noidx (like orders including defaults);

-- 同じ構造にインデックスを5本
create table bench_idx (like orders including defaults);
create index on bench_idx (user_id, ordered_at desc);
create index on bench_idx (ordered_at desc);
create index on bench_idx (status);
create index on bench_idx (total_cents);
create index on bench_idx (user_id, status, ordered_at desc);

-- 計測1: インデックス無し
\echo '== 計測1: 20万行を入れる（インデックス0本） =='
insert into bench_noidx (id, user_id, status, total_cents, ordered_at, updated_at, version)
select id, user_id, status, total_cents, ordered_at, updated_at, version
from orders limit 200000;

-- 計測2: インデックス5本
\echo '== 計測2: 20万行を入れる（インデックス5本） =='
insert into bench_idx (id, user_id, status, total_cents, ordered_at, updated_at, version)
select id, user_id, status, total_cents, ordered_at, updated_at, version
from orders limit 200000;

-- 計測3: UPDATE。インデックスに入っていない列だけを更新する場合（HOT更新が効きうる）
\echo '== 計測3: インデックスに入っていない列を更新する =='
\echo '-- インデックス0本'
update bench_noidx set updated_at = now() where id % 10 = 0;
\echo '-- インデックス5本'
update bench_idx   set updated_at = now() where id % 10 = 0;

-- 計測4: UPDATE。インデックスに入っている列を更新する場合（全インデックスの書き換えが要る）
\echo '== 計測4: インデックスに入っている列を更新する =='
\echo '-- インデックス0本'
update bench_noidx set status = 'shipped' where id % 10 = 1;
\echo '-- インデックス5本'
update bench_idx   set status = 'shipped' where id % 10 = 1;

\timing off

-- サイズの比較。インデックスの合計がテーブル本体より大きくなることも珍しくない
\echo '== サイズの比較 =='
select
  relname as table,
  pg_size_pretty(pg_table_size(relid))    as heap,
  pg_size_pretty(pg_indexes_size(relid))  as indexes,
  pg_size_pretty(pg_total_relation_size(relid)) as total
from pg_stat_user_tables
where relname in ('bench_noidx', 'bench_idx');

-- HOT更新がどれだけ効いたか。n_tup_hot_upd が大きいほどインデックスの書き換えを省けている。
-- n_dead_tup は、更新で不要になった古い行の数（VACUUM が片付ける）
\echo '== HOT更新の回数 =='
select
  relname as table,
  n_tup_upd     as updates,
  n_tup_hot_upd as hot_updates,
  n_dead_tup    as dead_tuples
from pg_stat_user_tables
where relname in ('bench_noidx', 'bench_idx');

-- 後片付け
\echo '== 後片付け =='
drop table bench_noidx, bench_idx;
