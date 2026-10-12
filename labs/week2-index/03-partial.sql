-- 部分インデックス。「探したいのは全体の数%だけ」というとき、その数%だけに索引を張る。
--
-- 題材は督促バッチ。未決済（pending）のまま1日以上放置された注文を拾うクエリ。
-- 対象は pending の注文だけで、全体の約10%。
--
--   create index idx_orders_pending_old
--     on orders (ordered_at)
--     where status = 'pending';
--
-- where 付きで作ると、条件に合う行だけがインデックスに入る。
-- 全行に張った場合と比べて:
--   - サイズが約1/10になる（\di+ で確認）
--   - pending 以外の注文を INSERT/UPDATE してもこのインデックスは触られない
--     ＝書き込みの負担も約1/10
--
-- 実行前に予想する:
--   - インデックス無しだと、100万行のうち何行を読んでから捨てることになるか
--   - 部分インデックスを足したあとの計画で、Filter は残るか消えるか
--
-- 注意: 使われる条件が狭い
--   部分インデックスは、クエリの where がインデックスの where を含んでいると
--   DBが判断できたときにしか使われない。
--     where status = 'pending' and ordered_at < ...    → 使える
--     where status = $1        and ordered_at < ...    → $1 に値が入った状態なら使える。
--                                                        汎用プランに切り替わると使えない
--   汎用プランとは、同じ形のSQLを何度も流すとき、DBが値を見ずに計画を使い回す
--   モードのこと。プリペアドステートメント（値だけ差し替えて再実行するSQL）を
--   5回以上実行すると起きうる。「アプリからだと遅いのに psql では速い」の原因のひとつ。
select o.id, o.user_id, o.ordered_at, o.total_cents
from orders o
where o.status = 'pending'
  and o.ordered_at < now() - interval '1 day'
order by o.ordered_at
limit 100;
