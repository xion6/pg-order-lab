-- 部分インデックス。「運用が探したいのは全体の数%だけ」というケース。
--
-- 未決済のまま1日以上放置された注文を拾う、督促バッチのクエリ。
-- 対象は pending の注文だけ（全体の約5%）。
--
--   create index idx_orders_pending_old
--     on orders (ordered_at)
--     where status = 'pending';
--
-- 全体に張ったインデックスと比べる:
--   - サイズが1/20になる（\di+ で確認）
--   - pending 以外の注文をINSERT/UPDATEしてもこのインデックスは更新されない
--     ＝書き込みコストも1/20
--
-- 注意: 部分インデックスは、WHERE句がインデックスの条件を含んでいると
-- プランナが判断できたときにしか使われない。
--   where status = 'pending' and ordered_at < ...    → 使える
--   where status = $1        and ordered_at < ...    → $1 がリテラルなら使える。
--                                                      汎用プランに切り替わると使えない
-- 後者は prepared statement を5回以上実行したときに起きうる。
-- 「アプリからだと遅いのにpsqlでは速い」の原因のひとつ。
select o.id, o.user_id, o.ordered_at, o.total_cents
from orders o
where o.status = 'pending'
  and o.ordered_at < now() - interval '1 day'
order by o.ordered_at
limit 100;
