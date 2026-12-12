import { z } from "zod";
import { db } from "../db";
import { optionalId } from "../schema";
import { defineAction } from "../registry";
import { startOfDay, endOfDay, startOfMonth, endOfMonth, addDays, isoDate, businessClock, businessDayStart } from "../dates";
import { invoiceTotals } from "./finance";
import { jobLabour, labourFor } from "../labour";
import { addressLine } from "../contact";

/**
 * Expenses that count as a cost. One booked against a job that was then
 * cancelled does not: in this business a cancelled job carries neither income
 * nor cost. Expenses with no job always count.
 */
export const countedExpense = { NOT: { job: { is: { status: "CANCELLED" } } } };

/**
 * The expenses the P&L deducts: everything not tied to a job, plus what the jobs
 * actually finished cost. A job still on the calendar has earned no sales yet, so
 * deducting what has already been paid out on it would understate profit; those costs
 * join the P&L once the job is done, alongside the sales it brings in. They land in the
 * month they were spent, which is the job's own month -- a job expense is dated on the
 * day of the job. Record one in a different month from its job and the two would part
 * company again, so keep them together.
 */
const earnedExpense = { OR: [{ jobId: null }, { job: { is: { status: "COMPLETED" } } }] };

function range(from?: string, to?: string) {
  const gte = from ? startOfDay(new Date(from)) : startOfMonth(new Date());
  const lte = to ? endOfDay(new Date(to)) : endOfMonth(new Date());
  return { gte, lte };
}

/** Revenue is recognised from payments received, not invoices raised. */
async function revenueIn(gte: Date, lte: Date) {
  // Summed in the database, in one round trip. Loading every payment row to add
  // it up in JS cost the same trip but grew with the table.
  const rows = await db.payment.groupBy({
    by: ["isRefund"], _sum: { amountCents: true }, where: { paidAt: { gte, lte } },
  });
  return rows.reduce((a, r) => a + (r.isRefund ? -1 : 1) * (r._sum.amountCents ?? 0), 0);
}

/**
 * What is still unpaid for one job on an invoice. An invoice for one job owes
 * its balance. One that bills several visits (a combined invoice) has its
 * payments applied to the oldest visits first, so each month owes only for its
 * own visits instead of every month showing the whole balance.
 */
export function unpaidOnJob(inv: any, jobId: string) {
  const balance = Math.max(0, invoiceTotals(inv).balance);
  const jobs = (inv.jobs ?? []).filter((j: any) => j.status !== "CANCELLED")
    .sort((a: any, b: any) => a.scheduledAt.getTime() - b.scheduledAt.getTime());
  if (jobs.length <= 1) return balance;
  let paid = Math.max(0, invoiceTotals(inv).paid);
  let left = balance;
  for (const j of jobs) {
    const unpaid = Math.min(left, Math.max(0, j.revenueCents - paid));
    paid = Math.max(0, paid - j.revenueCents);
    left -= unpaid;
    if (j.id === jobId) return unpaid;
  }
  return 0;
}

defineAction({
  name: "reports.summary",
  description: "Headline business figures for a period: sales earned, cash collected, expenses, labour cost, materials, profit, margin, job counts and new customers. Sales and profit cover the jobs finished in the period, with the labour, materials and expenses those jobs cost, so the two sides always match; a job booked but not done yet is in pendingSalesCents instead, with neither its sales nor its costs counted. revenueCollectedCents is cash actually received. Use for 'how much did we make this month'.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional().describe("ISO date; defaults to start of this month"), to: z.string().optional() }),
  handler: async ({ from, to }) => {
    const { gte, lte } = range(from, to);
    // Five independent queries. Awaited one after another they cost the sum of
    // five round trips; nothing here depends on anything else, so they go together.
    const [revenue, invoices, expenses, jobs, newCustomers] = await Promise.all([
      revenueIn(gte, lte),
      db.invoice.findMany({ where: { issuedAt: { gte, lte }, status: { not: "VOID" } }, include: { items: true, payments: true } }),
      db.expense.aggregate({ _sum: { amountCents: true }, where: { spentAt: { gte, lte }, ...earnedExpense } }),
      db.job.findMany({ where: { scheduledAt: { gte, lte } }, include: {
        assignments: { include: { staff: true } }, timeEntries: true,
        invoice: { include: { items: true, payments: true, jobs: { select: { id: true, scheduledAt: true, revenueCents: true, status: true } } } },
      } }),
      db.customer.count({ where: { createdAt: { gte, lte } } }),
    ]);
    const invoiced = invoices.reduce((a, i) => a + invoiceTotals(i).total, 0);

    // Costs of work actually done: the same labour figure the job page and payroll
    // use, and the materials the job used up. Materials used to be left out here,
    // so the P&L showed more profit than the jobs themselves added up to.
    const done = jobs.filter((x) => x.status === "COMPLETED");
    const labour = done.reduce((a, j) => a + jobLabour(j), 0);
    const materialCents = done.reduce((a, j) => a + j.materialCostCents, 0);
    const expenseCents = expenses._sum.amountCents ?? 0;
    // Sales earned in the period: the work actually finished, whether or not the money
    // has come in yet. Profit must compare like with like -- not cash collected, which
    // understates it whenever customers pay late, and not every job on the calendar
    // either, which brought in a booking's sales while its labour, materials and
    // expenses all waited on the job being done, and so overstated profit.
    const salesCents = done.reduce((a, j) => a + j.revenueCents, 0);
    // Booked and still to come. Not profit yet, but it says why sales earned can be
    // less than the month's calendar adds up to.
    const pendingSalesCents = jobs.filter((j) => j.status !== "COMPLETED" && j.status !== "CANCELLED")
      .reduce((a, j) => a + j.revenueCents, 0);
    const profit = salesCents - expenseCents - labour - materialCents;
    // Still owed on the work done in the period: what is unpaid on its invoices
    // (each invoice once, however many jobs it bills), plus finished jobs that
    // were never invoiced. This used to be sales less cash collected in the same
    // period, which nets late payments for last month against this month's
    // unpaid work -- September read RM 0 owing with RM 350 unpaid.
    const owed = new Map<string, number>();
    let unbilledCents = 0;
    for (const j of done) {
      if (!j.invoice) unbilledCents += j.revenueCents;
      else if (j.invoice.status !== "VOID") owed.set(`${j.invoice.id}:${j.id}`, unpaidOnJob(j.invoice, j.id));
    }
    const outstandingCents = unbilledCents + [...owed.values()].reduce((a, v) => a + v, 0);
    return {
      from: gte, to: lte,
      salesCents, pendingSalesCents, revenueCollectedCents: revenue, invoicedCents: invoiced,
      outstandingCents, unbilledCents,
      expenseCents, labourCents: labour, materialCents, totalCostCents: expenseCents + labour + materialCents, profitCents: profit,
      marginPct: salesCents > 0 ? +((profit / salesCents) * 100).toFixed(1) : 0,
      jobsScheduled: jobs.length, jobsCompleted: jobs.filter((j) => j.status === "COMPLETED").length,
      jobsCancelled: jobs.filter((j) => j.status === "CANCELLED").length,
      newCustomers,
      // Over the jobs the sales came from, so the two agree: a cancelled job earned
      // nothing and a job not yet done has earned nothing yet.
      avgJobValueCents: done.length ? Math.round(salesCents / done.length) : 0,
    };
  },
});

defineAction({
  name: "reports.revenueByService",
  description: "Revenue broken down by service over a period. Use for 'which service generated the most revenue this month'.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional(), to: z.string().optional() }),
  handler: async ({ from, to }) => {
    const { gte, lte } = range(from, to);
    const items = await db.bookingItem.findMany({
      where: { booking: { startAt: { gte, lte }, status: { not: "CANCELLED" } } },
      include: { service: true },
    });
    const map = new Map<string, { service: string; category: string; jobs: number; revenueCents: number }>();
    for (const i of items) {
      const e = map.get(i.serviceId) ?? { service: i.service.name, category: i.service.category, jobs: 0, revenueCents: 0 };
      e.jobs += i.qty; e.revenueCents += i.qty * i.priceCents; map.set(i.serviceId, e);
    }
    return [...map.values()].sort((a, b) => b.revenueCents - a.revenueCents);
  },
});

defineAction({
  name: "reports.revenueTrend",
  description: "Daily or monthly revenue trend for charting over a period.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional(), to: z.string().optional(), granularity: z.enum(["day", "month"]).default("day") }),
  handler: async ({ from, to, granularity }) => {
    const { gte, lte } = range(from, to);
    const pays = await db.payment.findMany({ where: { paidAt: { gte, lte } }, orderBy: { paidAt: "asc" } });
    // Bucket by local calendar day/month so periods line up with the range shown.
    const key = (d: Date) => granularity === "day" ? isoDate(d) : isoDate(d).slice(0, 7);
    const map = new Map<string, number>();
    if (granularity === "day") for (let d = new Date(gte); d <= lte; d = addDays(d, 1)) map.set(key(d), 0);
    for (const p of pays) map.set(key(p.paidAt), (map.get(key(p.paidAt)) ?? 0) + (p.isRefund ? -p.amountCents : p.amountCents));
    return [...map.entries()].map(([period, revenueCents]) => ({ period, revenueCents }));
  },
});

defineAction({
  name: "reports.topCustomers",
  description: "Customers ranked by money actually paid over a period, with job counts.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional(), to: z.string().optional(), limit: z.number().int().max(50).default(10) }),
  handler: async ({ from, to, limit }) => {
    const { gte, lte } = range(from, to);
    const pays = await db.payment.findMany({ where: { paidAt: { gte, lte } }, include: { customer: true } });
    const map = new Map<string, { customer: string; customerId: string; paidCents: number; payments: number }>();
    for (const p of pays) {
      const e = map.get(p.customerId) ?? { customer: p.customer.name, customerId: p.customerId, paidCents: 0, payments: 0 };
      e.paidCents += p.isRefund ? -p.amountCents : p.amountCents; e.payments++; map.set(p.customerId, e);
    }
    return [...map.values()].sort((a, b) => b.paidCents - a.paidCents).slice(0, limit);
  },
});

defineAction({
  name: "reports.staffPerformance",
  description: "Per-cleaner performance over a period: jobs completed, hours worked, revenue generated and cost.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional(), to: z.string().optional() }),
  handler: async ({ from, to }) => {
    const { gte, lte } = range(from, to);
    // Three queries total, whatever the headcount. This used to run two queries
    // per staff member in a loop, so twenty cleaners meant forty round trips.
    const [staff, jobs, entries] = await Promise.all([
      db.staff.findMany({ where: { active: true } }),
      db.job.findMany({
        where: { scheduledAt: { gte, lte }, assignments: { some: { staff: { active: true } } } },
        select: { status: true, revenueCents: true, assignments: { select: { staffId: true } } },
      }),
      db.timeEntry.findMany({
        where: { startAt: { gte, lte }, endAt: { not: null } },
        select: { staffId: true, startAt: true, endAt: true },
      }),
    ]);

    const minutesBy = new Map<string, number>();
    for (const e of entries) {
      minutesBy.set(e.staffId, (minutesBy.get(e.staffId) ?? 0) + (e.endAt!.getTime() - e.startAt.getTime()) / 60000);
    }
    const jobsBy = new Map<string, { assigned: number; completed: number; revenueCents: number }>();
    for (const j of jobs) {
      for (const a of j.assignments) {
        const e = jobsBy.get(a.staffId) ?? { assigned: 0, completed: 0, revenueCents: 0 };
        e.assigned++;
        if (j.status === "COMPLETED") { e.completed++; e.revenueCents += j.revenueCents; }
        jobsBy.set(a.staffId, e);
      }
    }

    return staff.map((s) => {
      const j = jobsBy.get(s.id) ?? { assigned: 0, completed: 0, revenueCents: 0 };
      const minutes = minutesBy.get(s.id) ?? 0;
      return { staffId: s.id, name: s.name, jobsAssigned: j.assigned, jobsCompleted: j.completed,
        completionRate: j.assigned ? +((j.completed / j.assigned) * 100).toFixed(0) : 0,
        hours: +(minutes / 60).toFixed(1),
        revenueGeneratedCents: j.revenueCents };
    }).sort((a, b) => b.revenueGeneratedCents - a.revenueGeneratedCents);
  },
});

defineAction({
  name: "reports.expenseBreakdown",
  description: "Expenses grouped by category over a period. The same expenses the profit figure deducts, so the categories add up to the Costs line: what was paid out on a job still to be done waits for the job, and shows here once it is finished.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ from: z.string().optional(), to: z.string().optional() }),
  handler: async ({ from, to }) => {
    const { gte, lte } = range(from, to);
    // The breakdown and the P&L's expense total sit side by side on the Reports
    // screen, so they have to be the same money. See earnedExpense.
    const rows = await db.expense.findMany({ where: { spentAt: { gte, lte }, ...earnedExpense }, include: { category: true } });
    const map = new Map<string, { category: string; count: number; amountCents: number }>();
    for (const e of rows) {
      const name = e.category?.name ?? "Uncategorised";
      const x = map.get(name) ?? { category: name, count: 0, amountCents: 0 };
      x.count++; x.amountCents += e.amountCents; map.set(name, x);
    }
    return [...map.values()].sort((a, b) => b.amountCents - a.amountCents);
  },
});

defineAction({
  name: "reports.dailyBriefing",
  description: "Summary of today's business activity: jobs today, their status, revenue collected, new bookings and anything needing attention. Use for 'summarize today's business activity'.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ date: z.string().optional().describe("ISO date; defaults to today") }),
  handler: async ({ date }) => {
    const d = date ? new Date(date) : new Date();
    const gte = startOfDay(d), lte = endOfDay(d);
    // Independent queries, issued together rather than one round trip at a time.
    const [jobs, revenue, newBookings, expenses, outstanding] = await Promise.all([
      db.job.findMany({ where: { scheduledAt: { gte, lte } },
        include: { customer: true, assignments: { include: { staff: true } } }, orderBy: { scheduledAt: "asc" } }),
      revenueIn(gte, lte),
      db.booking.count({ where: { createdAt: { gte, lte } } }),
      db.expense.aggregate({ _sum: { amountCents: true }, where: { spentAt: { gte, lte }, ...countedExpense } }),
      db.invoice.findMany({ where: { dueAt: { lt: new Date() }, status: { in: ["SENT", "PARTIAL", "OVERDUE"] } },
        include: { items: true, payments: true } }),
    ]);
    const unassigned = jobs.filter((j) => j.assignments.length === 0 && j.status !== "CANCELLED");
    return {
      date: gte,
      jobs: jobs.map((j) => ({ ref: j.ref, time: j.scheduledAt, customer: j.customer.name, status: j.status,
        cleaners: j.assignments.map((a) => a.staff.name) })),
      jobsTotal: jobs.length, completed: jobs.filter((j) => j.status === "COMPLETED").length,
      inProgress: jobs.filter((j) => j.status === "IN_PROGRESS").length,
      revenueCollectedCents: revenue, expensesCents: expenses._sum.amountCents ?? 0,
      newBookings,
      needsAttention: {
        unassignedJobs: unassigned.map((j) => ({ ref: j.ref, customer: j.customer.name, time: j.scheduledAt })),
        overdueInvoices: outstanding.length,
        overdueAmountCents: outstanding.reduce((a, i) => a + invoiceTotals(i).balance, 0),
      },
    };
  },
});

defineAction({
  name: "reports.myDay",
  description: "A cleaner's own day: their jobs for a date, their open check-in, hours worked this week and pay earned so far.",
  category: "Reports", roles: ["OWNER", "ADMIN", "STAFF"], readOnly: true,
  input: z.object({ date: z.string().optional().describe("ISO date; defaults to today"), staffId: optionalId() }),
  handler: async ({ date, staffId }, ctx) => {
    const id = ctx.user.role === "STAFF" ? ctx.user.staffId : (staffId ?? ctx.user.staffId);
    if (!id) throw new Error("No cleaner profile is linked to this account");
    const d = date ? new Date(date) : new Date();
    const gte = startOfDay(d), lte = endOfDay(d);
    const jobs = await db.job.findMany({
      where: { assignments: { some: { staffId: id } }, scheduledAt: { gte, lte } },
      orderBy: { scheduledAt: "asc" }, include: { customer: true, address: true, checklist: true },
    });
    const weekStart = startOfDay(addDays(d, -6));
    const entries = await db.timeEntry.findMany({ where: { staffId: id, startAt: { gte: weekStart, lte } } });
    const minutes = entries.reduce((a, e) => a + (e.endAt ? (e.endAt.getTime() - e.startAt.getTime()) / 60000 : 0), 0);
    const open = entries.find((e) => !e.endAt);
    const staff = await db.staff.findUnique({ where: { id } });
    // The same per-job figure payroll pays, so a cleaner sees what they will get.
    const weekJobs = await db.job.findMany({
      where: { status: "COMPLETED", scheduledAt: { gte: weekStart, lte }, assignments: { some: { staffId: id } } },
      include: { assignments: { where: { staffId: id }, include: { staff: true } }, timeEntries: { where: { staffId: id } } },
    });
    const earned = weekJobs.reduce((a, j) => a + jobLabour(j), 0);
    const upcoming = await db.job.count({ where: { assignments: { some: { staffId: id } }, scheduledAt: { gt: lte }, status: { notIn: ["CANCELLED", "COMPLETED"] } } });
    return {
      date: gte, staffName: staff?.name,
      jobs: jobs.map((j) => ({ id: j.id, ref: j.ref, time: j.scheduledAt, status: j.status,
        customer: j.customer.name, durationMin: j.durationMin,
        address: addressLine(j.address) || null, mapUrl: j.address?.mapUrl ?? null,
        checklistDone: j.checklist.filter((c) => c.done).length, checklistTotal: j.checklist.length })),
      jobsToday: jobs.length, completedToday: jobs.filter((j) => j.status === "COMPLETED").length,
      upcomingJobs: upcoming,
      hoursThisWeek: +(minutes / 60).toFixed(1), earnedThisWeekCents: earned,
      checkedInToJobId: open?.jobId ?? null,
    };
  },
});

defineAction({
  name: "audit.list",
  description: "Read the audit log of actions taken in the system, including everything the AI assistant did.",
  category: "Admin", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ source: z.enum(["ui", "assistant", "system"]).optional(), limit: z.number().int().max(200).default(50) }),
  handler: async ({ source, limit }) => db.auditLog.findMany({
    where: source ? { source } : {}, orderBy: { createdAt: "desc" }, take: limit }),
});

/* --------------------------------- Ledger ---------------------------------- */

/** One line of a ledger sheet. Amount fields are left out when zero, to keep it small. */
type LedgerRow = { date: string; label: string; ref?: string; [amount: string]: string | number | undefined };
const kuchingDate = (d: Date) => businessClock(d).date;
const byDate = (a: LedgerRow, b: LedgerRow) => a.date.localeCompare(b.date);
const sumOf = (rows: LedgerRow[], k: string) => rows.reduce((a, r) => a + (Number(r[k]) || 0), 0);
const row = (date: Date, label: string, amounts: Record<string, number>, ref?: string): LedgerRow => ({
  date: kuchingDate(date), label, ...(ref ? { ref } : {}),
  ...Object.fromEntries(Object.entries(amounts).filter(([, v]) => v !== 0)),
});
const isDriver = (category?: string | null) => /driver/i.test(category ?? "");

defineAction({
  name: "reports.ledger",
  description: "The money ledger for one month, laid out like the owner's spreadsheet. The owner's sheet: every amount collected, every amount paid out (expenses the owner paid, payouts to staff) and work done but not yet paid, with the balance brought forward and carried on. One sheet per worker: expenses they paid, their driver fees and job pay, what the owner paid them and customer money they collected, with what is owed to them. Use for 'show me September's ledger', 'what did Jong get in September' or 'how much cash should I have'.",
  category: "Reports", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ month: z.string().regex(/^\d{4}-\d{2}$/).describe("Month on the Kuching calendar, e.g. 2026-09") }),
  handler: async ({ month }) => {
    const [y, m] = month.split("-").map(Number);
    const from = businessDayStart(`${month}-01`);
    const to = businessDayStart(`${m === 12 ? y + 1 : y}-${String(m === 12 ? 1 : m + 1).padStart(2, "0")}-01`);
    const owner = await db.user.findFirst({ where: { role: "OWNER" }, orderBy: { createdAt: "asc" }, select: { name: true } });
    const ownerName = owner?.name ?? "Owner";

    // Everything up to the end of the month: earlier rows feed the brought-forward lines.
    const [payments, expenses, payouts, jobs] = await Promise.all([
      db.payment.findMany({ where: { paidAt: { lt: to } }, include: { customer: { select: { name: true } }, invoice: { select: { ref: true } } } }),
      db.expense.findMany({ where: { spentAt: { lt: to }, ...countedExpense }, include: { category: true, job: { select: { ref: true, customer: { select: { name: true } } } } } }),
      db.payout.findMany({ where: { status: "PAID", paidAt: { lt: to } }, include: { staff: { select: { name: true } } } }),
      db.job.findMany({ where: { status: "COMPLETED", scheduledAt: { lt: to } }, include: {
        customer: { select: { name: true } }, assignments: { include: { staff: true } }, timeEntries: true,
        invoice: { include: { items: true, payments: true, jobs: { select: { id: true, scheduledAt: true, revenueCents: true, status: true } } } },
      } }),
    ]);
    const inMonth = (d: Date) => d >= from;
    const signed = (p: { amountCents: number; isRefund: boolean }) => (p.isRefund ? -p.amountCents : p.amountCents);
    const payoutLabel = (p: { kind: string; staff: { name: string } }) => `${p.staff.name} · ${p.kind === "REIMBURSEMENT" ? "reimbursement" : "job pay"}`;

    /* The owner's sheet: cash in and out, plus work done and still unpaid. */
    const ownerCash = (d: Date) => d < from;
    const ownerIn = payments.filter((p) => !p.receivedById);
    const ownerOutExp = expenses.filter((e) => !e.staffId);
    const ownerRows: LedgerRow[] = [
      ...ownerIn.filter((p) => inMonth(p.paidAt)).map((p) => row(p.paidAt, `${p.customer.name}${p.isRefund ? " (refund)" : ""}`, { collectedCents: signed(p) }, p.invoice?.ref)),
      ...ownerOutExp.filter((e) => inMonth(e.spentAt)).map((e) => row(e.spentAt, e.vendor || e.category?.name || "Expense", { paidCents: e.amountCents }, e.ref)),
      ...payouts.filter((p) => inMonth(p.paidAt!)).map((p) => row(p.paidAt!, payoutLabel(p), { paidCents: p.amountCents }, p.ref)),
      ...jobs.filter((j) => inMonth(j.scheduledAt)).flatMap((j) => {
        const owing = j.invoice ? (j.invoice.status === "VOID" ? 0 : unpaidOnJob(j.invoice, j.id)) : j.revenueCents;
        return owing > 0 ? [row(j.scheduledAt, j.customer.name, { uncollectedCents: owing }, j.invoice?.ref ?? j.ref)] : [];
      }),
    ].sort(byDate);
    const ownerBf = ownerIn.filter((p) => ownerCash(p.paidAt)).reduce((a, p) => a + signed(p), 0)
      - ownerOutExp.filter((e) => ownerCash(e.spentAt)).reduce((a, e) => a + e.amountCents, 0)
      - payouts.filter((p) => ownerCash(p.paidAt!)).reduce((a, p) => a + p.amountCents, 0);
    const ownerTotals = { collectedCents: sumOf(ownerRows, "collectedCents"), paidCents: sumOf(ownerRows, "paidCents"), uncollectedCents: sumOf(ownerRows, "uncollectedCents") };

    /* One sheet per worker: what they paid and earned, what came back to them. */
    const staff = await db.staff.findMany({ orderBy: { name: "asc" }, select: { id: true, name: true } });
    const workers = staff.map((s) => {
      const all: { at: Date; r: LedgerRow }[] = [
        ...expenses.filter((e) => e.staffId === s.id).map((e) => ({ at: e.spentAt, r: row(e.spentAt,
          `${e.category?.name ?? "Expense"}${e.job ? ` · ${e.job.customer.name}` : ""}`,
          isDriver(e.category?.name) ? { driverCents: e.amountCents } : { expenseCents: e.amountCents }, e.ref) })),
        ...jobs.flatMap((j) => j.assignments.filter((a) => a.staffId === s.id).map((a) =>
          ({ at: j.scheduledAt, r: row(j.scheduledAt, `Driver · ${j.customer.name}`, { driverCents: labourFor(j, a, j.timeEntries).costCents }, j.ref) }))),
        ...payouts.filter((p) => p.staffId === s.id).map((p) => ({ at: p.paidAt!, r: row(p.paidAt!, `${ownerName} · ${p.kind === "REIMBURSEMENT" ? "reimbursement" : "job pay"}`, { fromOwnerCents: p.amountCents }, p.ref) })),
        ...payments.filter((p) => p.receivedById === s.id).map((p) => ({ at: p.paidAt, r: row(p.paidAt, p.customer.name, { fromCustomerCents: signed(p) }, p.invoice?.ref) })),
      ].filter(({ r }) => ["expenseCents", "driverCents", "fromOwnerCents", "fromCustomerCents"].some((k) => r[k]));
      const net = (r: LedgerRow) => (Number(r.expenseCents) || 0) + (Number(r.driverCents) || 0) - (Number(r.fromOwnerCents) || 0) - (Number(r.fromCustomerCents) || 0);
      const rows = all.filter((x) => x.at >= from).map((x) => x.r).sort(byDate);
      const broughtForwardCents = all.filter((x) => x.at < from).reduce((a, x) => a + net(x.r), 0);
      const totals = { expenseCents: sumOf(rows, "expenseCents"), driverCents: sumOf(rows, "driverCents"), fromOwnerCents: sumOf(rows, "fromOwnerCents"), fromCustomerCents: sumOf(rows, "fromCustomerCents") };
      return { staffId: s.id, name: s.name, rows, totals, broughtForwardCents,
        owedCents: broughtForwardCents + rows.reduce((a, r) => a + net(r), 0),
        driverEarnedToDateCents: sumOf(all.map((x) => x.r), "driverCents") };
    }).filter((w) => w.rows.length || w.broughtForwardCents);

    return {
      month, ownerName,
      owner: { rows: ownerRows, totals: ownerTotals, broughtForwardCents: ownerBf, balanceCents: ownerBf + ownerTotals.collectedCents - ownerTotals.paidCents },
      workers,
    };
  },
});
