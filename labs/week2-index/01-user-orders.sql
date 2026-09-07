-- 「あるユーザーの注文履歴を新しい順に20件」。APIで一番よく叩かれる形のクエリ。
--
-- この回でやること: インデックスを1本足して、足す前と後で速さと実行計画を比べる。
-- 実行計画（DBがそのSQLをどう処理したかの記録）の読み方は week1 でやった。
--
-- 手順。前を測ってからでないと、どれだけ良くなったかを言えない:
--   pnpm bench   labs/week2-index/01-user-orders.sql --label before
--   pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-before
--   ./scripts/psql.sh labs/week2-index/indexes-add.sql
--   pnpm bench   labs/week2-index/01-user-orders.sql --label after
--   pnpm explain labs/week2-index/01-user-orders.sql --save week2-01-after
--
-- 実行前に予想する:
--   - 今（インデックス無し）の実行計画はどんな形か。何ブロック読むか
--   - インデックスを足したあと、読むブロック数（Buffers）はどれくらい減るか
--
-- user_id = 42 は注文がとても多いユーザー（シードでわざと偏らせてある）。
-- 注文の少ないユーザー（例: 99000）でも試すこと。同じSQLでも、該当する行の数が
-- 違えばDBは別の計画を選ぶことがある。「同じ画面なのに人によって遅い」の正体がこれ。
--
-- 列順の実験:
--   (user_id, ordered_at desc) と、逆順の (ordered_at desc, user_id) の両方を作って比べる。
--   逆順はこのクエリには効かない。インデックスは先頭の列で絞れて初めて役に立つのに、
--   このクエリには ordered_at を絞る条件が無いので、先頭列で入口を決められず、
--   端から端まで舐めることになる。電話帳が名字順なのに、名前だけで探すようなもの。
select o.id, o.status, o.total_cents, o.ordered_at
from orders o
where o.user_id = 42
order by o.ordered_at desc, o.id desc
limit 20;
