import { z } from "zod";
import { db } from "../db";
import { optionalId, optionalText } from "../schema";
import { defineAction, runAction, ActionError, type ActionCtx } from "../registry";
import { businessClock } from "../dates";
import { readNotes, KINDS } from "../bulk";

defineAction({
  name: "bulk.read",
  description: "Read rough notes (pasted WhatsApp messages or typed lines such as '7/11 jasbir 100 cash, petrol 50') into proposed entries: money collected for jobs, money spent, labour paid for a job and jobs done. Nothing is saved; the person reviews the list and bulk.apply saves what they confirm.",
  category: "Bulk entry", roles: ["OWNER", "ADMIN"], readOnly: true,
  input: z.object({ text: z.string().min(1).max(12000).describe("The notes, as pasted"),
    lang: z.enum(["en", "zh"]).default("en").describe("Language for remarks and questions about the entries") }),
  handler: async ({ text, lang }) => readNotes(text, { lang }),
});

const item = z.object({
  kind: z.enum(KINDS),
  line: z.string().max(300).default("").describe("The note this entry came from; kept on the record"),
  jobId: optionalId(),
  amountCents: z.number().int().min(1).optional(),
  date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/).optional().describe("Kuching calendar date, YYYY-MM-DD"),
  method: z.enum(["CASH", "BANK", "CARD", "EWALLET", "CHEQUE"]).default("CASH"),
  staffId: optionalId().describe("collected: who received it, if not the owner. spent: the worker who paid from their own pocket. labour: the cleaner being paid."),
  category: optionalText(), vendor: optionalText(),
});

/** Midday on the Kuching calendar date, so the entry lands on that day whatever the server's clock. */
const at = (date: string) => `${date}T12:00:00+08:00`;
const noted = (line: string) => (line ? `From pasted notes: "${line}"` : "From pasted notes");

async function applyOne(i: z.infer<typeof item>, ctx: ActionCtx): Promise<string> {
  const run = async (name: string, input: unknown) => {
    const r = await runAction(name, input, ctx, { confirmed: true });
    if (!r.ok) throw new ActionError(r.error);
    return r.data as any;
  };
  const today = businessClock(new Date()).date;

  if (i.kind === "spent") {
    if (!i.amountCents) throw new ActionError("An expense needs an amount.");
    const e = await run("expenses.record", { amountCents: i.amountCents, categoryName: i.category, jobId: i.jobId, staffId: i.staffId,
      vendor: i.vendor, note: noted(i.line), spentAt: at(i.date ?? today), reimbursable: !!i.staffId });
    return `Expense ${e.ref}`;
  }

  if (!i.jobId) throw new ActionError("Pick the job this is for.");
  const job = await db.job.findUnique({ where: { id: i.jobId }, include: { customer: true } });
  if (!job) throw new ActionError("That job no longer exists.");
  if (job.status === "CANCELLED") throw new ActionError(`Job ${job.ref} is cancelled.`);

  if (i.kind === "jobDone") {
    if (job.status === "COMPLETED") return `${job.ref} was already done`;
    await run("jobs.updateStatus", { jobId: job.id, status: "COMPLETED" });
    return `${job.ref} marked done`;
  }

  if (i.kind === "labour") {
    if (!i.amountCents || !i.staffId) throw new ActionError("Labour needs a cleaner and an amount.");
    await run("jobs.updateCosting", { jobId: job.id, labour: [{ staffId: i.staffId, labourCents: i.amountCents }] });
    return `Labour on ${job.ref}`;
  }

  // collected: the job is invoiced if it is not yet, dated on the job like every
  // invoice before it, and the payment is dated on the day it was received.
  if (!i.amountCents) throw new ActionError("A payment needs an amount.");
  // No date given: the job's day, or today for a job still to come.
  const jobDay = businessClock(job.scheduledAt).date;
  let invoiceId = job.invoiceId;
  if (!invoiceId) {
    const inv = await run("invoices.createFromJob", { jobId: job.id });
    invoiceId = inv.invoiceId as string;
    await db.invoice.update({ where: { id: invoiceId }, data: { issuedAt: job.scheduledAt, dueAt: job.scheduledAt } });
  }
  const pay = await run("payments.record", { invoiceId, amountCents: i.amountCents, method: i.method,
    paidAt: at(i.date ?? (jobDay < today ? jobDay : today)), receivedById: i.staffId, note: noted(i.line) });
  return `Payment ${pay.paymentRef} on ${pay.invoiceRef}`;
}

defineAction({
  name: "bulk.apply",
  description: "Save entries a person has reviewed from bulk.read: payments collected for jobs (the job is invoiced first when it has no invoice), expenses, labour paid for a job, and jobs marked done. Each entry is saved on its own, so one that fails does not stop the rest; the result says which were saved and why any were not.",
  category: "Bulk entry", roles: ["OWNER", "ADMIN"], requiresConfirm: true,
  input: z.object({ items: z.array(item).min(1).max(80) }),
  handler: async ({ items }, ctx) => {
    const results: { index: number; ok: boolean; summary?: string; error?: string }[] = [];
    // One at a time: several entries can touch the same job or invoice.
    for (const [index, i] of items.entries()) {
      try { results.push({ index, ok: true, summary: await applyOne(i, ctx) }); }
      catch (e: any) { results.push({ index, ok: false, error: e?.message ?? "Could not be saved." }); }
    }
    return { saved: results.filter((r) => r.ok).length, failed: results.filter((r) => !r.ok).length, results };
  },
});
