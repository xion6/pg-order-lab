-- 大量データの分割（パーティショニング）。1つの大きな表を、見た目は1つのまま
-- 裏側で複数の小さな表（パーティション）に分けて持つ仕組み。
--   ./scripts/psql.sh labs/week4-design/03-partition.sql
--
-- 注文100万件では、正直まだ必要ない。必要になるのは次のような状況。
--   - 古いデータを定期的に捨てたい（DELETE より DROP TABLE のほうが桁違いに速い）
--   - 直近1か月しか触らないのに、インデックスが巨大で全部メモリに乗らない
--   - VACUUMやインデックス再作成が現実的な時間で終わらない
--
-- 逆に、パーティションを入れると失うもの。
--   - 主キーに分割の基準となる列（パーティションキー）を含める必要がある
--     （= id 単独の一意性を諦める）
--   - 他のテーブルからこのテーブルへの外部キーが張れない（PostgreSQL 17時点）
--   - パーティションをまたぐクエリは、各パーティションを見に行くので計画が重くなる
--
-- 「速くなるから入れる」ではなく、「捨てやすくするために入れる」と考えるとよい。

\echo '== 準備: orders を月ごとに分けた orders_part を作る =='
\timing on
set statement_timeout = 0;

drop table if exists orders_part;

-- ordered_at の範囲で分割する表を作る。この時点では入れ物だけで、行はまだ入れられない
create table orders_part (
  id          bigint      generated always as identity,
  user_id     bigint      not null,
  status      text        not null,
  total_cents bigint      not null,
  ordered_at  timestamptz not null,
  -- 主キーにパーティションキーを含めなければならない。
  -- 「idだけで一意」はDBでは保証できなくなり、アプリの前提が1つ増える
  primary key (id, ordered_at)
) partition by range (ordered_at);

-- 月ごとのパーティション。運用では作成を自動化する（pg_partman など）
create table orders_2026_05 partition of orders_part
  for values from ('2026-05-01') to ('2026-06-01');
create table orders_2026_06 partition of orders_part
  for values from ('2026-06-01') to ('2026-07-01');
create table orders_2026_07 partition of orders_part
  for values from ('2026-07-01') to ('2026-08-01');
-- どこにも当てはまらない行の受け皿。これが無いとINSERTがエラーになる
create table orders_default partition of orders_part default;

-- 親に作ったインデックスは、各パーティションに自動で作られる
create index on orders_part (user_id, ordered_at desc);

insert into orders_part (user_id, status, total_cents, ordered_at)
select user_id, status, total_cents, ordered_at from orders;

analyze orders_part;

-- 1. パーティションプルーニング（条件から「見なくてよいパーティション」を省くこと）。
--    7月のデータだけを見るクエリで、他の月を読まないことを確認する。
--    実行計画に orders_2026_07 だけが出れば効いている
\echo '== 1. 7月だけを集計する（分けた表 orders_part） =='
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders_part
where ordered_at >= date '2026-07-01' and ordered_at < date '2026-08-01';

-- 2. パーティションキーを条件に入れないと、全パーティションを読む。
--    分割したのに全部読んでいるなら、意味が無いどころか遅くなっている
\echo '== 2. user_id だけで絞る（分けた表 orders_part） =='
explain (analyze, buffers, costs off)
select count(*) from orders_part where user_id = 42;

-- 3. 分割していないテーブルと比べる
\echo '== 3. 7月だけを集計する（分けていない表 orders） =='
explain (analyze, buffers, costs off)
select count(*), sum(total_cents)
from orders
where ordered_at >= date '2026-07-01' and ordered_at < date '2026-08-01';

-- 4. 古いデータの切り離し。ここがパーティションの本命。
--    DELETE と違い、dead tuple（消した跡に残る古い行）も VACUUM も発生しない
\echo '== 4. 古いデータの切り離し（5月のパーティション） =='
\echo '-- 切り離す前のサイズ'
select pg_size_pretty(pg_total_relation_size('orders_2026_05')) as 切り離すサイズ;

\echo '-- 切り離して捨てる'
alter table orders_part detach partition orders_2026_05;
-- 切り離した後は普通のテーブル。アーカイブ用にダンプして落とす、などができる
drop table orders_2026_05;

-- 同じことをDELETEでやったら何秒かかるか（1日ぶんで試す）。
-- explain analyze は実際に実行するので、必ずトランザクションで包んで戻す。
--
-- ここで外部キーの設計が効いてくる。
--   order_items / order_status_history … on delete cascade（親を消すと子も消える）なので勝手に消える
--   payments                            … no action（子がいると親を消せない）なので、先に消さないと親を消せない
-- 「1日ぶん消す」だけで複数テーブルにまたがる手順になる。
-- パーティションなら detach + drop の2文で、しかも dead tuple も出ない。
begin;
\echo '-- 比べる: 1日分を DELETE で消す（payments）'
explain (analyze, costs off)
delete from payments p
using orders o
where p.order_id = o.id
  and o.ordered_at >= date '2026-06-01' and o.ordered_at < date '2026-06-02';

\echo '-- 比べる: 1日分を DELETE で消す（orders）'
explain (analyze, costs off)
delete from orders
where ordered_at >= date '2026-06-01' and ordered_at < date '2026-06-02';
rollback;

\timing off

-- 残っているパーティションの一覧とサイズ
\echo '== 残っているパーティションの一覧 =='
select
  child.relname as partition,
  pg_size_pretty(pg_total_relation_size(child.oid)) as size,
  pg_get_expr(child.relpartbound, child.oid) as range
from pg_inherits
join pg_class parent on parent.oid = inhparent
join pg_class child  on child.oid  = inhrelid
where parent.relname = 'orders_part'
order by child.relname;

\echo '== 後片付け =='
drop table orders_part;

-- 判断のポイント:
--   - 分割の軸は「捨てる単位」と「検索する単位」が一致する列を選ぶ。
--     注文なら日付。ユーザー単位で捨てることはまず無いので user_id では割らない
--   - パーティション数は多すぎても遅くなる（計画時に全パーティションを検討するため）。
--     月次なら数十〜百程度に収まるよう、保持期間とセットで決める
--   - 移行は無停止では難しい。新テーブルを作って二重書き込み → 切り替え、が現実的
