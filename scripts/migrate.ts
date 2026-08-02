import { readdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { pool, withTransaction } from "../server/db.ts";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const migrationsDir = path.join(root, "db", "migrations");

await pool.query(`
  create table if not exists schema_migrations (
    filename   text        primary key,
    applied_at timestamptz not null default now()
  )
`);

const applied = new Set(
  (await pool.query<{ filename: string }>("select filename from schema_migrations")).rows.map(
    (row) => row.filename,
  ),
);

const files = (await readdir(migrationsDir)).filter((f) => f.endsWith(".sql")).sort();

let count = 0;
for (const filename of files) {
  if (applied.has(filename)) continue;

  const sql = await readFile(path.join(migrationsDir, filename), "utf8");
  // マイグレーション本体と適用記録を同一トランザクションに入れる。
  // PostgreSQLはDDLもトランザクションに入るので、途中で失敗したものが
  // 「適用済み」として記録に残ることがない。
  // ただし create index concurrently のようにトランザクション内で使えないものもある。
  // その場合は専用のマイグレーション手順が要る（labs/week4-design で扱う）。
  const started = performance.now();
  await withTransaction(async (client) => {
    await client.query(sql);
    await client.query("insert into schema_migrations (filename) values ($1)", [filename]);
  });
  console.log(`applied ${filename} (${(performance.now() - started).toFixed(0)}ms)`);
  count += 1;
}

if (count === 0) console.log("no pending migrations");

await pool.end();
