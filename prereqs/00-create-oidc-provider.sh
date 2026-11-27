#!/bin/bash
set -euo pipefail

CLUSTER_NAME="public-endpoint-cluster"
REGION="eu-west-1"

OIDC_URL=$(aws eks describe-cluster \
  --name "$CLUSTER_NAME" \
  --region "$REGION" \
  --query 'cluster.identity.oidc.issuer' \
  --output text)

OIDC_HOSTPATH="${OIDC_URL#https://}"

EXISTING=$(aws iam list-open-id-connect-providers --query \
  "OpenIDConnectProviderList[?ends_with(Arn, '/${OIDC_HOSTPATH##*/}')].Arn" --output text)

if [ -n "$EXISTING" ]; then
  echo "OIDC provider already exists: $EXISTING"
  exit 0
fi

THUMBPRINT=$(openssl s_client -servername "$OIDC_HOSTPATH" -showcerts \
  -connect "${OIDC_HOSTPATH}:443" </dev/null 2>/dev/null \
  | openssl x509 -fingerprint -sha1 -noout \
  | sed 's/.*=//; s/://g' | tr '[:upper:]' '[:lower:]')

aws iam create-open-id-connect-provider \
  --url "$OIDC_URL" \
  --client-id-list sts.amazonaws.com \
  --thumbprint-list "$THUMBPRINT"

echo "OIDC provider created for $OIDC_URL"
