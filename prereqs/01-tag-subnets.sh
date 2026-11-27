#!/bin/bash
set -euo pipefail

CLUSTER="public-endpoint-cluster"
REGION="eu-west-1"

echo "Tagging public subnets for internet-facing ALBs..."
for SUBNET in subnet-0851a00c2fd289f51 subnet-089d5865c431ae902; do
  aws ec2 create-tags --resources "$SUBNET" --region "$REGION" --tags \
    "Key=kubernetes.io/role/elb,Value=1" \
    "Key=kubernetes.io/cluster/${CLUSTER},Value=shared"
done

echo "Tagging private subnets for internal ALBs..."
for SUBNET in subnet-09d23f0056aefb692 subnet-0075a6c22e0403d0f; do
  aws ec2 create-tags --resources "$SUBNET" --region "$REGION" --tags \
    "Key=kubernetes.io/role/internal-elb,Value=1" \
    "Key=kubernetes.io/cluster/${CLUSTER},Value=shared"
done

echo "Subnet tagging complete."
