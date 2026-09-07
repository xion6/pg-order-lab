-- Index Scan を見る。01 と読み取りブロック数を比べる。
--
-- 100万行から1行取るのに、実際に触るブロックは数個しかない。
-- インデックス（B-tree）は木の形をしていて、根から葉に向かって「大きいか小さいか」で
-- 枝を選びながら降りていく。100万行でも高さは3〜4段程度なので、数ブロック読めば
-- 目的の行の場所（TID。何ブロック目の何番目か）が分かる。あとはテーブル本体の
-- そのブロックを1つ読むだけで済む。
-- id は主キーなので、重複を防ぐためのインデックスが最初から付いている。それを使う。
--
-- 比較する:
--   pnpm explain labs/week1-explain/02-index-scan.sql
--   pnpm explain labs/week1-explain/02-index-scan.sql --pre "set enable_indexscan = off" --pre "set enable_bitmapscan = off"
--
-- 後者は「もしインデックスが無かったら」を再現する（--pre は実行前に設定を変える
-- オプション。ここではインデックスの使用を禁止している）。実行時間と Buffers が
-- どれだけ変わるかを記録しておく。これがインデックスの価値の実測値になる。
select id, user_id, status, total_cents, ordered_at
from orders
where id = 483920;
