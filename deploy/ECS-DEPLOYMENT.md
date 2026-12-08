# ECS Fargate and CloudFront deployment

This is the recommended production topology for CA2:

- ECS Fargate runs the Express backend across two tasks.
- An internet-facing Application Load Balancer sends `/api/*` and `/health` traffic to Fargate.
- RDS MySQL stores application data.
- S3 stores uploaded files.
- Parameter Store SecureString stores `DB_PASSWORD` and `APP_SECRET`.
- CloudFront and private S3 serve the React frontend over HTTPS.
- GitHub Actions checks pull requests and deploys merges to `main`.

## Prerequisites

- A VPC with at least two subnets.
- RDS MySQL reachable from the ECS task security group.
- An S3 bucket for uploads and a separate frontend bucket.
- ECR repositories for the backend and frontend images.
- An ACM certificate for HTTPS.
- AWS CLI, Docker, Bash, and Python 3 on the deployment machine.

## Create RDS, S3, and ECR resources

Create RDS and S3 in the AWS console or infrastructure tool. Push the backend and frontend images to ECR:

```sh
aws ecr get-login-password --region eu-west-1 | docker login --username AWS --password-stdin ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com

docker build -t ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-backend:initial backend
docker push ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-backend:initial

docker build -t ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-frontend:initial frontend
docker push ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-frontend:initial
```

## Create ECS resources

Set these values and run:

```sh
export AWS_REGION=eu-west-1
export NAME_PREFIX=dropbox
export BACKEND_IMAGE=ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-backend:initial
export DB_HOST=<rds-endpoint>
export DB_USER=<database-user>
export DB_PASSWORD='<database-password>'
export DB_NAME=app_db
export DB_PORT=3306
export APP_SECRET='<long-random-secret>'
export PUBLIC_URL=https://app.example.com
export S3_BUCKET=<uploads-bucket-name>
export VPC_ID=<vpc-id>
export SUBNET_IDS=<subnet-a>,<subnet-b>
export CERTIFICATE_ARN=<acm-certificate-arn>

./deploy/aws-create-ecs.sh
```

The script creates the ECS cluster, Fargate service, task roles, ALB, target group, security groups, SecureString parameters, and CloudWatch log group.

## Seed or migrate in a one-off task

After ECS resources exist:

```sh
export ECS_CLUSTER=dropbox-cluster
export ECS_TASK_DEFINITION=dropbox-backend
export ECS_SUBNET_IDS='<subnet-a>,<subnet-b>'
export ECS_TASK_SECURITY_GROUP=<ecs-task-security-group-id>

./deploy/aws-run-ecs-task.sh db/migrate.js
./deploy/aws-run-ecs-task.sh db/seed.js
```

The seed command must be run only for an intentionally disposable environment or initial setup.

## Create the CloudFront frontend

```sh
export API_ALB_DNS=<backend-alb-dns-name>
export FRONTEND_IMAGE=ACCOUNT_ID.dkr.ecr.eu-west-1.amazonaws.com/dropbox-frontend:initial
export DOMAIN_NAME=app.example.com
export CERTIFICATE_ARN=<cloudfront-certificate-arn>

./deploy/aws-create-cloudfront.sh
```

The certificate for CloudFront must be in `us-east-1`. Create the DNS CNAME/Alias record after CloudFront returns the distribution domain.

## Authentication rate limiting

The backend applies process-local limits to authentication endpoints:

- Login: 10 attempts per 15 minutes, keyed by client IP and email address.
- Registration: 5 attempts per hour per IP address.
- Password change: 5 attempts per 15 minutes per authenticated user.

The limits return HTTP `429` with a standard `Retry-After` header and JSON error response. The values can be changed with environment variables in `.env.example`.

The first implementation uses the package's memory store. ECS runs multiple tasks, so limits are enforced independently per task. Shared Redis-based limiting may be added in a later production hardening stage.

## GitHub Actions configuration

Add these repository variables:

- `AWS_REGION`
- `BACKEND_ECR_REPOSITORY`
- `ECS_CLUSTER`
- `ECS_SERVICE`
- `ECS_TASK_DEFINITION`
- `ECS_SUBNET_IDS`
- `ECS_TASK_SECURITY_GROUP`
- `FRONTEND_BUCKET`
- `CLOUDFRONT_DISTRIBUTION_ID`

Add this repository secret:

- `AWS_DEPLOY_ROLE_ARN`

The deploy workflow is in `.github/workflows/deploy.yml`. It assumes the AWS deployment role with OIDC, migrates the database, deploys the backend with a circuit breaker, syncs the frontend to S3, and invalidates CloudFront.

## Rollback

ECS supports rollback automatically when the deployment circuit breaker is enabled. For an explicit rollback:

```sh
aws ecs update-service --cluster dropbox-cluster --service dropbox-backend --task-definition <previous-task-definition-arn> --force-new-deployment
```

Frontend rollback can use an earlier Git commit or restore an earlier S3 object set and create a CloudFront invalidation. Database migrations must remain backward-compatible when rapid rollback is required.

## Tear down

```sh
./deploy/aws-destroy-ecs.sh
```

This removes ECS and ALB resources. RDS, S3, ECR, CloudFront, DNS, and ACM resources must be removed separately.
