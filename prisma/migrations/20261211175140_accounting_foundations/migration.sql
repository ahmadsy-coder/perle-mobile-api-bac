-- Accounting foundations. This migration is intentionally not applied here.
-- Commit enum additions before any statement uses their new values.
BEGIN;

ALTER TYPE "PaymentMethod" ADD VALUE IF NOT EXISTS 'WAVE';
ALTER TYPE "TransactionType" ADD VALUE IF NOT EXISTS 'MEMBER_RECEIPT';
ALTER TYPE "TransactionType" ADD VALUE IF NOT EXISTS 'MEMBER_REFUND';

CREATE TYPE "AccountingOperationType" AS ENUM (
  'RECEIPT', 'ALLOCATION', 'ADVANCE_MOVEMENT', 'ALLOCATION_RELEASE', 'REFUND', 'ADJUSTMENT'
);
CREATE TYPE "FundingBucket" AS ENUM (
  'UNALLOCATED', 'EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED', 'ADVANCE_AVAILABLE',
  'REFUND_RESERVED', 'RELEASE_RESERVED', 'REFUNDED', 'ADJUSTED_OUT'
);
CREATE TYPE "FundingLotEntryType" AS ENUM ('ORIGIN', 'TRANSFER');
CREATE TYPE "PartialPaymentSource" AS ENUM ('EXTERNAL', 'ADVANCE', 'LEGACY_UNMATCHED');
CREATE TYPE "AdvanceMovementType" AS ENUM (
  'RECEIPT_TO_ADVANCE', 'CONTRIBUTION_CONSUMPTION', 'ALLOCATION_RELEASE', 'ADVANCE_REFUND', 'ADJUSTMENT'
);
CREATE TYPE "AdvanceDirection" AS ENUM ('CREDIT', 'DEBIT');
CREATE TYPE "PaymentReceiptSource" AS ENUM ('MANUAL', 'WAVE');
CREATE TYPE "PaymentAttemptStatus" AS ENUM (
  'CREATING', 'PENDING', 'SUCCEEDED', 'FAILED', 'EXPIRED', 'OUTCOME_UNKNOWN', 'RECONCILIATION_REQUIRED'
);
CREATE TYPE "WebhookEventStatus" AS ENUM ('RECEIVED', 'PROCESSING', 'PROCESSED', 'RETRYABLE_FAILED', 'RECONCILIATION_REQUIRED');
CREATE TYPE "AllocationReleaseStatus" AS ENUM ('RESERVED', 'POSTED', 'FAILED_FINAL');
CREATE TYPE "AllocationReleaseCause" AS ENUM ('CONTRIBUTION_CANCELLATION', 'PAYMENT_CORRECTION', 'MANUAL_REVERSAL');
CREATE TYPE "RefundStatus" AS ENUM (
  'REQUESTED', 'RESERVED', 'SUBMITTING', 'PENDING_PROVIDER', 'OUTCOME_UNKNOWN',
  'SUCCEEDED', 'FAILED_FINAL', 'RECONCILIATION_REQUIRED'
);
CREATE TYPE "RefundOriginType" AS ENUM ('EXTERNAL_ALLOCATION', 'ADVANCE_AVAILABLE', 'ADVANCE_CONSUMED');
CREATE TYPE "AdjustmentDirection" AS ENUM ('CREDIT', 'DEBIT');
CREATE TYPE "AdjustmentStatus" AS ENUM ('DRAFT', 'PENDING_APPROVAL', 'APPROVED', 'POSTED', 'REJECTED');
CREATE TYPE "AdjustmentApprovalDecision" AS ENUM ('APPROVED', 'REJECTED');

COMMIT;

ALTER TABLE "contributions" ADD COLUMN "currency" TEXT;
ALTER TABLE "debts" ADD COLUMN "currency" TEXT;

ALTER TABLE "partial_payments"
  ADD COLUMN "amountExact" DECIMAL(20,4),
  ADD COLUMN "source" "PartialPaymentSource" NOT NULL DEFAULT 'LEGACY_UNMATCHED',
  ADD COLUMN "organizationId" TEXT,
  ADD COLUMN "membershipId" TEXT,
  ADD COLUMN "currency" TEXT,
  ADD COLUMN "paymentReceiptId" TEXT,
  ADD COLUMN "fundingLotId" TEXT,
  ADD COLUMN "advanceMovementId" TEXT,
  ADD COLUMN "accountingOperationId" TEXT,
  ADD COLUMN "idempotencyKey" TEXT;

ALTER TABLE "transactions"
  ADD COLUMN "paymentReceiptId" TEXT,
  ADD COLUMN "refundRequestId" TEXT;

ALTER TABLE "memberships"
  ADD CONSTRAINT "memberships_id_organization_key" UNIQUE ("id", "organizationId");
ALTER TABLE "contribution_plans"
  ADD CONSTRAINT "contribution_plans_id_organization_key" UNIQUE ("id", "organizationId");
ALTER TABLE "contributions"
  ADD CONSTRAINT "contributions_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");
ALTER TABLE "debts"
  ADD CONSTRAINT "debts_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");

CREATE TABLE "accounting_operations" (
  "id" TEXT NOT NULL,
  "type" "AccountingOperationType" NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "accounting_operations_pkey" PRIMARY KEY ("id")
);
CREATE TABLE "accounting_operation_events" (
  "id" TEXT NOT NULL,
  "accountingOperationId" TEXT NOT NULL,
  "eventType" TEXT NOT NULL,
  "details" JSONB,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "accounting_operation_events_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "accounting_operation_events_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "payment_receipts" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "source" "PaymentReceiptSource" NOT NULL,
  "paymentMethod" "PaymentMethod" NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  "providerReference" TEXT,
  "paymentAttemptId" TEXT,
  "accountingOperationId" TEXT NOT NULL,
  "receivedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "payment_receipts_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "payment_receipts_amount_check" CHECK ("amount" > 0),
  CONSTRAINT "payment_receipts_idempotency_nonempty" CHECK (length(btrim("idempotencyKey")) > 0),
  CONSTRAINT "payment_receipts_wave_source_method_check" CHECK (
    "source" <> 'WAVE' OR "paymentMethod" = 'WAVE'
  ),
  CONSTRAINT "payment_receipts_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "payment_receipts_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "payment_receipts_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "advance_accounts" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "availableBalance" DECIMAL(20,4) NOT NULL DEFAULT 0,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "advance_accounts_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "advance_accounts_available_nonnegative" CHECK ("availableBalance" >= 0),
  CONSTRAINT "advance_accounts_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "advance_accounts_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "funding_lots" (
  "id" TEXT NOT NULL,
  "accountId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "principalAmount" DECIMAL(20,4) NOT NULL,
  "sourceReceiptId" TEXT,
  "sourceAdjustmentOperationId" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "funding_lots_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "funding_lots_principal_positive" CHECK ("principalAmount" > 0),
  CONSTRAINT "funding_lots_exactly_one_source"
    CHECK (("sourceReceiptId" IS NULL) <> ("sourceAdjustmentOperationId" IS NULL))
);
CREATE TABLE "funding_lot_entries" (
  "id" TEXT NOT NULL,
  "fundingLotId" TEXT NOT NULL,
  "accountingOperationId" TEXT NOT NULL,
  "lineNumber" INTEGER NOT NULL,
  "entryType" "FundingLotEntryType" NOT NULL,
  "fromBucket" "FundingBucket",
  "toBucket" "FundingBucket" NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  "partialPaymentId" TEXT,
  "refundAllocationId" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "funding_lot_entries_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "funding_lot_entries_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "funding_lot_entries_shape_check" CHECK (
    ("entryType" = 'ORIGIN' AND "fromBucket" IS NULL)
    OR ("entryType" = 'TRANSFER' AND "fromBucket" IS NOT NULL AND "fromBucket" <> "toBucket")
  ),
  CONSTRAINT "funding_lot_entries_allowed_transition" CHECK (
    "entryType" = 'ORIGIN'
    OR ("fromBucket" = 'UNALLOCATED' AND "toBucket" IN ('EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_AVAILABLE'))
    OR ("fromBucket" = 'EXTERNAL_ALLOC_ACTIVE' AND "toBucket" IN ('REFUND_RESERVED', 'RELEASE_RESERVED', 'ADJUSTED_OUT'))
    OR ("fromBucket" = 'ADVANCE_AVAILABLE' AND "toBucket" IN ('ADVANCE_CONSUMED', 'REFUND_RESERVED', 'ADJUSTED_OUT'))
    OR ("fromBucket" = 'ADVANCE_CONSUMED' AND "toBucket" IN ('REFUND_RESERVED', 'RELEASE_RESERVED', 'ADJUSTED_OUT'))
    OR ("fromBucket" = 'RELEASE_RESERVED' AND "toBucket" IN (
      'EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED', 'ADVANCE_AVAILABLE'
    ))
    OR ("fromBucket" = 'REFUND_RESERVED' AND "toBucket" IN (
      'EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED', 'ADVANCE_AVAILABLE', 'REFUNDED'
    ))
  ),
  CONSTRAINT "funding_lot_entries_fundingLotId_fkey"
    FOREIGN KEY ("fundingLotId") REFERENCES "funding_lots"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "funding_lot_entries_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "advance_movements" (
  "id" TEXT NOT NULL,
  "accountId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "type" "AdvanceMovementType" NOT NULL,
  "direction" "AdvanceDirection" NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "accountingOperationId" TEXT NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "advance_movements_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "advance_movements_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "advance_movements_direction_check" CHECK (
    ("type" IN ('RECEIPT_TO_ADVANCE', 'ALLOCATION_RELEASE') AND "direction" = 'CREDIT')
    OR ("type" IN ('CONTRIBUTION_CONSUMPTION', 'ADVANCE_REFUND') AND "direction" = 'DEBIT')
    OR "type" = 'ADJUSTMENT'
  ),
  CONSTRAINT "advance_movements_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "advance_movement_allocations" (
  "id" TEXT NOT NULL,
  "movementId" TEXT NOT NULL,
  "fundingLotId" TEXT NOT NULL,
  "accountId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "fundingLotEntryId" TEXT NOT NULL,
  "refundAllocationId" TEXT,
  CONSTRAINT "advance_movement_allocations_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "advance_movement_allocations_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "advance_movement_allocations_fundingLotEntryId_fkey"
    FOREIGN KEY ("fundingLotEntryId") REFERENCES "funding_lot_entries"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "payment_attempts" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "contributionId" TEXT,
  "debtId" TEXT,
  "provider" TEXT NOT NULL,
  "providerSessionId" TEXT,
  "idempotencyKey" TEXT NOT NULL,
  "requestedAmount" DECIMAL(20,4) NOT NULL,
  "status" "PaymentAttemptStatus" NOT NULL,
  "expiresAt" TIMESTAMP(3),
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "payment_attempts_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "payment_attempts_amount_positive" CHECK ("requestedAmount" > 0),
  CONSTRAINT "payment_attempts_exactly_one_target" CHECK (
    ("contributionId" IS NULL) <> ("debtId" IS NULL)
  ),
  CONSTRAINT "payment_attempts_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "payment_attempts_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "payment_attempts_contributionId_fkey"
    FOREIGN KEY ("contributionId") REFERENCES "contributions"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "payment_attempts_debtId_fkey"
    FOREIGN KEY ("debtId") REFERENCES "debts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "webhook_events" (
  "id" TEXT NOT NULL,
  "provider" TEXT NOT NULL,
  "providerEventId" TEXT,
  "dedupeKey" TEXT NOT NULL,
  "paymentAttemptId" TEXT,
  "refundRequestId" TEXT,
  "eventType" TEXT NOT NULL,
  "status" "WebhookEventStatus" NOT NULL,
  "payload" JSONB,
  "receivedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "processedAt" TIMESTAMP(3),
  "retryCount" INTEGER NOT NULL DEFAULT 0,
  "lastError" TEXT,
  CONSTRAINT "webhook_events_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "webhook_events_paymentAttemptId_fkey"
    FOREIGN KEY ("paymentAttemptId") REFERENCES "payment_attempts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "allocation_release_operations" (
  "id" TEXT NOT NULL,
  "sourceAllocationId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "causeType" "AllocationReleaseCause" NOT NULL,
  "causeId" TEXT NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "status" "AllocationReleaseStatus" NOT NULL,
  "accountingOperationId" TEXT NOT NULL,
  "movementId" TEXT,
  "requestedByMembershipId" TEXT NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "allocation_release_operations_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "allocation_release_operations_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "allocation_release_operations_sourceAllocationId_fkey"
    FOREIGN KEY ("sourceAllocationId") REFERENCES "partial_payments"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "allocation_release_operations_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "allocation_release_operations_movementId_fkey"
    FOREIGN KEY ("movementId") REFERENCES "advance_movements"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "allocation_release_operations_requestedByMembershipId_organizationId_fkey"
    FOREIGN KEY ("requestedByMembershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "refund_requests" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "status" "RefundStatus" NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  "providerRefundId" TEXT,
  "accountingOperationId" TEXT NOT NULL,
  "advanceAccountId" TEXT,
  "advanceMovementId" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "refund_requests_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "refund_requests_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "refund_requests_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "refund_requests_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "refund_requests_advanceAccountId_fkey"
    FOREIGN KEY ("advanceAccountId") REFERENCES "advance_accounts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "refund_requests_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "refund_requests_advanceMovementId_fkey"
    FOREIGN KEY ("advanceMovementId") REFERENCES "advance_movements"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "refund_allocations" (
  "id" TEXT NOT NULL,
  "refundRequestId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "originType" "RefundOriginType" NOT NULL,
  "fundingLotId" TEXT NOT NULL,
  "partialPaymentId" TEXT,
  "amount" DECIMAL(20,4) NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  CONSTRAINT "refund_allocations_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "refund_allocations_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "refund_allocations_origin_shape" CHECK (
    ("originType" = 'EXTERNAL_ALLOCATION' AND "partialPaymentId" IS NOT NULL)
    OR ("originType" = 'ADVANCE_AVAILABLE' AND "partialPaymentId" IS NULL)
    OR ("originType" = 'ADVANCE_CONSUMED' AND "partialPaymentId" IS NOT NULL)
  ),
  CONSTRAINT "refund_allocations_fundingLotId_fkey"
    FOREIGN KEY ("fundingLotId") REFERENCES "funding_lots"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "refund_allocations_partialPaymentId_fkey"
    FOREIGN KEY ("partialPaymentId") REFERENCES "partial_payments"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "organization_accounting_policies" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "dualApprovalThreshold" DECIMAL(20,4) NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "organization_accounting_policies_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "organization_accounting_policies_threshold_nonnegative" CHECK ("dualApprovalThreshold" >= 0),
  CONSTRAINT "organization_accounting_policies_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "adjustment_operations" (
  "id" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "accountId" TEXT NOT NULL,
  "membershipId" TEXT NOT NULL,
  "currency" TEXT NOT NULL,
  "policyId" TEXT NOT NULL,
  "createdByMembershipId" TEXT NOT NULL,
  "operationReference" TEXT NOT NULL,
  "idempotencyKey" TEXT NOT NULL,
  "direction" "AdjustmentDirection" NOT NULL,
  "amount" DECIMAL(20,4) NOT NULL,
  "isSensitive" BOOLEAN NOT NULL DEFAULT false,
  "requiresDualApproval" BOOLEAN NOT NULL,
  "thresholdAtCreation" DECIMAL(20,4) NOT NULL,
  "status" "AdjustmentStatus" NOT NULL,
  "accountingOperationId" TEXT NOT NULL,
  "advanceMovementId" TEXT,
  "correctsOperationId" TEXT,
  "reason" TEXT NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt" TIMESTAMP(3) NOT NULL,
  CONSTRAINT "adjustment_operations_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "adjustment_operations_amount_positive" CHECK ("amount" > 0),
  CONSTRAINT "adjustment_operations_reason_nonempty" CHECK (length(btrim("reason")) > 0),
  CONSTRAINT "adjustment_operations_threshold_nonnegative" CHECK ("thresholdAtCreation" >= 0),
  CONSTRAINT "adjustment_operations_organizationId_fkey"
    FOREIGN KEY ("organizationId") REFERENCES "organizations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "adjustment_operations_createdByMembershipId_organizationId_fkey"
    FOREIGN KEY ("createdByMembershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "adjustment_operations_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "adjustment_operations_advanceMovementId_fkey"
    FOREIGN KEY ("advanceMovementId") REFERENCES "advance_movements"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "adjustment_operations_correctsOperationId_fkey"
    FOREIGN KEY ("correctsOperationId") REFERENCES "adjustment_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE
);
CREATE TABLE "adjustment_approvals" (
  "id" TEXT NOT NULL,
  "adjustmentOperationId" TEXT NOT NULL,
  "organizationId" TEXT NOT NULL,
  "approverMembershipId" TEXT NOT NULL,
  "decision" "AdjustmentApprovalDecision" NOT NULL,
  "reason" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "adjustment_approvals_pkey" PRIMARY KEY ("id"),
  CONSTRAINT "adjustment_approvals_adjustmentOperationId_fkey"
    FOREIGN KEY ("adjustmentOperationId") REFERENCES "adjustment_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT "adjustment_approvals_approverMembershipId_organizationId_fkey"
    FOREIGN KEY ("approverMembershipId", "organizationId") REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE
);

ALTER TABLE "payment_receipts"
  ADD CONSTRAINT "payment_receipts_providerReference_key" UNIQUE ("providerReference"),
  ADD CONSTRAINT "payment_receipts_paymentAttemptId_key" UNIQUE ("paymentAttemptId"),
  ADD CONSTRAINT "payment_receipts_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "payment_receipts_organizationId_membershipId_idempotencyKey_key"
    UNIQUE ("organizationId", "membershipId", "idempotencyKey"),
  ADD CONSTRAINT "payment_receipts_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");
ALTER TABLE "advance_accounts"
  ADD CONSTRAINT "advance_accounts_organizationId_membershipId_currency_key"
    UNIQUE ("organizationId", "membershipId", "currency"),
  ADD CONSTRAINT "advance_accounts_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");
ALTER TABLE "funding_lots"
  ADD CONSTRAINT "funding_lots_sourceReceiptId_key" UNIQUE ("sourceReceiptId"),
  ADD CONSTRAINT "funding_lots_sourceAdjustmentOperationId_key" UNIQUE ("sourceAdjustmentOperationId"),
  ADD CONSTRAINT "funding_lots_id_account_tenant_currency_key"
    UNIQUE ("id", "accountId", "organizationId", "membershipId", "currency");
ALTER TABLE "funding_lot_entries"
  ADD CONSTRAINT "funding_lot_entries_idempotencyKey_key" UNIQUE ("idempotencyKey"),
  ADD CONSTRAINT "funding_lot_entries_accountingOperationId_lineNumber_key"
    UNIQUE ("accountingOperationId", "lineNumber");
ALTER TABLE "advance_movements"
  ADD CONSTRAINT "advance_movements_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "advance_movements_id_account_tenant_currency_key"
    UNIQUE ("id", "accountId", "organizationId", "membershipId", "currency");
ALTER TABLE "advance_movement_allocations"
  ADD CONSTRAINT "advance_movement_allocations_refundAllocationId_key" UNIQUE ("refundAllocationId"),
  ADD CONSTRAINT "advance_movement_allocations_movementId_fundingLotId_refundAllocationId_key"
    UNIQUE ("movementId", "fundingLotId", "refundAllocationId"),
  ADD CONSTRAINT "advance_movement_allocations_fundingLotEntryId_key" UNIQUE ("fundingLotEntryId");
ALTER TABLE "payment_attempts"
  ADD CONSTRAINT "payment_attempts_providerSessionId_key" UNIQUE ("providerSessionId"),
  ADD CONSTRAINT "payment_attempts_organizationId_membershipId_idempotencyKey_key"
    UNIQUE ("organizationId", "membershipId", "idempotencyKey");
ALTER TABLE "webhook_events"
  ADD CONSTRAINT "webhook_events_dedupeKey_key" UNIQUE ("dedupeKey"),
  ADD CONSTRAINT "webhook_events_provider_providerEventId_key" UNIQUE ("provider", "providerEventId");
ALTER TABLE "allocation_release_operations"
  ADD CONSTRAINT "allocation_release_operations_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "allocation_release_operations_movementId_key" UNIQUE ("movementId"),
  ADD CONSTRAINT "allocation_release_operations_sourceAllocationId_causeType_causeId_key"
    UNIQUE ("sourceAllocationId", "causeType", "causeId");
ALTER TABLE "refund_requests"
  ADD CONSTRAINT "refund_requests_providerRefundId_key" UNIQUE ("providerRefundId"),
  ADD CONSTRAINT "refund_requests_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "refund_requests_advanceMovementId_key" UNIQUE ("advanceMovementId"),
  ADD CONSTRAINT "refund_requests_organizationId_membershipId_idempotencyKey_key"
    UNIQUE ("organizationId", "membershipId", "idempotencyKey"),
  ADD CONSTRAINT "refund_requests_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");
ALTER TABLE "refund_allocations"
  ADD CONSTRAINT "refund_allocations_idempotencyKey_key" UNIQUE ("idempotencyKey");
ALTER TABLE "organization_accounting_policies"
  ADD CONSTRAINT "organization_accounting_policies_organizationId_currency_key" UNIQUE ("organizationId", "currency"),
  ADD CONSTRAINT "organization_accounting_policies_id_organizationId_currency_key"
    UNIQUE ("id", "organizationId", "currency");
ALTER TABLE "adjustment_operations"
  ADD CONSTRAINT "adjustment_operations_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "adjustment_operations_advanceMovementId_key" UNIQUE ("advanceMovementId"),
  ADD CONSTRAINT "adjustment_operations_organizationId_accountId_operationReference_key"
    UNIQUE ("organizationId", "accountId", "operationReference"),
  ADD CONSTRAINT "adjustment_operations_organizationId_idempotencyKey_key"
    UNIQUE ("organizationId", "idempotencyKey"),
  ADD CONSTRAINT "adjustment_operations_id_tenant_currency_key"
    UNIQUE ("id", "organizationId", "membershipId", "currency");
ALTER TABLE "adjustment_approvals"
  ADD CONSTRAINT "adjustment_approvals_adjustmentOperationId_approverMembershipId_key"
    UNIQUE ("adjustmentOperationId", "approverMembershipId");

ALTER TABLE "funding_lots"
  ADD CONSTRAINT "funding_lots_accountId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("accountId", "organizationId", "membershipId", "currency")
    REFERENCES "advance_accounts"("id", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "advance_movements"
  ADD CONSTRAINT "advance_movements_accountId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("accountId", "organizationId", "membershipId", "currency")
    REFERENCES "advance_accounts"("id", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "advance_movement_allocations"
  ADD CONSTRAINT "advance_movement_allocations_movementId_accountId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("movementId", "accountId", "organizationId", "membershipId", "currency")
    REFERENCES "advance_movements"("id", "accountId", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "advance_movement_allocations_fundingLotId_accountId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("fundingLotId", "accountId", "organizationId", "membershipId", "currency")
    REFERENCES "funding_lots"("id", "accountId", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "refund_allocations"
  ADD CONSTRAINT "refund_allocations_refundRequestId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("refundRequestId", "organizationId", "membershipId", "currency")
    REFERENCES "refund_requests"("id", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "adjustment_operations"
  ADD CONSTRAINT "adjustment_operations_accountId_organizationId_membershipId_currency_fkey"
    FOREIGN KEY ("accountId", "organizationId", "membershipId", "currency")
    REFERENCES "advance_accounts"("id", "organizationId", "membershipId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "adjustment_operations_policyId_organizationId_currency_fkey"
    FOREIGN KEY ("policyId", "organizationId", "currency")
    REFERENCES "organization_accounting_policies"("id", "organizationId", "currency")
    ON DELETE RESTRICT ON UPDATE CASCADE;

ALTER TABLE "payment_receipts"
  ADD CONSTRAINT "payment_receipts_paymentAttemptId_fkey"
    FOREIGN KEY ("paymentAttemptId") REFERENCES "payment_attempts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "funding_lots"
  ADD CONSTRAINT "funding_lots_sourceReceiptId_fkey"
    FOREIGN KEY ("sourceReceiptId") REFERENCES "payment_receipts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "funding_lots_sourceAdjustmentOperationId_fkey"
    FOREIGN KEY ("sourceAdjustmentOperationId") REFERENCES "adjustment_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "funding_lot_entries"
  ADD CONSTRAINT "funding_lot_entries_partialPaymentId_fkey"
    FOREIGN KEY ("partialPaymentId") REFERENCES "partial_payments"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "funding_lot_entries_refundAllocationId_fkey"
    FOREIGN KEY ("refundAllocationId") REFERENCES "refund_allocations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "advance_movement_allocations"
  ADD CONSTRAINT "advance_movement_allocations_refundAllocationId_fkey"
    FOREIGN KEY ("refundAllocationId") REFERENCES "refund_allocations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "webhook_events"
  ADD CONSTRAINT "webhook_events_refundRequestId_fkey"
    FOREIGN KEY ("refundRequestId") REFERENCES "refund_requests"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "transactions"
  ADD CONSTRAINT "transactions_paymentReceiptId_key" UNIQUE ("paymentReceiptId"),
  ADD CONSTRAINT "transactions_refundRequestId_key" UNIQUE ("refundRequestId"),
  ADD CONSTRAINT "transactions_paymentReceiptId_fkey"
    FOREIGN KEY ("paymentReceiptId") REFERENCES "payment_receipts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "transactions_refundRequestId_fkey"
    FOREIGN KEY ("refundRequestId") REFERENCES "refund_requests"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "partial_payments"
  ADD CONSTRAINT "partial_payments_advanceMovementId_key" UNIQUE ("advanceMovementId"),
  ADD CONSTRAINT "partial_payments_accountingOperationId_key" UNIQUE ("accountingOperationId"),
  ADD CONSTRAINT "partial_payments_idempotencyKey_key" UNIQUE ("idempotencyKey"),
  ADD CONSTRAINT "partial_payments_paymentReceiptId_fkey"
    FOREIGN KEY ("paymentReceiptId") REFERENCES "payment_receipts"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "partial_payments_fundingLotId_fkey"
    FOREIGN KEY ("fundingLotId") REFERENCES "funding_lots"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "partial_payments_advanceMovementId_fkey"
    FOREIGN KEY ("advanceMovementId") REFERENCES "advance_movements"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "partial_payments_accountingOperationId_fkey"
    FOREIGN KEY ("accountingOperationId") REFERENCES "accounting_operations"("id")
    ON DELETE RESTRICT ON UPDATE CASCADE;

CREATE INDEX "accounting_operations_type_createdAt_idx" ON "accounting_operations"("type", "createdAt");
CREATE INDEX "accounting_operation_events_accountingOperationId_createdAt_idx"
  ON "accounting_operation_events"("accountingOperationId", "createdAt");
CREATE INDEX "payment_receipts_organizationId_membershipId_receivedAt_idx"
  ON "payment_receipts"("organizationId", "membershipId", "receivedAt");
CREATE INDEX "advance_accounts_membershipId_currency_idx" ON "advance_accounts"("membershipId", "currency");
CREATE INDEX "funding_lots_accountId_createdAt_idx" ON "funding_lots"("accountId", "createdAt");
CREATE INDEX "funding_lot_entries_fundingLotId_createdAt_idx" ON "funding_lot_entries"("fundingLotId", "createdAt");
CREATE INDEX "funding_lot_entries_fundingLotId_toBucket_idx" ON "funding_lot_entries"("fundingLotId", "toBucket");
CREATE INDEX "funding_lot_entries_partialPaymentId_idx" ON "funding_lot_entries"("partialPaymentId");
CREATE INDEX "funding_lot_entries_refundAllocationId_idx" ON "funding_lot_entries"("refundAllocationId");
CREATE INDEX "advance_movements_accountId_createdAt_idx" ON "advance_movements"("accountId", "createdAt");
CREATE INDEX "advance_movement_allocations_fundingLotId_idx" ON "advance_movement_allocations"("fundingLotId");
CREATE UNIQUE INDEX "advance_movement_allocations_one_regular_slice"
  ON "advance_movement_allocations"("movementId", "fundingLotId")
  WHERE "refundAllocationId" IS NULL;
CREATE INDEX "payment_attempts_organizationId_contributionId_status_idx"
  ON "payment_attempts"("organizationId", "contributionId", "status");
CREATE INDEX "payment_attempts_organizationId_debtId_status_idx"
  ON "payment_attempts"("organizationId", "debtId", "status");
CREATE INDEX "webhook_events_status_receivedAt_idx" ON "webhook_events"("status", "receivedAt");
CREATE INDEX "allocation_release_operations_organizationId_membershipId_status_idx"
  ON "allocation_release_operations"("organizationId", "membershipId", "status");
CREATE INDEX "refund_requests_organizationId_membershipId_status_idx"
  ON "refund_requests"("organizationId", "membershipId", "status");
CREATE INDEX "refund_allocations_refundRequestId_idx" ON "refund_allocations"("refundRequestId");
CREATE INDEX "refund_allocations_fundingLotId_idx" ON "refund_allocations"("fundingLotId");
CREATE INDEX "refund_allocations_partialPaymentId_idx" ON "refund_allocations"("partialPaymentId");
CREATE INDEX "adjustment_operations_organizationId_status_createdAt_idx"
  ON "adjustment_operations"("organizationId", "status", "createdAt");
CREATE INDEX "adjustment_approvals_organizationId_approverMembershipId_createdAt_idx"
  ON "adjustment_approvals"("organizationId", "approverMembershipId", "createdAt");

-- Replace legacy single-column tenant links with organization-scoped links.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM "contributions" c
    LEFT JOIN "memberships" m ON m."id" = c."membershipId"
    LEFT JOIN "contribution_plans" p ON p."id" = c."contributionPlanId"
    WHERE m."organizationId" IS DISTINCT FROM c."organizationId"
       OR p."organizationId" IS DISTINCT FROM c."organizationId"
  ) OR EXISTS (
    SELECT 1 FROM "debts" d
    LEFT JOIN "memberships" m ON m."id" = d."membershipId"
    WHERE m."organizationId" IS DISTINCT FROM d."organizationId"
  ) THEN
    RAISE EXCEPTION
      'Tenant mismatch in historical contribution or debt rows. Resolve explicitly before applying accounting foundations.';
  END IF;
END $$;

ALTER TABLE "contributions"
  DROP CONSTRAINT "contributions_membershipId_fkey",
  DROP CONSTRAINT "contributions_contributionPlanId_fkey",
  ADD CONSTRAINT "contributions_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId")
    REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE,
  ADD CONSTRAINT "contributions_contributionPlanId_organizationId_fkey"
    FOREIGN KEY ("contributionPlanId", "organizationId")
    REFERENCES "contribution_plans"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE;
ALTER TABLE "debts"
  DROP CONSTRAINT "debts_membershipId_fkey",
  ADD CONSTRAINT "debts_membershipId_organizationId_fkey"
    FOREIGN KEY ("membershipId", "organizationId")
    REFERENCES "memberships"("id", "organizationId")
    ON DELETE RESTRICT ON UPDATE CASCADE;

CREATE INDEX "partial_payments_paymentReceiptId_idx" ON "partial_payments"("paymentReceiptId");
CREATE INDEX "partial_payments_contributionId_paymentDate_idx"
  ON "partial_payments"("contributionId", "paymentDate");
CREATE INDEX "partial_payments_organizationId_membershipId_currency_idx"
  ON "partial_payments"("organizationId", "membershipId", "currency");

CREATE UNIQUE INDEX "funding_lot_entries_one_origin_per_lot"
  ON "funding_lot_entries"("fundingLotId") WHERE "entryType" = 'ORIGIN';

CREATE FUNCTION "reject_accounting_ledger_mutation"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  RAISE EXCEPTION 'Append-only accounting record in % cannot be updated or deleted', TG_TABLE_NAME
    USING ERRCODE = '55000';
END;
$$;

CREATE TRIGGER "funding_lot_entries_append_only"
  BEFORE UPDATE OR DELETE ON "funding_lot_entries"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "advance_movements_append_only"
  BEFORE UPDATE OR DELETE ON "advance_movements"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "advance_movement_allocations_append_only"
  BEFORE UPDATE OR DELETE ON "advance_movement_allocations"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "accounting_operation_events_append_only"
  BEFORE UPDATE OR DELETE ON "accounting_operation_events"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "accounting_operations_append_only"
  BEFORE UPDATE OR DELETE ON "accounting_operations"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "payment_receipts_append_only"
  BEFORE UPDATE OR DELETE ON "payment_receipts"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "funding_lots_append_only"
  BEFORE UPDATE OR DELETE ON "funding_lots"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "refund_allocations_append_only"
  BEFORE UPDATE OR DELETE ON "refund_allocations"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();
CREATE TRIGGER "adjustment_approvals_append_only"
  BEFORE UPDATE OR DELETE ON "adjustment_approvals"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();

CREATE FUNCTION "guard_advance_account_balance"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."organizationId" IS DISTINCT FROM OLD."organizationId"
     OR NEW."membershipId" IS DISTINCT FROM OLD."membershipId"
     OR NEW."currency" IS DISTINCT FROM OLD."currency" THEN
    RAISE EXCEPTION 'Advance account identity is immutable'
      USING ERRCODE = '55000';
  END IF;
  IF NEW."availableBalance" IS DISTINCT FROM OLD."availableBalance"
     AND pg_trigger_depth() <= 1 THEN
    RAISE EXCEPTION 'AdvanceAccount.availableBalance is a journal-derived projection'
      USING ERRCODE = '55000';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "advance_accounts_balance_projection_only"
  BEFORE UPDATE ON "advance_accounts"
  FOR EACH ROW EXECUTE FUNCTION "guard_advance_account_balance"();
CREATE TRIGGER "advance_accounts_no_delete"
  BEFORE DELETE ON "advance_accounts"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();

CREATE FUNCTION "guard_funding_lot_entry_insert"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  lot_row "funding_lots"%ROWTYPE;
  current_bucket NUMERIC(20,4);
  operation_type "AccountingOperationType";
  adjustment_direction "AdjustmentDirection";
BEGIN
  SELECT * INTO lot_row
  FROM "funding_lots"
  WHERE "id" = NEW."fundingLotId"
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Funding lot % does not exist', NEW."fundingLotId";
  END IF;
  IF EXISTS (
    SELECT 1
    FROM "refund_allocations" ra
    JOIN "refund_requests" rr ON rr."id" = ra."refundRequestId"
    WHERE ra."fundingLotId" = NEW."fundingLotId"
      AND rr."status" = 'RECONCILIATION_REQUIRED'
      AND NEW."refundAllocationId" IS DISTINCT FROM ra."id"
  ) THEN
    RAISE EXCEPTION 'Funding lot % is frozen by an unresolved refund reconciliation', NEW."fundingLotId"
      USING ERRCODE = '55000';
  END IF;

  SELECT "type" INTO operation_type
  FROM "accounting_operations"
  WHERE "id" = NEW."accountingOperationId";
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Accounting operation % does not exist', NEW."accountingOperationId";
  END IF;

  IF NEW."entryType" = 'ORIGIN' THEN
    IF NEW."fromBucket" IS NOT NULL OR NEW."amount" <> lot_row."principalAmount" THEN
      RAISE EXCEPTION 'Origin entry must equal the funding lot principal';
    END IF;
    IF lot_row."sourceReceiptId" IS NOT NULL THEN
      IF operation_type <> 'RECEIPT' OR NEW."toBucket" <> 'UNALLOCATED' THEN
        RAISE EXCEPTION 'Receipt-origin lots must originate in UNALLOCATED';
      END IF;
    ELSE
      SELECT "direction" INTO adjustment_direction
      FROM "adjustment_operations"
      WHERE "id" = lot_row."sourceAdjustmentOperationId";
      IF operation_type <> 'ADJUSTMENT'
         OR adjustment_direction <> 'CREDIT'
         OR NEW."toBucket" <> 'ADVANCE_AVAILABLE' THEN
        RAISE EXCEPTION 'Adjustment-origin lots require a posted credit adjustment';
      END IF;
    END IF;
  ELSE
    SELECT COALESCE(SUM(
      CASE WHEN "toBucket" = NEW."fromBucket" THEN "amount" ELSE 0 END
      - CASE WHEN "fromBucket" = NEW."fromBucket" THEN "amount" ELSE 0 END
    ), 0)
    INTO current_bucket
    FROM "funding_lot_entries"
    WHERE "fundingLotId" = NEW."fundingLotId";
    IF current_bucket < NEW."amount" THEN
      RAISE EXCEPTION 'Insufficient funds in lot % bucket %', NEW."fundingLotId", NEW."fromBucket"
        USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM "accounting_operations"
      WHERE "id" = NEW."accountingOperationId" AND "type" = 'REFUND'
    ) THEN
      RAISE EXCEPTION 'Refund request % requires a REFUND accounting operation', NEW."id"
        USING ERRCODE = '23514';
    END IF;

    IF NEW."fromBucket" IN ('EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED')
       AND NEW."toBucket" IN ('REFUND_RESERVED', 'RELEASE_RESERVED', 'ADVANCE_AVAILABLE', 'REFUNDED', 'ADJUSTED_OUT')
       AND NEW."partialPaymentId" IS NULL THEN
      RAISE EXCEPTION 'Allocation-funded compartments require the originating partial payment reference'
        USING ERRCODE = '23514';
    END IF;
    IF NEW."partialPaymentId" IS NOT NULL
       AND NEW."fromBucket" IN ('EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED') THEN
      SELECT COALESCE(SUM(
        CASE WHEN "toBucket" = NEW."fromBucket" THEN "amount" ELSE 0 END
        - CASE WHEN "fromBucket" = NEW."fromBucket" THEN "amount" ELSE 0 END
      ), 0)
      INTO current_bucket
      FROM "funding_lot_entries"
      WHERE "fundingLotId" = NEW."fundingLotId"
        AND "partialPaymentId" = NEW."partialPaymentId";
      IF current_bucket < NEW."amount" THEN
        RAISE EXCEPTION 'Insufficient funds in allocation % compartment %',
          NEW."partialPaymentId", NEW."fromBucket" USING ERRCODE = '23514';
      END IF;
    END IF;
    IF NEW."fromBucket" = 'RELEASE_RESERVED' THEN
      SELECT COALESCE(SUM(
        CASE WHEN "toBucket" = 'RELEASE_RESERVED' THEN "amount" ELSE 0 END
        - CASE WHEN "fromBucket" = 'RELEASE_RESERVED' THEN "amount" ELSE 0 END
      ), 0)
      INTO current_bucket
      FROM "funding_lot_entries"
      WHERE "fundingLotId" = NEW."fundingLotId"
        AND "accountingOperationId" = NEW."accountingOperationId"
        AND "partialPaymentId" = NEW."partialPaymentId";
      IF current_bucket < NEW."amount" THEN
        RAISE EXCEPTION 'Insufficient reservation for release operation %', NEW."accountingOperationId"
          USING ERRCODE = '23514';
      END IF;
    ELSIF NEW."fromBucket" = 'REFUND_RESERVED' THEN
      SELECT COALESCE(SUM(
        CASE WHEN "toBucket" = 'REFUND_RESERVED' THEN "amount" ELSE 0 END
        - CASE WHEN "fromBucket" = 'REFUND_RESERVED' THEN "amount" ELSE 0 END
      ), 0)
      INTO current_bucket
      FROM "funding_lot_entries"
      WHERE "fundingLotId" = NEW."fundingLotId"
        AND "accountingOperationId" = NEW."accountingOperationId"
        AND "refundAllocationId" = NEW."refundAllocationId";
      IF current_bucket < NEW."amount" THEN
        RAISE EXCEPTION 'Insufficient reservation for refund allocation %', NEW."refundAllocationId"
          USING ERRCODE = '23514';
      END IF;
    END IF;

    IF NEW."toBucket" = 'RELEASE_RESERVED'
       AND NEW."partialPaymentId" IS NULL THEN
      RAISE EXCEPTION 'Release reservations require their originating allocation'
        USING ERRCODE = '23514';
    END IF;
    IF NEW."toBucket" = 'REFUND_RESERVED'
       AND NEW."refundAllocationId" IS NULL THEN
      RAISE EXCEPTION 'Refund reservations require a refund allocation reference'
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "funding_lot_entries_validate_before_insert"
  BEFORE INSERT ON "funding_lot_entries"
  FOR EACH ROW EXECUTE FUNCTION "guard_funding_lot_entry_insert"();

CREATE FUNCTION "apply_funding_lot_entry_to_account_balance"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  account_id TEXT;
  delta NUMERIC(20,4) := 0;
BEGIN
  SELECT "accountId" INTO account_id FROM "funding_lots" WHERE "id" = NEW."fundingLotId";
  IF NEW."toBucket" = 'ADVANCE_AVAILABLE' THEN
    delta := delta + NEW."amount";
  END IF;
  IF NEW."fromBucket" = 'ADVANCE_AVAILABLE' THEN
    delta := delta - NEW."amount";
  END IF;
  IF delta <> 0 THEN
    UPDATE "advance_accounts"
    SET "availableBalance" = "availableBalance" + delta
    WHERE "id" = account_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Advance account % for funding lot % does not exist', account_id, NEW."fundingLotId";
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "funding_lot_entries_update_account_projection"
  AFTER INSERT ON "funding_lot_entries"
  FOR EACH ROW EXECUTE FUNCTION "apply_funding_lot_entry_to_account_balance"();

CREATE FUNCTION "assert_funding_lot_consistency"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  lot_id TEXT;
  lot_row "funding_lots"%ROWTYPE;
  origin_count BIGINT;
  origin_amount NUMERIC(20,4);
  origin_operation_id TEXT;
  source_amount NUMERIC(20,4);
  source_currency TEXT;
  source_organization TEXT;
  source_membership TEXT;
  source_operation_id TEXT;
  adjustment_direction "AdjustmentDirection";
  adjustment_status "AdjustmentStatus";
BEGIN
  IF TG_TABLE_NAME = 'funding_lots' THEN
    lot_id := NEW."id";
  ELSE
    lot_id := NEW."fundingLotId";
  END IF;
  SELECT * INTO lot_row FROM "funding_lots" WHERE "id" = lot_id;
  IF NOT FOUND THEN
    RETURN NULL;
  END IF;

  SELECT COUNT(*), COALESCE(SUM("amount"), 0), MAX("accountingOperationId")
  INTO origin_count, origin_amount, origin_operation_id
  FROM "funding_lot_entries"
  WHERE "fundingLotId" = lot_id AND "entryType" = 'ORIGIN';
  IF origin_count <> 1 OR origin_amount <> lot_row."principalAmount" THEN
    RAISE EXCEPTION 'Funding lot % must have exactly one origin equal to its principal', lot_id
      USING ERRCODE = '23514';
  END IF;

  IF lot_row."sourceReceiptId" IS NOT NULL THEN
    SELECT r."amount", r."currency", r."organizationId", r."membershipId", r."accountingOperationId"
    INTO source_amount, source_currency, source_organization, source_membership, source_operation_id
    FROM "payment_receipts" r
    WHERE r."id" = lot_row."sourceReceiptId";
    IF source_amount IS DISTINCT FROM lot_row."principalAmount"
       OR source_currency IS DISTINCT FROM lot_row."currency"
       OR source_organization IS DISTINCT FROM lot_row."organizationId"
       OR source_membership IS DISTINCT FROM lot_row."membershipId"
       OR source_operation_id IS DISTINCT FROM origin_operation_id
       OR lot_row."accountId" IS DISTINCT FROM (
         SELECT a."id" FROM "advance_accounts" a
         WHERE a."organizationId" = source_organization
           AND a."membershipId" = source_membership
           AND a."currency" = source_currency
       ) THEN
      RAISE EXCEPTION 'Funding lot % does not match its receipt/account origin', lot_id
        USING ERRCODE = '23514';
    END IF;
  ELSE
    SELECT "direction", "status", "amount", "currency", "organizationId", "membershipId", "accountingOperationId"
    INTO adjustment_direction, adjustment_status, source_amount, source_currency, source_organization, source_membership, source_operation_id
    FROM "adjustment_operations"
    WHERE "id" = lot_row."sourceAdjustmentOperationId";
    IF adjustment_direction IS DISTINCT FROM 'CREDIT'
       OR adjustment_status IS DISTINCT FROM 'POSTED'
       OR source_amount IS DISTINCT FROM lot_row."principalAmount"
       OR source_currency IS DISTINCT FROM lot_row."currency"
       OR source_organization IS DISTINCT FROM lot_row."organizationId"
       OR source_membership IS DISTINCT FROM lot_row."membershipId"
       OR source_operation_id IS DISTINCT FROM origin_operation_id THEN
      RAISE EXCEPTION 'Funding lot % does not match its credit adjustment origin', lot_id
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "funding_lots_origin_consistency"
  AFTER INSERT OR UPDATE ON "funding_lots"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_funding_lot_consistency"();
CREATE CONSTRAINT TRIGGER "funding_lot_entries_origin_consistency"
  AFTER INSERT ON "funding_lot_entries"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_funding_lot_consistency"();

CREATE FUNCTION "assert_receipt_has_funding_lot"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM "accounting_operations"
    WHERE "id" = NEW."accountingOperationId" AND "type" = 'RECEIPT'
  ) THEN
    RAISE EXCEPTION 'Payment receipt % requires a RECEIPT accounting operation', NEW."id"
      USING ERRCODE = '23514';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM "funding_lots" WHERE "sourceReceiptId" = NEW."id") THEN
    RAISE EXCEPTION 'Payment receipt % must have one stable funding lot', NEW."id"
      USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "payment_receipts_require_funding_lot"
  AFTER INSERT ON "payment_receipts"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_receipt_has_funding_lot"();

CREATE FUNCTION "assert_advance_movement_allocations"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  movement_id TEXT;
  movement_row "advance_movements"%ROWTYPE;
  allocated_total NUMERIC(20,4);
BEGIN
  IF TG_TABLE_NAME = 'advance_movements' THEN
    movement_id := NEW."id";
  ELSE
    movement_id := NEW."movementId";
  END IF;
  SELECT * INTO movement_row FROM "advance_movements" WHERE "id" = movement_id;
  IF NOT FOUND THEN RETURN NULL; END IF;

  IF NOT EXISTS (
    SELECT 1 FROM "accounting_operations" o
    WHERE o."id" = movement_row."accountingOperationId"
      AND o."type" = CASE movement_row."type"
        WHEN 'ALLOCATION_RELEASE' THEN 'ALLOCATION_RELEASE'::"AccountingOperationType"
        WHEN 'ADVANCE_REFUND' THEN 'REFUND'::"AccountingOperationType"
        WHEN 'ADJUSTMENT' THEN 'ADJUSTMENT'::"AccountingOperationType"
        ELSE 'ADVANCE_MOVEMENT'::"AccountingOperationType"
      END
  ) THEN
    RAISE EXCEPTION 'Advance movement % has an accounting operation with the wrong type', movement_id
      USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM("amount"), 0) INTO allocated_total
  FROM "advance_movement_allocations" WHERE "movementId" = movement_id;
  IF allocated_total <> movement_row."amount" OR allocated_total = 0 THEN
    RAISE EXCEPTION 'Movement % amount % does not equal allocated amount %',
      movement_id, movement_row."amount", allocated_total USING ERRCODE = '23514';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM "advance_movement_allocations" a
    JOIN "funding_lot_entries" e ON e."id" = a."fundingLotEntryId"
    WHERE a."movementId" = movement_id
      AND (
        e."fundingLotId" <> a."fundingLotId"
        OR e."amount" <> a."amount"
        OR e."accountingOperationId" <> movement_row."accountingOperationId"
        OR (movement_row."type" = 'RECEIPT_TO_ADVANCE'
            AND (e."entryType" <> 'TRANSFER' OR e."fromBucket" <> 'UNALLOCATED' OR e."toBucket" <> 'ADVANCE_AVAILABLE'))
        OR (movement_row."type" = 'CONTRIBUTION_CONSUMPTION'
            AND (e."entryType" <> 'TRANSFER' OR e."fromBucket" <> 'ADVANCE_AVAILABLE'
                 OR e."toBucket" <> 'ADVANCE_CONSUMED'))
        OR (movement_row."type" = 'ALLOCATION_RELEASE'
            AND (e."entryType" <> 'TRANSFER'
                 OR e."fromBucket" <> 'RELEASE_RESERVED'
                 OR e."toBucket" <> 'ADVANCE_AVAILABLE'))
        OR (movement_row."type" = 'ADVANCE_REFUND'
            AND (e."entryType" <> 'TRANSFER' OR e."fromBucket" <> 'REFUND_RESERVED' OR e."toBucket" <> 'REFUNDED'))
        OR (movement_row."type" = 'ADJUSTMENT' AND movement_row."direction" = 'CREDIT'
            AND (e."entryType" <> 'ORIGIN' OR e."toBucket" <> 'ADVANCE_AVAILABLE'))
        OR (movement_row."type" = 'ADJUSTMENT' AND movement_row."direction" = 'DEBIT'
            AND (e."entryType" <> 'TRANSFER'
                 OR e."fromBucket" NOT IN (
                   'UNALLOCATED', 'EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED', 'ADVANCE_AVAILABLE'
                 )
                 OR e."toBucket" <> 'ADJUSTED_OUT'))
      )
  ) THEN
    RAISE EXCEPTION 'Movement % has a ledger allocation with an invalid lot, amount, operation, or bucket',
      movement_id USING ERRCODE = '23514';
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "advance_movements_allocation_sum"
  AFTER INSERT ON "advance_movements"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_advance_movement_allocations"();
CREATE CONSTRAINT TRIGGER "advance_movement_allocations_sum"
  AFTER INSERT ON "advance_movement_allocations"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_advance_movement_allocations"();

CREATE FUNCTION "assert_partial_payment_source"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  payment_row "partial_payments"%ROWTYPE;
  movement_row "advance_movements"%ROWTYPE;
  entry_total NUMERIC(20,4);
BEGIN
  IF TG_TABLE_NAME = 'funding_lot_entries' THEN
    IF NEW."partialPaymentId" IS NULL THEN RETURN NULL; END IF;
    SELECT * INTO payment_row FROM "partial_payments" WHERE "id" = NEW."partialPaymentId";
    IF NOT FOUND THEN RETURN NULL; END IF;
  ELSE
    payment_row := NEW;
  END IF;

  IF payment_row."source" = 'LEGACY_UNMATCHED' THEN
    RETURN NULL;
  ELSIF payment_row."amountExact" IS NULL OR payment_row."amountExact" <= 0 THEN
    RAISE EXCEPTION 'New partial payment % requires a positive exact amount', payment_row."id"
      USING ERRCODE = '23514';
  ELSIF payment_row."accountingOperationId" IS NULL OR NOT EXISTS (
    SELECT 1 FROM "accounting_operations"
    WHERE "id" = payment_row."accountingOperationId" AND "type" = 'ALLOCATION'
  ) THEN
    RAISE EXCEPTION 'New partial payment % requires an ALLOCATION accounting operation', payment_row."id"
      USING ERRCODE = '23514';
  ELSIF payment_row."source" = 'EXTERNAL' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "contributions" c
      WHERE c."id" = payment_row."contributionId"
        AND c."organizationId" = payment_row."organizationId"
        AND c."membershipId" = payment_row."membershipId"
        AND c."currency" = payment_row."currency"
    ) THEN
      RAISE EXCEPTION 'External partial payment % does not match its contribution tenant/currency', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
    IF payment_row."paymentReceiptId" IS NULL
       OR payment_row."fundingLotId" IS NULL
       OR payment_row."advanceMovementId" IS NOT NULL THEN
      RAISE EXCEPTION 'External partial payment % has invalid source links', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM "payment_receipts" r
      JOIN "funding_lots" l ON l."sourceReceiptId" = r."id"
      WHERE r."id" = payment_row."paymentReceiptId"
        AND l."id" = payment_row."fundingLotId"
        AND r."organizationId" = payment_row."organizationId"
        AND r."membershipId" = payment_row."membershipId"
        AND r."currency" = payment_row."currency"
        AND l."organizationId" = payment_row."organizationId"
        AND l."membershipId" = payment_row."membershipId"
        AND l."currency" = payment_row."currency"
    ) THEN
      RAISE EXCEPTION 'External partial payment % does not match its receipt and funding lot', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(SUM("amount"), 0) INTO entry_total
    FROM "funding_lot_entries"
    WHERE "partialPaymentId" = payment_row."id"
      AND "accountingOperationId" = payment_row."accountingOperationId"
      AND "fromBucket" = 'UNALLOCATED'
      AND "toBucket" = 'EXTERNAL_ALLOC_ACTIVE';
    IF entry_total <> payment_row."amountExact" THEN
      RAISE EXCEPTION 'External partial payment % is not fully represented by active-allocation entries', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
  ELSE
    IF payment_row."advanceMovementId" IS NULL
       OR payment_row."fundingLotId" IS NOT NULL
       OR payment_row."paymentReceiptId" IS NOT NULL THEN
      RAISE EXCEPTION 'Advance partial payment % must be traced through its movement allocations', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
    SELECT * INTO movement_row FROM "advance_movements"
    WHERE "id" = payment_row."advanceMovementId";
    IF NOT EXISTS (
      SELECT 1 FROM "contributions" c
      WHERE c."id" = payment_row."contributionId"
        AND c."organizationId" = payment_row."organizationId"
        AND c."membershipId" = payment_row."membershipId"
        AND c."currency" = payment_row."currency"
    ) OR movement_row."type" <> 'CONTRIBUTION_CONSUMPTION'
       OR movement_row."amount" <> payment_row."amountExact"
       OR movement_row."organizationId" <> payment_row."organizationId"
       OR movement_row."membershipId" <> payment_row."membershipId"
       OR movement_row."currency" <> payment_row."currency" THEN
      RAISE EXCEPTION 'Advance partial payment % does not match its consumption movement', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(SUM(a."amount"), 0) INTO entry_total
    FROM "advance_movement_allocations" a
    JOIN "funding_lot_entries" e ON e."id" = a."fundingLotEntryId"
    WHERE a."movementId" = movement_row."id" AND e."partialPaymentId" = payment_row."id";
    IF entry_total <> payment_row."amountExact" THEN
      RAISE EXCEPTION 'Advance partial payment % is not fully represented by lot entries', payment_row."id"
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "partial_payments_source_consistency"
  AFTER INSERT OR UPDATE ON "partial_payments"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_partial_payment_source"();
CREATE CONSTRAINT TRIGGER "funding_lot_entries_partial_payment_consistency"
  AFTER INSERT ON "funding_lot_entries"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_partial_payment_source"();

CREATE FUNCTION "assert_refund_allocation_consistency"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  allocation_id TEXT;
  allocation_row "refund_allocations"%ROWTYPE;
  request_row "refund_requests"%ROWTYPE;
  allocated_total NUMERIC(20,4);
BEGIN
  IF TG_TABLE_NAME = 'refund_requests' THEN
    SELECT COALESCE(SUM("amount"), 0) INTO allocated_total
    FROM "refund_allocations" WHERE "refundRequestId" = NEW."id";
    IF allocated_total <> NEW."amount" THEN
      RAISE EXCEPTION 'Refund request % amount does not equal its allocation total', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    request_row := NEW;
    IF NEW."advanceAccountId" IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM "advance_accounts" a
      WHERE a."id" = NEW."advanceAccountId"
        AND a."organizationId" = NEW."organizationId"
        AND a."membershipId" = NEW."membershipId"
        AND a."currency" = NEW."currency"
    ) THEN
      RAISE EXCEPTION 'Refund request % has a mismatched advance account', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."advanceMovementId" IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM "advance_movements" m
      WHERE m."id" = NEW."advanceMovementId"
        AND m."type" = 'ADVANCE_REFUND'
        AND m."accountingOperationId" = NEW."accountingOperationId"
        AND m."organizationId" = NEW."organizationId"
        AND m."membershipId" = NEW."membershipId"
        AND m."currency" = NEW."currency"
    ) THEN
      RAISE EXCEPTION 'Refund request % has a mismatched advance refund movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(SUM(ra."amount"), 0) INTO allocated_total
    FROM "refund_allocations" ra
    WHERE ra."refundRequestId" = NEW."id"
      AND ra."originType" IN ('ADVANCE_AVAILABLE', 'ADVANCE_CONSUMED');
    IF allocated_total > 0 AND NEW."status" = 'SUCCEEDED'
       AND (NEW."advanceMovementId" IS NULL
            OR (SELECT m."amount" FROM "advance_movements" m WHERE m."id" = NEW."advanceMovementId") <> allocated_total) THEN
      RAISE EXCEPTION 'Advance refund request % must post the sum of its advance-origin allocations', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."advanceMovementId" IS NOT NULL AND
       (SELECT m."amount" FROM "advance_movements" m WHERE m."id" = NEW."advanceMovementId") <> allocated_total THEN
      RAISE EXCEPTION 'Refund request % advance movement amount does not match advance-origin allocations', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."status" = 'SUCCEEDED' AND EXISTS (
      SELECT 1 FROM "refund_allocations" ra
      LEFT JOIN "advance_movement_allocations" a
        ON a."refundAllocationId" = ra."id"
       AND a."fundingLotId" = ra."fundingLotId"
       AND a."amount" = ra."amount"
      WHERE ra."refundRequestId" = NEW."id"
        AND ra."originType" IN ('ADVANCE_AVAILABLE', 'ADVANCE_CONSUMED')
        AND a."refundAllocationId" IS NULL
    ) THEN
      RAISE EXCEPTION 'Successful advance refund % is missing a lot-slice movement allocation', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF allocated_total = 0 AND NEW."advanceMovementId" IS NOT NULL THEN
      RAISE EXCEPTION 'External-only refund request % cannot reference an advance refund movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."status" IN ('RESERVED', 'SUBMITTING', 'PENDING_PROVIDER', 'OUTCOME_UNKNOWN') THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."refundAllocationId" IN (
          SELECT ra."id" FROM "refund_allocations" ra WHERE ra."refundRequestId" = NEW."id"
        )
        AND e."toBucket" = 'REFUND_RESERVED';
      IF allocated_total <> NEW."amount" THEN
        RAISE EXCEPTION 'Refund request % must keep its full amount reserved until final outcome', NEW."id"
          USING ERRCODE = '23514';
      END IF;
    ELSIF NEW."status" = 'SUCCEEDED' THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."refundAllocationId" IN (
          SELECT ra."id" FROM "refund_allocations" ra WHERE ra."refundRequestId" = NEW."id"
        )
        AND e."fromBucket" = 'REFUND_RESERVED'
        AND e."toBucket" = 'REFUNDED';
      IF allocated_total <> NEW."amount" THEN
        RAISE EXCEPTION 'Successful refund request % must post the full reserved amount', NEW."id"
          USING ERRCODE = '23514';
      END IF;
    ELSIF NEW."status" = 'FAILED_FINAL' THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."refundAllocationId" IN (
          SELECT ra."id" FROM "refund_allocations" ra WHERE ra."refundRequestId" = NEW."id"
        )
        AND e."fromBucket" = 'REFUND_RESERVED';
      IF allocated_total <> NEW."amount" THEN
        RAISE EXCEPTION 'Failed refund request % must release the full reservation', NEW."id"
          USING ERRCODE = '23514';
      END IF;
    END IF;
  ELSE
    allocation_id := NEW."id";
    SELECT * INTO allocation_row FROM "refund_allocations" WHERE "id" = allocation_id;
    IF NOT FOUND THEN RETURN NULL; END IF;
    SELECT * INTO request_row FROM "refund_requests" WHERE "id" = allocation_row."refundRequestId";
    IF NOT FOUND THEN RETURN NULL; END IF;

    IF NOT EXISTS (
      SELECT 1 FROM "funding_lots" l
      WHERE l."id" = allocation_row."fundingLotId"
        AND l."organizationId" = allocation_row."organizationId"
        AND l."membershipId" = allocation_row."membershipId"
        AND l."currency" = allocation_row."currency"
    ) THEN
      RAISE EXCEPTION 'Refund allocation % does not match its funding lot tenant/currency', allocation_id
        USING ERRCODE = '23514';
    END IF;
    IF allocation_row."originType" = 'EXTERNAL_ALLOCATION'
       AND NOT EXISTS (
         SELECT 1 FROM "partial_payments" p
         WHERE p."id" = allocation_row."partialPaymentId"
           AND p."source" = 'EXTERNAL'
           AND p."fundingLotId" = allocation_row."fundingLotId"
           AND p."organizationId" = allocation_row."organizationId"
           AND p."membershipId" = allocation_row."membershipId"
           AND p."currency" = allocation_row."currency"
       ) THEN
      RAISE EXCEPTION 'External refund allocation % has no matching external partial payment', allocation_id
        USING ERRCODE = '23514';
    END IF;
    IF allocation_row."originType" = 'ADVANCE_CONSUMED'
       AND NOT EXISTS (
         SELECT 1 FROM "partial_payments" p
         WHERE p."id" = allocation_row."partialPaymentId"
           AND p."source" = 'ADVANCE'
           AND p."organizationId" = allocation_row."organizationId"
           AND p."membershipId" = allocation_row."membershipId"
           AND p."currency" = allocation_row."currency"
       ) THEN
      RAISE EXCEPTION 'Consumed-advance refund allocation % has no matching advance partial payment', allocation_id
        USING ERRCODE = '23514';
    END IF;
    IF allocation_row."originType" <> 'EXTERNAL_ALLOCATION'
       AND request_row."status" = 'SUCCEEDED'
       AND NOT EXISTS (
         SELECT 1 FROM "advance_movement_allocations" a
         WHERE a."refundAllocationId" = allocation_id
           AND a."fundingLotId" = allocation_row."fundingLotId"
           AND a."amount" = allocation_row."amount"
       ) THEN
      RAISE EXCEPTION 'Advance refund allocation % requires a matching lot-slice allocation', allocation_id
        USING ERRCODE = '23514';
    END IF;
    IF allocation_row."originType" <> 'EXTERNAL_ALLOCATION'
       AND (request_row."advanceAccountId" IS NULL OR NOT EXISTS (
         SELECT 1 FROM "advance_accounts" a
         JOIN "funding_lots" l ON l."accountId" = a."id"
         WHERE a."id" = request_row."advanceAccountId"
           AND l."id" = allocation_row."fundingLotId"
           AND a."organizationId" = allocation_row."organizationId"
           AND a."membershipId" = allocation_row."membershipId"
           AND a."currency" = allocation_row."currency"
       )) THEN
      RAISE EXCEPTION 'Refund allocation % does not match the request advance account', allocation_id
        USING ERRCODE = '23514';
    END IF;

    IF request_row."status" IN ('RESERVED', 'SUBMITTING', 'PENDING_PROVIDER', 'OUTCOME_UNKNOWN') THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = request_row."accountingOperationId"
        AND e."refundAllocationId" = allocation_id
        AND e."fundingLotId" = allocation_row."fundingLotId"
        AND e."toBucket" = 'REFUND_RESERVED'
        AND e."fromBucket" = CASE allocation_row."originType"
          WHEN 'EXTERNAL_ALLOCATION' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
          WHEN 'ADVANCE_CONSUMED' THEN 'ADVANCE_CONSUMED'::"FundingBucket"
          ELSE 'ADVANCE_AVAILABLE'::"FundingBucket"
        END;
      IF allocated_total <> allocation_row."amount" THEN
        RAISE EXCEPTION 'Refund allocation % is not fully reserved from its origin compartment', allocation_id
          USING ERRCODE = '23514';
      END IF;
    ELSIF request_row."status" = 'SUCCEEDED' THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = request_row."accountingOperationId"
        AND e."refundAllocationId" = allocation_id
        AND e."fundingLotId" = allocation_row."fundingLotId"
        AND e."fromBucket" = 'REFUND_RESERVED'
        AND e."toBucket" = 'REFUNDED';
      IF allocated_total <> allocation_row."amount" THEN
        RAISE EXCEPTION 'Successful refund allocation % is not fully posted', allocation_id
          USING ERRCODE = '23514';
      END IF;
    ELSIF request_row."status" = 'FAILED_FINAL' THEN
      SELECT COALESCE(SUM(e."amount"), 0) INTO allocated_total
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = request_row."accountingOperationId"
        AND e."refundAllocationId" = allocation_id
        AND e."fundingLotId" = allocation_row."fundingLotId"
        AND e."fromBucket" = 'REFUND_RESERVED'
        AND e."toBucket" = CASE allocation_row."originType"
          WHEN 'EXTERNAL_ALLOCATION' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
          WHEN 'ADVANCE_CONSUMED' THEN 'ADVANCE_CONSUMED'::"FundingBucket"
          ELSE 'ADVANCE_AVAILABLE'::"FundingBucket"
        END;
      IF allocated_total <> allocation_row."amount" THEN
        RAISE EXCEPTION 'Failed refund allocation % did not return to its original compartment', allocation_id
          USING ERRCODE = '23514';
      END IF;
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "refund_requests_allocation_sum"
  AFTER INSERT OR UPDATE ON "refund_requests"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_refund_allocation_consistency"();
CREATE CONSTRAINT TRIGGER "refund_allocations_origin_consistency"
  AFTER INSERT ON "refund_allocations"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_refund_allocation_consistency"();

CREATE FUNCTION "assert_release_operation_ledger"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  reserved_amount NUMERIC(20,4);
  released_amount NUMERIC(20,4);
  source_payment "partial_payments"%ROWTYPE;
BEGIN
  IF TG_OP = 'INSERT' AND NEW."status" <> 'RESERVED' THEN
    RAISE EXCEPTION 'A release operation must be created as RESERVED'
      USING ERRCODE = '23514';
  ELSIF TG_OP = 'UPDATE' AND NOT (
    OLD."status" = 'RESERVED' AND NEW."status" IN ('POSTED', 'FAILED_FINAL')
  ) AND NEW."status" IS DISTINCT FROM OLD."status" THEN
    RAISE EXCEPTION 'Invalid allocation release status transition: % -> %', OLD."status", NEW."status"
      USING ERRCODE = '23514';
  END IF;
  IF TG_OP = 'UPDATE' AND (
       NEW."sourceAllocationId" IS DISTINCT FROM OLD."sourceAllocationId"
       OR NEW."organizationId" IS DISTINCT FROM OLD."organizationId"
       OR NEW."membershipId" IS DISTINCT FROM OLD."membershipId"
       OR NEW."currency" IS DISTINCT FROM OLD."currency"
       OR NEW."causeType" IS DISTINCT FROM OLD."causeType"
       OR NEW."causeId" IS DISTINCT FROM OLD."causeId"
       OR NEW."amount" IS DISTINCT FROM OLD."amount"
       OR NEW."accountingOperationId" IS DISTINCT FROM OLD."accountingOperationId"
       OR NEW."requestedByMembershipId" IS DISTINCT FROM OLD."requestedByMembershipId"
       OR (OLD."movementId" IS NOT NULL AND NEW."movementId" IS DISTINCT FROM OLD."movementId")
     ) THEN
    RAISE EXCEPTION 'Allocation release identity and amount are immutable'
      USING ERRCODE = '55000';
  END IF;

  SELECT * INTO source_payment FROM "partial_payments" WHERE "id" = NEW."sourceAllocationId";
  IF NOT FOUND
     OR source_payment."organizationId" <> NEW."organizationId"
     OR source_payment."membershipId" <> NEW."membershipId"
     OR source_payment."currency" <> NEW."currency" THEN
    RAISE EXCEPTION 'Release operation % does not match its source allocation tenant/currency', NEW."id"
      USING ERRCODE = '23514';
  END IF;
  IF source_payment."source" NOT IN ('EXTERNAL', 'ADVANCE')
     OR NOT EXISTS (
       SELECT 1 FROM "accounting_operations"
       WHERE "id" = NEW."accountingOperationId" AND "type" = 'ALLOCATION_RELEASE'
     ) THEN
    RAISE EXCEPTION 'Release operation % has an unsupported source or operation type', NEW."id"
      USING ERRCODE = '23514';
  END IF;

  SELECT COALESCE(SUM("amount"), 0) INTO reserved_amount
  FROM "funding_lot_entries"
  WHERE "accountingOperationId" = NEW."accountingOperationId"
    AND "partialPaymentId" = NEW."sourceAllocationId"
    AND "toBucket" = 'RELEASE_RESERVED'
    AND "fromBucket" = CASE
      WHEN source_payment."source" = 'EXTERNAL' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
      ELSE 'ADVANCE_CONSUMED'::"FundingBucket"
    END;
  IF reserved_amount <> NEW."amount" THEN
    RAISE EXCEPTION 'Release operation % reservation is not equal to its requested amount', NEW."id"
      USING ERRCODE = '23514';
  END IF;

  IF NEW."status" = 'POSTED' THEN
    IF NEW."movementId" IS NULL OR NOT EXISTS (
      SELECT 1 FROM "advance_movements" m
      WHERE m."id" = NEW."movementId"
        AND m."type" = 'ALLOCATION_RELEASE'
        AND m."amount" = NEW."amount"
        AND m."accountingOperationId" = NEW."accountingOperationId"
    ) THEN
      RAISE EXCEPTION 'Posted release operation % requires its matching advance movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    SELECT COALESCE(SUM(a."amount"), 0) INTO released_amount
    FROM "advance_movement_allocations" a
    JOIN "funding_lot_entries" e ON e."id" = a."fundingLotEntryId"
    WHERE a."movementId" = NEW."movementId"
      AND e."partialPaymentId" = NEW."sourceAllocationId";
    IF released_amount <> NEW."amount" THEN
      RAISE EXCEPTION 'Posted release operation % does not match its originating allocation slices', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
      SELECT e."fundingLotId", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."toBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId"
      EXCEPT
      SELECT e."fundingLotId", SUM(e."amount")
      FROM "advance_movement_allocations" a
      JOIN "funding_lot_entries" e ON e."id" = a."fundingLotEntryId"
      WHERE a."movementId" = NEW."movementId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
      GROUP BY e."fundingLotId"
    ) OR EXISTS (
      SELECT e."fundingLotId", SUM(e."amount")
      FROM "advance_movement_allocations" a
      JOIN "funding_lot_entries" e ON e."id" = a."fundingLotEntryId"
      WHERE a."movementId" = NEW."movementId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
      GROUP BY e."fundingLotId"
      EXCEPT
      SELECT e."fundingLotId", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."toBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId"
    ) THEN
      RAISE EXCEPTION 'Posted release operation % changed a funding lot slice', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."status" = 'FAILED_FINAL' THEN
    SELECT COALESCE(SUM("amount"), 0) INTO released_amount
    FROM "funding_lot_entries"
    WHERE "accountingOperationId" = NEW."accountingOperationId"
      AND "partialPaymentId" = NEW."sourceAllocationId"
      AND "fromBucket" = 'RELEASE_RESERVED'
      AND "toBucket" = CASE
        WHEN source_payment."source" = 'EXTERNAL' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
        ELSE 'ADVANCE_CONSUMED'::"FundingBucket"
      END;
    IF released_amount <> NEW."amount" OR NEW."movementId" IS NOT NULL THEN
      RAISE EXCEPTION 'Failed release operation % must return the full reservation to its source compartment', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF EXISTS (
      SELECT e."fundingLotId", e."fromBucket", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."toBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId", e."fromBucket"
      EXCEPT
      SELECT e."fundingLotId", e."toBucket", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."fromBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId", e."toBucket"
    ) OR EXISTS (
      SELECT e."fundingLotId", e."toBucket", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."fromBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId", e."toBucket"
      EXCEPT
      SELECT e."fundingLotId", e."fromBucket", SUM(e."amount")
      FROM "funding_lot_entries" e
      WHERE e."accountingOperationId" = NEW."accountingOperationId"
        AND e."partialPaymentId" = NEW."sourceAllocationId"
        AND e."toBucket" = 'RELEASE_RESERVED'
      GROUP BY e."fundingLotId", e."fromBucket"
    ) THEN
      RAISE EXCEPTION 'Failed release operation % did not restore each exact lot compartment', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "allocation_release_ledger_consistency"
  AFTER INSERT OR UPDATE ON "allocation_release_operations"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_release_operation_ledger"();
CREATE TRIGGER "allocation_release_operations_no_delete"
  BEFORE DELETE ON "allocation_release_operations"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();

CREATE FUNCTION "guard_adjustment_operation"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  configured_threshold NUMERIC(20,4);
  creator_role "MembershipRole";
  approver_count INTEGER;
  rejected_count INTEGER;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF NEW."organizationId" IS DISTINCT FROM OLD."organizationId"
       OR NEW."accountId" IS DISTINCT FROM OLD."accountId"
       OR NEW."membershipId" IS DISTINCT FROM OLD."membershipId"
       OR NEW."currency" IS DISTINCT FROM OLD."currency"
       OR NEW."policyId" IS DISTINCT FROM OLD."policyId"
       OR NEW."createdByMembershipId" IS DISTINCT FROM OLD."createdByMembershipId"
       OR NEW."operationReference" IS DISTINCT FROM OLD."operationReference"
       OR NEW."idempotencyKey" IS DISTINCT FROM OLD."idempotencyKey"
       OR NEW."direction" IS DISTINCT FROM OLD."direction"
       OR NEW."amount" IS DISTINCT FROM OLD."amount"
       OR NEW."isSensitive" IS DISTINCT FROM OLD."isSensitive"
       OR NEW."requiresDualApproval" IS DISTINCT FROM OLD."requiresDualApproval"
       OR NEW."thresholdAtCreation" IS DISTINCT FROM OLD."thresholdAtCreation"
       OR NEW."accountingOperationId" IS DISTINCT FROM OLD."accountingOperationId"
       OR NEW."advanceMovementId" IS DISTINCT FROM OLD."advanceMovementId"
       OR NEW."correctsOperationId" IS DISTINCT FROM OLD."correctsOperationId"
       OR NEW."reason" IS DISTINCT FROM OLD."reason" THEN
      RAISE EXCEPTION 'Adjustment facts are immutable; create a compensating adjustment instead'
        USING ERRCODE = '55000';
    END IF;
    IF NEW."status" IS DISTINCT FROM OLD."status"
       AND NOT (
         (OLD."status" = 'DRAFT' AND NEW."status" IN ('PENDING_APPROVAL', 'REJECTED'))
         OR (OLD."status" = 'PENDING_APPROVAL' AND NEW."status" IN ('APPROVED', 'REJECTED'))
         OR (OLD."status" = 'APPROVED' AND NEW."status" IN ('POSTED', 'REJECTED'))
       ) THEN
      RAISE EXCEPTION 'Invalid adjustment status transition: % -> %', OLD."status", NEW."status"
        USING ERRCODE = '23514';
    END IF;
  ELSE
    SELECT "dualApprovalThreshold" INTO configured_threshold
    FROM "organization_accounting_policies"
    WHERE "id" = NEW."policyId"
      AND "organizationId" = NEW."organizationId"
      AND "currency" = NEW."currency";
    IF NOT FOUND OR NEW."thresholdAtCreation" <> configured_threshold
       OR NEW."requiresDualApproval" IS DISTINCT FROM
         (NEW."isSensitive" OR NEW."amount" > configured_threshold) THEN
      RAISE EXCEPTION 'Adjustment must snapshot the explicit organization/currency approval policy'
        USING ERRCODE = '23514';
    END IF;
    SELECT "role" INTO creator_role FROM "memberships"
    WHERE "id" = NEW."createdByMembershipId" AND "organizationId" = NEW."organizationId";
    IF creator_role NOT IN ('ADMIN', 'FINANCIAL_MANAGER') THEN
      RAISE EXCEPTION 'Only ADMIN or FINANCIAL_MANAGER memberships may create adjustments'
        USING ERRCODE = '42501';
    END IF;
    IF NOT EXISTS (
      SELECT 1 FROM "accounting_operations"
      WHERE "id" = NEW."accountingOperationId" AND "type" = 'ADJUSTMENT'
    ) THEN
      RAISE EXCEPTION 'Adjustment % requires an ADJUSTMENT accounting operation', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."correctsOperationId" IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM "adjustment_operations" prior
      WHERE prior."id" = NEW."correctsOperationId"
        AND prior."status" = 'POSTED'
        AND prior."organizationId" = NEW."organizationId"
        AND prior."accountId" = NEW."accountId"
        AND prior."membershipId" = NEW."membershipId"
        AND prior."currency" = NEW."currency"
        AND prior."id" <> NEW."id"
    ) THEN
      RAISE EXCEPTION 'Correction must reference a posted adjustment for the same account, member, organization, and currency'
        USING ERRCODE = '23514';
    END IF;
    IF NEW."status" NOT IN ('DRAFT', 'PENDING_APPROVAL') THEN
      RAISE EXCEPTION 'An adjustment must be created as DRAFT or PENDING_APPROVAL'
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF NEW."status" = 'POSTED'
     AND TG_OP = 'UPDATE' AND OLD."status" <> 'POSTED' THEN
    SELECT COUNT(*) INTO approver_count
    FROM "adjustment_approvals" a
    JOIN "memberships" m
      ON m."id" = a."approverMembershipId" AND m."organizationId" = a."organizationId"
    WHERE a."adjustmentOperationId" = NEW."id"
      AND a."decision" = 'APPROVED'
      AND a."approverMembershipId" <> NEW."createdByMembershipId"
      AND m."role" IN ('ADMIN', 'FINANCIAL_MANAGER');
    SELECT COUNT(*) INTO rejected_count
    FROM "adjustment_approvals" a
    WHERE a."adjustmentOperationId" = NEW."id" AND a."decision" = 'REJECTED';
    IF approver_count < (CASE WHEN NEW."requiresDualApproval" THEN 2 ELSE 1 END) THEN
      RAISE EXCEPTION 'Adjustment % lacks the required distinct approvals', NEW."id"
        USING ERRCODE = '42501';
    END IF;
    IF rejected_count > 0 THEN
      RAISE EXCEPTION 'Adjustment % has a rejected approval and cannot be posted', NEW."id"
        USING ERRCODE = '42501';
    END IF;
    IF NEW."advanceMovementId" IS NULL OR NOT EXISTS (
      SELECT 1 FROM "advance_movements" m
      WHERE m."id" = NEW."advanceMovementId"
        AND m."type" = 'ADJUSTMENT'
        AND m."direction" = CASE WHEN NEW."direction" = 'CREDIT' THEN 'CREDIT'::"AdvanceDirection" ELSE 'DEBIT'::"AdvanceDirection" END
        AND m."amount" = NEW."amount"
        AND m."accountId" = NEW."accountId"
        AND m."organizationId" = NEW."organizationId"
        AND m."membershipId" = NEW."membershipId"
        AND m."currency" = NEW."currency"
        AND m."accountingOperationId" = NEW."accountingOperationId"
    ) THEN
      RAISE EXCEPTION 'Posted adjustment % requires its matching movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."direction" = 'CREDIT'
       AND NOT EXISTS (
         SELECT 1 FROM "funding_lots" l
         WHERE l."sourceAdjustmentOperationId" = NEW."id"
           AND l."principalAmount" = NEW."amount"
           AND l."accountId" = NEW."accountId"
       ) THEN
      RAISE EXCEPTION 'A credit adjustment must create a matching funding lot'
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "adjustment_operations_guard"
  BEFORE INSERT OR UPDATE ON "adjustment_operations"
  FOR EACH ROW EXECUTE FUNCTION "guard_adjustment_operation"();
CREATE TRIGGER "adjustment_operations_no_delete"
  BEFORE DELETE ON "adjustment_operations"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();

CREATE FUNCTION "guard_adjustment_approval"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  adjustment_row "adjustment_operations"%ROWTYPE;
  approver_role "MembershipRole";
BEGIN
  SELECT * INTO adjustment_row FROM "adjustment_operations"
  WHERE "id" = NEW."adjustmentOperationId" FOR UPDATE;
  SELECT "role" INTO approver_role FROM "memberships"
  WHERE "id" = NEW."approverMembershipId" AND "organizationId" = NEW."organizationId";
  IF adjustment_row."organizationId" <> NEW."organizationId"
     OR adjustment_row."status" NOT IN ('DRAFT', 'PENDING_APPROVAL', 'APPROVED')
     OR adjustment_row."createdByMembershipId" = NEW."approverMembershipId"
     OR approver_role NOT IN ('ADMIN', 'FINANCIAL_MANAGER') THEN
    RAISE EXCEPTION 'Adjustment approval requires a distinct authorized approver in the same organization'
      USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "adjustment_approvals_authorization"
  BEFORE INSERT ON "adjustment_approvals"
  FOR EACH ROW EXECUTE FUNCTION "guard_adjustment_approval"();

CREATE VIEW "funding_lot_bucket_balances" AS
  SELECT "fundingLotId", "bucket", SUM("delta") AS "balance"
  FROM (
    SELECT "fundingLotId", "toBucket" AS "bucket", "amount" AS "delta"
    FROM "funding_lot_entries"
    UNION ALL
    SELECT "fundingLotId", "fromBucket" AS "bucket", -"amount" AS "delta"
    FROM "funding_lot_entries"
    WHERE "fromBucket" IS NOT NULL
  ) movements
  GROUP BY "fundingLotId", "bucket";

CREATE VIEW "advance_account_balance_reconciliation" AS
  SELECT a."id" AS "accountId",
         a."availableBalance" AS "materializedAvailableBalance",
         COALESCE(SUM(b."balance") FILTER (WHERE b."bucket" = 'ADVANCE_AVAILABLE'), 0) AS "journalAvailableBalance",
         a."availableBalance"
           - COALESCE(SUM(b."balance") FILTER (WHERE b."bucket" = 'ADVANCE_AVAILABLE'), 0) AS "difference"
  FROM "advance_accounts" a
  LEFT JOIN "funding_lots" l ON l."accountId" = a."id"
  LEFT JOIN "funding_lot_bucket_balances" b ON b."fundingLotId" = l."id"
  GROUP BY a."id", a."availableBalance";

CREATE VIEW "funding_lot_principal_reconciliation" AS
  SELECT l."id" AS "fundingLotId",
         l."principalAmount",
         COALESCE(SUM(b."balance"), 0) AS "journalCompartmentsTotal",
         l."principalAmount" - COALESCE(SUM(b."balance"), 0) AS "difference"
  FROM "funding_lots" l
  LEFT JOIN "funding_lot_bucket_balances" b ON b."fundingLotId" = l."id"
  GROUP BY l."id", l."principalAmount";

CREATE FUNCTION "guard_payment_attempt_target"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."contributionId" IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM "contributions" c
      WHERE c."id" = NEW."contributionId"
        AND c."organizationId" = NEW."organizationId"
        AND c."membershipId" = NEW."membershipId"
        AND c."currency" = NEW."currency"
        AND c."status" <> 'CANCELLED'
    ) THEN
      RAISE EXCEPTION 'Payment attempt % does not match an active contribution tenant/currency', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSE
    IF NOT EXISTS (
      SELECT 1 FROM "debts" d
      WHERE d."id" = NEW."debtId"
        AND d."organizationId" = NEW."organizationId"
        AND d."membershipId" = NEW."membershipId"
        AND d."currency" = NEW."currency"
        AND d."status" <> 'CANCELLED'
    ) THEN
      RAISE EXCEPTION 'Payment attempt % does not match an active debt tenant/currency', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "payment_attempts_validate_target"
  BEFORE INSERT OR UPDATE ON "payment_attempts"
  FOR EACH ROW EXECUTE FUNCTION "guard_payment_attempt_target"();

CREATE FUNCTION "guard_refund_request"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW."status" <> 'REQUESTED' THEN
      RAISE EXCEPTION 'A refund request must be created as REQUESTED'
        USING ERRCODE = '23514';
    END IF;
  ELSE
    PERFORM l."id"
    FROM "funding_lots" l
    JOIN "refund_allocations" ra ON ra."fundingLotId" = l."id"
    WHERE ra."refundRequestId" = OLD."id"
    ORDER BY l."id"
    FOR UPDATE OF l;

    IF NEW."organizationId" IS DISTINCT FROM OLD."organizationId"
       OR NEW."membershipId" IS DISTINCT FROM OLD."membershipId"
       OR NEW."currency" IS DISTINCT FROM OLD."currency"
       OR NEW."amount" IS DISTINCT FROM OLD."amount"
       OR NEW."idempotencyKey" IS DISTINCT FROM OLD."idempotencyKey"
       OR NEW."accountingOperationId" IS DISTINCT FROM OLD."accountingOperationId"
       OR NEW."advanceAccountId" IS DISTINCT FROM OLD."advanceAccountId"
       OR (OLD."providerRefundId" IS NOT NULL
           AND NEW."providerRefundId" IS DISTINCT FROM OLD."providerRefundId")
       OR (OLD."advanceMovementId" IS NOT NULL
           AND NEW."advanceMovementId" IS DISTINCT FROM OLD."advanceMovementId") THEN
      RAISE EXCEPTION 'Refund request identity and amount are immutable'
        USING ERRCODE = '55000';
    END IF;
    IF NEW."status" IS DISTINCT FROM OLD."status"
       AND NOT (
         (OLD."status" = 'REQUESTED' AND NEW."status" = 'RESERVED')
         OR (OLD."status" = 'RESERVED' AND NEW."status" IN (
           'SUBMITTING', 'PENDING_PROVIDER', 'OUTCOME_UNKNOWN', 'SUCCEEDED',
           'FAILED_FINAL', 'RECONCILIATION_REQUIRED'
         ))
         OR (OLD."status" = 'SUBMITTING' AND NEW."status" IN (
           'PENDING_PROVIDER', 'OUTCOME_UNKNOWN', 'SUCCEEDED', 'FAILED_FINAL', 'RECONCILIATION_REQUIRED'
         ))
         OR (OLD."status" = 'PENDING_PROVIDER' AND NEW."status" IN (
           'OUTCOME_UNKNOWN', 'SUCCEEDED', 'FAILED_FINAL', 'RECONCILIATION_REQUIRED'
         ))
         OR (OLD."status" = 'OUTCOME_UNKNOWN' AND NEW."status" IN (
           'SUCCEEDED', 'FAILED_FINAL', 'RECONCILIATION_REQUIRED'
         ))
         OR (OLD."status" = 'FAILED_FINAL' AND NEW."status" = 'RECONCILIATION_REQUIRED')
         OR (OLD."status" = 'RECONCILIATION_REQUIRED' AND NEW."status" IN ('SUCCEEDED', 'FAILED_FINAL'))
       ) THEN
      RAISE EXCEPTION 'Invalid refund status transition: % -> %', OLD."status", NEW."status"
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "refund_requests_guard"
  BEFORE INSERT OR UPDATE ON "refund_requests"
  FOR EACH ROW EXECUTE FUNCTION "guard_refund_request"();
CREATE TRIGGER "refund_requests_no_delete"
  BEFORE DELETE ON "refund_requests"
  FOR EACH ROW EXECUTE FUNCTION "reject_accounting_ledger_mutation"();

ALTER TABLE "transactions"
  ADD CONSTRAINT "transactions_receipt_or_refund_not_both" CHECK (
    "paymentReceiptId" IS NULL OR "refundRequestId" IS NULL
  ),
  ADD CONSTRAINT "transactions_member_money_requires_source" CHECK (
    ("type" <> 'MEMBER_RECEIPT' OR "paymentReceiptId" IS NOT NULL)
    AND ("type" <> 'MEMBER_REFUND' OR "refundRequestId" IS NOT NULL)
  );

CREATE FUNCTION "guard_member_money_transaction"() RETURNS trigger
LANGUAGE plpgsql AS $$
DECLARE
  receipt_row "payment_receipts"%ROWTYPE;
  refund_row "refund_requests"%ROWTYPE;
BEGIN
  IF NEW."paymentReceiptId" IS NOT NULL THEN
    SELECT * INTO receipt_row FROM "payment_receipts" WHERE "id" = NEW."paymentReceiptId";
    IF NEW."type" <> 'MEMBER_RECEIPT'
       OR NEW."organizationId" IS DISTINCT FROM receipt_row."organizationId"
       OR NEW."membershipId" IS DISTINCT FROM receipt_row."membershipId"
       OR NEW."currency" IS DISTINCT FROM receipt_row."currency"
       OR round(NEW."amount"::NUMERIC, 4) IS DISTINCT FROM receipt_row."amount" THEN
      RAISE EXCEPTION 'Treasury transaction does not match its member receipt'
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."refundRequestId" IS NOT NULL THEN
    SELECT * INTO refund_row FROM "refund_requests" WHERE "id" = NEW."refundRequestId";
    IF NEW."type" <> 'MEMBER_REFUND'
       OR NEW."organizationId" IS DISTINCT FROM refund_row."organizationId"
       OR NEW."membershipId" IS DISTINCT FROM refund_row."membershipId"
       OR NEW."currency" IS DISTINCT FROM refund_row."currency"
       OR round(NEW."amount"::NUMERIC, 4) IS DISTINCT FROM refund_row."amount" THEN
      RAISE EXCEPTION 'Treasury transaction does not match its member refund'
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER "transactions_member_money_consistency"
  BEFORE INSERT OR UPDATE ON "transactions"
  FOR EACH ROW EXECUTE FUNCTION "guard_member_money_transaction"();

CREATE FUNCTION "assert_funding_lot_entry_reference"() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
  IF NEW."entryType" = 'ORIGIN' THEN
    RETURN NULL;
  END IF;

  IF NEW."toBucket" = 'EXTERNAL_ALLOC_ACTIVE' AND NEW."fromBucket" = 'UNALLOCATED' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "partial_payments" p
      WHERE p."id" = NEW."partialPaymentId"
        AND p."source" = 'EXTERNAL'
        AND p."fundingLotId" = NEW."fundingLotId"
        AND p."accountingOperationId" = NEW."accountingOperationId"
    ) THEN
      RAISE EXCEPTION 'External allocation entry % is missing its matching partial payment', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" = 'ADVANCE_CONSUMED' AND NEW."fromBucket" = 'ADVANCE_AVAILABLE' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "partial_payments" p
      JOIN "advance_movements" m ON m."id" = p."advanceMovementId"
      JOIN "advance_movement_allocations" a
        ON a."movementId" = m."id" AND a."fundingLotId" = NEW."fundingLotId"
       AND a."fundingLotEntryId" = NEW."id"
      WHERE p."id" = NEW."partialPaymentId"
        AND p."source" = 'ADVANCE'
        AND m."type" = 'CONTRIBUTION_CONSUMPTION'
        AND m."accountingOperationId" = NEW."accountingOperationId"
        AND a."amount" = NEW."amount"
    ) THEN
      RAISE EXCEPTION 'Advance consumption entry % is missing its matching allocation movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" = 'RELEASE_RESERVED' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "allocation_release_operations" r
      JOIN "partial_payments" p ON p."id" = r."sourceAllocationId"
      WHERE r."accountingOperationId" = NEW."accountingOperationId"
        AND r."sourceAllocationId" = NEW."partialPaymentId"
        AND (p."source" <> 'EXTERNAL' OR p."fundingLotId" = NEW."fundingLotId")
    ) THEN
      RAISE EXCEPTION 'Release reservation entry % is missing its release operation', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" IN ('REFUND_RESERVED', 'REFUNDED') THEN
    IF NOT EXISTS (
      SELECT 1 FROM "refund_allocations" a
      JOIN "refund_requests" r ON r."id" = a."refundRequestId"
      WHERE a."id" = NEW."refundAllocationId"
        AND a."fundingLotId" = NEW."fundingLotId"
        AND a."partialPaymentId" IS NOT DISTINCT FROM NEW."partialPaymentId"
        AND r."accountingOperationId" = NEW."accountingOperationId"
    ) THEN
      RAISE EXCEPTION 'Refund entry % is missing its matching refund allocation/request', NEW."id"
        USING ERRCODE = '23514';
    END IF;
    IF NEW."toBucket" = 'REFUNDED' AND NOT EXISTS (
      SELECT 1 FROM "refund_allocations" a
      JOIN "refund_requests" r ON r."id" = a."refundRequestId"
      WHERE a."id" = NEW."refundAllocationId"
        AND a."fundingLotId" = NEW."fundingLotId"
        AND a."partialPaymentId" IS NOT DISTINCT FROM NEW."partialPaymentId"
        AND r."accountingOperationId" = NEW."accountingOperationId"
        AND r."status" = 'SUCCEEDED'
    ) THEN
      RAISE EXCEPTION 'Refund posting entry % requires a successful refund request', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" = 'ADVANCE_AVAILABLE' AND NEW."fromBucket" IN ('UNALLOCATED', 'RELEASE_RESERVED') THEN
    IF NOT EXISTS (
      SELECT 1 FROM "advance_movement_allocations" a
      JOIN "advance_movements" m ON m."id" = a."movementId"
      WHERE a."fundingLotEntryId" = NEW."id"
        AND a."fundingLotId" = NEW."fundingLotId"
        AND a."amount" = NEW."amount"
        AND m."accountingOperationId" = NEW."accountingOperationId"
        AND m."type" = CASE
          WHEN NEW."fromBucket" = 'UNALLOCATED' THEN 'RECEIPT_TO_ADVANCE'::"AdvanceMovementType"
          ELSE 'ALLOCATION_RELEASE'::"AdvanceMovementType"
        END
    ) THEN
      RAISE EXCEPTION 'Advance credit entry % requires its matching movement allocation', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" = 'ADVANCE_AVAILABLE' AND NEW."fromBucket" = 'REFUND_RESERVED' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "refund_allocations" a
      JOIN "refund_requests" r ON r."id" = a."refundRequestId"
      WHERE a."id" = NEW."refundAllocationId"
        AND a."fundingLotId" = NEW."fundingLotId"
        AND a."partialPaymentId" IS NOT DISTINCT FROM NEW."partialPaymentId"
        AND r."accountingOperationId" = NEW."accountingOperationId"
        AND r."status" IN ('FAILED_FINAL', 'RECONCILIATION_REQUIRED')
    ) THEN
      RAISE EXCEPTION 'Returned advance entry % requires a failed or reconciled refund', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."toBucket" = 'ADJUSTED_OUT' THEN
    IF NOT EXISTS (
      SELECT 1 FROM "adjustment_operations" o
      JOIN "advance_movement_allocations" a
        ON a."fundingLotEntryId" = NEW."id" AND a."fundingLotId" = NEW."fundingLotId"
       AND a."amount" = NEW."amount"
      WHERE o."accountingOperationId" = NEW."accountingOperationId"
        AND o."direction" = 'DEBIT'
        AND o."status" = 'POSTED'
        AND a."movementId" = o."advanceMovementId"
    ) THEN
      RAISE EXCEPTION 'Adjusted-out entry % requires its posted debit adjustment movement', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  END IF;

  IF NEW."fromBucket" = 'RELEASE_RESERVED'
     AND NEW."toBucket" IN ('EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED') THEN
    IF NOT EXISTS (
      SELECT 1 FROM "allocation_release_operations" r
      JOIN "partial_payments" p ON p."id" = r."sourceAllocationId"
      WHERE r."accountingOperationId" = NEW."accountingOperationId"
        AND r."sourceAllocationId" = NEW."partialPaymentId"
        AND r."status" = 'FAILED_FINAL'
        AND NEW."toBucket" = CASE
          WHEN p."source" = 'EXTERNAL' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
          ELSE 'ADVANCE_CONSUMED'::"FundingBucket"
        END
    ) THEN
      RAISE EXCEPTION 'Release reversal entry % must return funds to its source compartment', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  ELSIF NEW."fromBucket" = 'REFUND_RESERVED'
     AND NEW."toBucket" IN ('EXTERNAL_ALLOC_ACTIVE', 'ADVANCE_CONSUMED', 'ADVANCE_AVAILABLE') THEN
    IF NOT EXISTS (
      SELECT 1 FROM "refund_allocations" a
      JOIN "refund_requests" r ON r."id" = a."refundRequestId"
      WHERE a."id" = NEW."refundAllocationId"
        AND a."fundingLotId" = NEW."fundingLotId"
        AND a."partialPaymentId" IS NOT DISTINCT FROM NEW."partialPaymentId"
        AND r."accountingOperationId" = NEW."accountingOperationId"
        AND r."status" IN ('FAILED_FINAL', 'RECONCILIATION_REQUIRED')
        AND NEW."toBucket" = CASE a."originType"
          WHEN 'EXTERNAL_ALLOCATION' THEN 'EXTERNAL_ALLOC_ACTIVE'::"FundingBucket"
          WHEN 'ADVANCE_CONSUMED' THEN 'ADVANCE_CONSUMED'::"FundingBucket"
          ELSE 'ADVANCE_AVAILABLE'::"FundingBucket"
        END
    ) THEN
      RAISE EXCEPTION 'Refund reversal entry % must return funds to its original compartment', NEW."id"
        USING ERRCODE = '23514';
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
CREATE CONSTRAINT TRIGGER "funding_lot_entries_business_references"
  AFTER INSERT ON "funding_lot_entries"
  DEFERRABLE INITIALLY DEFERRED FOR EACH ROW
  EXECUTE FUNCTION "assert_funding_lot_entry_reference"();
