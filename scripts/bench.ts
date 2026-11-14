/**
 * 同じクエリを複数回流して、実行時間の分布を出す。
 *
 *   pnpm bench labs/week2-index/01-user-orders.sql
 *   pnpm bench <file> --runs 20 --warmup 3
 *   pnpm bench <file> --pre "set enable_indexscan = off"
 *   pnpm bench <file> --label before   # docs/results/bench.csv に追記して前後比較する
 *
 * 1回だけ測って速い/遅いを判断しない。1回目は、読むブロックがメモリに無ければディスクから読むぶん遅く、
 * 2回目以降は共有バッファかOSのキャッシュに載って速くなる。
 * 共有バッファの4分の1より大きいテーブルの Seq Scan は、共有バッファの一部だけを使い回すので、
 * 読んだブロックは共有バッファにほとんど残らない。その場合に効くのはOSのキャッシュ。
 * どちらも本番で起きる状態なので、「温まった状態の中央値」と「1回目」の両方を見る。
 */
import { readFile, appendFile, mkdir } from "node:fs/promises";
import path from "node:path";
import { pool } from "../server/db.ts";

const argv = process.argv.slice(2);
let file: string | undefined;
let sql: string | undefined;
let runs = 10;
let warmup = 2;
let label: string | undefined;
const pre: string[] = [];

for (let i = 0; i < argv.length; i++) {
  const arg = argv[i]!;
  if (arg === "--runs") runs = Number(argv[++i]);
  else if (arg === "--warmup") warmup = Number(argv[++i]);
  else if (arg === "--label") label = argv[++i];
  else if (arg === "--pre") pre.push(argv[++i]!);
  else if (arg === "-c") sql = argv[++i];
  else if (!arg.startsWith("--") && !file && !sql) file = arg;
}

if (!file && !sql) {
  console.error('usage: pnpm bench <file.sql> | -c "<sql>" [--runs N] [--warmup N] [--label name]');
  process.exit(1);
}

const query = (sql ?? (await readFile(file!, "utf8"))).trim().replace(/;\s*$/, "");
const client = await pool.connect();
for (const statement of pre) {
  await client.query(statement);
  console.log(`pre: ${statement}`);
}

const timings: number[] = [];
let rowCount = 0;
let firstRun = 0;

for (let i = 0; i < warmup + runs; i++) {
  const started = performance.now();
  const result = await client.query(query);
  const elapsed = performance.now() - started;
  rowCount = result.rowCount ?? 0;
  if (i === 0) firstRun = elapsed;
  if (i >= warmup) timings.push(elapsed);
}

timings.sort((a, b) => a - b);
const pick = (p: number) => timings[Math.min(timings.length - 1, Math.floor(timings.length * p))]!;
const stats = {
  label: label ?? "-",
  rows: rowCount,
  cold_1st: +firstRun.toFixed(1),
  min: +timings[0]!.toFixed(1),
  p50: +pick(0.5).toFixed(1),
  p95: +pick(0.95).toFixed(1),
  max: +timings.at(-1)!.toFixed(1),
};

console.log(`\n${file ?? "-c"}  (warmup=${warmup} runs=${runs})`);
console.table([stats]);

if (label) {
  const dir = path.resolve(import.meta.dirname, "..", "docs", "results");
  await mkdir(dir, { recursive: true });
  const csv = path.join(dir, "bench.csv");
  const row = [
    new Date().toISOString(),
    label,
    (file ?? "-c").replace(/,/g, " "),
    stats.rows,
    stats.cold_1st,
    stats.min,
    stats.p50,
    stats.p95,
    stats.max,
  ].join(",");
  await appendFile(csv, `${row}\n`);
  console.log(`appended: ${path.relative(process.cwd(), csv)}`);
}

client.release();
await pool.end();
