#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
NAME_PREFIX="${NAME_PREFIX:-dropbox}"
BACKEND_IMAGE="${BACKEND_IMAGE:"637901817106.dkr.ecr.eu-west-1.amazonaws.com/dropbox-backend:initial"}"
FRONTEND_IMAGE="${FRONTEND_IMAGE:"637901817106.dkr.ecr.eu-west-1.amazonaws.com/dropbox-frontend:initial"}"
DB_HOST="${DB_HOST:"app-db.c3ekm4kgik5g.eu-west-1.rds.amazonaws.com"}"
DB_USER="${DB_USER:"admin"}"
DB_PASSWORD="${DB_PASSWORD:?Set DB_PASSWORD}"
DB_NAME="${DB_NAME:-app_db}"
DB_PORT="${DB_PORT:-3306}"
APP_SECRET="${APP_SECRET:?Set APP_SECRET to a strong random secret}"
API_URL="${API_URL:?Set API_URL to the public API origin}"
CORS_ORIGIN="${CORS_ORIGIN:?Set CORS_ORIGIN to the public frontend origin}"
S3_BUCKET="${S3_BUCKET:?Set S3_BUCKET}"
MAX_UPLOAD_MB="${MAX_UPLOAD_MB:-50}"
CERTIFICATE_ARN="${CERTIFICATE_ARN:-}"

require() { command -v "$1" >/dev/null || { echo "Missing required command: $1" >&2; exit 1; }; }
require aws
require base64

AWS="aws --region $REGION"
VPC_ID=$($AWS ec2 describe-vpcs --filters Name=is-default,Values=true --query 'Vpcs[0].VpcId' --output text)
SUBNET_IDS=$($AWS ec2 describe-subnets --filters Name=vpc-id,Values="$VPC_ID" --query 'Subnets[?MapPublicIpOnLaunch==`true`].[SubnetId]' --output text)
SUBNET_ARRAY=()
ZONE_ARRAY=" "
for subnet in $SUBNET_IDS; do
  zone=$($AWS ec2 describe-subnets --subnet-ids "$subnet" --query 'Subnets[0].AvailabilityZone' --output text)
  if [[ "$ZONE_ARRAY" != *" $zone "* ]]; then
    SUBNET_ARRAY+=("$subnet")
    ZONE_ARRAY+="$zone "
  fi
  if ((${#SUBNET_ARRAY[@]} == 2)); then
    break
  fi
done
if ((${#SUBNET_ARRAY[@]} < 2)); then
  echo "The default VPC needs at least two public subnets in different Availability Zones." >&2
  exit 1
fi

AMI_ID=$($AWS ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query 'Parameter.Value' --output text)

INSTANCE_SG_NAME="${NAME_PREFIX}-instances-sg"
ALB_SG_NAME="${NAME_PREFIX}-alb-sg"

INSTANCE_SG_ID=$($AWS ec2 create-security-group --group-name "$INSTANCE_SG_NAME" --description "Dropbox EC2 instances" --vpc-id "$VPC_ID" --query 'GroupId' --output text)
ALB_SG_ID=$($AWS ec2 create-security-group --group-name "$ALB_SG_NAME" --description "Dropbox application load balancer" --vpc-id "$VPC_ID" --query 'GroupId' --output text)

$AWS ec2 authorize-security-group-ingress --group-id "$ALB_SG_ID" --protocol tcp --port 80 --cidr 0.0.0.0/0
if [[ -n "$CERTIFICATE_ARN" ]]; then
  $AWS ec2 authorize-security-group-ingress --group-id "$ALB_SG_ID" --protocol tcp --port 443 --cidr 0.0.0.0/0
fi

ROLE_NAME="${NAME_PREFIX}-instance-role"
cat > /tmp/${NAME_PREFIX}-trust-policy.json <<'JSON'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}
JSON
$AWS iam create-role --role-name "$ROLE_NAME" --assume-role-policy-document file:///tmp/${NAME_PREFIX}-trust-policy.json >/dev/null
$AWS iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
$AWS iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly

cat > /tmp/${NAME_PREFIX}-s3-policy.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject"],"Resource":"arn:aws:s3:::${S3_BUCKET}/*"},{"Effect":"Allow","Action":["s3:ListBucket"],"Resource":"arn:aws:s3:::${S3_BUCKET}"}]}
JSON
$AWS iam put-role-policy --role-name "$ROLE_NAME" --policy-name "${NAME_PREFIX}-s3-access" --policy-document file:///tmp/${NAME_PREFIX}-s3-policy.json

cat > /tmp/${NAME_PREFIX}-ssm-policy.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Action":["ssm:GetParameter","ssm:GetParameters"],"Resource":"arn:aws:ssm:${REGION}:*:parameter/${NAME_PREFIX}/*"}]}
JSON
$AWS iam put-role-policy --role-name "$ROLE_NAME" --policy-name "${NAME_PREFIX}-secret-read" --policy-document file:///tmp/${NAME_PREFIX}-ssm-policy.json

$AWS ssm put-parameter --name "/${NAME_PREFIX}/DB_PASSWORD" --type SecureString --value "$DB_PASSWORD" --overwrite >/dev/null
$AWS ssm put-parameter --name "/${NAME_PREFIX}/APP_SECRET" --type SecureString --value "$APP_SECRET" --overwrite >/dev/null

INSTANCE_PROFILE="${NAME_PREFIX}-instance-profile"
$AWS iam create-instance-profile --instance-profile-name "$INSTANCE_PROFILE" >/dev/null
$AWS iam add-role-to-instance-profile --instance-profile-name "$INSTANCE_PROFILE" --role-name "$ROLE_NAME"
sleep 10

COMPOSE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/docker-compose.prod.yml"
COMPOSE_CONTENT=$(cat "$COMPOSE_FILE" | base64 -w0)

cat > /tmp/${NAME_PREFIX}-env <<EOF
BACKEND_IMAGE=$BACKEND_IMAGE
FRONTEND_IMAGE=$FRONTEND_IMAGE
DB_HOST=$DB_HOST
DB_PORT=$DB_PORT
DB_USER=$DB_USER
DB_NAME=$DB_NAME
API_URL=$API_URL
CORS_ORIGIN=$CORS_ORIGIN
STORAGE_DRIVER=s3
S3_BUCKET=$S3_BUCKET
AWS_REGION=$REGION
MAX_UPLOAD_MB=$MAX_UPLOAD_MB
EOF
ENV_CONTENT=$(cat /tmp/${NAME_PREFIX}-env | base64 -w0)

cat > /tmp/${NAME_PREFIX}-user-data.sh <<EOF
#!/bin/bash
set -e
REGION='$REGION'
NAME_PREFIX='$NAME_PREFIX'
until dnf install -y docker docker-compose-plugin; do sleep 5; done
until dnf install -y awscli2; do
  if dnf install -y aws-cli; then break; fi
  if dnf install -y awscli; then break; fi
  sleep 5
done
systemctl enable --now docker
mkdir -p /opt/dropbox
printf '%s' '$COMPOSE_CONTENT' | base64 -d > /opt/dropbox/docker-compose.yml
printf '%s' '$ENV_CONTENT' | base64 -d > /opt/dropbox/.env
DB_PASSWORD=\$(aws ssm get-parameter --region "\$REGION" --name "/\${NAME_PREFIX}/DB_PASSWORD" --with-decryption --query 'Parameter.Value' --output text)
APP_SECRET=\$(aws ssm get-parameter --region "\$REGION" --name "/\${NAME_PREFIX}/APP_SECRET" --with-decryption --query 'Parameter.Value' --output text)
printf '\nDB_PASSWORD=%s\nAPP_SECRET=%s\n' "\$DB_PASSWORD" "\$APP_SECRET" >> /opt/dropbox/.env
cd /opt/dropbox
docker compose pull
docker compose up -d --remove-orphans
EOF

INSTANCE_IDS=()
for index in 1 2; do
  INSTANCE_ID=$($AWS ec2 run-instances \
    --image-id "$AMI_ID" \
    --instance-type t3.micro \
    --iam-instance-profile Name="$INSTANCE_PROFILE" \
    --security-group-ids "$INSTANCE_SG_ID" \
    --subnet-id "${SUBNET_ARRAY[$((index-1))]}" \
    --user-data file:///tmp/${NAME_PREFIX}-user-data.sh \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${NAME_PREFIX}-instance-${index}}]" \
    --query 'Instances[0].InstanceId' --output text)
  INSTANCE_IDS+=("$INSTANCE_ID")
done

$AWS ec2 wait instance-running --instance-ids "${INSTANCE_IDS[@]}"

$AWS ec2 authorize-security-group-ingress --group-id "$INSTANCE_SG_ID" --protocol tcp --port 80 --source-group "$ALB_SG_ID"

TARGET_GROUP_NAME="${NAME_PREFIX}-targets"
TARGET_GROUP_ARN=$($AWS elbv2 create-target-group \
  --name "$TARGET_GROUP_NAME" --protocol HTTP --port 80 --vpc-id "$VPC_ID" \
  --target-type instance --health-check-path /health --health-check-interval-seconds 10 \
  --healthy-threshold-count 2 --unhealthy-threshold-count 2 \
  --query 'TargetGroups[0].TargetGroupArn' --output text)

$AWS elbv2 register-targets --target-group-arn "$TARGET_GROUP_ARN" --targets $(printf 'Id=%s ' "${INSTANCE_IDS[@]}")

ALB_NAME="${NAME_PREFIX}-alb"
ALB_ARN=$($AWS elbv2 create-load-balancer --name "$ALB_NAME" --scheme internet-facing --type application \
  --subnets "${SUBNET_ARRAY[@]}" --security-groups "$ALB_SG_ID" \
  --query 'LoadBalancers[0].LoadBalancerArn' --output text)

if [[ -n "$CERTIFICATE_ARN" ]]; then
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTP --port 80 --default-actions Type=redirect,RedirectConfig='{Protocol=HTTPS,Port=443,StatusCode=HTTP_301}' >/dev/null
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTPS --port 443 --certificates CertificateArn="$CERTIFICATE_ARN" --default-actions Type=forward,TargetGroupArn="$TARGET_GROUP_ARN" >/dev/null
else
  $AWS elbv2 create-listener --load-balancer-arn "$ALB_ARN" --protocol HTTP --port 80 --default-actions Type=forward,TargetGroupArn="$TARGET_GROUP_ARN" >/dev/null
fi

ALB_DNS=$($AWS elbv2 describe-load-balancers --load-balancer-arns "$ALB_ARN" --query 'LoadBalancers[0].DNSName' --output text)

echo "Load balancer: $ALB_DNS"
echo "Instance IDs: ${INSTANCE_IDS[*]}"
echo "Target group: $TARGET_GROUP_ARN"

