import { Hono } from "hono";
import { pool } from "../db.ts";

export const products = new Hono();

/**
 * 商品検索。
 *
 * name like '%キーワード%' は前方一致ではないため、通常のB-treeインデックスが効かない
 * （B-treeは「先頭から順に比較して範囲を絞る」構造なので、先頭が分からない検索には使えない）。
 * week2で pg_trgm + GINインデックスを入れて、前後の実行計画を比べる。
 */
products.get("/", async (c) => {
  const q = c.req.query("q") ?? "";
  const category = c.req.query("category");
  const limit = Math.min(Number(c.req.query("limit") ?? 20), 100);

  const { rows } = await pool.query(
    `select p.id, p.sku, p.name, p.category, p.price_cents,
            i.quantity - i.reserved as available
     from products p
     join inventory i on i.product_id = p.id
     where p.deleted_at is null
       and p.status = 'active'
       and ($1 = '' or p.name like '%' || $1 || '%')
       and ($2::text is null or p.category = $2)
     order by p.id
     limit $3`,
    [q, category ?? null, limit],
  );
  return c.json({ products: rows });
});

/** 在庫僅少の商品。運用で毎朝見るような一覧。 */
products.get("/low-stock", async (c) => {
  const threshold = Number(c.req.query("threshold") ?? 10);
  const { rows } = await pool.query(
    `select p.id, p.name, i.quantity, i.reserved, i.quantity - i.reserved as available
     from inventory i
     join products p on p.id = i.product_id
     where i.quantity - i.reserved <= $1
     order by available, p.id
     limit 100`,
    [threshold],
  );
  return c.json({ products: rows });
});

products.get("/:id", async (c) => {
  const { rows } = await pool.query(
    `select p.id, p.sku, p.name, p.category, p.price_cents, p.status,
            i.quantity, i.reserved
     from products p
     left join inventory i on i.product_id = p.id
     where p.id = $1 and p.deleted_at is null`,
    [Number(c.req.param("id"))],
  );
  return rows[0] ? c.json(rows[0]) : c.json({ error: "not found" }, 404);
});
