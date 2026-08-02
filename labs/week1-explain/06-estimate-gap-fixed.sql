-- 06 を「列をそのまま比較する」形に書き換えたもの。
--
-- 同じ結果を返すが、プランナは ordered_at のヒストグラムを使えるので推定が当たる。
-- ordered_at にインデックスを付けたときも、こちらの形でなければ使われない。
--
-- 比べる:
--   pnpm explain labs/week1-explain/06-estimate-gap.sql       --save week1-gap-before
--   pnpm explain labs/week1-explain/06-estimate-gap-fixed.sql --save week1-gap-after
select count(*)
from orders
where ordered_at >= date '2026-01-01'
  and ordered_at <  date '2027-01-01';
