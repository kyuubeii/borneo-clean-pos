/**
 * Getting to a customer and getting hold of them: full addresses, map pins and
 * WhatsApp numbers. Against a disposable SQLite copy of the schema; never
 * imports the live client. Run through `npm run test:polish`.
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
  const { getAction } = await import("../src/lib/registry");
  await import("../src/lib/actions");
  const { addressLine, mapLinks, extractLink, whatsappNumber, whatsappLink, telLink } = await import("../src/lib/contact");

  const owner: any = { user: { id: "o", role: "OWNER", name: "Owner" }, source: "ui" };
  const run = async (name: string, input: any, ctx: any = owner) => { const a = getAction(name)!; return await a.handler(a.input.parse(input), ctx) as any; };

  let passed = 0;
  async function check(name: string, fn: () => Promise<void> | void) { await fn(); passed++; console.log(`PASS ${name}`); }

  await check("an address is one line with every part that is filled in", () => {
    assert.equal(addressLine({ line1: "Lot 12, Jalan Song", line2: "Taman Hui Sing", city: "Kuching", postcode: "93350" }),
      "Lot 12, Jalan Song, Taman Hui Sing, Kuching, 93350");
    assert.equal(addressLine({ line1: "Lot 12", line2: null, city: " ", postcode: "" }), "Lot 12");
    assert.equal(addressLine(null), "");
  });

  await check("map links keep the whole address, even with & + # in it", () => {
    const l = mapLinks("Lot 5 & 6, Jalan Tun #2+3");
    for (const url of Object.values(l)) {
      const q = new URL(url).searchParams;
      assert.equal(q.get("q") ?? q.get("query"), "Lot 5 & 6, Jalan Tun #2+3");
    }
    assert.match(l.waze, /^https:\/\/waze\.com\/ul\?navigate=yes&q=/);
    assert.match(l.google, /^https:\/\/www\.google\.com\/maps\/search\/\?api=1&query=/);
  });

  await check("the link is picked out of a pasted WhatsApp message", () => {
    assert.equal(extractLink("Sunny Hill Ice Cream\nhttps://maps.app.goo.gl/AbC123xyz"), "https://maps.app.goo.gl/AbC123xyz");
    assert.equal(extractLink("Use Waze to drive here: https://waze.com/ul/hw68p1x2yz."), "https://waze.com/ul/hw68p1x2yz");
    assert.equal(extractLink("behind the blue gate"), null);
  });

  await check("WhatsApp gets the number with Malaysia's country code", () => {
    assert.equal(whatsappNumber("012-345 6789"), "60123456789");
    assert.equal(whatsappNumber("+60 12-345 6789"), "60123456789");
    assert.equal(whatsappNumber("60123456789"), "60123456789");
    assert.equal(whatsappNumber("082-123456"), "6082123456");
    assert.equal(whatsappNumber("+65 9123 4567"), "6591234567");
    assert.equal(whatsappNumber("0060123456789"), "60123456789");
    assert.equal(whatsappNumber("n/a"), null);
    assert.equal(whatsappNumber(null), null);
    assert.equal(whatsappLink("012-345 6789"), "https://wa.me/60123456789");
    assert.equal(telLink("+60 12-345 6789"), "tel:+60123456789");
  });

  const customer = await run("customers.create", { name: "Pin Test", phone: "012-345 6789",
    address: { label: "Home", line1: "Lot 12, Jalan Song", line2: "Taman Hui Sing", city: "Kuching", postcode: "93350" } });
  const home = customer.addresses[0];

  await check("a pasted share message is saved as just its link", async () => {
    const a = await run("customers.updateAddress", { addressId: home.id, mapUrl: "Pin Test's house\nhttps://maps.app.goo.gl/AbC123xyz" });
    assert.equal(a.mapUrl, "https://maps.app.goo.gl/AbC123xyz");
    assert.equal(a.line1, "Lot 12, Jalan Song", "nothing else on the address moves");
  });

  await check("text that is not a link is refused, and the saved pin stays", async () => {
    await assert.rejects(run("customers.updateAddress", { addressId: home.id, mapUrl: "behind the blue gate" }), /not a map link/);
    await assert.rejects(run("customers.updateAddress", { addressId: home.id, mapUrl: "javascript:alert(1)" }), /not a map link/);
    assert.equal((await client.address.findUnique({ where: { id: home.id } })).mapUrl, "https://maps.app.goo.gl/AbC123xyz");
  });

  await check("leaving the pin out keeps it; an empty box clears it", async () => {
    await run("customers.updateAddress", { addressId: home.id, accessNotes: "Gate code 1234" });
    assert.equal((await client.address.findUnique({ where: { id: home.id } })).mapUrl, "https://maps.app.goo.gl/AbC123xyz");
    await run("customers.updateAddress", { addressId: home.id, mapUrl: "" });
    assert.equal((await client.address.findUnique({ where: { id: home.id } })).mapUrl, null);
  });

  await check("a new address can come with its pin, or without one", async () => {
    const shop = await run("customers.addAddress", { customerId: customer.id, label: "Shop", line1: "Lot 88, Saradise",
      mapUrl: "https://waze.com/ul/hw68p1x2yz" });
    assert.equal(shop.mapUrl, "https://waze.com/ul/hw68p1x2yz");
    const store = await run("customers.addAddress", { customerId: customer.id, label: "Store", line1: "Lot 3, Pending", mapUrl: "" });
    assert.equal(store.mapUrl, null);
  });

  await check("a cleaner's day list carries the full address and the pin", async () => {
    await run("customers.updateAddress", { addressId: home.id, mapUrl: "https://maps.app.goo.gl/AbC123xyz" });
    const staff = await client.staff.create({ data: { name: "Pin Cleaner" } });
    const at = new Date();
    const job = await client.job.create({ data: { ref: "CT-J1", customerId: customer.id, addressId: home.id, scheduledAt: at,
      assignments: { create: { staffId: staff.id } } } });
    const day = await run("reports.myDay", { staffId: staff.id, date: at.toISOString() });
    const row = day.jobs.find((j: any) => j.id === job.id);
    assert.ok(row, "the job is on the cleaner's day");
    assert.equal(row.address, "Lot 12, Jalan Song, Taman Hui Sing, Kuching, 93350");
    assert.equal(row.mapUrl, "https://maps.app.goo.gl/AbC123xyz");
  });

  console.log(`\n${passed} contact checks passed.`);
  await client.$disconnect();
}

main().catch((e) => { console.error(e); process.exit(1); });
