BEGIN;

DO $$
BEGIN
  IF EXISTS (
    SELECT 1
    FROM "contributions"
    GROUP BY
      "organizationId",
      "contributionPlanId",
      "membershipId",
      date_trunc('month', "dueDate")
    HAVING COUNT(*) > 1
  ) THEN
    RAISE EXCEPTION
      'Cannot add contribution period uniqueness: duplicate organization/plan/member/month rows exist. Resolve them without deleting financial records, then retry.';
  END IF;
END $$;

ALTER TABLE "contributions"
  ADD COLUMN "periodKey" VARCHAR(7);

UPDATE "contributions"
SET "periodKey" = to_char("dueDate", 'YYYY-MM');

ALTER TABLE "contributions"
  ALTER COLUMN "periodKey" SET NOT NULL;

CREATE UNIQUE INDEX "contributions_org_plan_member_period_key"
  ON "contributions"("organizationId", "contributionPlanId", "membershipId", "periodKey");

COMMIT;
