-- カバリングインデックスとIndex Only Scan。
--
-- 通常のIndex Scanは2段階で読む:
--   1. インデックスを引いて、行の位置（TID）を得る
--   2. テーブル本体（heap）からその行を読む  ← ここがランダムアクセス
--
-- 必要な列が全部インデックスに入っていれば、2 を省略できる（Index Only Scan）。
-- INCLUDE で付けた列は、検索条件には使えないが「持ち運ぶ」ためだけに入る。
-- キーに含めるよりインデックスが小さく済み、B-treeの探索コストも上がらない。
--
--   create index idx_orders_user_at_covering
--     on orders (user_id, ordered_at desc) include (total_cents, status);
--
-- 実行計画で見るポイント: Heap Fetches
--   Index Only Scan と表示されていても Heap Fetches が多いなら、結局本体を読んでいる。
--   これは可視性マップ（どのページが全トランザクションから見えるかの記録）が
--   古いために起きる。VACUUM が走ると解消する。試すなら:
--     update orders set updated_at = now() where user_id = 42;   -- 可視性マップを汚す
--     explain (analyze) ...                                       -- Heap Fetches が増える
--     vacuum orders;
--     explain (analyze) ...                                       -- 減る
--
-- 「インデックスだけで完結させる」のは強力だが、列を足すほどインデックスは太る。
-- 太れば書き込みもキャッシュ効率も悪化する。どの列まで含めるかが判断になる。
select o.ordered_at, o.total_cents, o.status
from orders o
where o.user_id = 42
  and o.ordered_at >= now() - interval '365 days'
order by o.ordered_at desc;
