-- ソートと集約。メモリに収まるかどうかで挙動が変わる。
--
-- 3通り実行して比べる:
--   pnpm explain labs/week1-explain/05-sort-aggregate.sql
--   pnpm explain labs/week1-explain/05-sort-aggregate.sql --pre "set work_mem = '64kB'"
--   pnpm explain labs/week1-explain/05-sort-aggregate.sql --pre "set work_mem = '256MB'"
--
-- 見るポイント:
--   - Sort Method が quicksort / top-N heapsort / external merge のどれか
--     external merge = 一時ファイルに書き出している（ディスクI/Oが発生している）
--   - HashAggregate か GroupAggregate か
--     HashAggregate はメモリにグループを持つ。グループ数の推定が外れると溢れる
--   - work_mem はセッション単位・ノード単位。同時に100本走れば100倍消費する。
--     「遅いから work_mem を上げる」は、同時実行数と掛け算で効いてくることを忘れない
select o.user_id,
       count(*)            as orders,
       sum(o.total_cents)  as revenue,
       max(o.ordered_at)   as last_order_at
from orders o
where o.status in ('paid', 'shipped')
group by o.user_id
order by revenue desc
limit 20;
