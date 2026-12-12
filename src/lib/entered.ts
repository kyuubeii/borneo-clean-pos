import { db } from "./db";

/**
 * Who recorded each payment or expense, by id, read from the activity log.
 *
 * The records carry no "entered by" of their own, and the log already says who
 * ran the action that made each one. A payment is matched on its reference and
 * an expense on its id, both within two minutes of the record's own creation
 * time, because references can be reused. Anything made outside the actions
 * (an import script writing rows directly) has no entry and is left out.
 */
export async function enteredBy(kind: "payment" | "expense", rows: { id: string; ref: string; createdAt: Date }[]): Promise<Map<string, string>> {
  const out = new Map<string, string>();
  if (!rows.length) return out;
  const slack = 2 * 60_000;
  const times = rows.map((r) => r.createdAt.getTime());
  const logs = await db.auditLog.findMany({
    where: { ok: true, action: kind === "payment" ? "payments.record" : "expenses.record",
      createdAt: { gte: new Date(Math.min(...times) - slack), lte: new Date(Math.max(...times) + slack) } },
    select: { actorName: true, result: true, createdAt: true },
  });
  for (const r of rows) {
    const needle = kind === "payment" ? `"paymentRef":"${r.ref}"` : `"id":"${r.id}"`;
    const hit = logs.find((l) => !!l.result?.includes(needle) && Math.abs(l.createdAt.getTime() - r.createdAt.getTime()) <= slack);
    if (hit) out.set(r.id, hit.actorName);
  }
  return out;
}
