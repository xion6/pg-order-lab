/**
 * APIに同時注文を投げて、レイテンシと失敗の内訳を見る。
 *
 *   pnpm start                 # 別ターミナルでAPIを起動しておく
 *   pnpm load                  # 既定: 同時20、合計200リクエスト
 *   CONCURRENCY=50 TOTAL=500 pnpm load
 *   SCARCE=1 pnpm load         # 在庫僅少の商品に集中させて競合を起こす
 *
 * 見るもの:
 *   - p95がp50から大きく離れていないか（離れていればどこかで待っている）
 *   - 409（在庫不足）と500（想定外）の区別。500が出たらそれはバグ
 *   - retries が増えているか（デッドロックや直列化失敗が起きている）
 *   - 実行中に別ターミナルで `pnpm stats locks` を叩き、待ちが発生しているか見る
 */
import { pool } from "../server/db.ts";

const BASE = process.env.API_URL ?? "http://localhost:3000";
const CONCURRENCY = Number(process.env.CONCURRENCY ?? 20);
const TOTAL = Number(process.env.TOTAL ?? 200);
const SCARCE = process.env.SCARCE === "1";

// 注文に使う商品を選ぶ。SCARCE=1 なら在庫の少ない商品だけを使い、競合を強める。
// 販売停止（archived）と削除済みは除く。混ざると409だらけになって、
// 測りたい「在庫競合による409」と区別が付かなくなる
const { rows: productRows } = await pool.query<{ id: number }>(
  `select i.product_id as id
   from inventory i
   join products p on p.id = i.product_id
   where p.status = 'active' and p.deleted_at is null
   order by ${SCARCE ? "i.quantity - i.reserved asc" : "random()"}
   limit ${SCARCE ? 5 : 100}`,
);
const products = productRows.map((r) => r.id);
const { rows: userRows } = await pool.query<{ id: number }>(
  "select id from users where deleted_at is null limit 500",
);
const users = userRows.map((r) => r.id);

console.log(
  `POST ${BASE}/orders  同時=${CONCURRENCY} 合計=${TOTAL} 商品=${products.length}種 ${
    SCARCE ? "(在庫僅少に集中)" : ""
  }`,
);

const latencies: number[] = [];
const status = new Map<string, number>();
let retries = 0;
let done = 0;

const bump = (key: string) => status.set(key, (status.get(key) ?? 0) + 1);

async function once(): Promise<void> {
  const items = Array.from({ length: 1 + Math.floor(Math.random() * 2) }, () => ({
    productId: products[Math.floor(Math.random() * products.length)]!,
    quantity: 1,
  }));
  const body = { userId: users[Math.floor(Math.random() * users.length)]!, items };

  const started = performance.now();
  try {
    const response = await fetch(`${BASE}/orders`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    });
    latencies.push(performance.now() - started);
    const json = (await response.json()) as { retries?: number; error?: string };
    retries += json.retries ?? 0;
    bump(response.status === 201 ? "201 created" : `${response.status} ${json.error ?? ""}`.trim());
  } catch (error) {
    latencies.push(performance.now() - started);
    bump(`fetch失敗: ${(error as Error).message}`);
  }
}

const started = performance.now();
// 同時実行数を CONCURRENCY で頭打ちにする。全部一斉に投げると、
// 測っているのがサーバの性能なのかクライアント側の詰まりなのか分からなくなる
await Promise.all(
  Array.from({ length: CONCURRENCY }, async () => {
    while (done < TOTAL) {
      done += 1;
      await once();
    }
  }),
);
const elapsed = (performance.now() - started) / 1000;

latencies.sort((a, b) => a - b);
const at = (p: number) => latencies[Math.min(latencies.length - 1, Math.floor(latencies.length * p))]!;

console.log(`\n${TOTAL}件 / ${elapsed.toFixed(1)}s = ${(TOTAL / elapsed).toFixed(0)} req/s`);
console.table([
  {
    p50: +at(0.5).toFixed(1),
    p90: +at(0.9).toFixed(1),
    p95: +at(0.95).toFixed(1),
    p99: +at(0.99).toFixed(1),
    max: +latencies.at(-1)!.toFixed(1),
    retries,
  },
]);
console.table([...status.entries()].map(([result, count]) => ({ result, count })));

// 在庫が負になっていないことを確認する。ここが崩れていたら実装が間違っている
const { rows: check } = await pool.query<{ bad: number }>(
  "select count(*)::int as bad from inventory where quantity < 0 or reserved > quantity",
);
console.log(
  check[0]!.bad === 0
    ? "在庫の整合性: OK（quantity >= 0 かつ reserved <= quantity）"
    : `在庫の整合性: 壊れている行が ${check[0]!.bad} 件ある`,
);

await pool.end();
