#!/usr/bin/env bash
set -euo pipefail

REGION="${AWS_REGION:-eu-west-1}"
NAME_PREFIX="${NAME_PREFIX:-dropbox}"
FRONTEND_IMAGE="${FRONTEND_IMAGE:?Set FRONTEND_IMAGE to the local frontend image tag}"
API_ALB_DNS="${API_ALB_DNS:?Set API_ALB_DNS to the ECS load balancer DNS name}"
DOMAIN_NAME="${DOMAIN_NAME:-}"
CERTIFICATE_ARN="${CERTIFICATE_ARN:-}"

require() { command -v "$1" >/dev/null || { echo "Missing required command: $1" >&2; exit 1; }; }
require aws
require docker
require base64

AWS="aws --region $REGION"
ACCOUNT_ID=$($AWS sts get-caller-identity --query Account --output text)
BUCKET="${NAME_PREFIX}-frontend-${ACCOUNT_ID}"

$AWS s3api create-bucket --bucket "$BUCKET" --region "$REGION" $([[ "$REGION" == "eu-west-1" ]] || echo "--create-bucket-configuration LocationConstraint=$REGION") >/dev/null 2>&1 || true
$AWS s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

rm -rf /tmp/${NAME_PREFIX}-frontend-build
mkdir -p /tmp/${NAME_PREFIX}-frontend-build
CID=$(docker create "$FRONTEND_IMAGE")
docker cp "$CID:/usr/share/nginx/html/." /tmp/${NAME_PREFIX}-frontend-build
docker rm "$CID" >/dev/null
$AWS s3 sync /tmp/${NAME_PREFIX}-frontend-build s3://"$BUCKET" --delete

OAC_ID=$(aws --region eu-west-1 cloudfront create-origin-access-control --origin-access-control-config '{"Name":"'"$NAME_PREFIX"'-oac","Description":"Private S3 frontend origin","SigningProtocol":"sigv4","SigningBehavior":"always","OriginAccessControlOriginType":"s3"}' --query 'OriginAccessControl.Id' --output text 2>/dev/null || true)

cat > /tmp/${NAME_PREFIX}-cloudfront.json <<JSON
{
  "CallerReference":"${NAME_PREFIX}-$(date +%s)",
  "Comment":"$NAME_PREFIX frontend and API",
  "Enabled":true,
  "Origins":[
    {
      "Id":"S3-$BUCKET",
      "DomainName":"$BUCKET.s3.$REGION.amazonaws.com",
      "S3OriginConfig":{"OriginAccessIdentity":""},
      "OriginAccessControlId":"$OAC_ID"
    },
    {
      "Id":"API-alb",
      "DomainName":"$API_ALB_DNS",
      "CustomOriginConfig":{"HTTPPort":80,"HTTPSPort":443,"OriginProtocolPolicy":"http-only","OriginSslProtocols":{"Quantity":1,"Items":["TLSv1.2"]}}
    }
  ],
  "DefaultCacheBehavior":{"TargetOriginId":"S3-$BUCKET","ViewerProtocolPolicy":"redirect-to-https","AllowedMethods":{"Quantity":2,"Items":["HEAD","GET"]},"CachedMethods":{"Quantity":2,"Items":["HEAD","GET"]},"ForwardedValues":{"QueryString":false,"Cookies":{"Forward":"none"}},"Compress":true},
  "CacheBehaviors":[
    {"PathPattern":"/api/*","TargetOriginId":"API-alb","ViewerProtocolPolicy":"https-only","AllowedMethods":{"Quantity":7,"Items":["GET","HEAD","OPTIONS","PUT","PATCH","POST","DELETE"]},"CachedMethods":{"Quantity":2,"Items":["HEAD","GET"]},"ForwardedValues":{"QueryString":true,"Headers":{"Quantity":1,"Items":["Authorization"]},"Cookies":{"Forward":"all"}},"MinTTL":0,"DefaultTTL":0,"MaxTTL":0},
    {"PathPattern":"/health","TargetOriginId":"API-alb","ViewerProtocolPolicy":"https-only","AllowedMethods":{"Quantity":2,"Items":["HEAD","GET"]},"CachedMethods":{"Quantity":2,"Items":["HEAD","GET"]},"ForwardedValues":{"QueryString":false,"Cookies":{"Forward":"none"}},"MinTTL":0,"DefaultTTL":0,"MaxTTL":0}
  ],
  "CustomErrorResponses":{"Quantity":1,"Items":[{"ErrorCode":404,"ResponsePagePath":"/index.html","ResponseCode":"200","ErrorCachingMinTTL":0}]}
}
JSON

if [[ -n "$DOMAIN_NAME" && -n "$CERTIFICATE_ARN" ]]; then
  python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["Aliases"]={"Quantity":1,"Items":[sys.argv[2]]}; d["ViewerCertificate"]={"ACMCertificateArn":sys.argv[3],"SSLSupportMethod":"sni-only","MinimumProtocolVersion":"TLSv1.2_2021"}; json.dump(d,open(p,"w"))' /tmp/${NAME_PREFIX}-cloudfront.json "$DOMAIN_NAME" "$CERTIFICATE_ARN"
else
  python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["ViewerCertificate"]={"CloudFrontDefaultCertificate":True,"MinimumProtocolVersion":"TLSv1.2_2021"}; json.dump(d,open(p,"w"))' /tmp/${NAME_PREFIX}-cloudfront.json
fi

DIST_ID=$(aws cloudfront create-distribution --distribution-config file:///tmp/${NAME_PREFIX}-cloudfront.json --query 'Distribution.Id' --output text)
DIST_DOMAIN=$(aws cloudfront get-distribution --id "$DIST_ID" --query 'Distribution.DomainName' --output text)

cat > /tmp/${NAME_PREFIX}-bucket-policy.json <<JSON
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"cloudfront.amazonaws.com"},"Action":"s3:GetObject","Resource":"arn:aws:s3:::${BUCKET}/*","Condition":{"StringEquals":{"AWS:SourceArn":"arn:aws:cloudfront::${ACCOUNT_ID}:distribution/${DIST_ID}"}}}]}
JSON
$AWS s3api put-bucket-policy --bucket "$BUCKET" --policy file:///tmp/${NAME_PREFIX}-bucket-policy.json

aws cloudfront create-invalidation --distribution-id "$DIST_ID" --paths "/*" >/dev/null

echo "Frontend bucket: s3://$BUCKET"
echo "CloudFront distribution: $DIST_ID"
echo "CloudFront domain: $DIST_DOMAIN"
