/**
 * Demo logins: accounts that work on the demo copy instead of the real books.
 * There is one, the App Review account, so Apple can use every part of the app
 * without seeing or changing real customers and money.
 *
 * Which accounts are demo logins is the `demo.emails` setting on the real
 * books (comma-separated). With no such setting, nothing here has any effect.
 */
import { Prisma } from "@prisma/client";
import { liveDb, demoDb, runInDemo, DEMO_SCHEMA } from "./db";
import { fillDemoData, CLEAR_ORDER } from "../../prisma/demo-data";

let cached: { at: number; emails: string[] } | null = null;
export async function demoEmails(): Promise<string[]> {
  if (cached && Date.now() - cached.at < 60_000) return cached.emails;
  const s = await liveDb.setting.findUnique({ where: { key: "demo.emails" } });
  const emails = (s?.value ?? "").split(",").map((e) => e.trim().toLowerCase()).filter(Boolean);
  cached = { at: Date.now(), emails };
  return emails;
}
export const forgetDemoEmails = () => { cached = null; };
export const isDemoEmail = async (email: string) => (await demoEmails()).includes(email.trim().toLowerCase());

/** Runs a request's work on the right copy for the person who made it. */
export function asUser<T>(user: { demo?: boolean } | null | undefined, fn: () => T): T {
  return user?.demo ? runInDemo(fn) : fn();
}

/** What a demo login may not do even on the demo copy: these reach outside the database (real sign-in accounts). */
export const blockedInDemo = (action: string) => action.startsWith("users.") || action.startsWith("demo.");

const testing = () => !!process.env.POLISH_TEST_CLIENT;

/**
 * Empties the demo copy and fills it with fresh sample data, then puts the demo
 * logins back so they can still sign in to it. The real books are not touched:
 * the wipe names the demo schema in the SQL itself.
 */
export async function resetDemo(emails?: string[]) {
  const demo = demoDb();
  if (testing()) {
    // The seed's own order, then what it leaves alone (settings and the like).
    for (const m of [...CLEAR_ORDER, "pushDevice", "setting", "capitalEntry"]) await (demo as any)[m].deleteMany();
  } else {
    const tables = Prisma.dmmf.datamodel.models.map((m) => `"${DEMO_SCHEMA}"."${m.dbName ?? m.name}"`);
    await demo.$executeRawUnsafe(`TRUNCATE TABLE ${tables.join(", ")} CASCADE`);
    // Before writing sample data through the client, prove its writes land in
    // the demo schema and nowhere else.
    const stamp = `check-${Date.now()}`;
    await demo.setting.create({ data: { key: "demo.marker", value: stamp } });
    const there: any[] = await liveDb.$queryRawUnsafe(`SELECT count(*)::int AS n FROM "${DEMO_SCHEMA}"."Setting" WHERE key = 'demo.marker' AND value = $1`, stamp);
    const here: any[] = await liveDb.$queryRawUnsafe(`SELECT count(*)::int AS n FROM "public"."Setting" WHERE key = 'demo.marker'`);
    if (here[0].n !== 0) await liveDb.$executeRawUnsafe(`DELETE FROM "public"."Setting" WHERE key = 'demo.marker'`);
    if (there[0].n !== 1 || here[0].n !== 0) throw new Error("The demo copy is not separate from the real books. Nothing was filled in.");
    await demo.setting.delete({ where: { key: "demo.marker" } });
  }
  const counts = await fillDemoData(demo);
  // The demo logins exist on the real books (that is where sign-in looks them
  // up); the demo copy needs the same people so their work has an owner.
  for (const email of emails ?? await demoEmails()) {
    const u = await liveDb.user.findUnique({ where: { email } });
    if (u) await demo.user.create({ data: { id: u.id, email: u.email, name: u.name, authUserId: u.authUserId, password: "", role: u.role, active: u.active, locale: u.locale } });
  }
  const at = new Date().toISOString();
  await demo.setting.create({ data: { key: "demo.lastResetAt", value: at } });
  return { resetAt: at, ...counts };
}

/** What the demo logins have done on the demo copy since it was last reset. */
export async function demoStatus() {
  const emails = await demoEmails();
  if (!emails.length) return { enabled: false, emails, lastResetAt: null, signIns: [], changes: [] };
  const users = await liveDb.user.findMany({ where: { email: { in: emails } }, select: { id: true } });
  const ids = users.map((u) => u.id);
  const demo = demoDb();
  const last = await demo.setting.findUnique({ where: { key: "demo.lastResetAt" } });
  const changes = await demo.auditLog.findMany({ where: { userId: { in: ids } }, orderBy: { createdAt: "desc" }, take: 100,
    select: { id: true, action: true, ok: true, source: true, createdAt: true } });
  // Signing in is recorded on the real books' activity log, as for everyone.
  const signIns = await liveDb.auditLog.findMany({ where: { userId: { in: ids }, action: "auth.signIn" }, orderBy: { createdAt: "desc" }, take: 20,
    select: { id: true, createdAt: true } });
  return { enabled: true, emails, lastResetAt: last?.value ?? null, signIns, changes };
}
