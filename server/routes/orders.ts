import { Hono, type Context } from "hono";
import { pool, withRetry, withTransaction, type Client } from "../db.ts";

export const orders = new Hono();

/**
 * 注文一覧（キーセットページング）。
 *
 * order by ordered_at desc, id desc + (ordered_at, id) < (前ページの最後) で次を取る。
 * OFFSET を使わない理由: OFFSET 100000 は「10万行読んで捨てる」なので、
 * ページが深くなるほど線形に遅くなる。キーセットなら深さに関係なく一定。
 * 代償として「10ページ目に飛ぶ」ができない（次へ/前へだけ）。
 * この割り切りができるかは、UIの仕様と合わせて決める。
 *
 * 必要なインデックス: orders (user_id, ordered_at desc, id desc)  ← week2で作る
 */
orders.get("/", async (c) => {
  const userId = c.req.query("userId");
  const status = c.req.query("status");
  const limit = Math.min(Number(c.req.query("limit") ?? 20), 100);
  const cursorAt = c.req.query("cursorAt");
  const cursorId = c.req.query("cursorId");

  const { rows } = await pool.query(
    `select o.id, o.user_id, o.status, o.total_cents, o.ordered_at, o.version
     from orders o
     where ($1::bigint is null or o.user_id = $1)
       and ($2::text   is null or o.status  = $2)
       -- 行値比較。(a, b) < (x, y) は「aが小さい、またはaが同じでbが小さい」を
       -- 1つの条件で書ける。複合インデックスの範囲検索にそのまま乗る
       and ($3::timestamptz is null or (o.ordered_at, o.id) < ($3, $4::bigint))
     order by o.ordered_at desc, o.id desc
     limit $5`,
    [userId ?? null, status ?? null, cursorAt ?? null, cursorId ?? null, limit],
  );

  const last = rows.at(-1);
  return c.json({
    orders: rows,
    nextCursor: last ? { cursorAt: last.ordered_at, cursorId: last.id } : null,
  });
});

/**
 * 同じ一覧を、よくある「遅い書き方」で実装したもの。week1/week2の比較対象。
 *
 * 遅い理由は3つ。
 *   1. to_char(ordered_at, ...) のように列を関数に通すと、ordered_at のインデックスは使えない
 *   2. OFFSET が大きいほど、捨てるためだけに行を読む
 *   3. count(*) over () で毎回全件数を数えている（総ページ数の表示のためによくやる）
 */
orders.get("/legacy", async (c) => {
  const month = c.req.query("month") ?? "2026-07"; // YYYY-MM
  const page = Number(c.req.query("page") ?? 1);
  const limit = 20;

  const { rows } = await pool.query(
    `select o.id, o.user_id, o.status, o.total_cents, o.ordered_at,
            count(*) over () as total_count
     from orders o
     where to_char(o.ordered_at, 'YYYY-MM') = $1
     order by o.ordered_at desc
     limit $2 offset $3`,
    [month, limit, (page - 1) * limit],
  );

  return c.json({ orders: rows, totalCount: rows[0]?.total_count ?? 0 });
});

/** 注文の詳細。明細と支払いを1往復ずつで取る（明細ごとにクエリを投げない）。 */
orders.get("/:id", async (c) => {
  const id = Number(c.req.param("id"));

  const { rows } = await pool.query(
    `select
       o.id, o.user_id, o.status, o.total_cents, o.ordered_at, o.version,
       -- 明細と支払いをJSONにまとめてから返す。アプリ側で結合し直す必要がなく、
       -- 明細の件数だけクエリが増える（N+1）ことも避けられる
       coalesce((
         select json_agg(json_build_object(
                  'lineNo', i.line_no, 'productId', i.product_id, 'name', p.name,
                  'quantity', i.quantity, 'unitPriceCents', i.unit_price_cents)
                order by i.line_no)
         from order_items i join products p on p.id = i.product_id
         where i.order_id = o.id
       ), '[]'::json) as items,
       coalesce((
         select json_agg(json_build_object(
                  'id', pm.id, 'status', pm.status, 'amountCents', pm.amount_cents)
                order by pm.id)
         from payments pm where pm.order_id = o.id
       ), '[]'::json) as payments
     from orders o
     where o.id = $1`,
    [id],
  );

  const order = rows[0];
  return order ? c.json(order) : c.json({ error: "not found" }, 404);
});

type ItemInput = { productId: number; quantity: number };

/**
 * 注文を作る。在庫の引当までを1つのトランザクションで行う。
 *
 * ここがこのプロジェクトの中心。同時に同じ商品を注文したときに在庫がマイナスに
 * ならないことを、次の3段構えで守っている。
 *   1. SELECT ... FOR UPDATE で在庫行をロックしてから数量を判定する
 *      （ロックなしで SELECT → UPDATE すると、2つの注文が同じ残数を見て両方通る）
 *   2. ロックを取る順番を product_id 昇順に固定する（デッドロック回避）
 *   3. それでも漏れたら inventory の check 制約が最後に弾く
 */
orders.post("/", async (c) => {
  const body = await c.req.json<{ userId?: number; items?: ItemInput[] }>();
  const userId = Number(body.userId);
  const items = (body.items ?? []).filter((i) => i.productId > 0 && i.quantity > 0);

  if (!userId || items.length === 0) {
    return c.json({ error: "userId と items は必須" }, 400);
  }

  // 同じ商品が複数行で来たらまとめる。まとめないと同じ行に2回引当ててしまう
  const merged = new Map<number, number>();
  for (const item of items) {
    merged.set(Number(item.productId), (merged.get(Number(item.productId)) ?? 0) + Number(item.quantity));
  }
  const productIds = [...merged.keys()].sort((a, b) => a - b);

  try {
    const { value, retries } = await withRetry(() =>
      withTransaction(async (client: Client) => {
        // 在庫行をロックする。
        // order by product_id を付けているのは、ロックを取る順序を全プロセスで
        // 揃えるため。順序がバラバラだと、AがX→Y、BがY→Xの順に待って詰む。
        // PostgreSQLは並べ替えた結果の順に行ロックを取るので、これで順序が固定される。
        const locked = await client.query<{ product_id: number; quantity: number; reserved: number }>(
          `select product_id, quantity, reserved
           from inventory
           where product_id = any($1::bigint[])
           order by product_id
           for update`,
          [productIds],
        );

        if (locked.rows.length !== productIds.length) {
          throw new HttpError(404, "存在しない商品が含まれている");
        }

        // 価格は products から取り、注文側にコピーする（後で値上げされても注文金額は変わらない）
        const priced = await client.query<{ id: number; price_cents: number }>(
          `select id, price_cents from products
           where id = any($1::bigint[]) and status = 'active' and deleted_at is null`,
          [productIds],
        );
        const priceById = new Map(priced.rows.map((r) => [r.id, r.price_cents]));

        const shortages: Array<{ productId: number; requested: number; available: number }> = [];
        for (const row of locked.rows) {
          const want = merged.get(row.product_id)!;
          const available = row.quantity - row.reserved;
          if (want > available) {
            shortages.push({ productId: row.product_id, requested: want, available });
          }
          if (!priceById.has(row.product_id)) {
            throw new HttpError(409, `商品 ${row.product_id} は販売停止中`);
          }
        }
        if (shortages.length > 0) throw new HttpError(409, "在庫不足", { shortages });

        const total = productIds.reduce(
          (sum, id) => sum + priceById.get(id)! * merged.get(id)!,
          0,
        );

        const inserted = await client.query<{ id: number }>(
          `insert into orders (user_id, status, total_cents)
           values ($1, 'pending', $2)
           returning id`,
          [userId, total],
        );
        const orderId = inserted.rows[0]!.id;

        // 明細をまとめて1文で入れる。1件ずつINSERTすると、
        // 明細数ぶんネットワーク往復とWAL書き込みが増える
        await client.query(
          `insert into order_items (order_id, line_no, product_id, quantity, unit_price_cents)
           select $1, ordinality, p.product_id, p.quantity, p.price
           from unnest($2::bigint[], $3::int[], $4::int[])
                with ordinality as p(product_id, quantity, price)`,
          [
            orderId,
            productIds,
            productIds.map((id) => merged.get(id)!),
            productIds.map((id) => priceById.get(id)!),
          ],
        );

        // 引当。ロック済みなので、ここでの読み書きは他のトランザクションと交錯しない
        await client.query(
          `update inventory i
           set reserved = i.reserved + p.quantity, updated_at = now()
           from unnest($1::bigint[], $2::int[]) as p(product_id, quantity)
           where i.product_id = p.product_id`,
          [productIds, productIds.map((id) => merged.get(id)!)],
        );

        await client.query(
          `insert into order_status_history (order_id, from_status, to_status, reason)
           values ($1, null, 'pending', 'created')`,
          [orderId],
        );

        return { orderId, totalCents: total };
      }),
    );

    return c.json({ ...value, retries }, 201);
  } catch (error) {
    return toResponse(c, error);
  }
});

/**
 * 支払い。冪等キーで二重決済を防ぐ。
 *
 * ネットワークが切れてクライアントが再送したとき、同じ Idempotency-Key なら
 * 2回目は「既にある支払い」を返す。一意インデックスの違反(23505)を
 * エラーではなく「既に処理済み」として扱うのがポイント。
 * アプリ側でSELECTしてから判定すると、その隙間に同時実行が入る。
 */
orders.post("/:id/pay", async (c) => {
  const orderId = Number(c.req.param("id"));
  const key = c.req.header("Idempotency-Key");
  if (!key) return c.json({ error: "Idempotency-Key ヘッダが必要" }, 400);

  try {
    const result = await withTransaction(async (client) => {
      // 1. まず同じキーの支払いがないか見る（再送の高速パス）。
      //    ここを飛ばして注文の状態だけ見ると、再送が「もう支払済みです」という
      //    エラーになってしまう。呼び出し側から見れば1回目と同じ結果が返るべき。
      const replay = await client.query<{ id: number }>(
        "select id from payments where idempotency_key = $1",
        [key],
      );
      if (replay.rowCount! > 0) {
        return { paymentId: replay.rows[0]!.id, replayed: true };
      }

      // 2. 注文行をロックしてから状態を見る。ロックしないと、
      //    支払い処理と取消処理が同時に走ったときにどちらも成功しうる
      const order = await client.query<{ id: number; status: string; total_cents: number }>(
        "select id, status, total_cents from orders where id = $1 for update",
        [orderId],
      );
      if (order.rowCount === 0) throw new HttpError(404, "注文が見つからない");
      const row = order.rows[0]!;
      if (row.status !== "pending") throw new HttpError(409, `支払えない状態: ${row.status}`);

      const payment = await client.query<{ id: number }>(
        `insert into payments (order_id, amount_cents, status, idempotency_key)
         values ($1, $2, 'captured', $3)
         returning id`,
        [orderId, row.total_cents, key],
      );

      await client.query(
        `update orders set status = 'paid', version = version + 1, updated_at = now() where id = $1`,
        [orderId],
      );
      await client.query(
        `insert into order_status_history (order_id, from_status, to_status, reason)
         values ($1, 'pending', 'paid', 'payment captured')`,
        [orderId],
      );

      return { paymentId: payment.rows[0]!.id, replayed: false };
    });
    return c.json(result, result.replayed ? 200 : 201);
  } catch (error) {
    const code = (error as { code?: string }).code;
    if (code === "23505") {
      // 一意制約違反。どちらの制約に当たったかで意味が違う
      const constraint = (error as { constraint?: string }).constraint;
      if (constraint === "payments_idempotency_key") {
        // 上の高速パスをすり抜けた＝2つの再送が同時に走った。
        // 「先にSELECTして無ければINSERT」だけでは防げないケースで、
        // 最終的に守っているのはアプリのifではなく一意インデックスのほう
        const existing = await pool.query<{ id: number }>(
          "select id from payments where idempotency_key = $1",
          [key],
        );
        return c.json({ paymentId: existing.rows[0]?.id, replayed: true }, 200);
      }
      if (constraint === "payments_order_active_key") {
        return c.json({ error: "この注文には既に有効な支払いがある" }, 409);
      }
    }
    return toResponse(c, error);
  }
});

/**
 * 取消。楽観ロックで「表示していた内容が古くないか」を確かめる。
 *
 * 行ロックを取らずに UPDATE ... WHERE version = $2 とすることで、
 * 画面を開いてから取消ボタンを押すまでの間に他の誰かが状態を変えていたら
 * 更新件数が0になり、競合として検出できる。
 * 画面を開いている間ずっとロックを持ち続ける（悲観ロック）よりも現実的。
 */
orders.post("/:id/cancel", async (c) => {
  const orderId = Number(c.req.param("id"));
  const version = Number(c.req.query("version"));
  if (Number.isNaN(version)) return c.json({ error: "version が必要" }, 400);

  try {
    const result = await withTransaction(async (client) => {
      const updated = await client.query<{ status: string }>(
        `update orders
         set status = 'cancelled', version = version + 1, updated_at = now()
         where id = $1 and version = $2 and status in ('pending', 'paid')
         returning status`,
        [orderId, version],
      );
      if (updated.rowCount === 0) {
        const current = await client.query<{ status: string; version: number }>(
          "select status, version from orders where id = $1",
          [orderId],
        );
        if (current.rowCount === 0) throw new HttpError(404, "注文が見つからない");
        throw new HttpError(409, "他の処理が先に更新した", { current: current.rows[0] });
      }

      // 引当を戻す。ここも product_id 順に処理してロック順を揃える
      await client.query(
        `update inventory i
         set reserved = i.reserved - x.quantity, updated_at = now()
         from (select product_id, quantity from order_items
               where order_id = $1 order by product_id) x
         where i.product_id = x.product_id`,
        [orderId],
      );
      await client.query(
        `insert into order_status_history (order_id, from_status, to_status, reason)
         values ($1, null, 'cancelled', 'user cancelled')`,
        [orderId],
      );
      return { orderId, status: "cancelled" };
    });
    return c.json(result);
  } catch (error) {
    return toResponse(c, error);
  }
});

class HttpError extends Error {
  status: number;
  detail: unknown;

  constructor(status: number, message: string, detail?: unknown) {
    super(message);
    this.status = status;
    this.detail = detail;
  }
}

function toResponse(c: Context, error: unknown): Response {
  if (error instanceof HttpError) {
    return c.json({ error: error.message, detail: error.detail }, error.status as 400);
  }
  const code = (error as { code?: string }).code;
  // 23514: check制約違反。在庫がマイナスになる更新をDBが弾いたケース。
  // アプリのロックが漏れていた証拠なので、500ではなく409で返しつつログに残す
  if (code === "23514") {
    console.error("check constraint violated", error);
    return c.json({ error: "在庫の整合性チェックに引っかかった" }, 409);
  }
  console.error(error);
  return c.json({ error: "internal error" }, 500);
}
