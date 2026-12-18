import { context, trace } from "@opentelemetry/api";
import pino from "pino";
import config from "./config.js";

const streams = [{ stream: process.stdout }];

if (config.LOKI_URL) {
  if (Boolean(config.LOKI_USERNAME) !== Boolean(config.LOKI_PASSWORD)) {
    throw new Error("LOKI_USERNAME and LOKI_PASSWORD must be set together");
  }

  const lokiTransport = pino.transport({
    target: "pino-loki",
    options: {
      host: config.LOKI_URL,
      ...(config.LOKI_USERNAME && {
        basicAuth: {
          username: config.LOKI_USERNAME,
          password: config.LOKI_PASSWORD,
        },
      }),
      ...(config.LOKI_TENANT_ID && {
        headers: { "X-Scope-OrgID": config.LOKI_TENANT_ID },
      }),
      labels: {
        application: "dropbox-api",
        environment: config.NODE_ENV,
      },
      batching: true,
      interval: 1,
    },
  });

  streams.push({ stream: lokiTransport });
}

const logger = pino(
  {
    level: config.LOG_LEVEL,
    mixin() {
      const span = trace.getSpan(context.active());
      const spanContext = span?.spanContext();
      return spanContext
        ? {
            trace_id: spanContext.traceId,
            span_id: spanContext.spanId,
          }
        : {};
    },
    base: {
      service: "dropbox-api",
      environment: config.NODE_ENV,
    },
    timestamp: pino.stdTimeFunctions.isoTime,
    redact: {
      paths: [
        "password",
        "*.password",
        "**.password",
        "token",
        "*.token",
        "**.token",
        "req.headers.authorization",
        "req.headers.cookie",
      ],
      censor: "[REDACTED]",
    },
  },
  pino.multistream(streams),
);

export default logger;
