import pg from "pg";

const { Pool } = pg;

// bigint（int8）は既定で文字列として返る。JSのnumberに収まらない値があるため
// pgはあえて安全側に倒している。このプロジェクトのIDと金額はnumberの安全域
// （2^53-1）に収まる範囲しか扱わないので、扱いやすさを優先して数値に変換する。
// 実サービスで桁が伸びる可能性があるならbigintのまま扱うか、文字列で持ち回る。
pg.types.setTypeParser(pg.types.builtins.INT8, (value) => Number(value));
// numeric も同様（統計系のクエリで出てくる）
pg.types.setTypeParser(pg.types.builtins.NUMERIC, (value) => Number(value));

export const connectionString =
  process.env.DATABASE_URL ?? "postgres://orderlab:orderlab@localhost:55433/orderlab";

export const pool = new Pool({
  connectionString,
  // 同時実行の実験をするので、コネクション数は明示しておく。
  // ここを増やしすぎるとDB側のCPUを食い合って全体が遅くなる（week3で観察する）
  max: Number(process.env.PG_POOL_MAX ?? 10),
  idleTimeoutMillis: 10_000,
  // 想定外の長時間クエリでプールを詰まらせない
  statement_timeout: Number(process.env.PG_STATEMENT_TIMEOUT_MS ?? 30_000),
});

export type Client = pg.PoolClient;

/**
 * トランザクションを張ってコールバックを実行する。
 * 例外が出たらROLLBACKし、成功したらCOMMITする。
 */
export async function withTransaction<T>(
  fn: (client: Client) => Promise<T>,
  options: { isolationLevel?: "read committed" | "repeatable read" | "serializable" } = {},
): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query("begin");
    if (options.isolationLevel) {
      await client.query(`set transaction isolation level ${options.isolationLevel}`);
    }
    const result = await fn(client);
    await client.query("commit");
    return result;
  } catch (error) {
    // ROLLBACK自体が失敗する場合（接続が切れているなど）は元の例外を優先する
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

/** 再試行してよいエラーかどうか。 */
export function isRetryable(error: unknown): boolean {
  const code = (error as { code?: string } | null)?.code;
  // 40001: serialization_failure（Repeatable Read以上で競合したとき）
  // 40P01: deadlock_detected
  // どちらも「もう一度やれば通る可能性がある」種類の失敗。
  // Serializableを使う場合、アプリ側にこの再試行があることが前提になる。
  return code === "40001" || code === "40P01";
}

/**
 * 直列化失敗とデッドロックだけを再試行する。
 * 制約違反（23505など）は再試行しても同じ結果になるので対象外。
 */
export async function withRetry<T>(
  fn: () => Promise<T>,
  { attempts = 3, baseDelayMs = 20 }: { attempts?: number; baseDelayMs?: number } = {},
): Promise<{ value: T; retries: number }> {
  let lastError: unknown;
  for (let i = 0; i < attempts; i++) {
    try {
      return { value: await fn(), retries: i };
    } catch (error) {
      if (!isRetryable(error)) throw error;
      lastError = error;
      // 全プロセスが同時に再試行して再衝突しないよう、指数バックオフ＋ジッタを入れる
      const delay = baseDelayMs * 2 ** i * (0.5 + Math.random());
      await new Promise((resolve) => setTimeout(resolve, delay));
    }
  }
  throw lastError;
}
