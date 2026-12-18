import { DiagConsoleLogger, DiagLogLevel, diag } from "@opentelemetry/api";
import { getNodeAutoInstrumentations } from "@opentelemetry/auto-instrumentations-node";
import { OTLPMetricExporter } from "@opentelemetry/exporter-metrics-otlp-http";
import { PrometheusExporter } from "@opentelemetry/exporter-prometheus";
import { OTLPTraceExporter } from "@opentelemetry/exporter-trace-otlp-http";
import { resourceFromAttributes } from "@opentelemetry/resources";
import { PeriodicExportingMetricReader } from "@opentelemetry/sdk-metrics";
import { NodeSDK } from "@opentelemetry/sdk-node";

diag.setLogger(new DiagConsoleLogger(), DiagLogLevel.ERROR);

const endpoint = process.env.OTEL_EXPORTER_OTLP_ENDPOINT;
const prometheusPort = Number(process.env.PROMETHEUS_METRICS_PORT);
const metricReader = prometheusPort
  ? new PrometheusExporter({
      host: process.env.PROMETHEUS_METRICS_HOST || "127.0.0.1",
      port: prometheusPort,
      endpoint: "/metrics",
      preventServerStart: true,
    })
  : endpoint
    ? new PeriodicExportingMetricReader({
        exporter: new OTLPMetricExporter(),
        exportIntervalMillis: 15_000,
      })
    : undefined;

const sdk = new NodeSDK({
  resource: resourceFromAttributes({
    "service.name": process.env.OTEL_SERVICE_NAME || "dropbox-api",
    "deployment.environment.name": process.env.NODE_ENV || "development",
  }),
  autoDetectResources: false,
  traceExporter: endpoint ? new OTLPTraceExporter() : undefined,
  metricReaders: metricReader ? [metricReader] : [],
  spanProcessors: endpoint ? undefined : [],
  instrumentations: [getNodeAutoInstrumentations()],
});

sdk.start();
if (metricReader instanceof PrometheusExporter) {
  await metricReader.startServer();
}

export function shutdownInstrumentation() {
  return sdk.shutdown();
}
