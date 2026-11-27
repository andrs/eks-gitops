#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "=== Phase 01: Installing Argo CD ==="

kubectl apply -f "${SCRIPT_DIR}/namespace.yaml"

helm repo add argo https://argoproj.github.io/argo-helm
helm repo update argo

helm install argocd argo/argo-cd \
  --namespace argocd \
  --values "${SCRIPT_DIR}/argocd-helm-values.yaml" \
  --wait --timeout 5m

echo ""
echo "Argo CD installed. Waiting for pods..."
kubectl -n argocd wait --for=condition=Ready pods --all --timeout=300s

echo ""
echo "Argo CD admin password:"
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d
echo ""

echo ""
echo "Argo CD server URL:"
kubectl -n argocd get svc argocd-server \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
echo ""
