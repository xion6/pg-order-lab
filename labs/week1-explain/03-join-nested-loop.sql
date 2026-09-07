-- Nested Loop を見る。結合（join。2つの表を突き合わせる処理）の方式のひとつ。
--
-- Nested Loop は「外側の表を1行ずつ取り、その行ごとに内側の表を引く」結合。
-- 外側の行が少なく、内側にインデックスがあるときだけ速い。
-- 逆に言えば、外側の行数の推定が外れると一気に破綻する。
--   外側10行の想定 → 実際は10万行だった → 内側を10万回引く
-- 遅いクエリの原因として一番よく見るのがこれ。
--
-- 見るポイント:
--   - 内側のノードの loops（そのノードが何回実行されたか）が外側の actual rows と一致しているか
--   - 内側の "actual time" は1回あたりの時間。loops 倍が実際の合計
-- ノードとは、実行計画の1行のこと。計画は木の形で、内側（インデントが深い方）から実行される。
select o.id, o.ordered_at, p.name, i.quantity, i.unit_price_cents
from orders o
join order_items i on i.order_id = o.id
join products p on p.id = i.product_id
where o.id between 500000 and 500020
order by o.id, i.line_no;
