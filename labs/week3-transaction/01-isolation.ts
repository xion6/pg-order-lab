/**
 * 分離レベルによって「同時に走っている他のトランザクションの変更が、自分からどう見えるか」が
 * どう変わるかを、実際に2つの接続（セッションAとB）を張って確認する。
 *
 *   node labs/week3-transaction/01-isolation.ts             # 全部
 *   node labs/week3-transaction/01-isolation.ts lostupdate  # 1つだけ
 *
 * 出力の読み方: 左端が経過時間、[A] [B] はどのセッションの操作か、[=] は解説、[!] は失敗。
 * 実験対象は products.id = 1 の在庫。終わったら元に戻す。
 *
 * 実行前に予想する: 4つの実験それぞれで、Read Committed と Repeatable Read の
 * どちらが「おかしな結果」になるか。
 */
import { openSession, log, section, sleep, shutdown, resetInventory } from "./lib.ts";

const PRODUCT = 1;
const only = process.argv[2];
const run = (name: string) => !only || only === name;

// ---------------------------------------------------------------------------
// 1. 反復不能読み取り（non-repeatable read）
//    同じトランザクションの中で同じ行を2回読み、その間に他のセッションが更新して
//    コミットする。2回目に読んだ値が1回目と変わるかどうか。
// ---------------------------------------------------------------------------
async function nonRepeatableRead(level: "read committed" | "repeatable read"): Promise<void> {
  section(`反復不能読み取り: ${level}`);
  await resetInventory(PRODUCT, 100);

  const a = await openSession("A");
  const b = await openSession("B");

  await a.q(`begin isolation level ${level}`, [], `begin (${level})`);
  const first = await a.q<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
    "1回目の読み取り",
  );
  log("A", `  読んだ値: ${first.rows[0]!.quantity}`);

  await b.q("begin");
  await b.q("update inventory set quantity = quantity - 10 where product_id = $1", [PRODUCT]);
  await b.q("commit", [], "commit（ここで他から見えるようになる）");

  const second = await a.q<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
    "2回目の読み取り",
  );
  log("A", `  読んだ値: ${second.rows[0]!.quantity}`);
  await a.q("commit");

  const changed = first.rows[0]!.quantity !== second.rows[0]!.quantity;
  log(
    "=",
    changed
      ? "→ 同じトランザクション内で値が変わった。Read Committed は文ごとにスナップショットを取り直すため"
      : "→ 値は変わらない。Repeatable Read はトランザクション開始時点のスナップショットを保持する",
  );

  a.close();
  b.close();
}

// ---------------------------------------------------------------------------
// 2. 更新の喪失（lost update）
//    アプリ側で「読む→計算する→書く」をやると、間に入られて片方の更新が消える。
//    2人が同時に在庫100を読み、それぞれ99を書き戻すと、2個売れたのに在庫は99になる。
// ---------------------------------------------------------------------------
async function lostUpdate(level: "read committed" | "repeatable read"): Promise<void> {
  section(`更新の喪失: ${level}`);
  await resetInventory(PRODUCT, 100);

  const a = await openSession("A");
  const b = await openSession("B");

  await a.q(`begin isolation level ${level}`, [], `begin (${level})`);
  await b.q(`begin isolation level ${level}`, [], `begin (${level})`);

  const readA = await a.q<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
    "在庫を読む",
  );
  const readB = await b.q<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
    "在庫を読む",
  );
  log("=", `A も B も ${readA.rows[0]!.quantity} を読んだ。ここから各自1個ぶん引く`);

  // アプリ側で計算した値をそのまま書き戻す。これが「読んだ値を信じて書く」形
  await a.q("update inventory set quantity = $2 where product_id = $1", [
    PRODUCT,
    readA.rows[0]!.quantity - 1,
  ]);
  await a.q("commit");

  // Bの更新はAのコミットを待つ。待った後どうなるかが分離レベルで変わる
  const code = await b.tryQ(
    "update inventory set quantity = $2 where product_id = $1",
    [PRODUCT, readB.rows[0]!.quantity - 1],
    "Aのコミット後に書き込む",
  );
  if (code === null) await b.q("commit");
  else await b.q("rollback");

  const { rows } = await a.q<{ quantity: number }>(
    "select quantity from inventory where product_id = $1",
    [PRODUCT],
    "最終確認",
  );
  log("=", `在庫は ${rows[0]!.quantity}（2個売れたなら98であるべき）`);
  log(
    "=",
    code === "40001"
      ? "→ Repeatable Read は競合を検出して失敗させた。売れたのは1個ぶんだけなので99は正しい。" +
          "アプリが再試行すれば98に落ち着く"
      : "→ Read Committed では両方成功したのに99。Aの更新がなかったことになった（lost update）",
  );

  a.close();
  b.close();
}

// ---------------------------------------------------------------------------
// 3. 書き込みスキュー（write skew）
//    「条件を確認してから書く」が、条件を確認した行と書く行が違うときに壊れる。
//    例: 「この注文にまだ有効な支払いが無いことを確認してから、支払いを作る」
//    行ロックは「今ある行」しか押さえられないので、これから入れる行は守れない。
// ---------------------------------------------------------------------------
async function writeSkew(level: "repeatable read" | "serializable"): Promise<void> {
  section(`書き込みスキュー（二重決済）: ${level}`);

  const setup = await openSession("C");
  // 実際の payments テーブルには部分一意インデックス（条件付きの重複禁止）があるので
  // 二重決済は起きない。ここでは「アプリのチェックだけで守ろうとした場合」を
  // 再現するために、制約のないテーブルを用意する
  await setup.q(
    `create table if not exists lab_payments (
       order_id bigint not null, amount_cents bigint not null, created_at timestamptz default now())`,
    [],
    "制約のない支払いテーブルを用意",
  );
  await setup.q("truncate lab_payments");

  const a = await openSession("A");
  const b = await openSession("B");
  await a.q(`begin isolation level ${level}`, [], `begin (${level})`);
  await b.q(`begin isolation level ${level}`, [], `begin (${level})`);

  const countA = await a.q<{ count: number }>(
    "select count(*)::int as count from lab_payments where order_id = 1",
    [],
    "有効な支払いがあるか確認",
  );
  const countB = await b.q<{ count: number }>(
    "select count(*)::int as count from lab_payments where order_id = 1",
    [],
    "有効な支払いがあるか確認",
  );
  log("=", `A: ${countA.rows[0]!.count}件、B: ${countB.rows[0]!.count}件 → どちらも「まだ無い」と判断する`);

  await a.q("insert into lab_payments (order_id, amount_cents) values (1, 5000)", [], "支払いを作る");
  await b.tryQ("insert into lab_payments (order_id, amount_cents) values (1, 5000)", [], "支払いを作る");

  await a.q("commit");
  const code = await b.tryQ("commit", [], "commit");
  if (code) await b.q("rollback");

  const { rows } = await setup.q<{ count: number }>(
    "select count(*)::int as count from lab_payments where order_id = 1",
  );
  log("=", `注文1に対する支払い: ${rows[0]!.count}件`);
  log(
    "=",
    rows[0]!.count > 1
      ? "→ 二重決済が成立した。読んだ行と書いた行が違うので、行ロックでは防げない"
      : "→ Serializable が競合を検出して片方を失敗させた（アプリ側の再試行が前提）",
  );
  log("=", "本番で最初に置くべき防御は分離レベルではなく一意制約。payments_order_active_key がそれ");

  await setup.q("drop table lab_payments");
  a.close();
  b.close();
  setup.close();
}

// ---------------------------------------------------------------------------
// 4. ファントムリード（phantom read）
//    同じ条件で2回数える間に、他のセッションが行を追加すると件数が変わる。
//    1 の「行が増える版」。
// ---------------------------------------------------------------------------
async function phantomRead(level: "read committed" | "repeatable read"): Promise<void> {
  section(`ファントムリード: ${level}`);
  const a = await openSession("A");
  const b = await openSession("B");

  await a.q(`begin isolation level ${level}`, [], `begin (${level})`);
  const first = await a.q<{ count: number }>(
    "select count(*)::int as count from orders where user_id = 1 and status = 'pending'",
    [],
    "件数を数える",
  );

  const inserted = await b.q<{ id: number }>(
    "insert into orders (user_id, status, total_cents) values (1, 'pending', 1000) returning id",
    [],
    "注文を1件追加してcommit",
  );

  const second = await a.q<{ count: number }>(
    "select count(*)::int as count from orders where user_id = 1 and status = 'pending'",
    [],
    "もう一度数える",
  );
  await a.q("commit");

  log("=", `1回目: ${first.rows[0]!.count}件 → 2回目: ${second.rows[0]!.count}件`);
  log(
    "=",
    first.rows[0]!.count === second.rows[0]!.count
      ? "→ 増えていない。Repeatable Read では、後から入った行は見えない"
      : "→ 増えた。集計の途中で件数が変わるため、合計と件数の辻褄が合わなくなることがある",
  );

  await b.q("delete from orders where id = $1", [inserted.rows[0]!.id], "後片付け");
  a.close();
  b.close();
}

// ---------------------------------------------------------------------------

if (run("nonrepeatable")) {
  await nonRepeatableRead("read committed");
  await nonRepeatableRead("repeatable read");
}
if (run("lostupdate")) {
  await lostUpdate("read committed");
  await lostUpdate("repeatable read");
}
if (run("writeskew")) {
  await writeSkew("repeatable read");
  await writeSkew("serializable");
}
if (run("phantom")) {
  await phantomRead("read committed");
  await phantomRead("repeatable read");
}

await resetInventory(PRODUCT, 100);
await shutdown();
