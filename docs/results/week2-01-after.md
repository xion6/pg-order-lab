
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
Limit                                                    est=15       actual=20          x1.3     0.3ms
  - Buffers: hit=26 read=0
  Index Scan on orders using idx_orders_user_ordered_at  est=15       actual=20          x1.3     0.3ms
    - Index Cond: (user_id = 42)
    - Buffers: hit=26 read=0
```

planning: 2.05ms  execution: 0.39ms  wall: 12ms
