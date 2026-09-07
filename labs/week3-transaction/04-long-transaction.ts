/**
 * 長時間トランザクションが何を壊すのかを、数字で見る。
 *
 *   node labs/week3-transaction/04-long-transaction.ts
 *
 * 「トランザクションを開けたまま放置してはいけない」とはよく言われるが、
 * 理由まで説明できる人は少ない。理由はMVCC（PostgreSQLが同時アクセスをさばく仕組み）にある。
 *
 * UPDATEは行を上書きせず、新しいバージョンを追加して古いほうに終了マークを付ける。
 * 古いバージョンは、それを見る可能性のあるトランザクションが全部終わるまで消せない。
 * 開きっぱなしのトランザクションが1つあるだけで、その間に更新された全テーブルの
 * 古い行（dead tuple）が回収できなくなり、ディスクとキャッシュを食いつぶす。
 *
 * 見るポイント: 出力の dead（回収待ちの古い行の数）と size が、VACUUM の前後でどう動くか。
 */
import { pool } from "../../server/db.ts";
import { openSession, log, section, sleep } from "./lib.ts";

const worker = await pool.connect();
await worker.query("set statement_timeout = 0");

type TableState = { dead: number; live: number; size: string };

async function state(): Promise<TableState> {
  const { rows } = await pool.query<TableState>(
    `select n_dead_tup as dead, n_live_tup as live,
            pg_size_pretty(pg_table_size('lab_bloat')) as size
     from pg_stat_user_tables where relname = 'lab_bloat'`,
  );
  return rows[0] ?? { dead: 0, live: 0, size: "-" };
}

async function churn(times: number): Promise<void> {
  for (let i = 0; i < times; i++) {
    await worker.query("update lab_bloat set updated_at = now()");
  }
}

section("準備: 20万行の作業用テーブルを作る");
await worker.query("drop table if exists lab_bloat");
await worker.query("create table lab_bloat as select * from orders limit 200000");
await worker.query("vacuum analyze lab_bloat");
log("=", `初期状態: ${JSON.stringify(await state())}`);

// ---------------------------------------------------------------------------
section("1. 長いトランザクションを開けたまま、20万行を3回更新する");
// ---------------------------------------------------------------------------
const idle = await openSession("L");
// Repeatable Read を使うのは、スナップショット（自分から見える世界の写し）を
// トランザクションの終わりまで確実に保持させるため。
// Read Committed でも、更新を1回でもすれば同じ問題が起きる
await idle.q("begin isolation level repeatable read", [], "begin (repeatable read)");
await idle.q("select count(*) from lab_bloat", [], "1回読んで、あとは何もしない（idle in transaction）");

await churn(3);
// pg_stat_user_tables（テーブルごとの利用統計）の数字は、集計係を経由するので
// 少し遅れて反映される。また n_live_tup / n_dead_tup は正確な件数ではなく推定値
await sleep(500);
log("=", `3回更新した後: ${JSON.stringify(await state())}`);

await worker.query("vacuum lab_bloat");
const blocked = await state();
log("!", `VACUUM後: ${JSON.stringify(blocked)}  ← dead が減らない`);

const { rows: activity } = await pool.query<{
  pid: number;
  state: string;
  xact_age: string;
  backend_xmin: string | null;
}>(
  `select pid, state,
          to_char(now() - xact_start, 'MI:SS') as xact_age,
          backend_xmin::text
   from pg_stat_activity
   where backend_xmin is not null and pid <> pg_backend_pid()
   order by xact_start`,
);
log("=", `古いスナップショットを持っているセッション: ${JSON.stringify(activity)}`);
log("=", "backend_xmin がVACUUMの回収可能ラインを押し戻している。これが原因");

// ---------------------------------------------------------------------------
section("2. 長いトランザクションを閉じてから、もう一度VACUUM");
// ---------------------------------------------------------------------------
await idle.q("commit", [], "ようやくcommit");
idle.close();

await sleep(200);
await worker.query("vacuum lab_bloat");
const recovered = await state();
log("=", `VACUUM後: ${JSON.stringify(recovered)}  ← dead が回収された`);
log(
  "=",
  `テーブルサイズ: ${blocked.size} → ${recovered.size}。` +
    "VACUUMは領域を再利用可能にするだけで、OSには返さない。" +
    "返すには VACUUM FULL（テーブル全体を書き直すため ACCESS EXCLUSIVE ロックが要る）",
);

// ---------------------------------------------------------------------------
section("3. 対策");
// ---------------------------------------------------------------------------
log("=", "1) idle_in_transaction_session_timeout: 放置されたトランザクションを自動で切る");
log("=", "   alter database orderlab set idle_in_transaction_session_timeout = '60s';");
log("=", "2) statement_timeout: 1文が長すぎるのを止める（このプロジェクトは30秒に設定済み）");
log("=", "3) アプリ側: トランザクションの中で外部APIを呼ばない、人の入力を待たない");
log("=", "4) 監視: pg_stat_activity の xact_start が古いセッションをアラートにする");

const { rows: oldest } = await pool.query<{ setting: string }>(
  "select setting from pg_settings where name = 'idle_in_transaction_session_timeout'",
);
log("=", `現在の idle_in_transaction_session_timeout: ${oldest[0]!.setting}（0は無制限）`);

await worker.query("drop table lab_bloat");
worker.release();
await pool.end();
