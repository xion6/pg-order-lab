
# labs/week1-explain/01-seq-scan.sql

```sql
-- Seq Scan（全件走査）を見る。
--
-- 実行前に予想する:
--   - 何行返ってくるか
--   - orders 全体の何%か
--   - 何ブロック読むか（1ブロック = 8kB）
--
-- 見るポイント:
--   - Rows Removed by Filter: 読んでから捨てた行数。ここが大きいほど無駄が多い
--   - Buffers: hit=共有バッファから読めた数 / read=ディスクから読んだ数
--   - 2回目に実行すると read が減る。キャッシュに載ったため。
--     「速くなった」の理由がインデックスなのかキャッシュなのかを混同しないこと
--
-- status にインデックスは無い。あっても、対象が全体の5%程度あると
-- プランナはSeq Scanを選ぶことが多い（ランダムアクセスのほうが高くつくため）。
select count(*), sum(total_cents)
from orders
where status = 'cancelled'
```

```
Aggregate                                                est=1        actual=1           x1.0     44.2ms
  - Buffers: hit=480 read=9.9k
  Gather                                                 est=2        actual=3           x1.5     44.2ms
    - Buffers: hit=480 read=9.9k
    Aggregate                                            est=3        actual=3           x1.0     36.1ms
      - Buffers: hit=480 read=9.9k
      Seq Scan on orders                                 est=63.1k    actual=50.0k       x1.3     34.3ms
        - Filter: (status = 'cancelled'::text)
        - Rows Removed by Filter: 950.0k
        - Buffers: hit=480 read=9.9k
```

planning: 1.23ms  execution: 44.44ms  wall: 50ms
