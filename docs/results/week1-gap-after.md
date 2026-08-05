
# labs/week1-explain/06-estimate-gap-fixed.sql

```sql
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
  and ordered_at <  date '2027-01-01'
```

```
Aggregate                                                est=1        actual=1           x1.0     71.1ms
  - Buffers: hit=10.1k read=256
  Gather                                                 est=2        actual=3           x1.5     71.1ms
    - Buffers: hit=10.1k read=256
    Aggregate                                            est=3        actual=3           x1.0     63.9ms
      - Buffers: hit=10.1k read=256
      Seq Scan on orders                                 est=680.1k   actual=540.9k      x1.3     50.7ms
        - Filter: ((ordered_at >= '2026-01-01'::date) AND (ordered_at < '2027-01-01'::date))
        - Rows Removed by Filter: 459.1k
        - Buffers: hit=10.1k read=256
```

planning: 1.52ms  execution: 71.35ms  wall: 78ms
