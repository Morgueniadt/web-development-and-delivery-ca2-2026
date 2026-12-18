import { metrics } from "@opentelemetry/api";

const meter = metrics.getMeter("dropbox-api");

export const httpRequests = meter.createCounter("notes_app_http_requests", {
  description: "Number of completed HTTP requests handled by the API",
});

export const httpRequestDuration = meter.createHistogram(
  "notes_app_http_request_duration_seconds",
  {
    description: "Duration of completed HTTP requests handled by the API",
    unit: "s",
  },
);

export const filesUploaded = meter.createCounter("notes_app_files_uploaded", {
  description: "Number of files successfully uploaded through the API",
});
