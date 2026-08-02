-- week2で追加したインデックスを全部消して、最初の状態に戻す。
--   ./scripts/psql.sh labs/week2-index/indexes-drop.sql
--
-- 制約のためのインデックス（主キー、一意制約）は消さない。消すと正しさが壊れる。
drop index if exists idx_orders_user_ordered_at;
drop index if exists idx_orders_ordered_at_user;
drop index if exists idx_orders_user_at_covering;
drop index if exists idx_orders_pending_old;
drop index if exists idx_order_items_product;
drop index if exists idx_payments_order;
drop index if exists idx_order_status_history_order;
drop index if exists idx_products_name_trgm;
drop index if exists idx_orders_ordered_at_brin;

\di+
