import { ipKeyGenerator, rateLimit } from "express-rate-limit";
import config from "../config.js";

const commonOptions = {
  standardHeaders: "draft-7",
  legacyHeaders: false,
  handler: (_req, res) => {
    res.status(429).json({
      error: "Too many requests. Please try again later.",
    });
  },
};

export const loginRateLimiter = rateLimit({
  ...commonOptions,
  windowMs: config.AUTH_RATE_LIMIT_WINDOW_MS,
  limit: config.AUTH_LOGIN_RATE_LIMIT,
  keyGenerator: (req) => {
    const email = String(req.body?.email || "").trim().toLowerCase();
    return `${ipKeyGenerator(req.ip)}:${email || "unknown"}`;
  },
});

export const registerRateLimiter = rateLimit({
  ...commonOptions,
  windowMs: config.REGISTER_RATE_LIMIT_WINDOW_MS,
  limit: config.AUTH_REGISTER_RATE_LIMIT,
  keyGenerator: (req) => ipKeyGenerator(req.ip),
});

export const passwordChangeRateLimiter = rateLimit({
  ...commonOptions,
  windowMs: config.AUTH_RATE_LIMIT_WINDOW_MS,
  limit: config.AUTH_PASSWORD_CHANGE_RATE_LIMIT,
  keyGenerator: (req) =>
    req.user?.internalId
      ? `user:${req.user.internalId}`
      : ipKeyGenerator(req.ip),
});
