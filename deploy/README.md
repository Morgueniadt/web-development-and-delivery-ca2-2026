# AWS load-balanced deployment

This deployment runs the React frontend and Express API as containers on two EC2 instances behind an Application Load Balancer (ALB). Application data is stored in RDS MySQL and uploaded files are stored in S3.

## Prerequisites

- AWS CLI configured for the target account
- Permission to create EC2, ELB, IAM, and security-group resources
- An RDS MySQL endpoint reachable from the EC2 instances
- An S3 bucket for uploaded files
- Backend and frontend container images in a registry reachable by EC2
- For HTTPS: an ACM certificate in the target region and a DNS record for the application

## Build and publish images

```sh
aws ecr get-login-password --region eu-west-1 | docker login --username AWS --password-stdin <account-id>.dkr.ecr.eu-west-1.amazonaws.com

docker build -t <backend-image>:<tag> backend
docker push <backend-image>:<tag>

docker build -t <frontend-image>:<tag> frontend
docker push <frontend-image>:<tag>
```

## Create resources

Set production values and run the script:

```sh
export AWS_REGION=eu-west-1
export BACKEND_IMAGE=<backend-image>:<tag>
export FRONTEND_IMAGE=<frontend-image>:<tag>
export DB_HOST=<rds-endpoint>
export DB_USER=<database-user>
export DB_PASSWORD=<database-password>
export DB_NAME=app_db
export DB_PORT=3306
export APP_SECRET='<long-random-secret>'
export API_URL=https://app.example.com
export CORS_ORIGIN=https://app.example.com
export S3_BUCKET=<bucket-name>
# Optional: set for HTTPS
export CERTIFICATE_ARN=<acm-certificate-arn>

./deploy/aws-create-load-balancer.sh
```

The script creates:

- `dropbox-instance-1` and `dropbox-instance-2` in public subnets
- `dropbox-instances-sg`, allowing inbound HTTP only from `dropbox-alb-sg`
- `dropbox-alb-sg`, allowing inbound HTTP and optional HTTPS
- `dropbox-targets`, checking `GET /health` every 10 seconds
- `dropbox-alb` as an internet-facing Application Load Balancer
- `dropbox-instance-role` with SSM, ECR pull, parameter-store secret read, and bucket-scoped S3 permissions

The instances run Docker Compose, migrate the database, and start the containers. The database password and application secret are stored as SecureString parameters under `/{NAME_PREFIX}/` and fetched by EC2 at boot through its instance role. The frontend Nginx proxy serves `/` and forwards `/api/` and `/health` to the backend container.

## Verify

Wait for both targets to become `Healthy`, then open the load balancer DNS name. For HTTPS, point the public domain at the ALB DNS name and open the domain.

Refresh several times to confirm requests can move between instances. For this state model, database and S3 state remain shared, so no instance owns application state.

## Enable sticky sessions

In the EC2 console, open the `dropbox-targets` target group, use **Attributes > Edit**, enable stickiness, set a duration, and save. Sticky sessions do not make the app stateless: data must remain in RDS/S3 so it survives instance failure or replacement.

## Roll back

Publish a known-good image tag, then replace or update the running containers on the instances through SSM or your registry deployment automation. Repeatedly running the create script will try to create duplicate named resources, so use it for a fresh environment and use container replacement for in-place rollback. The database migration command runs before each backend starts, so migrations must remain backward-compatible during a rollback.

## Tear down

```sh
./deploy/aws-destroy-load-balancer.sh
```

The destroy script removes only the EC2, ALB, target group, IAM, and security-group resources. It does not delete RDS or S3.
