import { pool, withTransaction } from "../server/db.ts";

type ColumnRow = { column_name: string };
type LegacyMigrationRow = { filename: string };

try {
  const columns = await pool.query<ColumnRow>(
    `select column_name
     from information_schema.columns
     where table_schema = current_schema()
       and table_name = 'schema_migrations'`,
  );
  const names = new Set(columns.rows.map((row) => row.column_name));

  if (names.size === 0 || names.has("version")) {
    // 空DBではdbmateがテーブルを作る。移行済みDBでは何もしない。
  } else if (!names.has("filename")) {
    throw new Error("schema_migrations has neither version nor filename column");
  } else {
    const legacy = await pool.query<LegacyMigrationRow>(
      "select filename from schema_migrations order by filename",
    );
    const versions = legacy.rows.map(({ filename }) => {
      const version = filename.match(/^\d+/)?.[0];
      if (!version) throw new Error(`migration filename has no numeric version: ${filename}`);
      return { filename, version };
    });

    if (new Set(versions.map(({ version }) => version)).size !== versions.length) {
      throw new Error("legacy migrations contain duplicate numeric versions");
    }

    await withTransaction(async (client) => {
      await client.query("alter table schema_migrations rename column filename to version");
      for (const { filename, version } of versions) {
        await client.query("update schema_migrations set version = $1 where version = $2", [
          version,
          filename,
        ]);
      }
      await client.query("alter table schema_migrations alter column version type varchar(255)");
      await client.query("alter table schema_migrations drop column if exists applied_at");
    });

    console.log(`adopted ${versions.length} migration record(s) for dbmate`);
  }
} finally {
  await pool.end();
}
