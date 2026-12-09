#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
CLUSTER="${ECS_CLUSTER:?Set ECS_CLUSTER}"
TASK_DEFINITION="${ECS_TASK_DEFINITION:?Set ECS_TASK_DEFINITION}"
SUBNETS="${ECS_SUBNET_IDS:?Set ECS_SUBNET_IDS as comma-separated subnet IDs}"
SECURITY_GROUP="${ECS_TASK_SECURITY_GROUP:?Set ECS_TASK_SECURITY_GROUP}"
COMMAND="${1:?Usage: aws-run-ecs-task.sh <node-script>}"

TASK_ARN=$(aws ecs run-task \
  --region "$REGION" \
  --cluster "$CLUSTER" \
  --task-definition "$TASK_DEFINITION" \
  --launch-type FARGATE \
  --network-configuration "awsvpcConfiguration={subnets=[$SUBNETS],securityGroups=[$SECURITY_GROUP],assignPublicIp=ENABLED}" \
  --overrides "{\"containerOverrides\":[{\"name\":\"backend\",\"command\":[\"node\",\"$COMMAND\"]}]}" \
  --query 'tasks[0].taskArn' \
  --output text)

if [[ -z "$TASK_ARN" || "$TASK_ARN" == "None" ]]; then
  echo "ECS did not start the task. Check the cluster, task definition, and task networking." >&2
  exit 1
fi

echo "Started task: $TASK_ARN"
aws ecs wait tasks-stopped --region "$REGION" --cluster "$CLUSTER" --tasks "$TASK_ARN"
EXIT_CODE=$(aws ecs describe-tasks \
  --region "$REGION" \
  --cluster "$CLUSTER" \
  --tasks "$TASK_ARN" \
  --query 'tasks[0].containers[0].exitCode' \
  --output text)

if [[ "$EXIT_CODE" != "0" ]]; then
  echo "Task exited with code $EXIT_CODE" >&2
  exit 1
fi

echo "Task completed successfully."
