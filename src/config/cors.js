/**
 * Les clients natifs sans en-tête Origin restent compatibles. Les navigateurs
 * sont limités à l'origine explicitement configurée pour l'application web.
 */
export const getCorsOptions = () => {
  const configuredOrigins = process.env.FRONTEND_URL || "http://localhost:4200";
  const allowedOrigins = new Set([
    ...configuredOrigins.split(",").map((origin) => origin.trim()).filter(Boolean),
    `http://localhost:${process.env.PORT || 3000}`,
  ]);

  return {
    origin(origin, callback) {
      if (!origin || allowedOrigins.has(origin)) {
        callback(null, true);
        return;
      }

      callback(new Error("Origin not allowed by CORS"));
    },

    methods: ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],

    allowedHeaders: [
      "Content-Type",
      "Authorization",
      "X-Requested-With",
      "Accept",
      "X-Api-Key",
    ],

    // Les contrats actuels utilisent des Bearer tokens, pas des cookies CORS.
    credentials: false,

    // Cache preflight 24h
    maxAge: 86400,
  };
};
