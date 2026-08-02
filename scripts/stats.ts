/**
 * 「今このDBで何が起きているか」を1画面にまとめる。
 *
 *   pnpm stats            # 全部
 *   pnpm stats queries    # 時間を食っているクエリ
 *   pnpm stats indexes    # インデックスの使われ方（使われていないものを含む）
 *   pnpm stats tables     # サイズ、不要行、自動VACUUMの状況
 *   pnpm stats locks      # いま待たされているセッション
 *   pnpm stats reset      # pg_stat_statements の累積をリセット
 *
 * 推測でインデックスを足す前に、ここを見る。
 */
import { pool } from "../server/db.ts";

const section = process.argv[2] ?? "all";
const show = (name: string) => section === "all" || section === name;

if (section === "reset") {
  await pool.query("select pg_stat_statements_reset()");
  console.log("pg_stat_statements をリセットした");
  await pool.end();
  process.exit(0);
}

async function table(title: string, sql: string): Promise<void> {
  const { rows } = await pool.query(sql);
  console.log(`\n== ${title}`);
  if (rows.length === 0) console.log("(なし)");
  else console.table(rows);
}

if (show("queries")) {
  await table(
    "合計実行時間の多いクエリ",
    `select
       left(regexp_replace(query, '\\s+', ' ', 'g'), 90) as query,
       calls,
       round(total_exec_time)::bigint  as total_ms,
       round(mean_exec_time::numeric, 2) as mean_ms,
       rows
     from pg_stat_statements
     where query not like '%pg_stat_statements%'
     order by total_exec_time desc
     limit 10`,
  );
}

if (show("indexes")) {
  await table(
    "使われていないインデックス（削除候補）",
    `select
       s.relname as table,
       s.indexrelname as index,
       pg_size_pretty(pg_relation_size(s.indexrelid)) as size,
       s.idx_scan as scans
     from pg_stat_user_indexes s
     join pg_index i on i.indexrelid = s.indexrelid
     -- 主キーと一意制約は「使われていない」ように見えても消せない（正しさのために要る）
     where not i.indisunique and not i.indisprimary
       and s.idx_scan = 0
     order by pg_relation_size(s.indexrelid) desc`,
  );

  await table(
    "インデックスの使われ方",
    `select
       s.relname as table,
       s.indexrelname as index,
       s.idx_scan as scans,
       pg_size_pretty(pg_relation_size(s.indexrelid)) as size
     from pg_stat_user_indexes s
     order by s.idx_scan desc, pg_relation_size(s.indexrelid) desc
     limit 20`,
  );
}

if (show("tables")) {
  await table(
    "テーブルのサイズと状態",
    `select
       relname as table,
       n_live_tup as live,
       n_dead_tup as dead,
       -- seq_scan が多くて件数も多いなら、インデックスが足りていない可能性がある
       seq_scan, idx_scan,
       pg_size_pretty(pg_table_size(relid)) as heap,
       pg_size_pretty(pg_indexes_size(relid)) as indexes,
       to_char(last_autovacuum, 'MM-DD HH24:MI') as last_autovacuum
     from pg_stat_user_tables
     order by pg_total_relation_size(relid) desc`,
  );

  await table(
    "キャッシュヒット率",
    `select
       sum(heap_blks_hit) as hit,
       sum(heap_blks_read) as read,
       round(100.0 * sum(heap_blks_hit) / nullif(sum(heap_blks_hit) + sum(heap_blks_read), 0), 2) as hit_pct
     from pg_statio_user_tables`,
  );
}

if (show("locks")) {
  await table(
    "ロック待ち（待たせている側と待っている側）",
    `select
       waiting.pid              as waiting_pid,
       left(waiting.query, 60)  as waiting_query,
       blocking.pid             as blocking_pid,
       left(blocking.query, 60) as blocking_query,
       waiting.wait_event_type,
       waiting.wait_event
     from pg_stat_activity waiting
     join lateral unnest(pg_blocking_pids(waiting.pid)) as b(pid) on true
     join pg_stat_activity blocking on blocking.pid = b.pid`,
  );

  await table(
    "長時間トランザクション（idle in transaction を含む）",
    `select
       pid, state,
       round(extract(epoch from now() - xact_start))::int as xact_sec,
       left(query, 70) as query
     from pg_stat_activity
     where xact_start is not null and state <> 'idle'
       and now() - xact_start > interval '5 seconds'
     order by xact_start`,
  );
}

await pool.end();
