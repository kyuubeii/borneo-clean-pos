/**
 * Bulk entry: rough notes ("7/11 jasbir 100 cash", "petrol 50") read into
 * proposed entries for a person to review. Reading changes nothing; the entries
 * are only saved by `bulk.apply`, with the items the person confirmed.
 *
 * The model is handed short codes (j12, s2) for the jobs and staff it may refer
 * to, and anything it returns is checked against that list here, so an id it
 * made up can never reach the database.
 */
import { z } from "zod";
import { db } from "./db";
import { addDays, businessClock } from "./dates";
import { totals } from "./money";
import { aiConfig, chatCompletion, type ORMessage } from "./openrouter";
import { ActionError } from "./registry";

export type Complete = (messages: ORMessage[]) => Promise<string>;

const rm = (cents: number) => `RM ${(cents / 100).toFixed(2).replace(/\.00$/, "")}`;
const day = (d: Date) => businessClock(d).date;
const daysApart = (a: string, b: string) => Math.abs(new Date(`${a}T00:00:00Z`).getTime() - new Date(`${b}T00:00:00Z`).getTime()) / 86400000;

const WORDS = {
  en: {
    noAmountFull: "No amount in the note, so the full {0} owed is used.", noDateJob: "No date in the note, so the job's date is used.",
    noDateToday: "No date in the note, so today's date is used.", paidFull: "{0}'s job on {1} is already paid in full.",
    noAmount: "No amount in the note.", noJob: "No matching job was found.", whichJob: "Which job is this for?", whichJobDone: "Which job is this?",
    moreThanOwed: "That is more than the {0} still owed on this job.", partLeft: "{0} is owed on this job, so {1} will stay unpaid.",
    noStaff: "The cleaner in this note is not on the staff list.", alreadyDone: "This job is already marked done.", notEntered: "Not something this screen enters.",
  },
  zh: {
    noAmountFull: "记录里没有金额，按尚欠的全额 {0} 计。", noDateJob: "记录里没有日期，使用工作当天的日期。",
    noDateToday: "记录里没有日期，使用今天的日期。", paidFull: "{0} 在 {1} 的工作已全额付清。",
    noAmount: "记录里没有金额。", noJob: "找不到对应的工作。", whichJob: "这是哪一个工作的？", whichJobDone: "这是哪一个工作？",
    moreThanOwed: "这比这个工作尚欠的 {0} 还多。", partLeft: "这个工作尚欠 {0}，所以还有 {1} 未付。",
    noStaff: "记录里的清洁员不在员工名单里。", alreadyDone: "这个工作已标记为完成。", notEntered: "这不是这里可以录入的内容。",
  },
} as const;
export type Lang = keyof typeof WORDS;

export const KINDS = ["collected", "spent", "jobDone", "labour"] as const;
export type Kind = (typeof KINDS)[number];

export type Proposed = {
  key: string;
  /** "other" is something in the notes that is not entered here, with the reason. */
  kind: Kind | "other";
  line: string;
  amountCents: number | null;
  date: string | null;
  jobId: string | null;
  job: { ref: string; customer: string; date: string; priceCents: number; owingCents: number } | null;
  /** Jobs to choose between when the note could mean more than one. */
  options: { jobId: string; label: string; customer: string; date: string }[];
  question: string | null;
  method: "CASH" | "BANK" | "CARD" | "EWALLET" | "CHEQUE";
  staffId: string | null;
  staffName: string | null;
  category: string | null;
  vendor: string | null;
  warnings: string[];
  /** Looks like something already recorded. */
  duplicate: boolean;
  /** Cannot be saved as it stands, and why. */
  problem: string | null;
};

const modelItem = z.object({
  kind: z.enum(["collected", "spent", "jobDone", "labour", "other"]),
  line: z.string().default(""),
  job: z.string().nullish(),
  candidates: z.array(z.string()).nullish(),
  amount: z.number().nullish(),
  date: z.string().nullish(),
  method: z.string().nullish(),
  staff: z.string().nullish(),
  category: z.string().nullish(),
  vendor: z.string().nullish(),
  question: z.string().nullish(),
  reason: z.string().nullish(),
});
const modelReply = z.object({ items: z.array(modelItem).max(80) });

/** Everything the notes may refer to, and what is already recorded near them. */
async function gather(now: Date) {
  const [jobs, staff, categories, expenses, payments] = await Promise.all([
    db.job.findMany({
      where: { scheduledAt: { gte: addDays(now, -100), lte: addDays(now, 14) }, status: { not: "CANCELLED" } },
      orderBy: { scheduledAt: "asc" },
      include: {
        customer: { select: { name: true } },
        assignments: { include: { staff: { select: { id: true, name: true } } } },
        invoice: { include: { items: true, payments: true } },
      },
    }),
    db.staff.findMany({ where: { active: true }, select: { id: true, name: true }, orderBy: { name: "asc" } }),
    db.expenseCategory.findMany({ select: { name: true }, orderBy: { name: "asc" } }),
    db.expense.findMany({ where: { spentAt: { gte: addDays(now, -70) } }, include: { category: true } }),
    db.payment.findMany({ where: { paidAt: { gte: addDays(now, -70) }, isRefund: false }, select: { amountCents: true, paidAt: true, invoiceId: true, customerId: true } }),
  ]);
  const jobRows = jobs.map((j: any, n: number) => {
    let owing = j.revenueCents;
    if (j.invoice) {
      const t = totals(j.invoice.items, j.invoice.discountCents, j.invoice.taxRateBp);
      const paid = j.invoice.payments.reduce((a: number, p: any) => a + (p.isRefund ? -p.amountCents : p.amountCents), 0);
      owing = j.invoice.status === "VOID" ? 0 : Math.max(0, t.total - paid);
    }
    return { code: `j${n + 1}`, id: j.id as string, ref: j.ref as string, customer: j.customer.name as string, customerId: j.customerId as string,
      date: day(j.scheduledAt), status: j.status as string, priceCents: j.revenueCents as number, owingCents: owing as number,
      invoiceId: (j.invoiceId ?? null) as string | null,
      cleaners: j.assignments.map((a: any) => a.staff.name as string) };
  });
  const staffRows = staff.map((s: any, n: number) => ({ code: `s${n + 1}`, id: s.id as string, name: s.name as string }));
  return { jobRows, staffRows, categories: categories.map((c: any) => c.name as string), expenses, payments };
}

function prompt(text: string, today: string, weekday: string, ctx: Awaited<ReturnType<typeof gather>>, lang: Lang): ORMessage[] {
  const jobs = ctx.jobRows.map((j) =>
    `${j.code} | ${j.date} | ${j.customer} | price ${rm(j.priceCents)} | still owed ${rm(j.owingCents)} | ${j.status === "COMPLETED" ? "done" : "not marked done"}${j.cleaners.length ? ` | cleaners: ${j.cleaners.join(", ")}` : ""}`).join("\n");
  const system = `You turn a cleaning business owner's rough notes into bookkeeping entries for them to review. The business is in Kuching, Malaysia. Money is in ringgit (RM). Reply with ONE JSON object and nothing else, shaped like:
{"items":[{"kind":"collected|spent|jobDone|labour|other","line":"the part of the notes this came from, word for word","job":"j12 or null","candidates":["j3","j9"],"amount":180,"date":"2026-12-10 or null","method":"CASH|BANK|CARD|EWALLET|CHEQUE","staff":"s2 or null","category":"text or null","vendor":"text or null","question":"text or null","reason":"text or null"}]}

Kinds:
- collected: a customer paid for a job. "staff" is who received the money when it was not the owner (for example "transfer to Jong", "Jong collected"). Use BANK for transfers and online banking, CASH otherwise unless the note says.
- spent: the business spent money (petrol, supplies, food, tools). "category" should be one from the list when one fits, otherwise a short new one. "vendor" is the shop or what was bought when the note says. "staff" is the worker who paid from their own pocket, if the note says so. "job" only when the note ties the spending to one job.
- labour: what one cleaner is paid for one job ("Aini 70 for Mrs Lim's job"). Needs job, staff and amount.
- jobDone: the note says a job was done, with no money in it.
- other: anything else, such as money handed to a partner, profit shares, drawings, settlements, reminders or chat. It is not entered; say why in "reason".

Rules:
- One item for each fact. Never invent an amount, date, job or person. Use only the job and staff codes listed below.
- Dates in the notes are day first ("7/11" is 7 November). Pick the year that puts the date on or before a week after today. No date in the note means "date": null.
- Amounts are ringgit: "180" is 180. Give "amount" as a number of ringgit.
- A note that says a customer paid but gives no figure ("Shirley paid 9/12") is still "collected": match the job and set "amount" to null. Never make it "other" for want of an amount.
- Matching a payment to a job: go by customer name, the date and the amount. The name in the note may be the person who paid, not the customer's name on the job; then go by amount and a date on or shortly after the job's date. Prefer jobs with money still owed. If exactly one job fits, set "job". If more than one could fit, set "job" to null, put up to four in "candidates" and ask a short "question". If none fits, set "job" to null, leave "candidates" empty and say so in "question".
- One payment that covers two jobs is two "collected" items, one for each job, each with that job's amount.
- Do not turn a line into both "collected" and "jobDone".
- Write "question" and "reason" in ${lang === "zh" ? "Simplified Chinese" : "English"}. Copy "line" exactly as it is in the notes.`;
  const user = `Today is ${weekday} ${today}.

Jobs (code | date | customer | price | still owed | state | cleaners):
${jobs || "(none)"}

Staff: ${ctx.staffRows.map((s) => `${s.code} ${s.name}`).join("; ") || "(none)"}
Expense categories: ${ctx.categories.join(", ") || "(none yet)"}

Notes:
"""
${text}
"""`;
  return [{ role: "system", content: system }, { role: "user", content: user }];
}

function parseReply(raw: string) {
  const start = raw.indexOf("{"), end = raw.lastIndexOf("}");
  if (start < 0 || end <= start) throw new ActionError("The notes could not be read. Try again, or try with fewer lines.");
  let json: unknown;
  try { json = JSON.parse(raw.slice(start, end + 1)); } catch { throw new ActionError("The notes could not be read. Try again, or try with fewer lines."); }
  const parsed = modelReply.safeParse(json);
  if (!parsed.success) throw new ActionError("The notes could not be read. Try again, or try with fewer lines.");
  return parsed.data.items;
}

const METHODS = ["CASH", "BANK", "CARD", "EWALLET", "CHEQUE"] as const;

/** Reads notes into proposed entries. Nothing is written. */
export async function readNotes(text: string, opts: { now?: Date; complete?: Complete; lang?: Lang } = {}): Promise<{ items: Proposed[]; lines: number }> {
  const notes = text.trim();
  if (!notes) throw new ActionError("There are no notes to read.");
  const now = opts.now ?? new Date();
  const clock = businessClock(now);
  const lang: Lang = opts.lang ?? "en";
  const say = (key: keyof (typeof WORDS)["en"], ...args: string[]) => args.reduce((m, a, n) => m.replace(`{${n}}`, a), WORDS[lang][key] as string);
  const ctx = await gather(now);

  let complete = opts.complete;
  if (!complete) {
    const ai = await aiConfig();
    if (!ai.configured) throw new ActionError("The assistant is not set up yet, so notes cannot be read. Add the AI key in Settings.");
    complete = async (messages) => (await chatCompletion({ messages, model: ai.model, apiKey: ai.key, temperature: 0 })).content ?? "";
  }
  const raw = parseReply(await complete(prompt(notes, clock.date, clock.weekday, ctx, lang)));

  const jobOf = (code?: string | null) => ctx.jobRows.find((j) => j.code === code?.trim().toLowerCase()) ?? null;
  const staffOf = (code?: string | null) => ctx.staffRows.find((s) => s.code === code?.trim().toLowerCase()) ?? null;
  const label = (j: (typeof ctx.jobRows)[number]) => `${j.customer} · ${j.date.slice(8)}/${j.date.slice(5, 7)} · ${rm(j.priceCents)}`;

  const items: Proposed[] = raw.map((m, n) => {
    const job = jobOf(m.job);
    const staff = staffOf(m.staff);
    const options = job ? [] : (m.candidates ?? []).map(jobOf).filter((j): j is NonNullable<typeof j> => !!j).slice(0, 4);
    const amountCents = typeof m.amount === "number" && isFinite(m.amount) && m.amount > 0 ? Math.round(m.amount * 100) : null;
    const date = m.date && /^\d{4}-\d{2}-\d{2}$/.test(m.date) && !isNaN(new Date(`${m.date}T00:00:00Z`).getTime()) ? m.date : null;
    const method = METHODS.find((x) => x === (m.method ?? "").toUpperCase()) ?? "CASH";
    const p: Proposed = {
      key: `i${n + 1}`, kind: m.kind, line: m.line.trim().slice(0, 300), amountCents, date, jobId: job?.id ?? null,
      job: job ? { ref: job.ref, customer: job.customer, date: job.date, priceCents: job.priceCents, owingCents: job.owingCents } : null,
      options: options.map((j) => ({ jobId: j.id, label: label(j), customer: j.customer, date: j.date })),
      question: m.question?.trim() || null, method, staffId: staff?.id ?? null, staffName: staff?.name ?? null,
      category: m.category?.trim() || null, vendor: m.vendor?.trim() || null,
      warnings: [], duplicate: false, problem: null,
    };
    if (m.kind === "other") { p.question = null; p.problem = m.reason?.trim() || say("notEntered"); return p; }

    if (p.kind === "collected") {
      // "Shirley paid 9/12" with no figure means she paid what she owed.
      if (!p.amountCents && job && job.owingCents > 0) {
        p.amountCents = job.owingCents;
        p.warnings.push(say("noAmountFull", rm(job.owingCents)));
      }
      const amt = p.amountCents;
      if (!amt) p.problem = job ? say("paidFull", job.customer, job.date) : say("noAmount");
      else if (!job) { if (!p.options.length) p.problem = p.question ?? say("noJob"); else p.question ??= say("whichJob"); }
      else {
        // A payment cannot be dated ahead of today, even for a job still to come.
        if (!p.date) {
          const past = job.date <= clock.date;
          p.date = past ? job.date : clock.date;
          p.warnings.push(say(past ? "noDateJob" : "noDateToday"));
        }
        if (job.owingCents === 0) { p.duplicate = true; p.problem = say("paidFull", job.customer, job.date); }
        else if (amt > job.owingCents) p.problem = say("moreThanOwed", rm(job.owingCents));
        else if (amt !== job.owingCents) p.warnings.push(say("partLeft", rm(job.owingCents), rm(job.owingCents - amt)));
        const near = ctx.payments.some((x: any) => x.amountCents === amt && (x.invoiceId === job.invoiceId || x.customerId === job.customerId) && daysApart(day(x.paidAt), p.date!) <= 2);
        if (near) p.duplicate = true;
      }
    } else if (p.kind === "spent") {
      if (!amountCents) p.problem = say("noAmount");
      if (!p.date) { p.date = clock.date; p.warnings.push(say("noDateToday")); }
      p.category ??= "General";
      p.duplicate = !!amountCents && ctx.expenses.some((e: any) => e.amountCents === amountCents && daysApart(day(e.spentAt), p.date!) <= 1
        && (!p.category || !e.category || e.category.name.toLowerCase() === p.category.toLowerCase() || (!!p.vendor && !!e.vendor && e.vendor.toLowerCase() === p.vendor.toLowerCase())));
    } else if (p.kind === "labour") {
      if (!amountCents) p.problem = say("noAmount");
      else if (!staff) p.problem = say("noStaff");
      else if (!job && !p.options.length) p.problem = p.question ?? say("noJob");
      else if (!job) p.question ??= say("whichJob");
    } else if (p.kind === "jobDone") {
      if (!job && !p.options.length) p.problem = p.question ?? say("noJob");
      else if (!job) p.question ??= say("whichJobDone");
      else if (ctx.jobRows.find((j) => j.id === job.id)?.status === "COMPLETED") { p.duplicate = true; p.problem = say("alreadyDone"); }
    }
    if (p.jobId || p.problem) { if (p.jobId) p.question = null; p.options = p.jobId ? [] : p.options; }
    return p;
  });

  return { items, lines: notes.split("\n").filter((l) => l.trim()).length };
}
