import { AsyncLocalStorage } from "node:async_hooks";
import { PrismaClient } from "@prisma/client";
import { useBusinessClock } from "./clock";
// Also done at start-up (instrumentation.ts); here too so scripts and any path
// that reaches the database is on the Kuching clock as well.
useBusinessClock();
const g = globalThis as unknown as { prisma?: PrismaClient; prismaDemo?: PrismaClient };

/** The real books. Use `db` everywhere; this is for the few things that must never be the demo copy. */
export const liveDb = g.prisma ?? new PrismaClient();
if (process.env.NODE_ENV !== "production") g.prisma = liveDb;

/**
 * The demo copy: the same tables in a separate Postgres schema of the same
 * database, holding sample data. A demo login (the App Review account) is
 * served from it, so nothing it does can reach the real books.
 */
export const DEMO_SCHEMA = "demo";
const scope = new AsyncLocalStorage<boolean>();
/** True while the work in hand belongs to a demo login. */
export const inDemo = () => scope.getStore() === true;
/** Everything `fn` does through `db`, however deep, goes to the demo copy. */
export function runInDemo<T>(fn: () => T): T { return scope.run(true, fn); }
/** The opposite, for work that must be on the real books whoever asked. */
export function runLive<T>(fn: () => T): T { return scope.run(false, fn); }
/** Keeps the current scope for a callback that runs later (after the response). */
export function keepScope<F extends (...args: any[]) => any>(fn: F): F { return AsyncLocalStorage.bind(fn); }

function demoUrl() {
  const url = process.env.DATABASE_URL ?? "";
  if (!/^postgres(ql)?:\/\//.test(url)) throw new Error("The demo copy needs the Postgres database.");
  const clean = url.replace(/([?&])schema=[^&]*(&|$)/, "$1").replace(/[?&]$/, "");
  return `${clean}${clean.includes("?") ? "&" : "?"}schema=${DEMO_SCHEMA}`;
}
/** The demo copy's own client. Prisma qualifies every table with the schema in the URL. */
export function demoDb(): PrismaClient {
  if (!g.prismaDemo) {
    // The logic tests bring their own throwaway demo database; they must never open the real one.
    if (process.env.POLISH_TEST_CLIENT) throw new Error("Tests must provide their own demo database.");
    g.prismaDemo = new PrismaClient({ datasources: { db: { url: demoUrl() } } });
  }
  return g.prismaDemo;
}

/**
 * The database for the work in hand: the real books, or the demo copy inside
 * `runInDemo`. Chosen each time a model or method is reached for, so code that
 * imports `db` needs no change and cannot pick the wrong one.
 */
export const db: PrismaClient = new Proxy({} as PrismaClient, {
  get(_target, prop) {
    const client: any = scope.getStore() === true ? demoDb() : liveDb;
    const value = client[prop];
    return typeof value === "function" ? value.bind(client) : value;
  },
});
