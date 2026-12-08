#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
NAME_PREFIX="${NAME_PREFIX:-dropbox}"
AWS="aws --region $REGION"

ALB_NAME="${NAME_PREFIX}-alb"
TARGET_GROUP_NAME="${NAME_PREFIX}-targets"
INSTANCE_SG_NAME="${NAME_PREFIX}-instances-sg"
ALB_SG_NAME="${NAME_PREFIX}-alb-sg"
ROLE_NAME="${NAME_PREFIX}-instance-role"
INSTANCE_PROFILE="${NAME_PREFIX}-instance-profile"

ALB_ARN=$($AWS elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)
if [[ -n "$ALB_ARN" && "$ALB_ARN" != "None" ]]; then
  $AWS elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN"
fi

INSTANCE_IDS=$($AWS ec2 describe-instances \
  --filters "Name=tag:Name,Values=${NAME_PREFIX}-instance-*" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
  --query 'Reservations[].Instances[].InstanceId' --output text)
if [[ -n "$INSTANCE_IDS" ]]; then
  read -r -a IDS <<< "$INSTANCE_IDS"
  $AWS ec2 terminate-instances --instance-ids "${IDS[@]}" >/dev/null
  $AWS ec2 wait instance-terminated --instance-ids "${IDS[@]}"
fi

TARGET_GROUP_ARN=$($AWS elbv2 describe-target-groups --names "$TARGET_GROUP_NAME" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)
if [[ -n "$TARGET_GROUP_ARN" && "$TARGET_GROUP_ARN" != "None" ]]; then
  $AWS elbv2 delete-target-group --target-group-arn "$TARGET_GROUP_ARN"
fi

$AWS iam remove-role-from-instance-profile --instance-profile-name "$INSTANCE_PROFILE" --role-name "$ROLE_NAME" 2>/dev/null || true
$AWS iam delete-instance-profile --instance-profile-name "$INSTANCE_PROFILE" 2>/dev/null || true
for POLICY in "${NAME_PREFIX}-s3-access" "${NAME_PREFIX}-secret-read"; do
  $AWS iam delete-role-policy --role-name "$ROLE_NAME" --policy-name "$POLICY" 2>/dev/null || true
done
$AWS iam detach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore 2>/dev/null || true
$AWS iam detach-role-policy --role-name "$ROLE_NAME" --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPullOnly 2>/dev/null || true
$AWS iam delete-role --role-name "$ROLE_NAME" 2>/dev/null || true

for SG_NAME in "$INSTANCE_SG_NAME" "$ALB_SG_NAME"; do
  SG_ID=$($AWS ec2 describe-security-groups --filters Name=group-name,Values="$SG_NAME" --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)
  if [[ -n "$SG_ID" && "$SG_ID" != "None" ]]; then
    $AWS ec2 delete-security-group --group-id "$SG_ID" 2>/dev/null || true
  fi
done

$AWS ssm delete-parameter --name "/${NAME_PREFIX}/DB_PASSWORD" 2>/dev/null || true
$AWS ssm delete-parameter --name "/${NAME_PREFIX}/APP_SECRET" 2>/dev/null || true

echo "Destroyed $NAME_PREFIX ALB resources."
