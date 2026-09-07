
# labs/week2-index/02-covering.sql

```sql
-- カバリングインデックス。「インデックスだけで答えを返し、テーブル本体を読まない」。
--
-- 仕組みを順に追う:
--   インデックスは本の索引と同じで、「user_id = 42 の注文はテーブルのこのページの
--   この位置」という場所（TID）を教えてくれる。場所が分かったら、テーブル本体
--   （heap と呼ぶ）までその行を取りに行く。この「取りに行く」は飛び飛びの読み
--   （ランダムアクセス）で、行数が多いほど高くつく。
--
--   そこで、欲しい列をインデックス側にもコピーして持たせておけば、本体まで行かずに
--   済む。これが Index Only Scan。INCLUDE はそのコピーを指定する書き方で、
--   検索や並び替えには使えないが「持ち運ぶ」ためだけに入る。キーに足すより
--   インデックスが小さく済み、探索も遅くならない。
--
--   create index idx_orders_user_at_covering
--     on orders (user_id, ordered_at desc) include (total_cents, status);
--
-- 手順:
--   01 で作った idx_orders_user_ordered_at がある状態が「前」。
--   pnpm explain labs/week2-index/02-covering.sql --text --save week2-02-before
--   pnpm bench   labs/week2-index/02-covering.sql --label before:02-covering
--   上の create index を流す。indexes-add.sql ではコメントアウトしてあるので、
--   ./scripts/psql.sh -c "create index ..." で直接流す。
--   pnpm explain labs/week2-index/02-covering.sql --text --save week2-02-after
--   pnpm bench   labs/week2-index/02-covering.sql --label after:02-covering
--
-- 実行前に予想する:
--   - 今の計画は Index Scan か Index Only Scan か
--   - カバリングを足したら、2本あるうちどちらのインデックスが選ばれるか
--   - Buffers の hit（読んだブロック数）は増えるか減るか
--
-- 見るポイント: Heap Fetches
--   Index Only Scan と出ていても、Heap Fetches が多ければ結局本体を読んでいる。
--   なぜそうなるか。PostgreSQL は行を返す前に「この行は今の自分から見えていい行か」
--   （他の人が消した直後の行かもしれない）を確かめる必要があり、その情報は本体側に
--   ある。ただし「このページの行は全部見えていい」と分かっているページは確認を
--   省ける。その記録が可視性マップで、更新が入ると古くなる。VACUUM が更新し直す。
--   試すなら（update は ./scripts/psql.sh -c で流す。pnpm explain は更新系を
--   自動で取り消すので、そちらで流しても汚れない）:
--     update orders set updated_at = now() where user_id = 42;   -- 可視性マップを汚す
--     explain (analyze) ...                                       -- Heap Fetches が増える
--     vacuum orders;
--     explain (analyze) ...                                       -- 減る
--   注意: pnpm explain の既定の表示は Heap Fetches を出さない。--text を付ける。
--
-- 判断:
--   「インデックスだけで完結させる」のは強力だが、列を足すほどインデックスは太る。
--   太れば書き込みもキャッシュ効率も悪化する。どの列まで含めるかが判断になる。
--   01 のインデックスと役割が重なるので、両方は要らない。サイズ（\di+）と、
--   01 のクエリをカバリングだけで流したときの計画を見て、どちらを残すか決める。
select o.ordered_at, o.total_cents, o.status
from orders o
where o.user_id = 42
  and o.ordered_at >= now() - interval '365 days'
order by o.ordered_at desc
```

```
Index Only Scan using idx_orders_user_at_covering on orders o  (cost=0.43..7.99 rows=268 width=22) (actual time=0.146..0.203 rows=163 loops=1)
  Index Cond: ((user_id = 42) AND (ordered_at >= (now() - '365 days'::interval)))
  Heap Fetches: 0
  Buffers: shared hit=4 read=4
  I/O Timings: shared read=0.068
Settings: work_mem = '8MB', random_page_cost = '1.1'
Planning:
  Buffers: shared hit=160 read=1
  I/O Timings: shared read=0.074
Planning Time: 1.580 ms
Execution Time: 0.265 ms
```
