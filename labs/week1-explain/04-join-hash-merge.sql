-- Hash Join、Merge Join、Nested Loop を見比べる。結合には3つの方式があり、DBが選ぶ。
--
-- Hash Join: 小さい側の表を読んでメモリ上に「キー→行」の対応表（ハッシュ表）を作り、
--            大きい側を流しながら突き合わせる。大きい集合同士をまとめて結合するときに強い。
--            ハッシュ表が work_mem（1つの処理に使ってよいメモリの上限）に収まらないと
--            複数回に分けて処理され、その時点で急に遅くなる。
-- Merge Join: 両側を同じキーで並べ替えてから、並べて突き合わせる。
--            既にインデックス順で取れているなら、並べ替えが要らないので強い。
-- Nested Loop: 外側の行ごとに内側を検索する。少量の結合やインデックス検索に強い。
--              同じ検索キーが繰り返される場合は Memoize（内側の結果を覚えておいて
--              使い回す仕組み）が効くため、大量の行を結合しても意外に速いことがある。
--
-- まず通常実行で、DBが選ぶ方式を確認する:
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql
--
-- 次に、比較対象以外を無効にして4パターンを明示的に比べる:
--   # Hash Join
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_mergejoin = off" --pre "set enable_nestloop = off"
--
--   # Merge Join
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_nestloop = off"
--
--   # Nested Loop + Memoize
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_mergejoin = off" --pre "set enable_memoize = on"
--
--   # Nested Loop（Memoize なし）
--   pnpm explain labs/week1-explain/04-join-hash-merge.sql --pre "set enable_hashjoin = off" --pre "set enable_mergejoin = off" --pre "set enable_memoize = off"
--
-- enable_* は本番で使う設定ではなく、比較実験のための道具。
-- Planning Time（計画を立てた時間）ではなく Execution Time（実行した時間）を数回測り、
-- 中央値で比べる。通常実行と4パターンを並べると、DBの判断が正しかったかと
-- Memoize の効果を検証できる。
select p.category,
       count(*)                                    as line_count,
       sum(i.quantity)                             as units,
       sum(i.quantity::bigint * i.unit_price_cents) as revenue
from order_items i
join products p on p.id = i.product_id
group by p.category
order by revenue desc;
