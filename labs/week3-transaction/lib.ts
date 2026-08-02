/** week3のスクリプト共通。複数セッションの動きを時系列で並べて表示する。 */
import pg from "pg";
import { pool } from "../../server/db.ts";

const started = performance.now();
const colors: Record<string, string> = {
  A: "\x1b[36m", // cyan
  B: "\x1b[35m", // magenta
  C: "\x1b[33m", // yellow
  "!": "\x1b[31m", // red
  "=": "\x1b[90m", // gray
};

export function log(who: string, message: string): void {
  const at = `${(performance.now() - started).toFixed(0)}ms`.padStart(7);
  const color = colors[who] ?? "";
  console.log(`${color}${at}  [${who}] ${message}\x1b[0m`);
}

export function section(title: string): void {
  console.log(`\n\x1b[1m── ${title}\x1b[0m`);
}

export const sleep = (ms: number): Promise<void> =>
  new Promise((resolve) => setTimeout(resolve, ms));

export type Session = {
  name: string;
  client: pg.PoolClient;
  /** SQLを実行して、何をしたかログに出す。 */
  q<T extends pg.QueryResultRow = pg.QueryResultRow>(
    sql: string,
    params?: unknown[],
    note?: string,
  ): Promise<pg.QueryResult<T>>;
  /** 失敗を期待する実行。エラーコードを返す。 */
  tryQ(sql: string, params?: unknown[], note?: string): Promise<string | null>;
  close(): void;
};

export async function openSession(name: string): Promise<Session> {
  const client = await pool.connect();
  const label = (sql: string, note?: string) =>
    note ?? sql.replace(/\s+/g, " ").trim().slice(0, 90);

  return {
    name,
    client,
    async q(sql, params, note) {
      const result = await client.query(sql, params);
      log(name, label(sql, note));
      return result as never;
    },
    async tryQ(sql, params, note) {
      try {
        await client.query(sql, params);
        log(name, `${label(sql, note)}  → 成功`);
        return null;
      } catch (error) {
        const code = (error as { code?: string }).code ?? "?";
        const message = (error as Error).message.split("\n")[0];
        log("!", `[${name}] ${label(sql, note)}  → 失敗 ${code}: ${message}`);
        return code;
      }
    },
    close() {
      client.release();
    },
  };
}

export async function shutdown(): Promise<void> {
  await pool.end();
}

/** 実験用に在庫を既知の状態へ戻す。 */
export async function resetInventory(productId: number, quantity: number): Promise<void> {
  await pool.query(
    "update inventory set quantity = $2, reserved = 0, updated_at = now() where product_id = $1",
    [productId, quantity],
  );
}
