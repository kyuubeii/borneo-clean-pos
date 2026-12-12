import { z } from "zod";
import { defineAction } from "../registry";
import { resetDemo, demoStatus } from "../demo";

defineAction({
  name: "demo.status",
  description: "Show the demo login used for App Review: whether it is switched on, when the demo data was last reset, when the login signed in, and what it has changed on the demo copy since. The demo login works on sample data and cannot see or change the real books.",
  category: "Admin", roles: ["OWNER"], readOnly: true,
  input: z.object({}),
  handler: async () => demoStatus(),
});

defineAction({
  name: "demo.reset",
  description: "Undo everything the App Review demo login has done: empties the demo copy and fills it with fresh sample data. The real books are not touched. Use for 'revert the Apple reviewer's changes' or 'reset the demo data'.",
  category: "Admin", roles: ["OWNER"], requiresConfirm: true,
  input: z.object({}),
  handler: async () => resetDemo(),
});
