import { assertEquals, assertThrows } from "@std/assert";
import { lastDelivery, notice, stagingOrigin as staging } from "./index.ts";

Deno.test("receipt excludes other messages and exposes only the latest delivery time", () => {
  const to = "fixture@gmail.com";
  const event = {
    event: "delivered",
    email: to,
    subject: notice(staging, to, [2]).subject,
    date: "2026-12-16T13:00:00Z",
    messageId: "private",
  };
  const unrelated = [
    { ...event, email: "elsewhere@example.org" },
    { ...event, subject: "other" },
    { ...event, event: "request" },
    { ...event, date: "invalid" },
    null,
  ];
  assertEquals(lastDelivery(unrelated, to), { deliveredAt: null });
  assertEquals(
    lastDelivery([event, ...unrelated, {
      ...event,
      date: "2026-12-16T12:00:00Z",
    }], to),
    { deliveredAt: "2026-12-16T13:00:00.000Z" },
  );
  assertThrows(() => lastDelivery(undefined, to));
});

Deno.test("one isolated staging destination and no report or queue data", () => {
  const obj = notice(staging, "fixture@gmail.com", [1234567, 34567]);
  assertEquals(obj.to.length, 1);
  assertEquals(JSON.stringify(obj).includes("1234567"), false);
  assertEquals(obj.subject.startsWith("[Silarah Staging]"), true);
  assertEquals(obj.textContent.includes("https://"), false);
});
Deno.test("reject wrong environment, injection, multiple targets and invalid batches", () => {
  assertThrows(() =>
    notice("https://other.supabase.co", "fixture@gmail.com", [1])
  );
  for (
    const value of [
      "",
      "a@gmail.com,b@gmail.com",
      "a@gmail.com\nBcc: b@gmail.com",
      "a@example.org",
    ]
  ) assertThrows(() => notice(staging, value, [1]));
  for (const ids of [[], [0], [-1], [1.2]]) {
    assertThrows(() => notice(staging, "fixture@gmail.com", ids));
  }
});
