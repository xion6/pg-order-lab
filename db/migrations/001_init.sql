-- 注文管理の中核スキーマ。
--
-- ここに書かれているインデックスは「制約を成立させるために必要なもの」だけに絞っている。
-- 検索を速くするためのインデックスは、week2で自分で測って足す（labs/week2-index）。
-- 最初から全部貼ってあると、遅いクエリを観察する題材が消えてしまうため。

-- migrate:up

-- ---------------------------------------------------------------------------
-- 拡張
-- ---------------------------------------------------------------------------
-- pg_stat_statements: クエリごとの累積実行時間・呼び出し回数。
-- 「体感で遅いクエリ」ではなく「実際に時間を使っているクエリ」を選ぶために使う。
create extension if not exists pg_stat_statements;


-- ---------------------------------------------------------------------------
-- users
-- ---------------------------------------------------------------------------
create table users (
  id           bigint      generated always as identity primary key,
  email        text        not null,
  display_name text        not null,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  -- 論理削除。退会後も注文履歴は残す必要があるので、行そのものは消さない
  deleted_at   timestamptz
);

-- メールの一意性は「生きている行の中でだけ」成立させたい。
-- 全行に unique を張ると、退会したユーザーが同じメールで再登録できなくなる。
-- 部分インデックスにすることで、deleted_at が入った行は一意制約の対象から外れる。
-- 大文字小文字を区別しないため lower() の式インデックスにしている
-- （このためログイン検索も lower(email) = lower($1) で書かないとインデックスが効かない）。
create unique index users_email_active_key on users (lower(email)) where deleted_at is null;


-- ---------------------------------------------------------------------------
-- products
-- ---------------------------------------------------------------------------
create table products (
  id          bigint      generated always as identity primary key,
  sku         text        not null,
  name        text        not null,
  category    text        not null,
  -- 金額は「円」を integer で持つ。float は丸め誤差が出るため使わない。
  -- numeric でもよいが、集計時の速度と型の単純さを優先した（ADR-0002）。
  price_cents integer     not null check (price_cents > 0),
  status      text        not null default 'active'
                          check (status in ('active', 'archived')),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  deleted_at  timestamptz
);

create unique index products_sku_key on products (sku) where deleted_at is null;


-- ---------------------------------------------------------------------------
-- inventory
-- ---------------------------------------------------------------------------
-- 在庫を products と分けている理由:
--   1. 更新頻度が違う。在庫は注文のたびに UPDATE されるが、商品名や価格はほぼ変わらない。
--      同じ行に入れると、在庫更新のたびに商品行の新バージョンが作られ（MVCC）、
--      商品検索用インデックスの更新コストまで毎回払うことになる。
--   2. ロックの範囲を在庫だけに閉じ込められる。
create table inventory (
  product_id bigint      primary key references products (id),
  -- 実在庫。マイナスにしないことをDB側で保証する。
  -- アプリのバグや同時実行の抜けがあっても、この check が最後の砦になる
  quantity   integer     not null check (quantity >= 0),
  -- 引当済み（注文されたが未出荷）
  reserved   integer     not null default 0 check (reserved >= 0),
  updated_at timestamptz not null default now(),
  constraint inventory_reserved_within_quantity check (reserved <= quantity)
);


-- ---------------------------------------------------------------------------
-- orders
-- ---------------------------------------------------------------------------
create table orders (
  id          bigint      generated always as identity primary key,
  user_id     bigint      not null references users (id),
  status      text        not null
                          check (status in ('pending', 'paid', 'shipped', 'cancelled')),
  -- 明細から計算できる冗長カラム。一覧画面で毎回 order_items を集計すると遅いので非正規化する。
  -- 整合性はアプリのトランザクションと、week4で追加するトリガのどちらで守るかを検討する
  total_cents bigint      not null default 0 check (total_cents >= 0),
  ordered_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  -- 楽観ロック用。更新のたびに +1 し、UPDATE ... WHERE version = $n で競合を検出する
  version     integer     not null default 0
);


-- ---------------------------------------------------------------------------
-- order_items
-- ---------------------------------------------------------------------------
create table order_items (
  order_id         bigint  not null references orders (id) on delete cascade,
  -- 明細番号。サロゲートキーを足すより (order_id, line_no) の複合キーのほうが、
  -- 「注文に紐づく明細」という所有関係がそのままキーに出る
  line_no          integer not null,
  product_id       bigint  not null references products (id),
  quantity         integer not null check (quantity > 0),
  -- 注文時点の価格のスナップショット。products.price_cents を参照すると、
  -- 値上げした瞬間に過去の注文金額が変わってしまう
  unit_price_cents integer not null check (unit_price_cents > 0),
  primary key (order_id, line_no)
);

-- 同じ注文に同じ商品を2行入れない（数量にまとめる）
create unique index order_items_order_product_key on order_items (order_id, product_id);


-- ---------------------------------------------------------------------------
-- payments
-- ---------------------------------------------------------------------------
create table payments (
  id              bigint      generated always as identity primary key,
  order_id        bigint      not null references orders (id),
  amount_cents    bigint      not null check (amount_cents > 0),
  status          text        not null
                              check (status in ('authorized', 'captured', 'failed', 'refunded')),
  -- 二重決済を防ぐための冪等キー。リトライされた同じリクエストは
  -- 「重複エラー」として弾き、アプリ側でそれを成功として扱う
  idempotency_key text        not null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create unique index payments_idempotency_key on payments (idempotency_key);

-- 1つの注文に対して有効な支払いは同時に1件だけ。失敗・返金済みは対象外にしたいので部分インデックス
create unique index payments_order_active_key
  on payments (order_id)
  where status in ('authorized', 'captured');


-- ---------------------------------------------------------------------------
-- order_status_history
-- ---------------------------------------------------------------------------
-- 「いつ誰が状態を変えたか」を追えるようにする。orders.status を上書きするだけだと
-- 障害調査で「いつ pending から paid になったのか」が永久に分からなくなる
create table order_status_history (
  id          bigint      generated always as identity primary key,
  order_id    bigint      not null references orders (id) on delete cascade,
  -- 初回記録では変更前の状態がないため、from_status の null は許可する。
  from_status text        check (from_status in ('pending', 'paid', 'shipped', 'cancelled')),
  to_status   text        not null
                          check (to_status in ('pending', 'paid', 'shipped', 'cancelled')),
  reason      text,
  changed_at  timestamptz not null default now()
);


-- migrate:down
-- 初期スキーマのロールバックは全データを失う。開発用DB以外では実行しないこと。
drop table if exists
  order_status_history,
  payments,
  order_items,
  inventory,
  orders,
  products,
  users;

drop extension if exists pg_stat_statements;
