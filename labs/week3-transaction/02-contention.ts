/**
 * 同時注文による在庫の競合（同じ行を同時に更新すること）を再現し、4つの実装を比べる。
 *
 *   node labs/week3-transaction/02-contention.ts
 *   CONCURRENCY=50 STOCK=10 node labs/week3-transaction/02-contention.ts
 *
 * 在庫10個の商品に、同時に50人が1個ずつ注文する。
 * 正しい実装なら「10件成功、40件在庫切れ、最終在庫0」になる。
 *
 * 比べる実装:
 *   naive     読んでから書く。ロックを取らない（よくある実装）
 *   forUpdate select ... for update で行を押さえてから判定する（悲観ロック。先に押さえる方式）
 *   atomic    1文のUPDATEに条件を埋め込む（ロックを明示しない）
 *   serial    分離レベルを Serializable（1つずつ順に実行したのと同じ結果をDBが保証する、
 *             いちばん厳しい設定）にして、失敗したら再試行する
 *
 * 実行前に予想する: 4つのうち、在庫を売り越す（成功件数が在庫より多くなる）のはどれか。
 */
import { pool, withRetry, isRetryable } from "../../server/db.ts";
import { log, section, resetInventory } from "./lib.ts";

const PRODUCT = 1;
const STOCK = Number(process.env.STOCK ?? 10);
const CONCURRENCY = Number(process.env.CONCURRENCY ?? 50);

type Outcome = { ok: boolean; reason?: string; retries?: number };

/** 実装1: ロックを取らずに読んで、計算して、書く。 */
async function naive(): Promise<Outcome> {
  const client = await pool.connect();
  try {
    await client.query("begin");
    const { rows } = await client.query<{ quantity: number }>(
      "select quantity from inventory where product_id = $1",
      [PRODUCT],
    );
    const quantity = rows[0]!.quantity;
    if (quantity < 1) {
      await client.query("rollback");
      return { ok: false, reason: "在庫なし" };
    }
    // 読んでから書くまでの間に、他のトランザクションが同じ値を読んでいる。
    // どちらも「1個減らした値」を書くので、片方の減算が消える
    await client.query("update inventory set quantity = $2 where product_id = $1", [
      PRODUCT,
      quantity - 1,
    ]);
    await client.query("commit");
    return { ok: true };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    return { ok: false, reason: (error as { code?: string }).code ?? "error" };
  } finally {
    client.release();
  }
}

/** 実装2: 行ロックを取ってから判定する（悲観ロック）。 */
async function forUpdate(): Promise<Outcome> {
  const client = await pool.connect();
  try {
    await client.query("begin");
    // for update は、同じ行を触ろうとする他のトランザクションを待たせる。
    // 待たされた側は、待ちが解けた時点の「最新の行」を読み直す
    const { rows } = await client.query<{ quantity: number }>(
      "select quantity from inventory where product_id = $1 for update",
      [PRODUCT],
    );
    const quantity = rows[0]!.quantity;
    if (quantity < 1) {
      await client.query("rollback");
      return { ok: false, reason: "在庫なし" };
    }
    await client.query("update inventory set quantity = $2 where product_id = $1", [
      PRODUCT,
      quantity - 1,
    ]);
    await client.query("commit");
    return { ok: true };
  } catch (error) {
    await client.query("rollback").catch(() => {});
    return { ok: false, reason: (error as { code?: string }).code ?? "error" };
  } finally {
    client.release();
  }
}

/** 実装3: 判定と更新を1文にまとめる。 */
async function atomic(): Promise<Outcome> {
  // quantity = quantity - 1 は「今の値」を基準に計算されるので、読んだ値が古くても正しい。
  // where quantity >= 1 が満たされなければ0行更新になり、それが在庫切れの合図になる。
  // 明示的なロックを書かなくても、UPDATEは対象行に排他ロックを取る
  const { rowCount } = await pool.query(
    `update inventory
     set quantity = quantity - 1, updated_at = now()
     where product_id = $1 and quantity >= 1`,
    [PRODUCT],
  );
  return rowCount === 0 ? { ok: false, reason: "在庫なし" } : { ok: true };
}

/** 実装4: Serializable + 再試行。 */
async function serializable(): Promise<Outcome> {
  try {
    const { retries } = await withRetry(
      async () => {
        const client = await pool.connect();
        try {
          await client.query("begin isolation level serializable");
          const { rows } = await client.query<{ quantity: number }>(
            "select quantity from inventory where product_id = $1",
            [PRODUCT],
          );
          const quantity = rows[0]!.quantity;
          if (quantity < 1) {
            await client.query("rollback");
            throw new OutOfStock();
          }
          await client.query("update inventory set quantity = $2 where product_id = $1", [
            PRODUCT,
            quantity - 1,
          ]);
          await client.query("commit");
        } catch (error) {
          await client.query("rollback").catch(() => {});
          throw error;
        } finally {
          client.release();
        }
      },
      { attempts: 20 },
    );
    return { ok: true, retries };
  } catch (error) {
    if (error instanceof OutOfStock) return { ok: false, reason: "在庫なし" };
    if (isRetryable(error)) return { ok: false, reason: "再試行しきれず失敗" };
    return { ok: false, reason: (error as { code?: string }).code ?? "error" };
  }
}

class OutOfStock extends Error {}

async function measure(name: string, fn: () => Promise<Outcome>): Promise<void> {
  await resetInventory(PRODUCT, STOCK);
  const started = performance.now();
  // Promise.all で一斉に投げる。接続プール（使い回す接続の束）の上限(既定10)が
  // そのまま同時実行数の上限になる
  const results = await Promise.all(Array.from({ length: CONCURRENCY }, () => fn()));
  const elapsed = performance.now() - started;

  const ok = results.filter((r) => r.ok).length;
  const retries = results.reduce((sum, r) => sum + (r.retries ?? 0), 0);
  const { rows } = await pool.query<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
  );
  const left = rows[0]!.quantity;
  const sold = STOCK - left;
  const oversold = ok - sold;

  log(
    oversold === 0 && ok === STOCK ? "=" : "!",
    `${name.padEnd(10)} 成功=${String(ok).padStart(3)}  残在庫=${String(left).padStart(3)}  ` +
      `実際に減った数=${String(sold).padStart(3)}  再試行=${String(retries).padStart(3)}  ` +
      `${elapsed.toFixed(0)}ms  ${
        oversold > 0 ? `← 売り越し ${oversold}件` : ok < STOCK ? "← 売れ残り（取りこぼし）" : "OK"
      }`,
  );
}

section(`在庫${STOCK}個の商品に、${CONCURRENCY}件の注文が同時に来る`);
log("=", "「成功件数」と「実際に減った在庫」が一致しない実装は、在庫を売り越している");
console.log();

await measure("naive", naive);
await measure("forUpdate", forUpdate);
await measure("atomic", atomic);
await measure("serial", serializable);

console.log();
log("=", "naive だけが破綻する。読んでから書くまでの間に他が入るため");
log("=", "forUpdate と atomic はどちらも正しい。違いは待ち方と書きやすさ");
log("=", "serial は正しいが、失敗と再試行が増える。競合の多い一点集中の更新には向かない");
log("=", "実際のAPI（server/routes/orders.ts）は forUpdate 方式。複数商品をまとめてロックするため");

await resetInventory(PRODUCT, 100);
await pool.end();
