#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
CLUSTER="${ECS_CLUSTER:?Set ECS_CLUSTER}"
TASK_DEFINITION="${ECS_TASK_DEFINITION:?Set ECS_TASK_DEFINITION}"
SUBNETS="${ECS_SUBNET_IDS:?Set ECS_SUBNET_IDS as comma-separated subnet IDs}"
SECURITY_GROUP="${ECS_TASK_SECURITY_GROUP:?Set ECS_TASK_SECURITY_GROUP}"
COMMAND="${1:?Usage: aws-run-ecs-task.sh <node-script>}"

aws ecs run-task \
  --region "$REGION" \
  --cluster "$CLUSTER" \
  --task-definition "$TASK_DEFINITION" \
  --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SECURITY_GROUP],assignPublicIp=ENABLED}" \
  --overrides "{\"containerOverrides\":[{\"name\":\"backend\",\"command\":[\"node\",\"$COMMAND\"]}]}" \
  --query 'tasks[0].taskArn' \
  --output text
