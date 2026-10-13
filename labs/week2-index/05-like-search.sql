-- 中間一致検索（like '%キーワード%'）をどうするか。
--   ./scripts/psql.sh labs/week2-index/05-like-search.sql
--
-- 普通のインデックス（B-tree）は、辞書のように先頭から順に並べて範囲を絞る構造。
-- だから先頭が決まらない検索には使えない。前方一致（'キー%'）なら使える。
--
-- 対策はいくつかある。
--   - pg_trgm + GIN: 文字列を3文字ずつの組（トライグラム）に分解して、
--     「この3文字組を含む行はどれか」の索引（転置索引）を作る。中間一致に効く
--   - 全文検索(tsvector): 単語単位で索引を作る。日本語は単語の切れ目が無いので、
--     形態素解析かbigram（2文字組）の設定が要る
--   - 外部の検索エンジンに逃がす
-- ここでは pg_trgm を試す。日本語でも3文字組は作られるので中間一致に使える。

\timing on
set statement_timeout = 0;

-- ---------------------------------------------------------------------------
-- 1. まず、インデックスが要らない場合を確認する
-- ---------------------------------------------------------------------------
\echo '== 1. まず、インデックスが要らない場合を確認する =='
-- products は5000行・約1MB。全件読んでも1ms未満で終わる。
-- この規模では、GINインデックスを足してもDBは Seq Scan（全件読み）を選ぶ。それが正しい。
-- 「中間一致だからGINが要る」ではなく、「行数とテーブルサイズが問題になるなら要る」
explain (analyze, buffers, costs off)
select id, name from products where name like '%スピーカー%' limit 20;

-- ---------------------------------------------------------------------------
-- 2. 効果が見える規模を作る
-- ---------------------------------------------------------------------------
\echo '== 2. 効果が見える規模を作る =='
-- products を60倍に水増しした実験用の表を作る（最後に消す）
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

\echo '-- 作った表の行数とサイズ'
select count(*) as 行数, pg_size_pretty(pg_table_size('lab_products_large')) as サイズ
from lab_products_large;

-- 改善前: 30万行を全部読んで、1行ずつ文字列比較する
\echo '-- 中間一致 %スピーカー%（インデックスなし）'
explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '%スピーカー%';

-- 前方一致なら、普通のB-treeでも使える。
-- ただし text_pattern_ops という指定が要る。DBの言語設定（ロケール）が C 以外だと、
-- 文字の並び順が単純な文字コード順と一致せず、そのままでは like の前方一致に使えないため
create index if not exists idx_lab_products_name_prefix
  on lab_products_large (name text_pattern_ops);
analyze lab_products_large;

\echo '-- 前方一致 静音スピーカー%（B-tree text_pattern_ops あり）'
explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '静音スピーカー%';

-- ---------------------------------------------------------------------------
-- 3. pg_trgm + GIN
-- ---------------------------------------------------------------------------
\echo '== 3. pg_trgm + GIN =='
-- pg_trgm は拡張機能なので、最初に有効にする
create extension if not exists pg_trgm;

create index if not exists idx_lab_products_name_trgm
  on lab_products_large using gin (name gin_trgm_ops);
analyze lab_products_large;

-- 改善後: Bitmap Index Scan on idx_lab_products_name_trgm になる
\echo '-- 中間一致 %スピーカー%（GIN あり）'
explain (analyze, buffers, costs off)
select id, name from lab_products_large where name like '%スピーカー%';

-- おまけ: 似た文字列を探す検索もできるようになる（打ち間違いに強い検索）。
-- % は「似ている」を表す pg_trgm の演算子
\echo '-- おまけ: 似た文字列を探す'
select id, name, round(similarity(name, 'スピーカ')::numeric, 3) as sim
from lab_products_large
where name % 'スピーカ'
order by sim desc, id
limit 5;

-- ---------------------------------------------------------------------------
-- 4. 代償を確認する
-- ---------------------------------------------------------------------------
\echo '== 4. 代償を確認する =='
-- GINはB-treeより大きく、更新も重い。商品マスタのように更新が少ない表なら払える
\echo '-- インデックスのサイズ'
select
  indexrelname as index,
  pg_size_pretty(pg_relation_size(indexrelid)) as size
from pg_stat_user_indexes
where relname = 'lab_products_large'
order by pg_relation_size(indexrelid) desc;

-- 書き込みコスト。GINは既定で、新しい行をすぐ索引に入れず一時的な待ち行列
-- （pending list）に溜めておく。だから挿入直後は速く見えることがある。
-- 溜まりが gin_pending_list_limit を超えるとまとめて反映され、そのときだけ遅くなる
\echo '-- GIN のある表に2万行を入れる'
insert into lab_products_large (id, name, category, price_cents)
select 1000000 + g, 'テスト商品 ' || g, 'misc', 1000 from generate_series(1, 20000) g;

\timing off

\echo '== 後片付け =='
drop table lab_products_large;

-- 判断:
--   - まず行数とサイズを見る。数千行なら何もしなくてよい
--   - 中間一致が本当に必要かを疑う。前方一致で済むならB-treeで足りる
--   - GINを入れるなら、更新頻度と再作成時間（障害時の復旧時間）も見る
--   - 検索が要件の中心になるなら、DBの外（検索エンジン）を検討する段階
