-- 中間一致検索（like '%キーワード%'）をどうするか。
--   ./scripts/psql.sh labs/week2-index/05-like-search.sql
--
-- B-treeは「先頭から順に大小比較して範囲を絞る」構造なので、
-- 先頭が決まらない検索には使えない。前方一致（'キー%'）なら使える。
--
-- 対策はいくつかある。
--   - pg_trgm + GIN: 3文字組に分解して転置索引を作る。中間一致に効く
--   - 全文検索(tsvector): 単語単位。日本語は形態素解析かbigramの設定が要る
--   - 外部の検索エンジンに逃がす
-- ここでは pg_trgm を試す。日本語でも3文字組は作られるので中間一致に使える。

\timing on
set statement_timeout = 0;

-- ---------------------------------------------------------------------------
-- 1. まず、インデックスが要らない場合を確認する
-- ---------------------------------------------------------------------------
-- products は5000行・約1MB。全件読んでも1ms未満で終わる。
-- この規模では、GINインデックスを足してもプランナはSeq Scanを選ぶ。それが正しい。
-- 「中間一致だからGINが要る」ではなく、「行数とテーブルサイズが問題になるなら要る」
explain (analyze, buffers, costs off)
select id, name from products where name like '%スピーカー%' limit 20;

-- ---------------------------------------------------------------------------
-- 2. 効果が見える規模を作る
-- ---------------------------------------------------------------------------
drop table if exists lab_products_large;

create table lab_products_large as
select
  row_number() over () as id,
  p.name || ' ' || g || '型' as name,
  p.category,
  p.price_cents
from products p, generate_series(1, 60) g;

create index on lab_products_large (id);
analyze lab_products_large;

select count(*) as 行数, pg_size_pretty(pg_table_size('lab_products_large')) as サイズ
from lab_products_large;

-- 改善前: 30万行を全部読んで、1行ずつ文字列比較する
explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '%スピーカー%';

-- 前方一致なら、通常のB-treeでも使える。
-- ただしロケールがCでなければ、like用には opclass の指定が要る
create index if not exists idx_lab_products_name_prefix
  on lab_products_large (name text_pattern_ops);
analyze lab_products_large;

explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '静音スピーカー%';

-- ---------------------------------------------------------------------------
-- 3. pg_trgm + GIN
-- ---------------------------------------------------------------------------
create extension if not exists pg_trgm;

create index if not exists idx_lab_products_name_trgm
  on lab_products_large using gin (name gin_trgm_ops);
analyze lab_products_large;

-- 改善後: Bitmap Index Scan on idx_lab_products_name_trgm になる
explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '%スピーカー%';

-- おまけ: 類似度検索もできるようになる（打ち間違いに強い検索）
select id, name, round(similarity(name, 'スピーカ')::numeric, 3) as sim
from lab_products_large
where name % 'スピーカ'
order by sim desc, id
limit 5;

-- ---------------------------------------------------------------------------
-- 4. 代償を確認する
-- ---------------------------------------------------------------------------
-- GINはB-treeより大きく、更新も重い。商品マスタのように更新が少ない表なら払える
select
  indexrelname as index,
  pg_size_pretty(pg_relation_size(indexrelid)) as size
from pg_stat_user_indexes
where relname = 'lab_products_large'
order by pg_relation_size(indexrelid) desc;

-- 書き込みコスト。GINは既定で挿入を遅延させる仕組み（pending list）を持つので、
-- 挿入直後は速く見えることがある。gin_pending_list_limit を超えると
-- まとめて反映され、そのタイミングだけ遅くなる
insert into lab_products_large (id, name, category, price_cents)
select 1000000 + g, 'テスト商品 ' || g, 'misc', 1000 from generate_series(1, 20000) g;

\timing off

drop table lab_products_large;

-- 判断:
--   - まず行数とサイズを見る。数千行なら何もしなくてよい
--   - 中間一致が本当に必要かを疑う。前方一致で済むならB-treeで足りる
--   - GINを入れるなら、更新頻度と再作成時間（障害時の復旧時間）も見る
--   - 検索が要件の中心になるなら、DBの外（検索エンジン）を検討する段階
