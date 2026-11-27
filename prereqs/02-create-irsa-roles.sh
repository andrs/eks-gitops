#!/bin/bash
set -euo pipefail

ACCOUNT_ID="992382824243"
REGION="eu-west-1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "=== Creating IRSA roles ==="

echo "1/3 Creating eks-crossplane-role..."
aws iam create-role \
  --role-name eks-crossplane-role \
  --assume-role-policy-document "file://${SCRIPT_DIR}/iam-trust-policies/crossplane-trust-policy.json" \
  --tags Key=eks-cluster,Value=public-endpoint-cluster \
  2>/dev/null || echo "  Role already exists, updating trust policy..." && \
  aws iam update-assume-role-policy \
    --role-name eks-crossplane-role \
    --policy-document "file://${SCRIPT_DIR}/iam-trust-policies/crossplane-trust-policy.json" 2>/dev/null || true

aws iam put-role-policy \
  --role-name eks-crossplane-role \
  --policy-name crossplane-permissions \
  --policy-document "file://${SCRIPT_DIR}/iam-policies/crossplane-policy.json"
echo "  Done."

echo "2/3 Creating eks-alb-controller-role..."
aws iam create-role \
  --role-name eks-alb-controller-role \
  --assume-role-policy-document "file://${SCRIPT_DIR}/iam-trust-policies/alb-controller-trust-policy.json" \
  --tags Key=eks-cluster,Value=public-endpoint-cluster \
  2>/dev/null || echo "  Role already exists, updating trust policy..." && \
  aws iam update-assume-role-policy \
    --role-name eks-alb-controller-role \
    --policy-document "file://${SCRIPT_DIR}/iam-trust-policies/alb-controller-trust-policy.json" 2>/dev/null || true

aws iam put-role-policy \
  --role-name eks-alb-controller-role \
  --policy-name alb-controller-permissions \
  --policy-document "file://${SCRIPT_DIR}/iam-policies/alb-controller-policy.json"
echo "  Done."

echo "3/3 Creating eks-ebs-csi-role..."
aws iam create-role \
  --role-name eks-ebs-csi-role \
  --assume-role-policy-document "file://${SCRIPT_DIR}/iam-trust-policies/ebs-csi-trust-policy.json" \
  --tags Key=eks-cluster,Value=public-endpoint-cluster \
  2>/dev/null || echo "  Role already exists, updating trust policy..." && \
  aws iam update-assume-role-policy \
    --role-name eks-ebs-csi-role \
    --policy-document "file://${SCRIPT_DIR}/iam-trust-policies/ebs-csi-trust-policy.json" 2>/dev/null || true

aws iam attach-role-policy \
  --role-name eks-ebs-csi-role \
  --policy-arn arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy
echo "  Done."

echo ""
echo "=== All IRSA roles created ==="
echo "  eks-crossplane-role     -> arn:aws:iam::${ACCOUNT_ID}:role/eks-crossplane-role"
echo "  eks-alb-controller-role -> arn:aws:iam::${ACCOUNT_ID}:role/eks-alb-controller-role"
echo "  eks-ebs-csi-role        -> arn:aws:iam::${ACCOUNT_ID}:role/eks-ebs-csi-role"
