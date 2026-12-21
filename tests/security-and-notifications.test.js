import assert from "node:assert/strict";
import { test } from "node:test";
import { getClientIp } from "../src/config/rateLimiter.js";
import { ChannelRegistry } from "../src/modules/notifications/notification.channels.js";

test("rate limiting uses Express's IP instead of caller-supplied forwarding headers", () => {
  const request = {
    ip: "203.0.113.42",
    headers: {
      "x-forwarded-for": "192.0.2.12",
      "x-real-ip": "198.51.100.27",
    },
  };

  assert.equal(getClientIp(request), "203.0.113.42");
});

test("external notification channels identify simulation instead of claiming delivery", async () => {
  const notification = { title: "Test", message: "Message de test" };
  const member = { email: "test@example.invalid", phone: "+10000000000" };

  assert.deepEqual(
    await ChannelRegistry.IN_APP.send(notification, member),
    { status: "DELIVERED" },
  );
  assert.deepEqual(
    await ChannelRegistry.SMS.send(notification, member),
    { status: "SIMULATED" },
  );
  assert.deepEqual(
    await ChannelRegistry.WHATSAPP.send(notification, member),
    { status: "SIMULATED" },
  );
  assert.deepEqual(
    await ChannelRegistry.EMAIL.send(notification, member),
    { status: "SIMULATED" },
  );
});
