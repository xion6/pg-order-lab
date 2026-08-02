
# labs/week1-explain/05-sort-aggregate.sql

```sql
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
limit 20
```

```
Limit                                                    est=20       actual=20          x1.0     266.9ms
  - Buffers: hit=10.4k read=0
  Sort                                                   est=62.4k    actual=20          x3120.2  266.9ms
    - Sort: top-N heapsort 27kB
    - Buffers: hit=10.4k read=0
    Aggregate                                            est=62.4k    actual=99.6k       x1.6     258.7ms
      - Buffers: hit=10.4k read=0
      Seq Scan on orders                                 est=849.8k   actual=850.1k      x1.0     84.9ms
        - Filter: (status = ANY ('{paid,shipped}'::text[]))
        - Rows Removed by Filter: 149.9k
        - Buffers: hit=10.4k read=0
```

planning: 0.80ms  execution: 268.12ms  wall: 274ms
