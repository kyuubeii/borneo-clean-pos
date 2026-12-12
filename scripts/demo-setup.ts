/**
 * The demo copy that the App Review login works on (see src/lib/demo.ts).
 *
 *   npx tsx scripts/demo-setup.ts fill <email>   empty the demo copy and fill it with sample data
 *   npx tsx scripts/demo-setup.ts check <email>  prove a demo login's reads and writes stay on the demo copy
 *   npx tsx scripts/demo-setup.ts on <email>     make that account a demo login
 *   npx tsx scripts/demo-setup.ts off            no demo logins: every account is back on the real books
 *
 * The demo copy's tables are created once with `prisma db push` against the
 * same database with `schema=demo` on both connection strings. `fill` and
 * `check` never change the real books; `on` and `off` write one setting there.
 */
import { liveDb, demoDb } from "../src/lib/db";
import { runAction } from "../src/lib/registry";
import "../src/lib/actions";
import { resetDemo, forgetDemoEmails } from "../src/lib/demo";
import { writeFile } from "fs/promises";

const real = async () => (await liveDb.$queryRawUnsafe<any[]>(`select
  (select count(*)::int from "public"."Customer") customers, (select count(*)::int from "public"."Job") jobs,
  (select count(*)::int from "public"."Invoice") invoices, (select count(*)::int from "public"."Payment") payments,
  (select count(*)::int from "public"."Expense") expenses, (select count(*)::int from "public"."AuditLog") audit,
  (select count(*)::int from "public"."Setting") settings, (select count(*)::int from "public"."User") users`))[0];
const same = (a: any, b: any) => JSON.stringify(a) === JSON.stringify(b);

async function main() {
  const [cmd, emailArg] = process.argv.slice(2);
  const email = (emailArg ?? "").trim().toLowerCase();
  const need = async () => {
    const u = await liveDb.user.findUnique({ where: { email } });
    if (!u) throw new Error(`No account with the email "${email}".`);
    if (u.role === "OWNER") throw new Error("The owner cannot be a demo login.");
    return u;
  };

  if (cmd === "fill") {
    await need();
    const before = await real();
    const out = await resetDemo([email]);
    const after = await real();
    if (!same(before, after)) throw new Error(`The real books changed during the fill: ${JSON.stringify(before)} -> ${JSON.stringify(after)}`);
    console.log("demo copy filled:", JSON.stringify(out));
    console.log("real books unchanged:", JSON.stringify(after));
  } else if (cmd === "check") {
    const u = await need();
    const ctx: any = { user: { id: u.id, email: u.email, name: u.name, role: u.role, staffId: null, demo: true }, source: "system" };
    const before = await real();
    const list: any = await runAction("customers.search", { limit: 50 }, ctx);
    if (!list.ok) throw new Error(list.error);
    const names: string[] = (list.data.customers ?? list.data).map((c: any) => c.name);
    const realNames = new Set((await liveDb.customer.findMany({ select: { name: true } })).map((c) => c.name));
    const leaked = names.filter((n) => realNames.has(n));
    console.log(`demo login sees ${names.length} customers, e.g. ${names.slice(0, 3).join(", ")}; real customers among them: ${leaked.length}`);
    const note = `demo-check-${Date.now()}`;
    const w: any = await runAction("expenses.record", { amountCents: 123, note, categoryName: "Demo check" }, ctx, { confirmed: true });
    if (!w.ok) throw new Error(w.error);
    const inDemo = (await liveDb.$queryRawUnsafe<any[]>(`select count(*)::int n from "demo"."Expense" where note = $1`, note))[0].n;
    const inReal = (await liveDb.$queryRawUnsafe<any[]>(`select count(*)::int n from "public"."Expense" where note = $1`, note))[0].n;
    const txn: any = await runAction("bookings.list", { limit: 1 }, ctx);
    const after = await real();
    // Tidy up on the demo copy only.
    await demoDb().$executeRawUnsafe(`delete from "demo"."Expense" where note = $1`, note);
    await demoDb().$executeRawUnsafe(`delete from "demo"."ExpenseCategory" where name = 'Demo check'`);
    await demoDb().$executeRawUnsafe(`delete from "demo"."AuditLog" where "userId" = $1 and action = 'expenses.record' and payload like $2`, u.id, `%${note}%`);
    console.log(`write landed on demo copy: ${inDemo}, on real books: ${inReal}; bookings.list ok: ${txn.ok}`);
    console.log("real books before:", JSON.stringify(before));
    console.log("real books after: ", JSON.stringify(after));
    if (leaked.length || inDemo !== 1 || inReal !== 0 || !same(before, after)) throw new Error("NOT SEPARATE");
    console.log("separate: yes");
  } else if (cmd === "on") {
    const u = await need();
    if (!(await demoDb().user.findUnique({ where: { id: u.id } }))) throw new Error("Fill the demo copy for this account first.");
    // Phones registered to this account on the real books would still get real notifications.
    const devices = await liveDb.pushDevice.findMany({ where: { userId: u.id } });
    if (devices.length) {
      const file = `backups/${new Date().toISOString().slice(0, 10)}-demo-login-push-devices.json`;
      await writeFile(file, JSON.stringify({ takenAt: new Date().toISOString(), devices }, null, 2));
      await liveDb.pushDevice.deleteMany({ where: { id: { in: devices.map((d) => d.id) } } });
      console.log(`removed ${devices.length} phone registration(s) of this account from the real books (backup: ${file})`);
    }
    await liveDb.setting.upsert({ where: { key: "demo.emails" }, create: { key: "demo.emails", value: email }, update: { value: email } });
    forgetDemoEmails();
    console.log(`${email} is now a demo login (takes up to a minute to reach every server).`);
  } else if (cmd === "off") {
    await liveDb.setting.deleteMany({ where: { key: "demo.emails" } });
    console.log("No demo logins. Every account is on the real books.");
  } else throw new Error("fill | check | on | off");
}
main().catch((e) => { console.error("STOPPED:", String(e.message || e).slice(0, 500)); process.exitCode = 1; })
  .finally(async () => { await liveDb.$disconnect(); try { await demoDb().$disconnect(); } catch {} });
