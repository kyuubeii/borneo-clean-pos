/**
 * Bulk entry: notes read into proposed entries, and the confirmed ones saved.
 * The model is replaced by a stand-in that answers with fixed JSON, so this
 * tests everything around it: codes checked against real records, duplicates,
 * what cannot be saved, and what saving does to the books. Against a disposable
 * SQLite copy of the schema; never imports the live client. Run through
 * `npm run test:polish`.
 */
import assert from "node:assert/strict";
import { createRequire } from "node:module";
const require = createRequire(import.meta.url);

async function main() {
  const path = process.env.POLISH_TEST_CLIENT;
  if (!path || !path.includes("borneo-polish-test")) throw new Error("Use npm run test:polish; an isolated client is required.");
  const { PrismaClient } = require(path);
  const client = new PrismaClient();
  (globalThis as any).prisma = client;
  for (const k of ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_KEY"]) delete process.env[k];
  const { runAction } = await import("../src/lib/registry");
  await import("../src/lib/actions");
  const { readNotes } = await import("../src/lib/bulk");
  const { businessClock } = await import("../src/lib/dates");

  // A real account, so its actions reach the activity log (the log row points at the user).
  const ownerRow = await client.user.create({ data: { email: "bulk-owner@test.local", name: "Owner", password: "", role: "OWNER" } });
  const owner: any = { user: { id: ownerRow.id, role: "OWNER", name: "Owner" }, source: "ui" };
  const cleaner: any = { user: { id: "c", role: "STAFF", name: "Cleaner" }, source: "ui" };
  const act = async (name: string, input: any, ctx: any = owner) => {
    const r: any = await runAction(name, input, ctx, { confirmed: true });
    if (!r.ok) throw new Error(r.error);
    return r.data;
  };

  const now = new Date();
  const ago = (n: number) => new Date(now.getTime() - n * 86400000);
  const dateOf = (d: Date) => businessClock(d).date;
  const lim = await client.customer.create({ data: { name: "Bulk Lim" } });
  const wong = await client.customer.create({ data: { name: "Bulk Wong" } });
  const aini = await client.staff.create({ data: { name: "Bulk Aini" } });
  const jong = await client.staff.create({ data: { name: "Bulk Jong" } });
  const job = (ref: string, customerId: string, daysAgo: number, cents: number) =>
    client.job.create({ data: { ref, customerId, scheduledAt: ago(daysAgo), revenueCents: cents } });
  const limJob = await job("BK-J1", lim.id, 4, 18000);
  const wongA = await job("BK-J2", wong.id, 6, 12000);
  const wongB = await job("BK-J3", wong.id, 5, 12000);
  const doneJob = await job("BK-J4", lim.id, 3, 9000);

  // The stand-in model: it finds the codes the prompt gave these records, the way the real one reads them.
  let seen = "";
  const code = (needle: string) => { const m = seen.match(new RegExp(`^(j\\d+) \\| [^\\n]*${needle}`, "m")); assert.ok(m, `prompt lists ${needle}`); return m![1]; };
  const staffCode = (name: string) => { const m = seen.match(new RegExp(`(s\\d+) ${name}`)); assert.ok(m, `prompt lists ${name}`); return m![1]; };
  const reading = (make: () => any[]) => readNotes("notes", { now, complete: async (messages: any[]) => {
    seen = messages.map((m) => m.content).join("\n");
    return "Here you go:\n```json\n" + JSON.stringify({ items: make() }) + "\n```";
  } });

  let passed = 0;
  async function check(name: string, fn: () => Promise<void> | void) { await fn(); passed++; console.log(`PASS ${name}`); }
  const paidOn = dateOf(ago(2));

  await check("a payment is matched to its job and nothing is saved by reading", async () => {
    const r = await reading(() => [{ kind: "collected", line: "lim 180 transfer to jong", job: code("Bulk Lim \\| price RM 180"), amount: 180, date: paidOn, method: "bank", staff: staffCode("Bulk Jong") }]);
    const p = r.items[0];
    assert.equal(p.jobId, limJob.id);
    assert.equal(p.amountCents, 18000);
    assert.equal(p.method, "BANK");
    assert.equal(p.staffId, jong.id);
    assert.equal(p.problem, null);
    assert.equal(p.duplicate, false);
    assert.equal(await client.payment.count({ where: { customerId: lim.id } }), 0);
    assert.equal(await client.invoice.count({ where: { customerId: lim.id } }), 0);
  });

  await check("saving it invoices the job on the job's date and receipts it on the day it was paid", async () => {
    const out = await act("bulk.apply", { items: [{ kind: "collected", line: "lim 180 transfer to jong", jobId: limJob.id, amountCents: 18000, date: paidOn, method: "BANK", staffId: jong.id }] });
    assert.equal(out.saved, 1);
    const j = await client.job.findUnique({ where: { id: limJob.id }, include: { invoice: { include: { payments: true } } } });
    assert.ok(j.invoice, "the job is invoiced");
    assert.equal(dateOf(j.invoice.issuedAt), dateOf(limJob.scheduledAt));
    assert.equal(j.invoice.status, "PAID");
    const pay = j.invoice.payments[0];
    assert.equal(pay.amountCents, 18000);
    assert.equal(dateOf(pay.paidAt), paidOn);
    assert.equal(pay.receivedById, jong.id);
    assert.match(pay.note, /lim 180 transfer to jong/);
    assert.equal(j.status, "SCHEDULED", "the job's status is left alone");
  });

  await check("the same note read again is caught as already paid", async () => {
    const r = await reading(() => [{ kind: "collected", line: "lim 180", job: code("Bulk Lim \\| price RM 180"), amount: 180, date: paidOn }]);
    assert.equal(r.items[0].duplicate, true);
    assert.match(r.items[0].problem!, /already paid in full/);
  });

  await check("'paid' with no figure means the full amount owed", async () => {
    const r = await reading(() => [{ kind: "collected", line: "wong paid", job: code("Bulk Wong"), amount: null, date: paidOn }]);
    assert.equal(r.items[0].amountCents, 12000);
    assert.equal(r.items[0].problem, null);
    assert.match(r.items[0].warnings.join(" "), /full RM 120 owed/);
  });

  await check("a job the model made up never becomes an entry", async () => {
    const r = await reading(() => [{ kind: "collected", line: "someone 70", job: "j999", amount: 70, date: paidOn }]);
    assert.equal(r.items[0].jobId, null);
    assert.ok(r.items[0].problem);
  });

  await check("a note that fits two jobs asks which, and cannot be saved until answered", async () => {
    const r = await reading(() => [{ kind: "collected", line: "wong 120", job: null, candidates: [code("Bulk Wong"), "j999"], amount: 120, date: paidOn, question: "Which Wong job?" }]);
    const p = r.items[0];
    assert.equal(p.jobId, null);
    assert.equal(p.question, "Which Wong job?");
    assert.equal(p.options.length, 1, "the made-up candidate is dropped");
    assert.match(p.options[0].label, /Bulk Wong/);
    assert.equal(p.options[0].customer, "Bulk Wong");
    const out = await act("bulk.apply", { items: [{ kind: "collected", line: "wong 120", amountCents: 12000, date: paidOn }] });
    assert.equal(out.saved, 0);
    assert.match(out.results[0].error, /Pick the job/);
  });

  await check("more than is owed is refused before and at saving", async () => {
    const r = await reading(() => [{ kind: "collected", line: "wong 500", job: code("Bulk Wong"), amount: 500, date: paidOn }]);
    assert.match(r.items[0].problem!, /more than/);
    const out = await act("bulk.apply", { items: [{ kind: "collected", line: "wong 500", jobId: wongA.id, amountCents: 50000, date: paidOn }] });
    assert.equal(out.saved, 0);
    assert.equal(await client.payment.count({ where: { customerId: wong.id } }), 0);
  });

  await check("one bad entry does not stop the others", async () => {
    const out = await act("bulk.apply", { items: [
      { kind: "collected", line: "wong 500", jobId: wongB.id, amountCents: 50000, date: paidOn },
      { kind: "spent", line: "petrol 50", amountCents: 5000, date: paidOn, category: "Petrol" },
      { kind: "labour", line: "aini 70 wong", jobId: wongA.id, staffId: aini.id, amountCents: 7000 },
      { kind: "jobDone", line: "lim done", jobId: doneJob.id },
    ] });
    assert.equal(out.saved, 3);
    assert.equal(out.failed, 1);
    const e = await client.expense.findFirst({ where: { note: { contains: "petrol 50" } }, include: { category: true } });
    assert.equal(e.amountCents, 5000);
    assert.equal(e.category.name, "Petrol");
    assert.equal(dateOf(e.spentAt), paidOn);
    assert.equal((await client.jobAssignment.findFirst({ where: { jobId: wongA.id, staffId: aini.id } })).labourCents, 7000);
    assert.equal((await client.job.findUnique({ where: { id: doneJob.id } })).status, "COMPLETED");
  });

  await check("an expense or a finished job already recorded is flagged", async () => {
    const r = await reading(() => [
      { kind: "spent", line: "petrol 50", amount: 50, date: paidOn, category: "Petrol" },
      { kind: "spent", line: "soap 12.37", amount: 12.37, date: null, category: null },
      { kind: "jobDone", line: "lim done", job: code("Bulk Lim \\| price RM 90") },
    ]);
    assert.equal(r.items[0].duplicate, true);
    assert.equal(r.items[1].duplicate, false);
    assert.equal(r.items[1].date, dateOf(now), "no date in the note means today");
    assert.equal(r.items[1].category, "General");
    assert.equal(r.items[2].duplicate, true);
  });

  await check("what is not bookkeeping is listed, not entered", async () => {
    const r = await reading(() => [{ kind: "other", line: "gave jong 3000", reason: "A settlement with a partner." }]);
    assert.equal(r.items[0].kind, "other");
    assert.match(r.items[0].problem!, /settlement/);
    const bad: any = await runAction("bulk.apply", { items: [{ kind: "other", line: "gave jong 3000" }] }, owner, { confirmed: true });
    assert.equal(bad.ok, false);
  });

  await check("lists say who entered a payment and an expense", async () => {
    const pays = await act("payments.list", { customerId: lim.id });
    assert.equal(pays.find((p: any) => p.amountCents === 18000)?.enteredBy, "Owner");
    const exps = await act("expenses.list", {});
    assert.equal(exps.find((e: any) => e.note?.includes("petrol 50"))?.enteredBy, "Owner");
    const direct = await client.expense.create({ data: { ref: "BK-EXP-DIRECT", amountCents: 999, note: "written without an action" } });
    assert.equal((await act("expenses.list", {})).find((e: any) => e.id === direct.id)?.enteredBy, null);
  });

  await check("remarks come back in Chinese when asked", async () => {
    const r = await readNotes("notes", { now, lang: "zh", complete: async (messages: any[]) => {
      seen = messages.map((m) => m.content).join("\n");
      return JSON.stringify({ items: [{ kind: "spent", line: "soap 12", amount: 12, date: null }, { kind: "collected", line: "x 5", job: "j999", amount: 5 }] });
    } });
    assert.match(seen, /Simplified Chinese/);
    assert.equal(r.items[0].warnings[0], "记录里没有日期，使用今天的日期。");
    assert.equal(r.items[1].problem, "找不到对应的工作。");
  });

  await check("a cleaner cannot read or save notes, and a broken reply is an error, not entries", async () => {
    const denied: any = await runAction("bulk.apply", { items: [{ kind: "spent", amountCents: 100 }] }, cleaner, { confirmed: true });
    assert.equal(denied.code, "FORBIDDEN");
    const deniedRead: any = await runAction("bulk.read", { text: "x" }, cleaner);
    assert.equal(deniedRead.code, "FORBIDDEN");
    await assert.rejects(readNotes("notes", { now, complete: async () => "Sorry, I can't help with that." }), /could not be read/);
    await assert.rejects(readNotes("   ", { now, complete: async () => "{}" }), /no notes/);
  });

  console.log(`\n${passed} bulk entry checks passed.`);
  await client.$disconnect();
}

main().catch((e) => { console.error(e); process.exit(1); });
