import { httpRequestDuration, httpRequests } from "../metrics.js";

export function requestMetrics(req, res, next) {
  const startedAt = process.hrtime.bigint();

  res.on("finish", () => {
    const durationSeconds =
      Number(process.hrtime.bigint() - startedAt) / 1_000_000_000;
    const route = req.route ? `${req.baseUrl}${req.route.path}` : "unmatched";
    const attributes = {
      "http.request.method": req.method,
      "http.route": route,
      "http.response.status_code": res.statusCode,
    };

    httpRequests.add(1, attributes);
    httpRequestDuration.record(durationSeconds, attributes);
  });

  next();
}
