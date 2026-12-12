/**
 * The demo copy: a demo login (the App Review account) works on sample data in
 * a separate database and can never read or change the real books. Two
 * throwaway SQLite databases stand in for the two Postgres schemas. Run through
 * `npm run test:polish`.
 */
import assert from "node:assert/strict";
import { createRequire } from "node:module";
const require = createRequire(import.meta.url);

async function main() {
  const path = process.env.POLISH_TEST_CLIENT, demoPath = process.env.POLISH_DEMO_DB;
  if (!path || !path.includes("borneo-polish-test") || !demoPath?.includes("borneo-polish-test")) throw new Error("Use npm run test:polish; isolated databases are required.");
  const { PrismaClient } = require(path);
  const real = new PrismaClient();
  const demo = new PrismaClient({ datasources: { db: { url: `file:${demoPath}` } } });
  (globalThis as any).prisma = real;
  (globalThis as any).prismaDemo = demo;
  for (const k of ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_KEY"]) delete process.env[k];
  const { runAction } = await import("../src/lib/registry");
  await import("../src/lib/actions");
  const { db, inDemo, runInDemo, keepScope } = await import("../src/lib/db");
  const { resetDemo, isDemoEmail, forgetDemoEmails, asUser } = await import("../src/lib/demo");

  const EMAIL = "review@demo.test";
  const reviewer = await real.user.create({ data: { email: EMAIL, name: "App Review", password: "", role: "ADMIN", authUserId: "auth-review" } });
  const owner: any = { user: { id: "o", role: "OWNER", name: "Owner" }, source: "ui" };
  const review: any = { user: { id: reviewer.id, role: "ADMIN", name: "App Review", email: EMAIL, demo: true }, source: "ui" };
  const act = async (name: string, input: any, ctx: any) => {
    const r: any = await runAction(name, input, ctx, { confirmed: true });
    if (!r.ok) throw new Error(`${name}: ${r.error}`);
    return r.data;
  };
  const realCustomer = await real.customer.create({ data: { name: "Real Customer Only" } });
  const realJob = await real.job.create({ data: { ref: "DM-REAL-1", customerId: realCustomer.id, scheduledAt: new Date(), revenueCents: 10000 } });
  const tally = async (c: any) => ({ customers: await c.customer.count(), jobs: await c.job.count(), invoices: await c.invoice.count(),
    payments: await c.payment.count(), expenses: await c.expense.count(), audit: await c.auditLog.count(), staff: await c.staff.count() });

  let passed = 0;
  async function check(name: string, fn: () => Promise<void> | void) { await fn(); passed++; console.log(`PASS ${name}`); }

  await check("nobody is a demo login until the setting names them", async () => {
    assert.equal(await isDemoEmail(EMAIL), false);
    await real.setting.create({ data: { key: "demo.emails", value: " Review@Demo.Test " } });
    forgetDemoEmails();
    assert.equal(await isDemoEmail(EMAIL), true);
    assert.equal(await isDemoEmail("owner@demo.test"), false);
  });

  const before = await tally(real);
  await check("filling the demo copy leaves the real books exactly as they were", async () => {
    const out = await resetDemo();
    assert.ok(out.customers >= 10 && out.jobs > 50);
    assert.deepEqual(await tally(real), before);
    assert.equal((await demo.user.findUnique({ where: { id: reviewer.id } }))?.email, EMAIL, "the demo login exists on the demo copy");
    assert.equal(await demo.customer.count({ where: { name: "Real Customer Only" } }), 0);
  });

  await check("`db` is the real books outside a demo scope and the demo copy inside, across awaits", async () => {
    assert.equal(inDemo(), false);
    assert.equal(await db.customer.count({ where: { name: "Real Customer Only" } }), 1);
    await runInDemo(async () => {
      await new Promise((r) => setTimeout(r, 5));
      assert.equal(inDemo(), true);
      assert.equal(await db.customer.count({ where: { name: "Real Customer Only" } }), 0);
      assert.equal(await db.$transaction(async (tx: any) => tx.customer.count({ where: { name: "Real Customer Only" } })), 0);
    });
    assert.equal(inDemo(), false);
    const later = runInDemo(() => keepScope(() => inDemo()));
    assert.equal(later(), true, "a callback kept for later remembers its copy");
    assert.equal(await asUser({ demo: true }, async () => inDemo()), true);
    assert.equal(await asUser({}, async () => inDemo()), false);
    assert.equal(await asUser(null, async () => inDemo()), false);
  });

  await check("the demo login reads sample data, never real customers", async () => {
    const staff = await act("staff.list", {}, review);
    assert.ok(staff.some((s: any) => s.name === "Aisyah Binti Omar"));
    const all = await act("customers.search", { limit: 50 }, review);
    const names = (all.customers ?? all).map((c: any) => c.name);
    assert.ok(names.includes("Tan Ai Lin") && !names.includes("Real Customer Only"));
    const peek: any = await runAction("customers.get", { customerId: realCustomer.id }, review);
    assert.ok(!peek.ok || !peek.data, "a real customer cannot be opened by id");
    const mine: any = await runAction("customers.get", { customerId: realCustomer.id }, owner);
    assert.equal(mine.ok, true);
  });

  await check("what the demo login writes lands on the demo copy, with its audit row, and nowhere else", async () => {
    const was = await tally(real);
    await act("expenses.record", { amountCents: 4321, note: "demo-write-1", categoryName: "Demo cat" }, review);
    assert.equal(await demo.expense.count({ where: { note: "demo-write-1" } }), 1);
    assert.equal(await demo.auditLog.count({ where: { userId: reviewer.id, action: "expenses.record" } }), 1);
    assert.deepEqual(await tally(real), was);
    assert.equal(await real.expenseCategory.count({ where: { name: "Demo cat" } }), 0);
  });

  await check("the owner's work still lands on the real books, even when started inside a demo scope", async () => {
    const was = await demo.expense.count();
    await act("expenses.record", { amountCents: 1111, note: "real-write-1" }, owner);
    await runInDemo(() => act("expenses.record", { amountCents: 1112, note: "real-write-2" }, owner));
    assert.equal(await real.expense.count({ where: { note: { in: ["real-write-1", "real-write-2"] } } }), 2);
    assert.equal(await demo.expense.count(), was);
  });

  await check("demo and real requests running at the same moment never cross", async () => {
    // One of each at a time: two expenses recorded at the same instant on the
    // same books can be handed the same reference, which is not what this checks.
    for (let n = 0; n < 12; n++) await Promise.all([
      act("expenses.record", { amountCents: 100 + n, note: `mix-demo-${n}` }, review),
      act("expenses.record", { amountCents: 200 + n, note: `mix-real-${n}` }, owner),
      act("staff.list", {}, n % 2 ? review : owner),
    ]);
    assert.equal(await real.expense.count({ where: { note: { startsWith: "mix-real-" } } }), 12);
    assert.equal(await real.expense.count({ where: { note: { startsWith: "mix-demo-" } } }), 0);
    assert.equal(await demo.expense.count({ where: { note: { startsWith: "mix-demo-" } } }), 12);
    assert.equal(await demo.expense.count({ where: { note: { startsWith: "mix-real-" } } }), 0);
  });

  await check("invoicing and taking a payment as the demo login stays on the demo copy", async () => {
    const was = await tally(real);
    const job = await demo.job.findFirst({ where: { invoiceId: null, status: { not: "CANCELLED" }, revenueCents: { gt: 0 } } });
    assert.ok(job, "the sample data has an uninvoiced job");
    const out = await act("bulk.apply", { items: [{ kind: "collected", line: "demo paid", jobId: job.id, amountCents: 100 }] }, review);
    assert.equal(out.saved, 1, JSON.stringify(out.results));
    assert.ok((await demo.job.findUnique({ where: { id: job.id } })).invoiceId);
    assert.equal(await demo.payment.count({ where: { note: { contains: "demo paid" } } }), 1);
    assert.deepEqual(await tally(real), was);
  });

  await check("a real record's id is nothing to the demo login", async () => {
    const r: any = await runAction("jobs.updateStatus", { jobId: realJob.id, status: "COMPLETED" }, review, { confirmed: true });
    assert.equal(r.ok, false);
    assert.equal((await real.job.findUnique({ where: { id: realJob.id } })).status, "SCHEDULED");
  });

  await check("a demo login cannot manage sign-in accounts or the demo itself, whatever its role", async () => {
    const boss: any = { user: { ...review.user, role: "OWNER" }, source: "ui" };
    for (const [name, input] of [["users.create", { name: "x", email: "x@x.test", password: "password1", role: "ADMIN" }], ["demo.reset", {}]] as const) {
      const r: any = await runAction(name, input, boss, { confirmed: true });
      assert.equal(r.ok, false, name);
      assert.match(r.error, /switched off on the demo login/);
    }
    const hidden: any = await runAction("demo.status", {}, review);
    assert.equal(hidden.code, "FORBIDDEN");
  });

  await check("the owner sees what the demo login did, and a reset undoes all of it", async () => {
    await real.auditLog.create({ data: { userId: reviewer.id, actorName: "App Review", action: "auth.signIn" } });
    const status = await act("demo.status", {}, owner);
    assert.equal(status.enabled, true);
    assert.ok(status.changes.some((c: any) => c.action === "expenses.record"));
    assert.equal(status.signIns.length, 1);
    const was = await tally(real);
    const out = await act("demo.reset", {}, owner);
    assert.ok(out.resetAt);
    assert.equal(await demo.expense.count({ where: { note: { startsWith: "mix-demo-" } } }), 0);
    assert.equal(await demo.payment.count({ where: { note: { contains: "demo paid" } } }), 0);
    assert.equal((await act("demo.status", {}, owner)).changes.length, 0);
    assert.ok(await demo.user.findUnique({ where: { id: reviewer.id } }), "the demo login is put back");
    // The reset itself is the owner's action, so it is logged on the real books; nothing else there moves.
    const now = await tally(real);
    assert.deepEqual({ ...now, audit: 0 }, { ...was, audit: 0 });
    assert.equal(await real.expense.count({ where: { note: { startsWith: "mix-real-" } } }), 12);
  });

  await check("with the setting removed the demo is off", async () => {
    await real.setting.delete({ where: { key: "demo.emails" } });
    forgetDemoEmails();
    assert.equal(await isDemoEmail(EMAIL), false);
    assert.equal((await act("demo.status", {}, owner)).enabled, false);
  });

  console.log(`\n${passed} demo copy checks passed.`);
  await real.$disconnect(); await demo.$disconnect();
}

main().catch((e) => { console.error(e); process.exit(1); });
