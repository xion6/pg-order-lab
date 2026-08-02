import { serve } from "@hono/node-server";
import { Hono } from "hono";
import { orders } from "./routes/orders.ts";
import { products } from "./routes/products.ts";
import { pool } from "./db.ts";

const app = new Hono();

// 遅いリクエストを自分でも把握できるようにする。
// サーバ側の処理時間とDB側の実行時間（auto_explainのログ）を突き合わせると、
// 「DBは速いのにAPIが遅い」＝コネクション待ちや直列化の問題を切り分けられる
app.use(async (c, next) => {
  const started = performance.now();
  await next();
  const elapsed = performance.now() - started;
  if (elapsed > 200) {
    console.warn(`slow ${c.req.method} ${c.req.path} ${elapsed.toFixed(0)}ms`);
  }
});

app.get("/health", async (c) => {
  const { rows } = await pool.query("select now() as now");
  return c.json({
    ok: true,
    now: rows[0]!.now,
    // プールが枯渇していないかを見る。waitingCount が常に0でないなら、
    // DBが遅いのではなくコネクション待ちで詰まっている
    pool: { total: pool.totalCount, idle: pool.idleCount, waiting: pool.waitingCount },
  });
});

app.route("/orders", orders);
app.route("/products", products);

const port = Number(process.env.PORT ?? 3000);
serve({ fetch: app.fetch, port }, (info) => {
  console.log(`listening on http://localhost:${info.port}`);
});

// 落とすときは、処理中のトランザクションを中断しないように接続を閉じる
for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => {
    void pool.end().then(() => process.exit(0));
  });
}
