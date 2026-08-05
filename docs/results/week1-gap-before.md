
# labs/week1-explain/06-estimate-gap.sql

```sql
-- 推定行数と実際の行数がずれる典型例。
--
-- 列を関数に通すと、プランナはその列の統計を使えなくなる。
-- extract(year from ordered_at) の結果がどう分布しているかを知らないので、
-- 「等値条件なら全体の0.5%くらいだろう」という既定値で見積もる。
-- 実際には数十%が該当するため、推定が数十倍〜数百倍ずれる。
--
-- ズレると何が困るか:
--   この見積もりを前提に、上位のノードが結合方法とソート方法を決める。
--   「5000行しか来ない」つもりでNested Loopを選び、実際に35万行来ると詰む。
--
-- 対策は3つ。どれを選ぶかは状況次第:
--   1. 条件を書き換える  ordered_at >= '2026-01-01' and ordered_at < '2027-01-01'
--      → ordered_at の統計とインデックスがそのまま使える。まずこれを検討する
--   2. 式インデックスを作る  create index on orders ((extract(year from ordered_at)))
--      → 式そのものの統計も取られるようになる
--   3. 式の統計だけ作る  create statistics on (extract(year from ordered_at)) from orders
--      → インデックスは作らず、見積もりだけ直す（PostgreSQL 14以降）
--
-- 1 に書き換えたものが 06-estimate-gap-fixed.sql。両方を explain して比べる。
select count(*)
from orders
where extract(year from ordered_at) = 2026
```

```
Aggregate                                                est=1        actual=1           x1.0     158.2ms
  - Buffers: hit=10.1k read=352
  Gather                                                 est=2        actual=3           x1.5     158.2ms
    - Buffers: hit=10.1k read=352
    Aggregate                                            est=3        actual=3           x1.0     146.3ms
      - Buffers: hit=10.1k read=352
      Seq Scan on orders                                 est=6.2k     actual=540.9k   !! x86.6    136.0ms
        - Filter: (EXTRACT(year FROM ordered_at) = '2026'::numeric)
        - Rows Removed by Filter: 459.1k
        - Buffers: hit=10.1k read=352
```

planning: 1.77ms  execution: 158.35ms  wall: 172ms

## 気になる点
- Seq Scan on orders: 推定 6.2k 行に対し実際 540.9k 行（87倍のズレ）
