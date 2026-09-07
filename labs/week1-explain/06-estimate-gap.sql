-- 推定行数と実際の行数がずれる典型例。
--
-- DBは実行前に「この条件なら何行くらい残るか」を、列ごとの統計（ANALYZE が集めた
-- 値の分布の記録）から見積もる。ところが列を関数に通すと、その統計を使えなくなる。
-- extract(year from ordered_at) の結果がどう分布しているかは知らないので、
-- 「等値条件なら全体の0.5%くらいだろう」という決め打ちの値で見積もる。
-- 実際には数十%が該当するため、推定が数十倍〜数百倍ずれる。
--
-- ズレると何が困るか:
--   この見積もりを前提に、上位のノードが結合方法と並べ替え方法を決める。
--   「5000行しか来ない」つもりで Nested Loop を選び、実際に35万行来ると詰む。
--
-- 対策は3つ。どれを選ぶかは状況次第:
--   1. 条件を書き換える  ordered_at >= '2026-01-01' and ordered_at < '2027-01-01'
--      → ordered_at の統計とインデックスがそのまま使える。まずこれを検討する
--   2. 式インデックスを作る  create index on orders ((extract(year from ordered_at)))
--      → 式の結果に対するインデックス。式そのものの統計も取られるようになる
--   3. 式の統計だけ作る  create statistics on (extract(year from ordered_at)) from orders
--      → インデックスは作らず、見積もりだけ直す（PostgreSQL 14以降）
--
-- 1 に書き換えたものが 06-estimate-gap-fixed.sql。両方を explain して比べる。
select count(*)
from orders
where extract(year from ordered_at) = 2026;
