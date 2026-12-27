# Dropbox

A file storage web app for storing files in the Cloud. Users can register, log in, and upload, download, rename, star and delete their files.

- `backend/` is an Express API. It stores data in MySQL, and files on local disk or in Amazon S3.
- `frontend/` is a React app.

## Run it locally

You need Node 24 and Docker.

Start the local services, including MySQL, Grafana, Loki, Tempo, and Prometheus:

```sh
docker compose up -d
```

Open Grafana at http://localhost:3001 and sign in with `admin` / `admin` (Grafana will ask you to change the password). The local observability datasources and dashboard are configured automatically.

Then start the backend:

```sh
cd backend
cp .env.example .env
npm install

# Add the sample data
npm run db:seed

# Start the API on http://localhost:3000
npm run dev
```

The API restarts by itself when you change a file in `backend/`.
The backend sends structured JSON logs to stdout and, when `LOKI_URL` is set in `backend/.env`, forwards them to local Loki. `backend/.env.example` also enables local traces to Tempo and exposes metrics for Prometheus to scrape. Request logs include the method, path, status, duration, request ID, and trace/span IDs. See [observability/README.md](observability/README.md) for dashboard use, error tracing, Grafana Cloud setup, CloudWatch panels, and email alert instructions.

In another terminal, start the frontend:

```sh
cd frontend
cp .env.example .env
npm install

# Start the frontend on http://localhost:5173
npm run dev
```

Open http://localhost:5173 and log in as one of the sample users. You can check the API is running at http://localhost:3000/health.

`npm run db:seed` seeds the database with three sample users and sample files. They all have the password `password123`:

- `alice@example.com`
- `bob@example.com`
- `charlie@example.com`

## Scripts

Run these in `backend/`:

| Command                | Description                                                    |
| ---------------------- | -------------------------------------------------------------- |
| `npm run dev`          | Starts the API, and restarts it when you change a file         |
| `npm start`            | Starts the API                                                 |
| `npm run db:seed`      | Deletes all data, creates the tables and adds the sample users |
| `npm run db:migrate`   | Runs any new migrations in `db/migrations`                     |
| `npm run db:generate`  | Writes a new migration after you change `src/schema.js`        |
| `npm run lint`         | Checks the code for mistakes with ESLint                       |
| `npm run format`       | Formats the code with Prettier                                 |
| `npm run format:check` | Checks the code is formatted, without changing it              |

GitHub Actions runs the backend tests and lint checks, plus frontend lint and
build, for every push and pull request. The backend tests include checks that
the login and registration endpoints return `429` after their configured
request limits.

Run these in `frontend/`:

| Command                | Description                                                        |
| ---------------------- | ------------------------------------------------------------------ |
| `npm run dev`          | Starts the frontend, and reloads the page when you change a file   |
| `npm run build`        | Builds the frontend into `dist/`, using `VITE_API_URL` from `.env` |
| `npm run preview`      | Serves the built frontend from `dist/`, to check it                |
| `npm run lint`         | Checks the code for mistakes with ESLint                           |
| `npm run format`       | Formats the code with Prettier                                     |
| `npm run format:check` | Checks the code is formatted, without changing it                  |

## Load test

The k6 scenario in [load-tests/api.js](load-tests/api.js) ramps from 10 to 50
virtual users against `/health`, then ramps down. It checks API availability,
HTTP failures, and p95 response time. Install k6, start the API, and run:

```sh
k6 run -e BASE_URL=http://localhost:3000 load-tests/api.js
```

For a deployed test, use its HTTPS URL for `BASE_URL` and run the test at a
rate approved for that environment. The thresholds are a starting point; tune
them to the service's capacity and expected latency before treating them as
production SLOs.

## AWS ECS and CloudFront deployment

The recommended production topology uses ECS Fargate for the API, RDS MySQL for application data, S3 for uploaded files, and CloudFront for the React frontend.

- ECS runs two backend tasks behind an Application Load Balancer.
- Parameter Store SecureString supplies database credentials and `APP_SECRET` to ECS.
- CloudFront serves the frontend from private S3 storage over HTTPS.
- `/api/*` and `/health` are forwarded through CloudFront to the backend ALB.
- GitHub Actions checks pull requests and deploys merges to `main`.
- Authentication login, registration, and password-change endpoints are rate limited.
- The production deploy applies ECS CPU target tracking (2-6 tasks) through
  [deploy/ecs-autoscaling.yml](deploy/ecs-autoscaling.yml). The deployed AWS
  account already has a CloudWatch dashboard and CPU/memory alarms.

Normal application releases do not require running an AWS script from your computer. The GitHub Actions workflow in `.github/workflows/deploy.yml` deploys automatically when changes are pushed to `main` (including a merge) and can also be started from the Actions tab with **Run workflow**. It builds and pushes the backend image, runs database migrations as an ECS task, updates the ECS service, configures autoscaling, uploads the frontend to S3, and invalidates CloudFront.

Configure the workflow's `AWS_DEPLOY_ROLE_ARN` GitHub secret for GitHub OIDC
and these repository variables before deploying: `AWS_REGION`,
`BACKEND_ECR_REPOSITORY`, `ECS_CLUSTER`, `ECS_SERVICE`, `ECS_TASK_DEFINITION`,
`ECS_SUBNET_IDS`, `ECS_TASK_SECURITY_GROUP`, `FRONTEND_BUCKET`, and
`CLOUDFRONT_DISTRIBUTION_ID`. The assumed role needs the ECR, ECS, S3,
CloudFront, CloudFormation, and Application Auto Scaling permissions used by
the workflow.

The ECS task definition must already contain its Parameter Store SecureString
references for `DB_PASSWORD` and `APP_SECRET`, along with the required database,
storage, and telemetry settings. The deploy workflow retains that configuration
when it registers image updates.

AWS provisioning, one-off-task, and teardown shell scripts have been removed from this repository. Normal application releases use the GitHub Actions workflow only. The database seed has already been run; the seed command deletes existing application data and should not be run again against production.

The observability code and Grafana Cloud setup guide are in [observability/](observability/). The deployed ECS task writes logs to CloudWatch, and the account has a CloudWatch dashboard plus CPU/memory alarms with an SNS action. To send API traces and application metrics to Grafana Cloud, configure the ECS task-definition environment and secrets as documented there.

The CloudFront distribution must also have an ACM certificate in `us-east-1`,
the desired alternate domain names, and matching DNS records configured for
your domain. These account- and domain-specific settings are not changed by the
application deployment workflow.

## Try the API

`backend/openapi.yaml` is an OpenAPI spec of all of the endpoints. Import it into a REST API client like Postman to get a request for each one.

If using Postman, in the import settings, set "Parameter generation" to "Example" so the requests use the sample users.

Most requests need you to be logged in. Send the "Log in" request, and copy the `token` from its response. Then open the collection's Authorization tab, choose "Bearer Token", and paste the token in. Every request in the collection then sends it. Tokens expire after 7 days.

## Code conventions

- Request and response bodies use snake_case, e.g. `first_name`. JavaScript variables use camelCase.
- Rows from the database keep their column names, e.g. `user.avatar_key`, but `req.user` uses camelCase, e.g. `req.user.avatarKey`.
- The frontend uses the API's field names as they are, e.g. `user.first_name`.
- The API sends each record's UUID as `id`. The numeric database id (`req.user.internalId`) is only used in SQL queries.
