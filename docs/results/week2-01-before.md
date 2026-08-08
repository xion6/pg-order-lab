
# labs/week2-index/01-user-orders.sql

```sql
-- 「あるユーザーの注文履歴を新しい順に20件」。APIで一番よく叩かれる形。
--
--   pnpm bench   labs/week2-index/01-user-orders.sql --label before
--   pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-before
--   ./scripts/psql.sh labs/week2-index/indexes-add.sql
--   pnpm bench   labs/week2-index/01-user-orders.sql --label after
--   pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-after
--
-- user_id = 42 はヘビーユーザー（シードで注文が偏るように作ってある）。
-- 注文数の少ないユーザー（例: 99000）でも試すこと。同じクエリでも、
-- 該当行数によってプランナの選択が変わる。これが「パラメータによって速度が違う」の正体。
--
-- 列順の実験:
--   (user_id, ordered_at desc) と (ordered_at desc, user_id) の両方を作って比べる。
--   後者はこのクエリには効かない。ordered_at で絞る条件が無いため、
--   インデックスの先頭列を範囲指定できず、全部を舐めることになる。
select o.id, o.status, o.total_cents, o.ordered_at
from orders o
where o.user_id = 42
order by o.ordered_at desc, o.id desc
limit 20
```

```
Limit                                                    est=12       actual=20          x1.7     36.6ms
  - Buffers: hit=2.2k read=8.3k
  Gather Merge                                           est=12       actual=20          x1.7     36.6ms
    - Buffers: hit=2.2k read=8.3k
    Sort                                                 est=18       actual=51          x2.8     29.5ms
      - Sort: top-N heapsort 27kB
      - Buffers: hit=2.2k read=8.3k
      Seq Scan on orders                                 est=18       actual=243      !! x13.5    29.2ms
        - Filter: (user_id = 42)
        - Rows Removed by Filter: 999.8k
        - Buffers: hit=2.1k read=8.3k
```

planning: 1.29ms  execution: 36.83ms  wall: 44ms

## 気になる点
- Seq Scan on orders: 推定 18 行に対し実際 243 行（14倍のズレ）
