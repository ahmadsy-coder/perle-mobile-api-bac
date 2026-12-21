import { ContributionPlanRepository } from "./contribution-plan.repository.js";
import { prisma } from "../../config/database.js";
import { pushTokenService } from "../push-tokens/push-token.service.js";
import {
  ForbiddenError,
  NotFoundError,
  BadRequestError,
} from "../../shared/errors/AppError.js";

const planRepo = new ContributionPlanRepository();

// ─── Pure Helpers ─────────────────────────────────────────────
const getMonthRange = (date) => {
  const start = new Date(
    Date.UTC(date.getUTCFullYear(), date.getUTCMonth(), 1),
  );
  const end = new Date(
    Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + 1, 1),
  );
  return { gte: start, lt: end, from: start, to: end };
};

const getPeriodKey = (date) => date.toISOString().slice(0, 7);

const calculateDueDate = (frequency, offsetDays = 0) => {
  const d = new Date();
  const map = {
    WEEKLY: () => d.setDate(d.getDate() + 7),
    MONTHLY: () => d.setMonth(d.getMonth() + 1),
    QUARTERLY: () => d.setMonth(d.getMonth() + 3),
    YEARLY: () => d.setFullYear(d.getFullYear() + 1),
  };
  (map[frequency] || (() => d.setDate(d.getDate() + 30)))();
  d.setDate(d.getDate() + offsetDays);
  return d;
};

const resolveAmount = (plan, membership) => {
  const gender = membership.user?.gender || membership.provisionalGender;
  if (plan.differentiateByGender) {
    if (gender === "MALE" && plan.amountMale != null) return plan.amountMale;
    if (gender === "FEMALE" && plan.amountFemale != null)
      return plan.amountFemale;
  }
  if (plan.amount != null) return plan.amount;
  throw new BadRequestError("Aucun montant défini pour ce membre");
};

const checkAccess = async (userId, organizationId, roles = []) => {
  const membership = await planRepo.requireMembership(
    userId,
    organizationId,
    roles,
  );
  if (!membership) throw new ForbiddenError("Accès non autorisé");
  return membership;
};

const formatAmount = (amount, currency = "XOF") =>
  `${amount.toLocaleString("fr-FR")} ${currency}`;

const formatDate = (date) =>
  new Date(date).toLocaleDateString("fr-FR", {
    day: "numeric",
    month: "long",
    year: "numeric",
  });

// ─── Service ──────────────────────────────────────────────────

export class ContributionLifecycleService {
  
  async generateForPlan(organizationId, planId, userId, options = {}) {
    const { force = false, dueDateOffset = 0 } = options;
    const admin = await checkAccess(userId, organizationId, [
      "ADMIN",
      "FINANCIAL_MANAGER",
    ]);

    const plan = await planRepo.findActivePlan(planId, organizationId);
    if (!plan) throw new NotFoundError("Plan invalide ou inactif");

    const dueDate = calculateDueDate(plan.frequency, dueDateOffset);
    const period = getMonthRange(dueDate);
    const periodKey = getPeriodKey(dueDate);

    const result = await prisma.$transaction(async (tx) => {
      const members = await planRepo.findActiveMembers(organizationId, tx);
      if (members.length === 0)
        throw new NotFoundError("Aucun membre actif trouvé");

      const existing = await planRepo.findContributionsForPeriod(
        tx,
        members.map((member) => member.id),
        planId,
        organizationId,
        periodKey,
      );
      const existingMembershipIds = new Set(
        existing.map((contribution) => contribution.membershipId),
      );
      const missingMembers = members.filter(
        (member) => !existingMembershipIds.has(member.id),
      );
      const contributionsData = missingMembers.map((member) => ({
        membershipId: member.id,
        contributionPlanId: planId,
        organizationId,
        periodKey,
        amount: resolveAmount(plan, member),
        dueDate,
        status: "PENDING",
      }));

      const created = await planRepo.createManyContributions(
        tx,
        contributionsData,
      );
      const createdMembershipIds = new Set(
        created.map((contribution) => contribution.membershipId),
      );
      const provisionalCount = members.filter((m) => !m.userId).length;
      const skippedCount = members.length - created.length;

      await planRepo.createAuditLogInTx(tx, {
        action: "GENERATE_CONTRIBUTIONS",
        resource: "contribution_plan",
        resourceId: planId,
        userId,
        organizationId,
        membershipId: admin.id,
        details: {
          generatedCount: created.length,
          skippedCount,
          periodFrom: period.from,
          periodTo: period.to,
          dueDate,
          forceRequested: force,
          totalMembers: members.length,
          provisionalMembers: provisionalCount,
          withAccount: members.length - provisionalCount,
        },
      });

      return {
        generatedCount: created.length,
        skippedCount,
        dueDate,
        period,
        newMemberUserIds: members
          .filter(
            (member) => createdMembershipIds.has(member.id) && member.userId,
          )
          .map((member) => member.userId),
        stats: {
          total: members.length,
          provisional: provisionalCount,
          withAccount: members.length - provisionalCount,
        },
      };
    });

    if (result.newMemberUserIds.length > 0) {
      pushTokenService
        .sendToUsers(result.newMemberUserIds, {
          title: "Nouvelle cotisation",
          body: `Une nouvelle cotisation "${plan.name}" a été générée. Échéance : ${formatDate(result.dueDate)}.`,
          data: {
            type: "CONTRIBUTION_GENERATED",
            planId,
            organizationId,
            dueDate: result.dueDate.toISOString(),
          },
        })
        .catch((err) =>
          console.error("[PUSH] Erreur génération cotisations:", err.message),
        );
    }

    const { newMemberUserIds: _, ...finalResult } = result;
    return finalResult;
  }

  async assignPlanToMember(organizationId, planId, membershipId, userId) {
    const admin = await checkAccess(userId, organizationId, [
      "ADMIN",
      "FINANCIAL_MANAGER",
    ]);

    const member = await planRepo.findMemberForAssignment(membershipId);
    if (!member || member.organizationId !== organizationId)
      throw new NotFoundError("Membre non trouvé");

    const plan = await planRepo.findActivePlan(planId, organizationId);
    if (!plan) throw new NotFoundError("Plan invalide ou inactif");

    const dueDate = calculateDueDate(plan.frequency);
    const periodKey = getPeriodKey(dueDate);

    const result = await prisma.$transaction(async (tx) => {
      const existing = await planRepo.findExistingContributionForPeriod(
        tx,
        membershipId,
        planId,
        organizationId,
        periodKey,
      );
      if (existing) return { contribution: existing, created: false };

      const { contribution, created } = await planRepo.createContributionIfAbsent(
        tx,
        {
          membershipId,
          contributionPlanId: planId,
          organizationId,
          periodKey,
          amount: resolveAmount(plan, member),
          dueDate,
          status: "PENDING",
        },
      );

      if (created) {
        await planRepo.createAuditLogInTx(tx, {
          action: "ASSIGN_CONTRIBUTION",
          resource: "contribution",
          resourceId: contribution.id,
          userId,
          organizationId,
          membershipId: admin.id,
          details: {
            membershipId,
            planId,
            amount: contribution.amount,
            dueDate: contribution.dueDate,
            isProvisional: !member.userId,
            memberName: member.userId
              ? `${member.user?.prenom} ${member.user?.nom}`
              : `${member.provisionalFirstName} ${member.provisionalLastName}`,
          },
        });
      }

      return { contribution, created };
    });

    // Notification push si le membre a un compte (non bloquant)
    if (result.created && member.userId) {
      pushTokenService
        .sendToUser(member.userId, {
          title: "Nouvelle cotisation assignée",
          body: `Une cotisation "${plan.name}" de ${formatAmount(result.contribution.amount)} vous a été assignée. Échéance : ${formatDate(result.contribution.dueDate)}.`,
          data: {
            type: "CONTRIBUTION_ASSIGNED",
            contributionId: result.contribution.id,
            planId,
            organizationId,
            dueDate: result.contribution.dueDate.toISOString(),
          },
        })
        .catch((err) =>
          console.error("[PUSH] Erreur assignation cotisation:", err.message),
        );
    }

    return result.contribution;
  }

  async updateContributionStatus(
    organizationId,
    contributionId,
    userId,
    status,
  ) {
    const admin = await checkAccess(userId, organizationId, [
      "ADMIN",
      "FINANCIAL_MANAGER",
    ]);

    const allowedStatuses = [
      "PENDING",
      "PARTIAL",
      "PAID",
      "OVERDUE",
      "CANCELLED",
    ];
    if (!allowedStatuses.includes(status))
      throw new BadRequestError("Statut invalide");

    const contribution =
      await planRepo.findContributionWithMember(contributionId);
    if (!contribution || contribution.organizationId !== organizationId)
      throw new NotFoundError("Cotisation non trouvée");

    const updated = await planRepo.updateContributionStatus(
      contributionId,
      status,
    );

    await planRepo.createAuditLog({
      action: "UPDATE_CONTRIBUTION_STATUS",
      resource: "contribution",
      resourceId: contributionId,
      userId,
      organizationId,
      membershipId: admin.id,
      details: {
        oldStatus: contribution.status,
        newStatus: status,
        isProvisional: !contribution.membership.userId,
      },
    });

    return updated;
  }
}
