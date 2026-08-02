-- Index Scan を見る。01 と読み取りブロック数を比べる。
--
-- 100万行から1行取るのに、実際に触るブロックは数個しかない。
-- B-treeの高さは100万行でも3〜4段程度なので、ルートから葉まで数ブロック読めば
-- 目的の行の位置（TID）が分かり、そこからテーブルの1ブロックを読むだけで済む。
--
-- 比較する:
--   pnpm explain labs/week1-explain/02-index-scan.sql
--   pnpm explain labs/week1-explain/02-index-scan.sql --pre "set enable_indexscan = off" --pre "set enable_bitmapscan = off"
--
-- 後者は「もしインデックスが無かったら」を再現する。実行時間とBuffersが
-- どれだけ変わるかを記録しておく。これがインデックスの価値の実測値になる。
select id, user_id, status, total_cents, ordered_at
from orders
where id = 483920;
