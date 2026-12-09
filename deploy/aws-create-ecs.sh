#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
NAME_PREFIX="${NAME_PREFIX:-dropbox}"
BACKEND_IMAGE="${BACKEND_IMAGE:?Set BACKEND_IMAGE}"
DB_HOST="${DB_HOST:"app-db.c3ekm4kgik5g.eu-west-1.rds.amazonaws.com"}"
DB_USER="${DB_USER:"admin"}"
DB_PASSWORD="${DB_PASSWORD:?Set DB_PASSWORD}"
DB_NAME="${DB_NAME:-app_db}"
DB_PORT="${DB_PORT:-3306}"
APP_SECRET="${APP_SECRET:?Set APP_SECRET}"
PUBLIC_URL="${PUBLIC_URL:?Set PUBLIC_URL, for example https://app.example.com}"
S3_BUCKET="${S3_BUCKET:?Set S3_BUCKET to your uploads bucket name}"
VPC_ID="${VPC_ID:?Set VPC_ID to the VPC ID containing ECS and RDS}"
SUBNET_IDS="${SUBNET_IDS:?Set two comma-separated subnet IDs}"
CERTIFICATE_ARN="${CERTIFICATE_ARN:-}"

if [[ "$DB_HOST" =~ [[:space:]] ]]; then
  echo "DB_HOST must be an RDS endpoint hostname without whitespace." >&2
  exit 1
fi

AWS="aws --region $REGION"
CLUSTER_NAME="${NAME_PREFIX}-cluster"
SERVICE_NAME="${NAME_PREFIX}-backend"
TASK_FAMILY="${NAME_PREFIX}-backend"
CONTAINER_NAME="backend"

$AWS ecs create-cluster --cluster-name "$CLUSTER_NAME" >/dev/null
$AWS logs create-log-group --log-group-name "/ecs/$TASK_FAMILY" 2>/dev/null || true

cat > /tmp/${NAME_PREFIX}-trust-policy.json <<'JSON'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ecs-tasks.amazonaws.com"},"Action":"sts:AssumeRole"}]}
JSON

for role in "${NAME_PREFIX}-ecs-execution-role" "${NAME_PREFIX}-ecs-task-role"; do
  $AWS iam create-role --role-name "$role" --assume-role-policy-document file:///tmp/${NAME_PREFIX}-trust-policy.json >/dev/null 2>&1 || true
done

EXECUTION_ROLE="${NAME_PREFIX}-ecs-execution-role"
TASK_ROLE="${NAME_PREFIX}-ecs-task-role"
$AWS iam attach-role-policy --role-name "$EXECUTION_ROLE" --policy-arn arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy

cat > /tmp/${NAME_PREFIX}-execution-policy.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["ssm:GetParameters","ssm:GetParameter","kms:Decrypt"],"Resource":["arn:aws:ssm:${REGION}:*:parameter/${NAME_PREFIX}/*","arn:aws:kms:${REGION}:*:alias/aws/ssm"]}]}
JSON
$AWS iam put-role-policy --role-name "$EXECUTION_ROLE" --policy-name "${NAME_PREFIX}-parameter-store" --policy-document file:///tmp/${NAME_PREFIX}-execution-policy.json

cat > /tmp/${NAME_PREFIX}-task-policy.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject"],"Resource":"arn:aws:s3:::${S3_BUCKET}/*"},{"Effect":"Allow","Action":"s3:ListBucket","Resource":"arn:aws:s3:::${S3_BUCKET}"}]}
JSON
$AWS iam put-role-policy --role-name "$TASK_ROLE" --policy-name "${NAME_PREFIX}-s3-access" --policy-document file:///tmp/${NAME_PREFIX}-task-policy.json

$AWS ssm put-parameter --name "/${NAME_PREFIX}/DB_PASSWORD" --type SecureString --value "$DB_PASSWORD" --overwrite >/dev/null
$AWS ssm put-parameter --name "/${NAME_PREFIX}/APP_SECRET" --type SecureString --value "$APP_SECRET" --overwrite >/dev/null

EXECUTION_ROLE_ARN=$($AWS iam get-role --role-name "$EXECUTION_ROLE" --query 'Role.Arn' --output text)
TASK_ROLE_ARN=$($AWS iam get-role --role-name "$TASK_ROLE" --query 'Role.Arn' --output text)

ACCOUNT_ID=$($AWS sts get-caller-identity --query Account --output text)

TASK_DEFINITION_FILE="/tmp/${NAME_PREFIX}-task-definition.json"
TASK_FAMILY="$TASK_FAMILY" \
CONTAINER_NAME="$CONTAINER_NAME" \
BACKEND_IMAGE="$BACKEND_IMAGE" \
EXECUTION_ROLE_ARN="$EXECUTION_ROLE_ARN" \
TASK_ROLE_ARN="$TASK_ROLE_ARN" \
DB_HOST="$DB_HOST" \
DB_PORT="$DB_PORT" \
DB_USER="$DB_USER" \
DB_NAME="$DB_NAME" \
PUBLIC_URL="$PUBLIC_URL" \
S3_BUCKET="$S3_BUCKET" \
REGION="$REGION" \
ACCOUNT_ID="$ACCOUNT_ID" \
NAME_PREFIX="$NAME_PREFIX" \
python3 - "$TASK_DEFINITION_FILE" <<'PY'
import json
import os
import sys

db_host = os.environ["DB_HOST"]
if any(character.isspace() or ord(character) < 32 for character in db_host):
    raise SystemExit("DB_HOST must be an RDS endpoint hostname without whitespace")

task_family = os.environ["TASK_FAMILY"]
region = os.environ["REGION"]
account_id = os.environ["ACCOUNT_ID"]
name_prefix = os.environ["NAME_PREFIX"]

definition = {
    "family": task_family,
    "networkMode": "awsvpc",
    "requiresCompatibilities": ["FARGATE"],
    "cpu": "512",
    "memory": "1024",
    "executionRoleArn": os.environ["EXECUTION_ROLE_ARN"],
    "taskRoleArn": os.environ["TASK_ROLE_ARN"],
    "containerDefinitions": [
        {
            "name": os.environ["CONTAINER_NAME"],
            "image": os.environ["BACKEND_IMAGE"],
            "essential": True,
            "portMappings": [{"containerPort": 3000, "protocol": "tcp"}],
            "command": ["sh", "-c", "node db/migrate.js && node src/server.js"],
            "environment": [
                {"name": "NODE_ENV", "value": "production"},
                {"name": "PORT", "value": "3000"},
                {"name": "DB_HOST", "value": db_host},
                {"name": "DB_PORT", "value": os.environ["DB_PORT"]},
                {"name": "DB_USER", "value": os.environ["DB_USER"]},
                {"name": "DB_NAME", "value": os.environ["DB_NAME"]},
                {"name": "API_URL", "value": os.environ["PUBLIC_URL"]},
                {"name": "CORS_ORIGIN", "value": os.environ["PUBLIC_URL"]},
                {"name": "STORAGE_DRIVER", "value": "s3"},
                {"name": "S3_BUCKET", "value": os.environ["S3_BUCKET"]},
                {"name": "AWS_REGION", "value": region},
                {"name": "AUTH_RATE_LIMIT_WINDOW_MS", "value": "900000"},
                {"name": "AUTH_LOGIN_RATE_LIMIT", "value": "10"},
                {"name": "AUTH_REGISTER_RATE_LIMIT", "value": "5"},
                {"name": "AUTH_PASSWORD_CHANGE_RATE_LIMIT", "value": "5"},
                {"name": "REGISTER_RATE_LIMIT_WINDOW_MS", "value": "3600000"},
            ],
            "secrets": [
                {
                    "name": "DB_PASSWORD",
                    "valueFrom": f"arn:aws:ssm:{region}:{account_id}:parameter/{name_prefix}/DB_PASSWORD",
                },
                {
                    "name": "APP_SECRET",
                    "valueFrom": f"arn:aws:ssm:{region}:{account_id}:parameter/{name_prefix}/APP_SECRET",
                },
            ],
            "healthCheck": {
                "command": [
                    "CMD-SHELL",
                    "wget -qO- http://localhost:3000/health >/dev/null || exit 1",
                ],
                "interval": 30,
                "timeout": 5,
                "retries": 3,
                "startPeriod": 30,
            },
            "logConfiguration": {
                "logDriver": "awslogs",
                "options": {
                    "awslogs-group": f"/ecs/{task_family}",
                    "awslogs-region": region,
                    "awslogs-stream-prefix": "ecs",
                },
            },
        }
    ],
}

with open(sys.argv[1], "w", encoding="utf-8") as task_file:
    json.dump(definition, task_file)
PY

TASK_DEF_ARN=$($AWS ecs register-task-definition --cli-input-json "file://${TASK_DEFINITION_FILE}" --query 'taskDefinition.taskDefinitionArn' --output text)

ALB_SG_NAME="${NAME_PREFIX}-alb-sg"
TASK_SG_NAME="${NAME_PREFIX}-ecs-tasks-sg"
ALB_SG_ID=$($AWS ec2 create-security-group --group-name "$ALB_SG_NAME" --description "Dropbox ECS ALB" --vpc-id "$VPC_ID" --query 'GroupId' --output text 2>/dev/null || $AWS ec2 describe-security-groups --filters Name=group-name,Values="$ALB_SG_NAME" --query 'SecurityGroups[0].GroupId' --output text)
TASK_SG_ID=$($AWS ec2 create-security-group --group-name "$TASK_SG_NAME" --description "Dropbox ECS tasks" --vpc-id "$VPC_ID" --query 'GroupId' --output text 2>/dev/null || $AWS ec2 describe-security-groups --filters Name=group-name,Values="$TASK_SG_NAME" --query 'SecurityGroups[0].GroupId' --output text)

$AWS ec2 authorize-security-group-ingress --group-id "$ALB_SG_ID" --protocol tcp --port 80 --cidr 0.0.0.0/0 2>/dev/null || true
if [[ -n "$CERTIFICATE_ARN" ]]; then
  $AWS ec2 authorize-security-group-ingress --group-id "$ALB_SG_ID" --protocol tcp --port 443 --cidr 0.0.0.0/0 2>/dev/null || true
fi
$AWS ec2 authorize-security-group-ingress --group-id "$TASK_SG_ID" --protocol tcp --port 3000 --source-group "$ALB_SG_ID" 2>/dev/null || true

IFS=',' read -r -a SUBNET_ARRAY <<< "$SUBNET_IDS"
TARGET_GROUP_ARN=$($AWS elbv2 create-target-group --name "${NAME_PREFIX}-ecs-targets" --protocol HTTP --port 3000 --vpc-id "$VPC_ID" --target-type ip --health-check-path /health --health-check-interval-seconds 10 --healthy-threshold-count 2 --unhealthy-threshold-count 2 --query 'TargetGroups[0].TargetGroupArn' --output text)
ALB_ARN=$($AWS elbv2 create-load-balancer --name "${NAME_PREFIX}-ecs-alb" --scheme internet-facing --type application --subnets "${SUBNET_ARRAY[@]}" --security-groups "$ALB_SG_ID" --query 'LoadBalancers[0].LoadBalancerArn' --output text)

if [[ -n "$CERTIFICATE_ARN" ]]; then
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTP --port 80 --default-actions Type=redirect,RedirectConfig='{Protocol=HTTPS,Port=443,StatusCode=HTTP_301}' >/dev/null
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTPS --port 443 --certificates CertificateArn="$CERTIFICATE_ARN" --default-actions Type=forward,TargetGroupArn="$TARGET_GROUP_ARN" >/dev/null
else
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTP --port 80 --default-actions Type=forward,TargetGroupArn="$TARGET_GROUP_ARN" >/dev/null
fi

NETWORK_CONFIG="awsvpcConfiguration={subnets=[$SUBNET_IDS],securityGroups=[$TASK_SG_ID],assignPublicIp=ENABLED}"
$AWS ecs create-service --cluster "$CLUSTER_NAME" --service-name "$SERVICE_NAME" --task-definition "$TASK_DEF_ARN" --desired-count 2 --launch-type FARGATE --network-configuration "$NETWORK_CONFIG" --load-balancers "targetGroupArn=$TARGET_GROUP_ARN,containerName=$CONTAINER_NAME,containerPort=3000" --deployment-configuration "deploymentCircuitBreaker={enable=true,rollback=true}" --deployment-controller "type=ECS" >/dev/null

ALB_DNS=$($AWS elbv2 describe-load-balancers --load-balancer-arns "$ALB_ARN" --query 'LoadBalancers[0].DNSName' --output text)
echo "Cluster: $CLUSTER_NAME"
echo "Service: $SERVICE_NAME"
echo "Backend ALB: $ALB_DNS"
echo "Task definition: $TASK_DEF_ARN"
