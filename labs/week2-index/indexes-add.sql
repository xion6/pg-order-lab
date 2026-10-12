-- week2で検討するインデックス一式。
--   ./scripts/psql.sh labs/week2-index/indexes-add.sql
--
-- 一度に全部作らないこと。1つ足して測る、を繰り返す。
-- まとめて作ると「どれが効いたのか」が分からなくなる。
-- 実際の運用でも、効果の分からないインデックスは削除の判断ができず残り続ける。

\timing on

-- [01] ユーザーの注文履歴。等値（=）で絞る user_id を左、並び替えに使う ordered_at を右。
-- id を最後に足しているのは、同じ時刻の注文が複数あってもページングがずれないようにするため。
-- 「前回の最後の行より後」を条件にして次のページを取る方式（キーセットページング）の
-- 条件 (ordered_at, id) < (?, ?) が、そのままこのインデックスの並び順に乗る。
create index if not exists idx_orders_user_ordered_at
  on orders (user_id, ordered_at desc, id desc);

-- [01の比較用] 列順を逆にしたもの。作って比べたら削除する。
-- create index if not exists idx_orders_ordered_at_user
--   on orders (ordered_at desc, user_id);

-- [02] カバリング。total_cents と status を持ち運んで、テーブル本体の読み取りを消す。
-- 01 と役割が重なるので、両方は要らない。どちらを残すかを測って決める
-- create index if not exists idx_orders_user_at_covering
--   on orders (user_id, ordered_at desc) include (total_cents, status);

-- [03] 未処理注文の督促バッチ用。全体の約10%しか入らない
create index if not exists idx_orders_pending_old
  on orders (ordered_at)
  where status = 'pending';

-- [結合] order_items から products への外部キー（別の表の行を指す列）に対応するインデックス。
-- 「商品から注文明細を引く」クエリだけでなく、products の行を削除・更新するときにも効く。
-- 外部キーの参照元にインデックスが無いと、親を1行消すたびに子テーブルの全件走査が走る。
-- これは自動では作られないので、外部キーを張ったら参照元にインデックスが要るか毎回考える。
create index if not exists idx_order_items_product
  on order_items (product_id);

-- [結合] 注文から支払いを引く。payments には「有効な（authorized か captured の）支払いは注文ごとに1件」を守るための
-- 部分一意インデックス（where 付きの一意制約）しか無く、
-- 失敗・返金済みを含めて全部引くクエリには使えない
create index if not exists idx_payments_order
  on payments (order_id);

-- [履歴] 注文の状態遷移を時系列で引く
create index if not exists idx_order_status_history_order
  on order_status_history (order_id, changed_at);

\timing off

-- 作った直後は統計が無いので、必要ならANALYZEする（インデックス作成時に基本的な統計は取られる）
analyze orders;

\di+ idx_*
