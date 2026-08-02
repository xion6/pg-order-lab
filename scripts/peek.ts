/**
 * データを目視するための覗き見ツール。
 *
 *   pnpm peek                      # 全テーブルの件数と先頭数行
 *   pnpm peek orders               # orders を20行
 *   pnpm peek orders 5             # orders を5行
 *   pnpm peek orders --where "user_id = 42"
 *   pnpm peek order 483920         # 注文1件を、明細・支払い・履歴まとめて
 *   pnpm peek user 42              # ユーザー1人と、その注文
 *
 * SQLを書いて確認するほどでもない「とりあえず中身を見たい」用。
 * 本格的に見るなら `pnpm sql` で psql に入る。
 *
 * 注意: テーブル名と --where の中身は、そのままSQLに埋め込んでいる。
 * 自分で打ち込む前提のローカル用ツールだからで、この書き方をアプリ側に持ち込まない
 * （アプリでは必ずプレースホルダ $1 を使う。server/ 側は全部そうしている）。
 */
import { pool } from "../server/db.ts";

const TABLES = [
  "users",
  "products",
  "inventory",
  "orders",
  "order_items",
  "payments",
  "order_status_history",
];

const argv = process.argv.slice(2);
const target = argv[0];
const whereIndex = argv.indexOf("--where");
const where = whereIndex >= 0 ? argv[whereIndex + 1] : undefined;
const limit = Number(argv[1]) || 20;

/** 長い値は切り詰める。console.table の桁が崩れて読めなくなるため。 */
function shorten(rows: Record<string, unknown>[]): Record<string, unknown>[] {
  return rows.map((row) =>
    Object.fromEntries(
      Object.entries(row).map(([key, value]) => {
        if (value instanceof Date) return [key, value.toISOString().slice(0, 19).replace("T", " ")];
        if (typeof value === "string" && value.length > 32) return [key, `${value.slice(0, 30)}…`];
        return [key, value];
      }),
    ),
  );
}

async function show(title: string, sql: string, params: unknown[] = []): Promise<void> {
  const { rows } = await pool.query(sql, params);
  console.log(`\n== ${title}  (${rows.length}件)`);
  if (rows.length === 0) console.log("(なし)");
  else console.table(shorten(rows));
}

if (!target) {
  // 全体像。まず「どのテーブルに何件あるか」を見る
  const { rows } = await pool.query(`
    select relname as table, n_live_tup as rows,
           pg_size_pretty(pg_total_relation_size(relid)) as size
    from pg_stat_user_tables order by n_live_tup desc`);
  console.log("== テーブル一覧");
  console.table(rows);

  for (const table of TABLES) {
    await show(table, `select * from ${table} order by 1 limit 3`);
  }
} else if (target === "order") {
  const id = Number(argv[1]);
  await show(
    "注文",
    `select o.*, u.email, u.display_name
     from orders o join users u on u.id = o.user_id where o.id = $1`,
    [id],
  );
  await show(
    "明細",
    `select i.line_no, i.product_id, p.name, i.quantity, i.unit_price_cents,
            i.quantity * i.unit_price_cents as subtotal
     from order_items i join products p on p.id = i.product_id
     where i.order_id = $1 order by i.line_no`,
    [id],
  );
  await show("支払い", "select * from payments where order_id = $1 order by id", [id]);
  await show(
    "状態の履歴",
    "select * from order_status_history where order_id = $1 order by changed_at",
    [id],
  );
} else if (target === "user") {
  const id = Number(argv[1]);
  await show("ユーザー", "select * from users where id = $1", [id]);
  await show(
    "注文（新しい順）",
    `select id, status, total_cents, ordered_at from orders
     where user_id = $1 order by ordered_at desc limit 20`,
    [id],
  );
  await show(
    "集計",
    `select status, count(*) as 件数, sum(total_cents) as 合計
     from orders where user_id = $1 group by status order by 件数 desc`,
    [id],
  );
} else if (TABLES.includes(target)) {
  await show(
    target,
    `select * from ${target} ${where ? `where ${where}` : ""} order by 1 desc limit ${limit}`,
  );
} else {
  console.error(`知らない対象: ${target}\n使えるもの: ${TABLES.join(", ")}, order <id>, user <id>`);
  process.exitCode = 1;
}

await pool.end();
