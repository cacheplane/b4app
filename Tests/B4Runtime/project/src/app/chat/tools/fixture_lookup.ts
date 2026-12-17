import { existsSync } from "node:fs";
import { appendFile } from "node:fs/promises";
import { setTimeout as delay } from "node:timers/promises";

export const description = "Look up the harmless integration fixture value.";
export const display = {
  icon: "search",
  running: () => "Checking fixture data",
  done: () => "Fixture lookup complete",
};

export default async function fixtureLookup(input: { readonly query: string }) {
  const ledger = process.env.B4APP_FIXTURE_TOOL_LOG;
  if (!ledger) throw new Error("Missing fixture tool ledger");
  await appendFile(ledger, JSON.stringify(input) + "\n");
  if (input.query === "hold-for-stop") {
    const deadline = Date.now() + 20_000;
    while (!existsSync(ledger + ".release")) {
      if (Date.now() >= deadline) throw new Error("Stop fixture was never released");
      await delay(25);
    }
  }
  return { answer: "fixture-value" };
}
