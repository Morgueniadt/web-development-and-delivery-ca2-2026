# Dropbox API observability

The API emits JSON logs, traces and metrics. The same code supports the local
Grafana stack and Grafana Cloud; there are no AWS provisioning scripts here.

## Local Grafana

1. Copy `backend/.env.example` to `backend/.env`.
2. Start the local backends from the repository root:

   ```sh
   docker compose up -d
   ```

3. Start the API from `backend/` with `npm run dev`, then use the app or call
   `http://localhost:3000/health`.
4. Open Grafana at `http://localhost:3001` and sign in with `admin` / `admin`.
   Change the password when prompted. The **Dropbox API** folder contains the
   provisioned local dashboard.

The local dashboard graphs request rate, 4xx/5xx rate, p95 request duration,
and successful file uploads. Logs are sent to Loki; traces are sent to Tempo.
Prometheus scrapes the API's local `/metrics` endpoint. The sample config binds
that development-only endpoint to all interfaces so the Compose container can
reach it; do not set these Prometheus variables in ECS. The Grafana datasources
are provisioned in `grafana/provisioning/datasources/loki.yml`.

### Find the cause of an error

1. In Grafana **Explore**, select Loki and run:

   ```logql
   {application="dropbox-api"} | json | status_code >= 500
   ```

2. Open a failed request log and click its `TraceID` derived field. The link
   opens that trace in Tempo.
3. In Tempo, inspect the failed server span and its child spans. The API records
   exception details on 5xx spans; the `files.add` span also covers upload
   persistence and cleanup.

Request logs include `request_id`, `trace_id`, and `span_id` when the request
has an active trace. Request metric labels use the HTTP method, route template,
and status code; unmatched requests share the `unmatched` route label so IDs
and arbitrary URLs do not create unbounded time series.

### Custom instrumentation

`backend/src/services/files.service.js` creates the `files.add` span and records
the number and total byte size of uploaded files. Successful uploads increment
`notes_app_files_uploaded`. The request middleware records
`notes_app_http_requests` and `notes_app_http_request_duration_seconds`.
OpenTelemetry's Node auto-instrumentations add HTTP, Express, and MySQL spans.

## Grafana Cloud and AWS

The dashboard export in `grafana/exports/dropbox-api-cloud.json` includes app
metrics and ECS CPU/memory panels. The AWS panels initially use placeholder
dimensions; replace them with your ECS cluster and service names after import.
CloudWatch metric queries need a Grafana Cloud CloudWatch datasource connected
to the AWS account and region.

### Send app telemetry from ECS

1. In Grafana Cloud, open **Connections** and follow the OpenTelemetry
   configuration for this stack. Copy its OTLP endpoint and generate a
   write-scoped access-policy token. The endpoint and authentication format
   shown for your stack are authoritative; they vary by stack region.
2. In AWS Systems Manager Parameter Store or Secrets Manager, store the OTLP
   authorization header as a secret. Do not put access-policy tokens in this
   repository, GitHub variables, or a plain-text task-definition environment
   field.
3. In the ECS task definition, add these container environment values:

   | Name                          | Value                                                                              |
   | ----------------------------- | ---------------------------------------------------------------------------------- |
   | `OTEL_SERVICE_NAME`           | `dropbox-api`                                                                      |
   | `OTEL_EXPORTER_OTLP_ENDPOINT` | Grafana Cloud OTLP endpoint from step 1                                            |
   | `OTEL_EXPORTER_OTLP_HEADERS`  | Secret containing the authorization header in the exact format provided by Grafana |
   | `LOKI_URL`                    | Grafana Cloud Loki base URL for your stack (not the `/loki/api/v1/push` path)      |
   | `LOKI_USERNAME`               | Grafana Cloud Loki user/instance ID                                                |
   | `LOKI_PASSWORD`               | Secret containing a Loki write token                                               |
   | `LOKI_TENANT_ID`              | Tenant/organization ID, only if Grafana's Loki instructions require it             |

   Set `OTEL_EXPORTER_OTLP_HEADERS` and `LOKI_PASSWORD` through the task
   definition's `secrets` mapping to SecureString parameters or Secrets Manager
   values. `LOKI_USERNAME` and `LOKI_TENANT_ID` are identifiers, not passwords.
   Leave `PROMETHEUS_METRICS_PORT` unset in ECS; production metrics are sent
   using OTLP instead of exposing a scrape port.

4. Register a new task-definition revision and update the ECS service to use
   it. Check the service events and CloudWatch container logs after deployment.
   The existing GitHub Actions workflow builds the app and deploys against the
   task-definition family configured in its repository variables; keep the
   Grafana endpoint and secret references on that family so future releases
   retain them.
5. In Grafana Cloud, add a Prometheus/Mimir datasource for the stack's metrics
   and a CloudWatch datasource for the AWS account. Import
   `grafana/exports/dropbox-api-cloud.json`, map its Prometheus and CloudWatch
   datasource inputs, then edit the ECS panel dimensions to the actual
   `ClusterName` and `ServiceName`. Select the deployed AWS region in each
   CloudWatch query.

### Connect CloudWatch

In Grafana Cloud, create a CloudWatch datasource and use the AWS account
connection/assume-role flow provided by Grafana. Create the read-only AWS role
and trust relationship using the account, external ID, and principal values
shown by that flow; do not copy credentials from an unrelated AWS role. Grant
only the CloudWatch read actions required by the datasource (`GetMetricData`,
`GetMetricStatistics`, `ListMetrics`, and, if used, `DescribeAlarms`). For ECS
service CPU and memory, the dashboard queries `AWS/ECS` metrics with dimensions
`ClusterName` and `ServiceName`. If these metrics are not available in the
account, enable the relevant ECS/Container Insights metrics for the service.
Replace the dashboard placeholders after import. CloudWatch metrics are
separate from the API's OTLP metrics.

### Email alerts

1. In Grafana Cloud, open **Alerting → Contact points**, add an Email contact
   point, enter your own recipient address, and use **Test** to verify delivery.
2. Add a notification policy that routes the API alert labels to that contact
   point.
3. Create Grafana-managed alert rules using the Grafana Cloud Metrics
   datasource. For example, a sustained 5xx alert can use:

   ```promql
   sum(rate(notes_app_http_requests_total{http_response_status_code=~"5.."}[5m]))
   /
   clamp_min(sum(rate(notes_app_http_requests_total[5m])), 1e-9)
   ```

   Set the condition to above `0.05` for 5 minutes. A latency alert can use:

   ```promql
   histogram_quantile(
     0.95,
     sum by (le) (rate(notes_app_http_request_duration_seconds_bucket[5m]))
   )
   ```

   Set the condition to above `1` second for 5 minutes. Tune thresholds to the
   app's normal traffic and expected response times before relying on them.

4. Use **Preview** and **Test rule** before saving. Confirm a test notification
   arrives at the email contact point.

No AWS deployment, CloudWatch role, Grafana Cloud account, credentials, or
email contact point has been created by these repository changes. Those are
account-specific setup steps.
