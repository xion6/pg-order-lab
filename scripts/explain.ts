/**
 * EXPLAIN ANALYZE を実行して、推定と実測のズレを目立つ形で表示する。
 *
 *   pnpm explain labs/week1-explain/01-seq-scan.sql
 *   pnpm explain -c "select * from orders where user_id = 1"
 *   pnpm explain <file> --pre "set enable_seqscan = off"   # 設定を変えて比べる
 *   pnpm explain <file> --no-analyze                       # 実行せず見積もりだけ
 *   pnpm explain <file> --text                             # psqlと同じテキスト計画
 *   pnpm explain <file> --save week2-before                # docs/results/ に保存
 *
 * 更新系SQLについて:
 *   EXPLAIN ANALYZE は実際にクエリを実行する。INSERT/UPDATE/DELETE をそのまま
 *   流すとデータが変わってしまうため、このスクリプトは更新系を検出したら
 *   トランザクションで包んでROLLBACKする（--commit を付けたときだけ確定する）。
 */
import { readFile, writeFile, mkdir } from "node:fs/promises";
import path from "node:path";
import { pool } from "../server/db.ts";

type PlanNode = {
  "Node Type": string;
  "Relation Name"?: string;
  "Index Name"?: string;
  "Plan Rows": number;
  "Actual Rows"?: number;
  "Actual Loops"?: number;
  "Actual Total Time"?: number;
  "Total Cost": number;
  "Join Type"?: string;
  "Scan Direction"?: string;
  "Filter"?: string;
  "Index Cond"?: string;
  "Hash Cond"?: string;
  "Rows Removed by Filter"?: number;
  "Sort Method"?: string;
  "Sort Space Used"?: number;
  "Shared Hit Blocks"?: number;
  "Shared Read Blocks"?: number;
  Plans?: PlanNode[];
};

const argv = process.argv.slice(2);
const flags = {
  analyze: !argv.includes("--no-analyze"),
  text: argv.includes("--text"),
  commit: argv.includes("--commit"),
  pre: [] as string[],
  save: undefined as string | undefined,
  sql: undefined as string | undefined,
  file: undefined as string | undefined,
};

for (let i = 0; i < argv.length; i++) {
  const arg = argv[i]!;
  if (arg === "--pre") flags.pre.push(argv[++i]!);
  else if (arg === "--save") flags.save = argv[++i]!;
  else if (arg === "-c") flags.sql = argv[++i]!;
  else if (!arg.startsWith("--") && !flags.file && !flags.sql) flags.file = arg;
}

if (!flags.file && !flags.sql) {
  console.error("usage: pnpm explain <file.sql> | -c \"<sql>\" [--pre <sql>] [--no-analyze] [--text] [--save <name>]");
  process.exit(1);
}

const sql = (flags.sql ?? (await readFile(flags.file!, "utf8"))).trim().replace(/;\s*$/, "");

// コメントを落として先頭のキーワードを見る
const firstKeyword =
  sql
    .replace(/--[^\n]*/g, "")
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .trim()
    .split(/\s+/)[0]
    ?.toLowerCase() ?? "";
const readOnly = firstKeyword === "select" || firstKeyword === "with" || firstKeyword === "table";

const options = [
  flags.analyze ? "analyze true" : null,
  "buffers true",
  "verbose false",
  "costs true",
  "settings true",
  flags.text ? "format text" : "format json",
]
  .filter(Boolean)
  .join(", ");

const client = await pool.connect();
const lines: string[] = [];
const out = (line = "") => {
  lines.push(line);
  console.log(line);
};

try {
  for (const pre of flags.pre) {
    await client.query(pre);
    out(`-- pre: ${pre}`);
  }

  const needsRollback = flags.analyze && !readOnly && !flags.commit;
  if (needsRollback) {
    await client.query("begin");
    out("-- 更新系SQLのため、トランザクション内で実行してROLLBACKする（--commit で確定）");
  }

  const started = performance.now();
  const result = await client.query(`explain (${options}) ${sql}`);
  const wall = performance.now() - started;

  if (needsRollback) await client.query("rollback");

  out();
  out(`# ${flags.file ?? "-c"}`);
  out();
  out("```sql");
  out(sql);
  out("```");
  out();

  if (flags.text) {
    out("```");
    for (const row of result.rows) out((row as Record<string, string>)["QUERY PLAN"]!);
    out("```");
  } else {
    const payload = (result.rows[0] as Record<string, unknown>)["QUERY PLAN"] as Array<{
      Plan: PlanNode;
      "Planning Time"?: number;
      "Execution Time"?: number;
    }>;
    const root = payload[0]!;

    out("```");
    const warnings: string[] = [];
    // Limit の下では「推定より実際が少ない」のが正常（必要な行数だけ取って止まる）。
    // そこを警告にすると本当のズレが埋もれるので、Limit配下かどうかを持ち回る
    const render = (node: PlanNode, depth: number, underLimit = false): void => {
      const loops = node["Actual Loops"] ?? 1;
      const est = node["Plan Rows"] * loops;
      const actual = node["Actual Rows"] !== undefined ? node["Actual Rows"] * loops : undefined;
      const label = [
        node["Node Type"],
        node["Join Type"] ? `(${node["Join Type"]})` : "",
        node["Relation Name"] ? `on ${node["Relation Name"]}` : "",
        node["Index Name"] ? `using ${node["Index Name"]}` : "",
      ]
        .filter(Boolean)
        .join(" ");

      const parts = [`${"  ".repeat(depth)}${label}`.padEnd(56)];
      parts.push(`est=${fmt(est)}`.padEnd(12));
      if (actual !== undefined) {
        const ratio = actual / Math.max(est, 1);
        const gap = Math.max(ratio, 1 / Math.max(ratio, 1e-9));
        // 過小推定（実際のほうが多い）は常に危ない。Nested Loopを選ばせる原因になる。
        // 過大推定は、Limitで打ち切っただけのこともあるので配下では警告しない
        const suspicious = ratio >= 10 || (ratio <= 0.1 && !underLimit);
        parts.push(`actual=${fmt(actual)}`.padEnd(15));
        parts.push(`${suspicious ? "!! " : "   "}x${gap.toFixed(1)}`.padEnd(11));
        parts.push(`${(node["Actual Total Time"] ?? 0).toFixed(1)}ms`);
        if (suspicious) {
          warnings.push(
            `${label}: 推定 ${fmt(est)} 行に対し実際 ${fmt(actual)} 行（${gap.toFixed(0)}倍のズレ）`,
          );
        }
      }
      // padEnd だけに頼ると、ノード名が長いときに次の列とくっつく
      out(parts.join(" "));

      const detail: string[] = [];
      if (node["Index Cond"]) detail.push(`Index Cond: ${node["Index Cond"]}`);
      if (node["Hash Cond"]) detail.push(`Hash Cond: ${node["Hash Cond"]}`);
      if (node["Filter"]) detail.push(`Filter: ${node["Filter"]}`);
      if (node["Rows Removed by Filter"]) {
        detail.push(`Rows Removed by Filter: ${fmt(node["Rows Removed by Filter"] * loops)}`);
      }
      if (node["Sort Method"]) {
        detail.push(`Sort: ${node["Sort Method"]} ${node["Sort Space Used"] ?? 0}kB`);
        if (node["Sort Method"].includes("external")) {
          warnings.push("ソートがディスクに落ちている（work_mem不足）");
        }
      }
      const hit = node["Shared Hit Blocks"] ?? 0;
      const read = node["Shared Read Blocks"] ?? 0;
      if (hit || read) detail.push(`Buffers: hit=${fmt(hit)} read=${fmt(read)}`);
      for (const line of detail) out(`${"  ".repeat(depth + 1)}- ${line}`);

      const limitAbove = underLimit || node["Node Type"] === "Limit";
      for (const child of node.Plans ?? []) render(child, depth + 1, limitAbove);
    };
    render(root.Plan, 0);
    out("```");
    out();
    out(`planning: ${(root["Planning Time"] ?? 0).toFixed(2)}ms  execution: ${(root["Execution Time"] ?? 0).toFixed(2)}ms  wall: ${wall.toFixed(0)}ms`);

    if (warnings.length > 0) {
      out();
      out("## 気になる点");
      for (const w of [...new Set(warnings)]) out(`- ${w}`);
    }
  }

  if (flags.save) {
    const dir = path.resolve(import.meta.dirname, "..", "docs", "results");
    await mkdir(dir, { recursive: true });
    const file = path.join(dir, `${flags.save}.md`);
    await writeFile(file, `${lines.join("\n")}\n`);
    console.log(`\nsaved: ${path.relative(process.cwd(), file)}`);
  }
} finally {
  client.release();
  await pool.end();
}

function fmt(n: number): string {
  return n >= 1_000_000
    ? `${(n / 1_000_000).toFixed(1)}M`
    : n >= 1_000
      ? `${(n / 1_000).toFixed(1)}k`
      : String(Math.round(n));
}
