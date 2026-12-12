import { mkdtempSync, readFileSync, writeFileSync, mkdirSync, rmSync, copyFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { resolve, join } from "node:path";
import { spawnSync } from "node:child_process";

// Generate a separate SQLite client; never push the application's Postgres schema.
const scratch = mkdtempSync(join(tmpdir(), "borneo-polish-test-"));
const localTemp = resolve("scripts/.tmp");
mkdirSync(localTemp, { recursive: true });
const schemaPath = join(localTemp, `polish-${process.pid}.prisma`);
const clientPath = join(scratch, "client");
const databasePath = join(scratch, "test.db");
// A second empty database with the same tables, standing in for the demo copy.
const demoPath = join(scratch, "demo.db");
const schema = readFileSync("prisma/schema.prisma", "utf8")
  .replace('provider = "prisma-client-js"', `provider = "prisma-client-js"\n  output = ${JSON.stringify(clientPath)}`)
  .replace('provider  = "postgresql"', 'provider  = "sqlite"')
  .replace('url       = env("DATABASE_URL")', `url = ${JSON.stringify(`file:${databasePath}`)}`)
  .replace('  directUrl = env("DIRECT_URL")', '');
if (schema.includes('provider  = "postgresql"') || schema.includes('env("DATABASE_URL")')) throw new Error("Test schema must be isolated");
writeFileSync(schemaPath, schema);
writeFileSync(databasePath, "");
const run = (bin, args, extra = {}) => {
  const result = spawnSync(resolve("node_modules/.bin", bin), args, { stdio: "inherit", env: { ...process.env, PRISMA_GENERATE_SKIP_AUTOINSTALL: "1", ...extra } });
  if (result.status !== 0) throw new Error(`${bin} exited with ${result.status}: ${result.error ?? "see output"}`);
};
// `--ai` runs the real-model assistant check instead (uses OpenRouter credit).
const aiOnly = process.argv.includes("--ai");
try {
  run("prisma", ["generate", "--schema", schemaPath]);
  run("prisma", ["db", "push", "--schema", schemaPath, "--skip-generate"]);
  copyFileSync(databasePath, demoPath);
  if (aiOnly) { run("tsx", ["scripts/ai-eval.ts"], { POLISH_TEST_CLIENT: clientPath }); }
  else {
  run("tsx", ["scripts/polish.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/push.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/reminders.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/cancel.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/access.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/merge.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/collect.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/ledger.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/ai-tools.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/contact.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/bulk.test.ts"], { POLISH_TEST_CLIENT: clientPath });
  run("tsx", ["scripts/demo.test.ts"], { POLISH_TEST_CLIENT: clientPath, POLISH_DEMO_DB: demoPath });
  run("tsx", ["scripts/clock.test.ts"], { TZ: "UTC" });
  }
} finally {
  rmSync(schemaPath, { force: true });
  rmSync(scratch, { recursive: true, force: true });
}
