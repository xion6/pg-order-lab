-- Hash Join と Merge Join を見比べる。
--
-- Hash Join: 小さい側でハッシュテーブルを作り、大きい側を流しながら突き合わせる。
--            大きい集合同士をまとめて結合するときに強い。work_mem に収まらないと
--            複数バッチに分割され、その時点で急に遅くなる。
-- Merge Join: 両側をソート済みにして、並べて突き合わせる。
--            既にインデックス順で取れているなら、ソート不要で強い。
--
-- 3通り実行して比べる:
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off"
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_mergejoin = off"
--
-- enable_* は本番で使う設定ではなく、「プランナが他の選択肢をどう見積もっていたか」を
-- 知るための道具。3つの実行時間を並べると、プランナの判断が妥当だったか検証できる。
select p.category,
       count(*)                                    as line_count,
       sum(i.quantity)                             as units,
       sum(i.quantity::bigint * i.unit_price_cents) as revenue
from order_items i
join products p on p.id = i.product_id
group by p.category
order by revenue desc;
