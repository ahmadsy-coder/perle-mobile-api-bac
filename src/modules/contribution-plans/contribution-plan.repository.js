import { prisma } from "../../config/database.js";
import { BaseRepository } from "../../shared/base/base.repository.js";

export class ContributionPlanRepository extends BaseRepository {
  constructor() {
    super(prisma.contributionPlan);
  }

  // ─── Contribution Plans ───────────────────────────────────────

  async createPlan(data) {
    return prisma.contributionPlan.create({ data });
  }

  async findPlanByIdAndOrg(planId, organizationId) {
    return prisma.contributionPlan.findFirst({
      where: { id: planId, organizationId },
    });
  }

  async findByIdWithDetails(planId, organizationId) {
    return prisma.contributionPlan.findFirst({
      where: { id: planId, organizationId },
      include: {
        _count: { select: { contributions: true } },
        contributions: {
          include: {
            membership: {
              include: {
                user: {
                  select: {
                    id: true,
                    prenom: true,
                    nom: true,
                    email: true,
                    phone: true,
                    avatar: true,
                    gender: true,
                  },
                },
              },
            },
          },
          orderBy: [{ status: "asc" }, { dueDate: "desc" }],
        },
      },
    });
  }

  async findWithFilters(organizationId, { isActive, search, page, limit }) {
    const skip = (page - 1) * limit;
    const where = {
      organizationId,
      ...(isActive !== undefined && { isActive }),
      ...(search && {
        OR: [
          { name: { contains: search, mode: "insensitive" } },
          { description: { contains: search, mode: "insensitive" } },
        ],
      }),
    };

    const [plans, total] = await Promise.all([
      prisma.contributionPlan.findMany({
        where,
        skip,
        take: limit,
        orderBy: { createdAt: "desc" },
        include: { _count: { select: { contributions: true } } },
      }),
      prisma.contributionPlan.count({ where }),
    ]);

    return { plans, total };
  }

  async updatePlan(planId, data) {
    return prisma.contributionPlan.update({
      where: { id: planId },
      data,
    });
  }

  async togglePlanStatus(planId, isActive) {
    return prisma.contributionPlan.update({
      where: { id: planId },
      data: { isActive },
    });
  }

  // ─── Membership ───────────────────────────────────────────────

  async requireMembership(userId, organizationId, roles = []) {
    return prisma.membership.findFirst({
      where: {
        userId,
        organizationId,
        status: "ACTIVE",
        ...(roles.length && { role: { in: roles } }),
      },
    });
  }

  async findMemberForAssignment(membershipId) {
    return prisma.membership.findUnique({
      where: { id: membershipId },
      include: { user: { select: { gender: true, prenom: true, nom: true } } },
    });
  }

  async findActiveMembers(organizationId, client = prisma) {
    return client.membership.findMany({
      where: { organizationId, status: "ACTIVE" },
      include: { user: { select: { gender: true, prenom: true, nom: true } } },
    });
  }

  // ─── Contributions ────────────────────────────────────────────

  async findActivePlan(planId, organizationId) {
    return prisma.contributionPlan.findFirst({
      where: { id: planId, organizationId, isActive: true },
    });
  }

  async findExistingContributionForPeriod(
    client,
    membershipId,
    planId,
    organizationId,
    periodKey,
  ) {
    return client.contribution.findUnique({
      where: {
        organizationId_contributionPlanId_membershipId_periodKey: {
          organizationId,
          contributionPlanId: planId,
          membershipId,
          periodKey,
        },
      },
      include: {
        membership: {
          include: {
            user: {
              select: { prenom: true, nom: true, gender: true },
            },
          },
        },
        contributionPlan: {
          select: { name: true, frequency: true },
        },
      },
    });
  }

  async findContributionsForPeriod(
    client,
    membershipIds,
    planId,
    organizationId,
    periodKey,
  ) {
    return client.contribution.findMany({
      where: {
        membershipId: { in: membershipIds },
        contributionPlanId: planId,
        organizationId,
        periodKey,
      },
      select: { membershipId: true },
    });
  }

  async createContributionIfAbsent(tx, data) {
    const created = await tx.contribution.createManyAndReturn({
      data: [data],
      skipDuplicates: true,
      select: { id: true },
    });
    const contribution = await this.findExistingContributionForPeriod(
      tx,
      data.membershipId,
      data.contributionPlanId,
      data.organizationId,
      data.periodKey,
    );
    if (!contribution) {
      throw new Error("Contribution insert completed without a matching cycle row");
    }

    return { contribution, created: created.length === 1 };
  }

  async createManyContributions(tx, data) {
    if (data.length === 0) return [];

    return tx.contribution.createManyAndReturn({
      data,
      skipDuplicates: true,
      select: { membershipId: true },
    });
  }

  async findContributionWithMember(contributionId) {
    return prisma.contribution.findUnique({
      where: { id: contributionId },
      include: {
        membership: {
          include: { user: { select: { prenom: true, nom: true } } },
        },
      },
    });
  }

  async updateContributionStatus(contributionId, status) {
    return prisma.contribution.update({
      where: { id: contributionId },
      data: { status },
    });
  }

  // ─── Audit Log ────────────────────────────────────────────────

  async createAuditLog(data) {
    return prisma.auditLog.create({ data });
  }

  async createAuditLogInTx(tx, data) {
    return tx.auditLog.create({ data });
  }

  async markOverdue() {
    return prisma.contribution.updateMany({
      where: {
        status: { in: ["PENDING", "PARTIAL"] },
        dueDate: { lt: new Date() },
      },
      data: { status: "OVERDUE" },
    });
  }
}
