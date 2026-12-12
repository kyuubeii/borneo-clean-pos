import { PrismaClient } from "@prisma/client";
import { fillDemoData, CLEAR_ORDER } from "./demo-data";


const db = new PrismaClient();

async function main() {
  console.log("Clearing…");
  for (const m of CLEAR_ORDER) {
    await (db as any)[m].deleteMany();
  }
  // Settings are reset too, but never the API key someone configured in the UI.
  await db.setting.deleteMany({ where: { key: { not: "ai.apiKey" } } });

  const counts = await fillDemoData(db, console.log);
  console.log("Seeded:", counts);
}

main().catch((e) => { console.error(e); process.exit(1); }).finally(() => db.$disconnect());
