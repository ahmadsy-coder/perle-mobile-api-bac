import { z } from "zod";

export const PAYABLE_TYPES = ["CONTRIBUTION", "DEBT"];

export const initiatePaymentSchema = z.object({
  params: z.object({
    organizationId: z.string().uuid("L'identifiant de l'organisation est invalide"),
  }),
  body: z.object({
    type: z.enum(PAYABLE_TYPES, {
      errorMap: () => ({ message: "Le type doit être CONTRIBUTION ou DEBT" }),
    }),
    resourceId: z.string().uuid("L'identifiant de la ressource est invalide"),
    successUrl: z
      .string()
      .url("URL de succès invalide")
      .optional()
      .default("https://app.organisation.sn/payment/success"),
    errorUrl: z
      .string()
      .url("URL d'erreur invalide")
      .optional()
      .default("https://app.organisation.sn/payment/error"),
  }),
});

export const checkPaymentSchema = z.object({
  params: z.object({
    organizationId: z.string().uuid("L'identifiant de l'organisation est invalide"),
    sessionId: z.string().min(1, "Session ID requis"),
  }),
});