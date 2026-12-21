import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { after, before, test } from "node:test";

const testDatabaseUrl = process.env.TEST_DATABASE_URL;
if (!testDatabaseUrl) {
  throw new Error("TEST_DATABASE_URL must point to the dedicated local test database");
}

const databaseUrl = new URL(testDatabaseUrl);
if (
  !["localhost", "127.0.0.1", "[::1]"].includes(databaseUrl.hostname) ||
  databaseUrl.pathname !== "/perle_contribution_lifecycle_test"
) {
  throw new Error(
    "Integration tests only run against the local perle_contribution_lifecycle_test database",
  );
}

process.env.DATABASE_URL = testDatabaseUrl;
process.env.NODE_ENV = "test";
process.env.JWT_SECRET = "contribution-lifecycle-test-secret";
process.env.JWT_REFRESH_SECRET = "contribution-lifecycle-test-refresh-secret";

const { prisma } = await import("../src/config/database.js");
const { ContributionLifecycleService } = await import(
  "../src/modules/contribution-plans/contribution-lifecycle.service.js"
);
const { ContributionService } = await import(
  "../src/modules/contributions/contribution.service.js"
);
const { ContributionRepository } = await import(
  "../src/modules/contributions/contribution.repository.js"
);
const lifecycle = new ContributionLifecycleService();
const contributions = new ContributionService();
const contributionRepository = new ContributionRepository();

const suffix = randomUUID();
const adminUserId = randomUUID();
const organizationSettingsId = randomUUID();
const organizationId = randomUUID();
const adminMembershipId = randomUUID();
const memberIds = [randomUUID(), randomUUID()];
const planIds = [];

const createPlan = async (name) => {
  const plan = await prisma.contributionPlan.create({
    data: {
      name: `${name}-${suffix}`,
      amount: 125,
      frequency: "MONTHLY",
      startDate: new Date("2025-01-01T00:00:00.000Z"),
      organizationId,
    },
  });
  planIds.push(plan.id);
  return plan;
};

const createPaymentContribution = async (name, amount, amountPaid = 0) => {
  const plan = await createPlan(name);
  return prisma.contribution.create({
    data: {
      membershipId: memberIds[0],
      contributionPlanId: plan.id,
      organizationId,
      periodKey: "2026-12",
      amount,
      amountPaid,
      dueDate: new Date("2026-12-28T00:00:00.000Z"),
      status: amountPaid > 0 ? "PARTIAL" : "PENDING",
    },
  });
};

before(async () => {
  await prisma.organizationSettings.create({
    data: { id: organizationSettingsId, allowPartialPayments: true },
  });
  await prisma.user.create({
    data: {
      id: adminUserId,
      prenom: "Lifecycle",
      nom: "Test",
      phone: `+1999${suffix.replaceAll("-", "").slice(0, 10)}`,
    },
  });
  await prisma.organization.create({
    data: {
      id: organizationId,
      name: `Lifecycle test ${suffix}`,
      type: "DAHIRA",
      ownerId: adminUserId,
      settingsId: organizationSettingsId,
    },
  });
  await prisma.organizationWallet.create({ data: { organizationId } });
  await prisma.membership.create({
    data: {
      id: adminMembershipId,
      userId: adminUserId,
      organizationId,
      role: "ADMIN",
      loginId: `lifecycle-admin-${suffix}`,
    },
  });
  await prisma.membership.createMany({
    data: memberIds.map((id, index) => ({
      id,
      organizationId,
      loginId: `lifecycle-member-${index}-${suffix}`,
      provisionalFirstName: `Member${index}`,
      provisionalLastName: "Lifecycle",
    })),
  });
});

after(async () => {
  const organizationContributions = await prisma.contribution.findMany({
    where: { organizationId },
    select: { id: true },
  });
  await prisma.partialPayment.deleteMany({
    where: {
      contributionId: { in: organizationContributions.map(({ id }) => id) },
    },
  });
  await prisma.notification.deleteMany({ where: { organizationId } });
  await prisma.contribution.deleteMany({ where: { organizationId } });
  await prisma.transaction.deleteMany({ where: { organizationId } });
  await prisma.organizationWallet.deleteMany({ where: { organizationId } });
  await prisma.auditLog.deleteMany({ where: { organizationId } });
  await prisma.contributionPlan.deleteMany({
    where: { id: { in: planIds } },
  });
  await prisma.membership.deleteMany({ where: { organizationId } });
  await prisma.organization.deleteMany({ where: { id: organizationId } });
  await prisma.organizationSettings.deleteMany({
    where: { id: organizationSettingsId },
  });
  await prisma.user.deleteMany({ where: { id: adminUserId } });
  await prisma.$disconnect();
});

test("assignment, generation, retries, and concurrent calls preserve one contribution per cycle", async (t) => {
  const assignedPlan = await createPlan("assigned");

  await t.test("assignment is idempotent and generation adds only missing members", async () => {
    const assigned = await lifecycle.assignPlanToMember(
      organizationId,
      assignedPlan.id,
      memberIds[0],
      adminUserId,
    );
    const paidAmount = 40;
    const paidDueDate = new Date("2031-02-14T12:00:00.000Z");
    await prisma.contribution.update({
      where: { id: assigned.id },
      data: {
        amount: 111,
        amountPaid: paidAmount,
        status: "PARTIAL",
        dueDate: paidDueDate,
      },
    });

    const generated = await lifecycle.generateForPlan(
      organizationId,
      assignedPlan.id,
      adminUserId,
      { force: true },
    );
    assert.equal(generated.generatedCount, 2);
    assert.equal(generated.skippedCount, 1);

    const existing = await prisma.contribution.findUnique({
      where: { id: assigned.id },
    });
    assert.equal(existing.amount, 111);
    assert.equal(existing.amountPaid, paidAmount);
    assert.equal(existing.status, "PARTIAL");
    assert.equal(existing.dueDate.toISOString(), paidDueDate.toISOString());

    const repeatedAssignment = await lifecycle.assignPlanToMember(
      organizationId,
      assignedPlan.id,
      memberIds[0],
      adminUserId,
    );
    assert.equal(repeatedAssignment.id, assigned.id);

    const periodContributions = await prisma.contribution.findMany({
      where: {
        organizationId,
        contributionPlanId: assignedPlan.id,
      },
    });
    assert.equal(periodContributions.length, 3);
  });

  await t.test("repeated generation creates nothing and preserves records", async () => {
    await prisma.contributionPlan.update({
      where: { id: assignedPlan.id },
      data: { amount: null },
    });
    const first = await lifecycle.generateForPlan(
      organizationId,
      assignedPlan.id,
      adminUserId,
    );
    await prisma.contributionPlan.update({
      where: { id: assignedPlan.id },
      data: { amount: 125 },
    });
    const beforeRows = await prisma.contribution.findMany({
      where: { contributionPlanId: assignedPlan.id, organizationId },
      orderBy: { membershipId: "asc" },
    });
    const second = await lifecycle.generateForPlan(
      organizationId,
      assignedPlan.id,
      adminUserId,
    );
    const afterRows = await prisma.contribution.findMany({
      where: { contributionPlanId: assignedPlan.id, organizationId },
      orderBy: { membershipId: "asc" },
    });

    assert.equal(first.generatedCount, 0);
    assert.equal(second.generatedCount, 0);
    assert.equal(second.skippedCount, 3);
    assert.deepEqual(
      afterRows.map(({ id, amount, amountPaid, status, dueDate }) => ({
        id,
        amount,
        amountPaid,
        status,
        dueDate: dueDate.toISOString(),
      })),
      beforeRows.map(({ id, amount, amountPaid, status, dueDate }) => ({
        id,
        amount,
        amountPaid,
        status,
        dueDate: dueDate.toISOString(),
      })),
    );
  });

  await t.test("database uniqueness rejects a duplicate cycle", async () => {
    const existing = await prisma.contribution.findFirst({
      where: { contributionPlanId: assignedPlan.id, organizationId },
    });
    await assert.rejects(
      prisma.contribution.create({
        data: {
          membershipId: existing.membershipId,
          contributionPlanId: assignedPlan.id,
          organizationId,
          periodKey: existing.periodKey,
          amount: 999,
          dueDate: new Date("2032-01-01T00:00:00.000Z"),
        },
      }),
      (error) => error.code === "P2002",
    );
  });

  await t.test("concurrent generation calls do not create duplicates", async () => {
    const concurrentPlan = await createPlan("concurrent");
    const results = await Promise.all([
      lifecycle.generateForPlan(organizationId, concurrentPlan.id, adminUserId),
      lifecycle.generateForPlan(organizationId, concurrentPlan.id, adminUserId),
    ]);
    const rows = await prisma.contribution.findMany({
      where: { contributionPlanId: concurrentPlan.id, organizationId },
    });

    assert.equal(rows.length, 3);
    assert.equal(
      results.reduce((sum, result) => sum + result.generatedCount, 0),
      3,
    );
    assert.equal(
      results.reduce((sum, result) => sum + result.skippedCount, 0),
      3,
    );
  });

  await t.test("concurrent assignment and generation share one cycle row", async () => {
    const mixedPlan = await createPlan("mixed");
    const [assigned, generated] = await Promise.all([
      lifecycle.assignPlanToMember(
        organizationId,
        mixedPlan.id,
        memberIds[0],
        adminUserId,
      ),
      lifecycle.generateForPlan(organizationId, mixedPlan.id, adminUserId),
    ]);
    const rows = await prisma.contribution.findMany({
      where: { contributionPlanId: mixedPlan.id, organizationId },
    });

    assert.equal(rows.length, 3);
    assert.equal(
      rows.filter((row) => row.membershipId === memberIds[0]).length,
      1,
    );
    assert.ok(rows.some((row) => row.id === assigned.id));
    assert.ok(generated.generatedCount === 2 || generated.generatedCount === 3);
  });

  await t.test("concurrent repeated assignments return the same contribution", async () => {
    const assignmentPlan = await createPlan("assignment-race");
    const assignments = await Promise.all([
      lifecycle.assignPlanToMember(
        organizationId,
        assignmentPlan.id,
        memberIds[1],
        adminUserId,
      ),
      lifecycle.assignPlanToMember(
        organizationId,
        assignmentPlan.id,
        memberIds[1],
        adminUserId,
      ),
    ]);
    const rows = await prisma.contribution.findMany({
      where: { contributionPlanId: assignmentPlan.id, organizationId },
    });

    assert.equal(assignments[0].id, assignments[1].id);
    assert.equal(rows.length, 1);
  });
});

test("concurrent payments and cancellation preserve contribution and wallet totals", async () => {
  const partial = await createPaymentContribution("partial-race", 10_000);
  const partialResults = await Promise.allSettled([
    contributions.addPartialPayment(organizationId, partial.id, adminUserId, {
      amount: 3_000,
      paymentMethod: "CASH",
    }),
    contributions.addPartialPayment(organizationId, partial.id, adminUserId, {
      amount: 3_000,
      paymentMethod: "CASH",
    }),
  ]);
  assert.ok(partialResults.every(({ status }) => status === "fulfilled"));

  const partialAfter = await prisma.contribution.findUnique({
    where: { id: partial.id },
  });
  const partialRows = await prisma.partialPayment.findMany({
    where: { contributionId: partial.id },
  });
  const partialTransactions = await prisma.transaction.findMany({
    where: {
      organizationId,
      reference: { startsWith: "PARTIAL-" },
    },
  });
  const walletAfterPartial = await prisma.organizationWallet.findUnique({
    where: { organizationId },
  });

  assert.equal(partialAfter.amountPaid, 6_000);
  assert.equal(partialAfter.status, "PARTIAL");
  assert.equal(partialRows.reduce((total, row) => total + row.amount, 0), 6_000);
  assert.equal(
    partialTransactions.reduce((total, row) => total + row.amount, 0),
    6_000,
  );
  assert.equal(walletAfterPartial.currentBalance, 6_000);

  const full = await createPaymentContribution("full-race", 10_000);
  const fullResults = await Promise.allSettled([
    contributions.markAsPaid(organizationId, full.id, adminUserId, {
      amountPaid: 10_000,
      paymentMethod: "CASH",
    }),
    contributions.markAsPaid(organizationId, full.id, adminUserId, {
      amountPaid: 10_000,
      paymentMethod: "CASH",
    }),
  ]);
  assert.equal(
    fullResults.filter(({ status }) => status === "fulfilled").length,
    1,
  );
  assert.equal(
    fullResults.filter(({ status }) => status === "rejected").length,
    1,
  );

  const fullAfter = await prisma.contribution.findUnique({
    where: { id: full.id },
  });
  const walletAfterFull = await prisma.organizationWallet.findUnique({
    where: { organizationId },
  });
  assert.equal(fullAfter.amountPaid, 10_000);
  assert.equal(fullAfter.status, "PAID");
  assert.equal(walletAfterFull.currentBalance, 16_000);

  const partialForCancellation = await createPaymentContribution(
    "cancel-race",
    10_000,
    2_500,
  );
  const cancellationResults = await Promise.allSettled([
    contributions.cancelContribution(
      organizationId,
      partialForCancellation.id,
      adminUserId,
      "Test concurrent cancellation",
    ),
    contributions.cancelContribution(
      organizationId,
      partialForCancellation.id,
      adminUserId,
      "Test concurrent cancellation",
    ),
  ]);
  assert.equal(
    cancellationResults.filter(({ status }) => status === "fulfilled").length,
    1,
  );
  assert.equal(
    cancellationResults.filter(({ status }) => status === "rejected").length,
    1,
  );

  const cancelledAfter = await prisma.contribution.findUnique({
    where: { id: partialForCancellation.id },
  });
  const walletAfterCancellation = await prisma.organizationWallet.findUnique({
    where: { organizationId },
  });
  assert.equal(cancelledAfter.status, "CANCELLED");
  assert.equal(walletAfterCancellation.currentBalance, 13_500);
});

test("contribution detail lookup does not cross organization boundaries", async () => {
  const contribution = await createPaymentContribution("tenant-scope", 1_000);

  const result = await contributionRepository.findByIdWithDetails(
    contribution.id,
    randomUUID(),
  );

  assert.equal(result, null);
});
