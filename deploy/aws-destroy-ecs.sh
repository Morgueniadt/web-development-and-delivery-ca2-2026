#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
NAME_PREFIX="${NAME_PREFIX:-dropbox}"
AWS="aws --region $REGION"

$AWS ecs update-service --cluster "${NAME_PREFIX}-cluster" --service "${NAME_PREFIX}-backend" --desired-count 0 >/dev/null 2>&1 || true
$AWS ecs delete-service --cluster "${NAME_PREFIX}-cluster" --service "${NAME_PREFIX}-backend" --force >/dev/null 2>&1 || true
$AWS ecs delete-cluster --cluster "${NAME_PREFIX}-cluster" >/dev/null 2>&1 || true

for ALB_NAME in "${NAME_PREFIX}-ecs-alb"; do
  ALB_ARN=$($AWS elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)
  if [[ -n "$ALB_ARN" && "$ALB_ARN" != "None" ]]; then
    $AWS elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN"
  fi
done
sleep 5

TG_ARN=$($AWS elbv2 describe-target-groups --names "${NAME_PREFIX}-ecs-targets" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)
if [[ -n "$TG_ARN" && "$TG_ARN" != "None" ]]; then
  $AWS elbv2 delete-target-group --target-group-arn "$TG_ARN"
fi

for SG_NAME in "${NAME_PREFIX}-ecs-tasks-sg" "${NAME_PREFIX}-alb-sg"; do
  SG_ID=$($AWS ec2 describe-security-groups --filters Name=group-name,Values="$SG_NAME" --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)
  if [[ -n "$SG_ID" && "$SG_ID" != "None" ]]; then
    $AWS ec2 delete-security-group --group-id "$SG_ID" 2>/dev/null || true
  fi
done

for ROLE in "${NAME_PREFIX}-ecs-execution-role" "${NAME_PREFIX}-ecs-task-role"; do
  $AWS iam list-role-policies --role-name "$ROLE" --query 'PolicyNames' --output text 2>/dev/null | tr '\t' '\n' | while read -r policy; do
    [[ -n "$policy" ]] && $AWS iam delete-role-policy --role-name "$ROLE" --policy-name "$policy"
  done
  $AWS iam list-attached-role-policies --role-name "$ROLE" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null | tr '\t' '\n' | while read -r policy; do
    [[ -n "$policy" ]] && $AWS iam detach-role-policy --role-name "$ROLE" --policy-arn "$policy"
  done
  $AWS iam delete-role --role-name "$ROLE" 2>/dev/null || true
done

$AWS ssm delete-parameter --name "/${NAME_PREFIX}/DB_PASSWORD" 2>/dev/null || true
$AWS ssm delete-parameter --name "/${NAME_PREFIX}/APP_SECRET" 2>/dev/null || true
$AWS logs delete-log-group --log-group-name "/ecs/${NAME_PREFIX}-backend" 2>/dev/null || true

echo "Destroyed $NAME_PREFIX ECS resources."
