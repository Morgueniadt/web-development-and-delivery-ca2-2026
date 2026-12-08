# Dropbox deployment architecture and runbook

## 1. Overview

This repository contains a Dropbox-style file storage application. The React
frontend is delivered through Amazon CloudFront. Its static files are stored in
a private S3 bucket. CloudFront also forwards API calls to an Application Load
Balancer (ALB), which distributes them across two Express API tasks running on
Amazon ECS with AWS Fargate. The API stores metadata and user records in Amazon
RDS for MySQL and uploaded file contents in a separate private S3 bucket.

The application is intended to be deployed in `eu-west-1`. The ACM certificate
used by CloudFront must be in `us-east-1`. The frontend and backend share one
public website origin, for example `https://app.example.com`; the API is reached
through that origin at `/api`.

```mermaid
flowchart LR
    Browser[User browser]
    GH[GitHub Actions]
    CF[CloudFront]
    WebS3[Private S3: frontend build]
    ALB[Application Load Balancer]
    ECS[ECS Fargate service: 2 API tasks]
    RDS[(RDS MySQL)]
    UploadS3[(Private S3: user uploads)]
    SSM[Systems Manager Parameter Store]
    CW[CloudWatch Logs]
    ECR[Amazon ECR]

    Browser -->|HTTPS / static files| CF
    Browser -->|HTTPS /api/*| CF
    CF -->|origin requests| WebS3
    CF -->|API origin| ALB
    ALB -->|HTTP :3000 /health and API| ECS
    ECS -->|SQL| RDS
    ECS -->|IAM role and signed URLs| UploadS3
    ECS -->|execution role reads secrets| SSM
    ECS --> CW
    GH -->|OIDC role; pushes backend image| ECR
    GH -->|runs migration task and updates service| ECS
    GH -->|syncs frontend files and invalidates cache| WebS3
    ECR -->|image pull| ECS
```

## 2. Request and data flow

The browser downloads the built single-page application from CloudFront. The
CloudFront default behavior serves files from the private frontend S3 origin,
redirecting viewer requests to HTTPS. The `/api/*` cache behavior forwards
requests to the backend ALB and is configured not to cache API responses. The
`/health` behavior also points to the ALB. The ALB target group uses IP targets
because Fargate tasks receive private IP addresses in `awsvpc` network mode.
It checks `GET /health`; the app responds only when it can reach MySQL.

The frontend sends API requests to paths such as `/api/auth/login` and
`/api/files`. The Express API validates requests, checks authentication for
protected operations, and uses MySQL for records and metadata. Uploaded files
are written to S3 using the task role's narrowly scoped permissions. File
downloads use time-limited S3 presigned URLs; the upload bucket does not need
public access.

There are two Fargate tasks behind the ALB. A failed task is removed from
service after failing health checks, and ECS replaces it to maintain the
desired count. Application state is shared in RDS and S3 rather than held on a
particular task. The current authentication rate limit counters are an
exception: they are held in each API process's memory, so each task tracks its
own count.

## 3. AWS resources and setup

The setup scripts create the ECS service and CloudFront distribution, but
several foundational resources must be created first in the AWS console or
with your own infrastructure-as-code. Use one AWS account and region
consistently.

### Prepare foundational resources

1. **VPC and subnets:** use a VPC with at least two subnets in different
   Availability Zones. The deployment script creates public-facing ALB
   resources and configures Fargate tasks with public IP assignment so they can
   pull images and reach AWS APIs. A more locked-down deployment should use
   private task subnets with NAT or VPC endpoints.
2. **RDS MySQL:** create the database and application user. Record its endpoint,
   database name, user, and password. Keep the database private.
3. **S3 upload bucket:** create a bucket for user uploads; enable block-public-
   access and encryption. This is separate from the frontend bucket.
4. **ECR:** create a backend repository and push an initial backend image.
5. **DNS and certificates:** request and validate a CloudFront certificate in
   `us-east-1` for the public website domain. The current CloudFront setup can
   use its default `cloudfront.net` hostname when no custom domain is supplied.

Build and push the initial backend image as described in
[`deploy/ECS-DEPLOYMENT.md`](deploy/ECS-DEPLOYMENT.md). No frontend ECR
repository is needed for routine releases; GitHub Actions builds the frontend
and syncs its `dist/` output to S3. The initial CloudFront setup script does
expect a built frontend Docker image so it can copy the static files from it.

### Create the ECS backend

From a Bash environment with AWS CLI configured, export the variables listed
in [`deploy/ECS-DEPLOYMENT.md`](deploy/ECS-DEPLOYMENT.md), including
`BACKEND_IMAGE`, `DB_HOST`, `DB_USER`, `DB_PASSWORD`, `APP_SECRET`,
`PUBLIC_URL`, `S3_BUCKET`, `VPC_ID`, and two comma-separated `SUBNET_IDS`.
Choose a long, unique `APP_SECRET`; do not commit it or put it in a repository
variable. Run:

```sh
./deploy/aws-create-ecs.sh
```

The script registers a Fargate task definition, creates an ECS cluster and a
service with two tasks, makes an ALB and target group, configures health checks,
creates IAM roles and policies, stores the database password and app secret as
SSM `SecureString` parameters, and creates a CloudWatch log group. The task
definition uses the backend image and starts the database migrations before
starting the API.

The ECS task security group allows inbound TCP port 3000 only from the ALB
security group. The ALB security group allows inbound port 80 from the
internet, and port 443 only if configured with a certificate. The task security
group must also be allowed to make outbound connections to RDS on TCP 3306.
In the RDS security group, add an inbound MySQL rule whose source is the ECS
task security group. Do not use a public IP/CIDR as the database rule.

Wait until both targets are healthy. Record the ECS cluster, service, task
definition family, task security-group ID, and the ALB DNS name. Run the
database seed command only when initializing an empty database: `db/seed.js`
deletes existing data. The one-off task helper is
[`deploy/aws-run-ecs-task.sh`](deploy/aws-run-ecs-task.sh).

### Publish the frontend

Build a frontend image using the repository Dockerfile, then run
[`deploy/aws-create-cloudfront.sh`](deploy/aws-create-cloudfront.sh) with
`FRONTEND_IMAGE`, `API_ALB_DNS`, and optionally `DOMAIN_NAME` and
`CERTIFICATE_ARN`. The script creates a private frontend S3 bucket, uploads
the static files, creates a CloudFront origin access control (OAC), restricts
bucket reads to CloudFront, and creates a distribution with an API origin.
After the distribution is provisioned, add a DNS alias/CNAME from your domain
to the CloudFront domain.

The ACM certificate for a custom CloudFront domain must be in `us-east-1`.
Keep the S3 website bucket private; CloudFront should be its only reader.

## 4. IAM and security boundaries

The ECS **execution role** is used by ECS to pull images, publish container
logs, and retrieve `DB_PASSWORD` and `APP_SECRET` from Parameter Store. Its
SSM permissions should be restricted to the `/${NAME_PREFIX}/*` parameters.
The ECS **task role** is assumed by the application container and grants
`GetObject`, `PutObject`, and `DeleteObject` for objects in the uploads bucket,
plus `ListBucket` on that bucket. It does not need broad S3 access.

The GitHub deployment role is a separate role. GitHub Actions obtains
temporary credentials through OIDC; no long-lived AWS access key should be
stored in GitHub. Its trust relationship should be restricted to this
repository and the `main` branch. Its permissions need to cover pushing the
backend image to its ECR repository, registering/running ECS task definitions
and tasks, updating the ECS service, uploading frontend files to the frontend
bucket, invalidating the CloudFront distribution, and passing only the ECS
execution and task roles (`iam:PassRole`). The repository does not currently
provide a GitHub deployment-role policy or a script to create that role; it
must be configured by the account owner.

Keep all S3 buckets private, encrypt RDS and S3 at rest, and use TLS from the
browser to CloudFront. The current CloudFront script configures the API origin
as HTTP-only, so the CloudFront-to-ALB hop is not TLS protected. To meet a
strict end-to-end-in-transit encryption requirement, configure HTTPS from
CloudFront to the ALB with a matching origin certificate and use
`https-only` for that origin before treating the deployment as production
ready.

## 5. Configuration and secrets

Local development settings are in `backend/.env.example` and
`frontend/.env.example`; copy them to local `.env` files and never commit the
real files. Production settings are passed to ECS as task environment values.
The database password and `APP_SECRET` are stored as SSM `SecureString`
parameters and injected by ECS through the execution role. The app gets S3
access from the task role, not embedded AWS keys.

Authentication limits are configurable through environment variables:

| Variable | Default | Scope |
|---|---:|---|
| `AUTH_LOGIN_RATE_LIMIT` | 10 | Per IP and normalized email |
| `AUTH_RATE_LIMIT_WINDOW_MS` | 900000 ms | Login/password-change window |
| `AUTH_REGISTER_RATE_LIMIT` | 5 | Per client IP |
| `REGISTER_RATE_LIMIT_WINDOW_MS` | 3600000 ms | Registration window |
| `AUTH_PASSWORD_CHANGE_RATE_LIMIT` | 5 | Per authenticated user |

The middleware returns HTTP 429 and rate-limit headers when a limit is exceeded.
Because the current store is process memory, counters are not shared across
the two ECS tasks and reset when a task restarts. A Redis-backed store is a
future improvement if a service-wide limit is required.

## 6. CI and production deployment

`.github/workflows/ci.yml` runs for pushes and pull requests. It installs the
backend and frontend dependencies, runs ESLint for both, and builds the
frontend. It currently does not run an automated test suite.

`.github/workflows/deploy.yml` runs on a push to `main` or manual dispatch. It
assumes the AWS OIDC role, builds and pushes a backend image tagged with the
commit SHA, starts a one-off Fargate task to run database migrations, updates
the ECS service to the new task definition, waits for ECS stability, builds
the frontend, syncs its output to S3, and requests a CloudFront invalidation.
The ECS deployment circuit breaker is enabled so a failed service deployment
can roll back to the prior healthy task definition.

Configure these GitHub repository variables: `AWS_REGION`,
`BACKEND_ECR_REPOSITORY`, `ECS_CLUSTER`, `ECS_SERVICE`,
`ECS_TASK_DEFINITION`, `ECS_SUBNET_IDS`, `ECS_TASK_SECURITY_GROUP`,
`FRONTEND_BUCKET`, and `CLOUDFRONT_DISTRIBUTION_ID`. Configure the
`AWS_DEPLOY_ROLE_ARN` repository secret. Use the actual names/IDs printed or
created during setup. Configure branch protection so `main` accepts changes
through pull requests and requires the CI check to pass.

## 7. Operations and rollback

Check ECS service events and task health in the ECS console; inspect API output
in the `/ecs/dropbox-backend` CloudWatch log group; inspect ALB target health
in EC2 Target Groups; and check RDS connectivity/security-group rules if the
API health check fails. A 429 from an authentication endpoint indicates that
the process-local rate limit was exceeded.

To roll back the backend, update the ECS service to a previous task-definition
revision. CloudFront frontend rollback requires restoring a prior build to S3
and invalidating the distribution. Database migrations must be backward
compatible with the previous application version to make rollback safe.
[`deploy/aws-destroy-ecs.sh`](deploy/aws-destroy-ecs.sh) removes ECS and ALB
resources, but does not delete RDS, S3, ECR, CloudFront, DNS, or ACM resources.
Review and remove retained resources separately to avoid ongoing charges.

## 8. Current scope and trade-offs

This implementation covers the first five suggested CA2 stages: CI checks,
ECS deployment, CloudFront delivery, basic CloudWatch logging, and
authentication rate limiting. It does not implement autoscaling/load tests,
custom metrics dashboards, or alerts. It also does not yet include
infrastructure-as-code for the foundational VPC/RDS resources or a least-
privilege GitHub OIDC deployment role policy. The Fargate tasks currently use
public IPs, and CloudFront-to-ALB traffic currently uses HTTP, as described
above. These are known gaps to address before describing the system as fully
production-hardened.
