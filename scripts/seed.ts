/**
 * 100万件規模のテストデータを投入する。
 *
 *   pnpm seed              # 注文100万件（既定）
 *   ORDERS=50000 pnpm seed # 小さく試す
 *
 * データはわざと偏らせている。均一乱数で作ったデータは、どんなクエリでも
 * プランナの推定が当たってしまい、「推定行数と実際の行数がずれる」という
 * 一番大事な現象が観察できないため。
 *   - ユーザーごとの注文数: べき乗分布（一部のユーザーに注文が集中する）
 *   - 商品の売れ方: べき乗分布（売れ筋とロングテール）
 *   - 注文日時: 直近に寄せる
 *   - ステータス: paidが7割
 */
import { pool } from "../server/db.ts";

const ORDERS = Number(process.env.ORDERS ?? 1_000_000);
const USERS = Number(process.env.USERS ?? Math.max(1_000, Math.round(ORDERS / 10)));
const PRODUCTS = Number(process.env.PRODUCTS ?? 5_000);

const client = await pool.connect();

async function step(label: string, sql: string, params: unknown[] = []): Promise<void> {
  const started = performance.now();
  const result = await client.query(sql, params);
  const elapsed = ((performance.now() - started) / 1000).toFixed(1);
  const rows = result.rowCount ?? 0;
  console.log(`  ${label.padEnd(28)} ${elapsed.padStart(6)}s  ${rows ? `${rows} rows` : ""}`);
}

console.log(`seeding: orders=${ORDERS} users=${USERS} products=${PRODUCTS}`);
const wholeStarted = performance.now();

// このセッションだけの設定。
// synchronous_commit=off にすると、COMMIT時にWALのディスク書き込み完了を待たなくなる。
// クラッシュ時に直近のコミットが失われうるが、失われて困らないシードでは有効な手段。
// work_mem を上げるのは、この後の大きなソートとハッシュをディスクに落とさないため。
// アプリ用の statement_timeout（30秒）はここでは邪魔になる。
// 明細200万行のINSERTでは、行ごとに外部キーの存在確認（親行への FOR KEY SHARE）が
// 走るため、1文で数十秒かかる。バルクロードはアプリのタイムアウトとは別の基準で扱う。
await client.query("set statement_timeout = 0");
await client.query("set synchronous_commit = off");
await client.query("set work_mem = '128MB'");
await client.query("set maintenance_work_mem = '256MB'");

// truncate ... restart identity で、IDが必ず1から振られる状態にする。
// この後の明細生成が「注文IDは1..Nの連番」という前提を使うため。
// delete と違い truncate はテーブルファイルを丸ごと切り詰めるので速いが、
// 行単位のトリガは発火せず、実行中は対象テーブルへの排他ロックを取る。
await step(
  "truncate",
  `truncate order_status_history, payments, order_items, orders, inventory, products, users
   restart identity cascade`,
);

// --- users -----------------------------------------------------------------
await step(
  "users",
  `insert into users (email, display_name, created_at, updated_at, deleted_at)
   select
     'user' || g || '@example.test',
     'ユーザー' || g,
     now() - (random() * 900) * interval '1 day',
     now(),
     -- 1%は退会済み。論理削除された行が検索条件から漏れていないかを試す材料
     case when random() < 0.01 then now() - (random() * 30) * interval '1 day' end
   from generate_series(1, $1) g`,
  [USERS],
);

// --- products --------------------------------------------------------------
await step(
  "products",
  `insert into products (sku, name, category, price_cents, status, created_at, updated_at)
   select
     'SKU-' || lpad(g::text, 7, '0'),
     (array['ワイヤレス','折りたたみ','静音','防水','大容量','軽量','高速','コンパクト'])[1 + (g % 8)]
       || (array['キーボード','マウス','スピーカー','ヘッドホン','ケーブル','スタンド','バッテリー','ハブ'])[1 + (g % 8)]
       || ' ' || (array['Pro','Lite','Max','Mini','Plus','Air'])[1 + (g % 6)]
       || ' v' || (1 + g % 9),
     -- カテゴリは10種類しかない。カラムの値の種類が少ないと、条件を付けても
     -- 行がほとんど絞れず、インデックスがあっても使われない（week2で確認する）
     (array['keyboard','mouse','audio','cable','stand','battery','hub','display','storage','misc'])[1 + (g % 10)],
     100 + (g * 37 % 49_900),
     case when random() < 0.05 then 'archived' else 'active' end,
     now() - (random() * 900) * interval '1 day',
     now()
   from generate_series(1, $1) g`,
  [PRODUCTS],
);

await step(
  "inventory",
  `insert into inventory (product_id, quantity, reserved)
   select
     id,
     -- 2%は在庫僅少。week3の在庫競合はこの商品を使う
     case when random() < 0.02 then 3 + floor(random() * 8)::int
          else 50 + floor(random() * 500)::int end,
     0
   from products`,
);

// --- orders / order_items --------------------------------------------------
// 明細を先に一時テーブルへ作り、そこから合計金額を計算してから注文を入れる。
// 注文を入れてから UPDATE orders SET total_cents = ... とすると、100万行を
// 更新することになり、MVCCの仕組み上100万件の不要バージョンが残る（＝肥大化）。
// 順番を変えるだけでこれを避けられる。
await step(
  "tmp: orders",
  // 一時テーブルはセッションに紐づく。このスクリプトは1本のコネクションを
  // 掴んだまま最後まで動かすので、途中の全ステップから見える
  `create temp table orders_tmp as
   select
     -- 注文日時の順に番号を振る。実サービスと同じく「IDの順＝時系列の順」にしたい。
     -- この相関があるかどうかで、日付範囲検索のコストが大きく変わる（week2のBRINで扱う）
     row_number() over (order by ordered_at) as order_no,
     user_id, status, ordered_at
   from (
     select
       -- power(random(), 2) で小さい値に偏らせる。ID若いユーザーほど注文が多い＝ヘビーユーザー
       1 + floor(power(random(), 2) * $1)::bigint as user_id,
       case
         when r < 0.70 then 'paid'
         when r < 0.85 then 'shipped'
         when r < 0.95 then 'pending'
         else 'cancelled'
       end as status,
       now() - (power(random(), 2) * 730) * interval '1 day' as ordered_at
     from (select random() as r from generate_series(1, $2)) s
   ) x`,
  [USERS, ORDERS],
);

await step(
  "tmp: order_items",
  `create temp table lines_tmp as
   with raw as (
     select
       o.order_no,
       -- power(random(), 3) で売れ筋商品に強く偏らせる
       1 + floor(power(random(), 3) * $1)::bigint as product_id,
       1 + floor(random() * 3)::int as quantity
     from orders_tmp o,
          -- 明細数は1〜3件。ここで o.order_no を使って外側の行に依存させるのが重要。
          -- generate_series(1, 1 + floor(random()*3)) のように外側を参照しない式にすると、
          -- プランナが「どの行でも同じ結果」とみなして1回だけ評価し、
          -- 全注文が同じ明細数（＝1件）になることがある。実際にそれで踏んだ。
          lateral generate_series(1, 1 + ((o.order_no * 2654435761) % 3)::int)
   ),
   dedup as (
     -- 同じ注文に同じ商品が2行入ると unique 制約に当たるので、ここで潰す
     select distinct on (order_no, product_id) order_no, product_id, quantity from raw
   )
   select
     d.order_no,
     row_number() over (partition by d.order_no order by d.product_id) as line_no,
     d.product_id,
     d.quantity,
     p.price_cents as unit_price_cents
   from dedup d
   join products p on p.id = d.product_id`,
  [PRODUCTS],
);

await step(
  "orders",
  `insert into orders (user_id, status, total_cents, ordered_at, updated_at)
   select t.user_id, t.status, coalesce(l.total, 0), t.ordered_at, t.ordered_at
   from orders_tmp t
   left join (
     select order_no, sum(quantity::bigint * unit_price_cents) as total
     from lines_tmp group by order_no
   ) l on l.order_no = t.order_no
   -- order_no の順に入れることで、採番されるIDが order_no と一致する
   order by t.order_no`,
);

// 前提（IDが1..Nの連番になっていること）が崩れていないか確認する。
// 崩れたまま明細を入れると、存在しない注文を参照して外部キー違反になるか、
// 最悪の場合は別の注文にぶら下がる
const check = await client.query<{ max_id: number; count: number }>(
  "select coalesce(max(id), 0) as max_id, count(*)::bigint as count from orders",
);
const { max_id, count } = check.rows[0]!;
if (max_id !== count || count !== ORDERS) {
  throw new Error(`order id assumption broken: max_id=${max_id} count=${count} expected=${ORDERS}`);
}

await step(
  "order_items",
  `insert into order_items (order_id, line_no, product_id, quantity, unit_price_cents)
   select order_no, line_no, product_id, quantity, unit_price_cents from lines_tmp`,
);

// --- payments / history ----------------------------------------------------
await step(
  "payments",
  `insert into payments (order_id, amount_cents, status, idempotency_key, created_at, updated_at)
   select
     o.id, o.total_cents, 'captured', 'seed-' || o.id,
     o.ordered_at + interval '3 minutes', o.ordered_at + interval '3 minutes'
   from orders o
   where o.status in ('paid', 'shipped') and o.total_cents > 0`,
);

await step(
  "payments (failed)",
  `insert into payments (order_id, amount_cents, status, idempotency_key, created_at, updated_at)
   select
     o.id, o.total_cents, 'failed', 'seed-failed-' || o.id,
     o.ordered_at + interval '2 minutes', o.ordered_at + interval '2 minutes'
   from orders o
   -- 失敗した支払いは payments_order_active_key（部分インデックス）の対象外なので、
   -- 同じ注文に対して何件でも残せる
   where o.status = 'cancelled' and o.total_cents > 0 and random() < 0.3`,
);

await step(
  "order_status_history",
  `insert into order_status_history (order_id, from_status, to_status, reason, changed_at)
   select o.id, 'pending', o.status, 'seed', o.ordered_at + interval '5 minutes'
   from orders o
   where o.status <> 'pending'`,
);

// 一時テーブルはセッションが終われば消えるが、コネクションをプールへ返す前に
// 明示的に落としておく（使い回された次の処理から見えないようにする）
await client.query("drop table if exists lines_tmp, orders_tmp");

// --- 統計情報 --------------------------------------------------------------
// ANALYZE を忘れると、プランナは古い（あるいは空の）統計で計画を立てる。
// 大量投入の直後に「なぜかSeq Scanになる」の主因はだいたいこれ。
// 自動VACUUMも走るが、投入直後に測るなら自分で流したほうが確実。
await step("vacuum analyze", "vacuum analyze");

console.log(`done in ${((performance.now() - wholeStarted) / 1000).toFixed(1)}s`);

const summary = await client.query<{ table: string; rows: number; size: string }>(`
  select relname as table,
         n_live_tup as rows,
         pg_size_pretty(pg_total_relation_size(relid)) as size
  from pg_stat_user_tables
  order by n_live_tup desc
`);
console.table(summary.rows);

client.release();
await pool.end();
