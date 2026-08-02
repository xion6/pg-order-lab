import { pool } from "../server/db.ts";

const deadline = Date.now() + 60_000;

while (true) {
  try {
    await pool.query("select 1");
    console.log("db is ready");
    break;
  } catch (error) {
    if (Date.now() > deadline) {
      console.error("db did not become ready in 60s");
      throw error;
    }
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
}

await pool.end();
