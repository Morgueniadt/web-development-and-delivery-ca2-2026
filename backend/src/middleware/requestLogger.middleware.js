import { context, trace } from "@opentelemetry/api";
import { randomUUID } from "node:crypto";
import logger from "../logger.js";

export function requestLogger(req, res, next) {
  const requestId = randomUUID();
  const startedAt = process.hrtime.bigint();
  const spanContext = trace.getSpan(context.active())?.spanContext();
  req.id = requestId;
  req.log = logger.child({
    request_id: requestId,
    ...(spanContext && {
      trace_id: spanContext.traceId,
      span_id: spanContext.spanId,
    }),
  });
  res.setHeader("x-request-id", requestId);

  res.on("finish", () => {
    const durationMs = Number(process.hrtime.bigint() - startedAt) / 1e6;
    const fields = {
      method: req.method,
      path: req.path,
      status_code: res.statusCode,
      duration_ms: Number(durationMs.toFixed(2)),
    };

    if (res.statusCode >= 500) {
      req.log.error(fields, "HTTP request");
    } else if (res.statusCode >= 400) {
      req.log.warn(fields, "HTTP request");
    } else {
      req.log.info(fields, "HTTP request");
    }
  });

  next();
}
