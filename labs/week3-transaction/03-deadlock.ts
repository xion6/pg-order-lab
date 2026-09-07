/**
 * デッドロックを意図的に起こし、対策の効果を測る。
 *
 *   node labs/week3-transaction/03-deadlock.ts
 *
 * デッドロックは「AがXを持ってYを待ち、BがYを持ってXを待つ」状態。
 * 互いに相手が手放すのを待つので、放っておくと永久に止まる。
 * PostgreSQLは deadlock_timeout（このプロジェクトでは1秒）ごとに検出処理を走らせ、
 * 見つけたら片方を強制的に失敗させる（エラーコード 40P01）。
 * つまりDBは自動で復旧するが、失敗した側のトランザクションは巻き戻る。
 * アプリが再試行しなければ、それはそのままユーザーへのエラーになる。
 *
 * ここでは inventory の product_id = 1（X）と 2（Y）の2行を使う。
 */
import { pool, isRetryable, withRetry } from "../../server/db.ts";
import { openSession, log, section, sleep, resetInventory } from "./lib.ts";

const X = 1;
const Y = 2;

async function deadlockCount(): Promise<number> {
  const { rows } = await pool.query<{ deadlocks: number }>(
    "select deadlocks from pg_stat_database where datname = current_database()",
  );
  return rows[0]!.deadlocks;
}

// ---------------------------------------------------------------------------
section("1. 逆順にロックを取ってデッドロックさせる");
// ---------------------------------------------------------------------------
{
  await resetInventory(X, 100);
  await resetInventory(Y, 100);
  const before = await deadlockCount();

  const a = await openSession("A");
  const b = await openSession("B");
  await a.q("begin");
  await b.q("begin");

  await a.q(`update inventory set reserved = reserved + 1 where product_id = ${X}`, [], `商品${X}をロック`);
  await b.q(`update inventory set reserved = reserved + 1 where product_id = ${Y}`, [], `商品${Y}をロック`);

  log("=", "ここで互いに相手のロックを待つ。検出まで deadlock_timeout（1秒）かかる");

  // 両方を同時に待たせる。片方が40P01で落ちる
  const aWaits = a.tryQ(
    `update inventory set reserved = reserved + 1 where product_id = ${Y}`,
    [],
    `商品${Y}を待つ`,
  );
  await sleep(50);
  const bWaits = b.tryQ(
    `update inventory set reserved = reserved + 1 where product_id = ${X}`,
    [],
    `商品${X}を待つ`,
  );

  const [codeA, codeB] = await Promise.all([aWaits, bWaits]);
  const victim = codeA === "40P01" ? "A" : codeB === "40P01" ? "B" : null;

  await a.q(codeA ? "rollback" : "commit");
  await b.q(codeB ? "rollback" : "commit");

  log("=", victim ? `→ ${victim} が犠牲者として強制終了された（40P01）` : "→ デッドロックにならなかった（タイミング次第）");
  log("=", `pg_stat_database.deadlocks: ${before} → ${await deadlockCount()}`);
  log("=", "サーバログにも「Process X waits for ...」という形で相手が記録される");

  a.close();
  b.close();
}

// ---------------------------------------------------------------------------
section("2. ロック順序を揃えると起きない");
// ---------------------------------------------------------------------------
{
  await resetInventory(X, 100);
  await resetInventory(Y, 100);
  const before = await deadlockCount();

  const a = await openSession("A");
  const b = await openSession("B");
  await a.q("begin");
  await b.q("begin");

  // 両者とも product_id の昇順で取る
  await a.q(`update inventory set reserved = reserved + 1 where product_id = ${X}`, [], `商品${X}をロック`);

  const bWaits = b.tryQ(
    `update inventory set reserved = reserved + 1 where product_id = ${X}`,
    [],
    `商品${X}を待つ（Aが持っている）`,
  );
  await sleep(100);
  await a.q(`update inventory set reserved = reserved + 1 where product_id = ${Y}`, [], `商品${Y}をロック`);
  await a.q("commit", [], "commit（ここでBの待ちが解ける）");

  await bWaits;
  await b.q(`update inventory set reserved = reserved + 1 where product_id = ${Y}`, [], `商品${Y}をロック`);
  await b.q("commit");

  log("=", `deadlocks: ${before} → ${await deadlockCount()}（増えていない）`);
  log("=", "→ Bは待たされるだけで済む。待つのは正常な動作で、詰むのとは違う");

  a.close();
  b.close();
}

// ---------------------------------------------------------------------------
section("3. 実際の注文処理に近い形で、順序の有無を比べる");
// ---------------------------------------------------------------------------
{
  const WORKERS = 30;
  const productPool = [1, 2, 3, 4, 5];

  async function order(sorted: boolean): Promise<{ ok: boolean; deadlock: boolean; retries: number }> {
    // 各注文は3商品をランダムに選ぶ。sorted=false なら選んだ順、true なら昇順にロックする
    const picked = [...productPool].sort(() => Math.random() - 0.5).slice(0, 3);
    const ids = sorted ? [...picked].sort((a, b) => a - b) : picked;

    let deadlock = false;
    try {
      const { retries } = await withRetry(
        async () => {
          const client = await pool.connect();
          try {
            await client.query("begin");
            for (const id of ids) {
              // 1行ずつロックを取る＝ロック順序がそのままアプリのループ順になる
              await client.query(
                "select quantity from inventory where product_id = $1 for update",
                [id],
              );
              await sleep(5); // 実処理の時間。ここが長いほど競合しやすい
            }
            await client.query("commit");
          } catch (error) {
            await client.query("rollback").catch(() => {});
            if (isRetryable(error)) deadlock = true;
            throw error;
          } finally {
            client.release();
          }
        },
        { attempts: 5 },
      );
      return { ok: true, deadlock, retries };
    } catch {
      return { ok: false, deadlock, retries: 0 };
    }
  }

  for (const sorted of [false, true]) {
    const before = await deadlockCount();
    const started = performance.now();
    const results = await Promise.all(Array.from({ length: WORKERS }, () => order(sorted)));
    const elapsed = performance.now() - started;
    const after = await deadlockCount();

    log(
      after - before > 0 ? "!" : "=",
      `${sorted ? "昇順にロック" : "バラバラにロック"}: ` +
        `成功=${results.filter((r) => r.ok).length}/${WORKERS}  ` +
        `デッドロック=${after - before}件  ` +
        `再試行=${results.reduce((s, r) => s + r.retries, 0)}回  ` +
        `${elapsed.toFixed(0)}ms`,
    );
  }

  log("=", "→ 順序を揃えるだけでデッドロックは消える。再試行はその上の保険として置く");
  log("=", "→ 再試行だけで対処すると、競合が増えたときに再試行が雪崩を打つ");
}

for (const id of [1, 2, 3, 4, 5]) await resetInventory(id, 100);
await pool.end();
