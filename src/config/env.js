import "dotenv/config";

const isProd = process.env.NODE_ENV === "production";

// ─── Validation au démarrage ──────────────────────────────────
const REQUIRED_ALWAYS = [
  "DATABASE_URL",
  "JWT_SECRET",
  "JWT_REFRESH_SECRET",
];

const missing = [
  ...REQUIRED_ALWAYS.filter((k) => !process.env[k]),
];

if (missing.length > 0) {
  console.error("❌ Variables d'environnement manquantes :");
  missing.forEach((k) => console.error(`   → ${k}`));
  process.exit(1);
}

// ─── Validation PORT ──────────────────────────────────────────
const PORT = parseInt(process.env.PORT || "3000", 10);
if (isNaN(PORT) || PORT < 1 || PORT > 65535) {
  console.error(`❌ PORT invalide : "${process.env.PORT}"`);
  process.exit(1);
}

const trustProxyValue = process.env.TRUST_PROXY ?? "1";
const TRUST_PROXY = /^\d+$/.test(trustProxyValue)
  ? Number(trustProxyValue)
  : ["true", "yes"].includes(trustProxyValue.toLowerCase())
    ? true
    : ["false", "no", "off"].includes(trustProxyValue.toLowerCase())
      ? false
      : trustProxyValue;

if (!process.env.JWT_DURATION) {
  console.warn("⚠️  JWT_DURATION non défini — valeur par défaut : 15m");
}
if (!process.env.JWT_REFRESH_DURATION) {
  console.warn("⚠️  JWT_REFRESH_DURATION non défini — valeur par défaut : 30d");
}

// ─── Export ───────────────────────────────────────────────────
export const env = {
  PORT,
  HOST: process.env.HOST || "0.0.0.0",
  TRUST_PROXY,
  NODE_ENV: process.env.NODE_ENV || "development",
  IS_PROD: isProd,
  IS_DEV: process.env.NODE_ENV === "development",

  DATABASE_URL: process.env.DATABASE_URL,
  FRONTEND_URL: process.env.FRONTEND_URL || "http://localhost:4200",

  JWT_SECRET: process.env.JWT_SECRET,
  JWT_DURATION: process.env.JWT_DURATION || "15m",
  JWT_REFRESH_SECRET: process.env.JWT_REFRESH_SECRET,
  JWT_REFRESH_DURATION: process.env.JWT_REFRESH_DURATION || "30d",

  CLOUDINARY_CLOUD_NAME: process.env.CLOUDINARY_CLOUD_NAME || "",
  CLOUDINARY_API_KEY: process.env.CLOUDINARY_API_KEY || "",
  CLOUDINARY_API_SECRET: process.env.CLOUDINARY_API_SECRET || "",
  WAVE_API_KEY: process.env.WAVE_API_KEY || "",
  WAVE_WEBHOOK_SECRET: process.env.WAVE_WEBHOOK_SECRET || "",

  LOG_LEVEL: process.env.LOG_LEVEL || (isProd ? "info" : "debug"),
};
