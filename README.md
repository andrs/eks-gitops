<p align="center">
  <img src="https://raw.githubusercontent.com/kubernetes/kubernetes/master/logo/logo.svg" width="80" alt="Kubernetes">
  &nbsp;&nbsp;&nbsp;
  <img src="https://raw.githubusercontent.com/argoproj/argo-cd/master/docs/assets/argo.png" width="80" alt="Argo CD">
  &nbsp;&nbsp;&nbsp;
  <img src="https://raw.githubusercontent.com/crossplane/crossplane/master/banner.png" width="200" alt="Crossplane">
</p>

<h1 align="center">EKS GitOps</h1>

<p align="center">
  <strong>Production-ready GitOps platform for Amazon EKS using Argo CD and Crossplane</strong>
</p>

<p align="center">
  <a href="https://kubernetes.io"><img src="https://img.shields.io/badge/Kubernetes-v1.35-326CE5?logo=kubernetes&logoColor=white" alt="Kubernetes"></a>
  <a href="https://argoproj.github.io/cd"><img src="https://img.shields.io/badge/Argo%20CD-v3.6-EF7B4D?logo=argo&logoColor=white" alt="Argo CD"></a>
  <a href="https://crossplane.io"><img src="https://img.shields.io/badge/Crossplane-v1.17-9B59B6?logo=crossplane&logoColor=white" alt="Crossplane"></a>
  <a href="https://aws.amazon.com/eks"><img src="https://img.shields.io/badge/Amazon%20EKS-eu--west--1-FF9900?logo=amazonaws&logoColor=white" alt="EKS"></a>
  <a href="https://helm.sh"><img src="https://img.shields.io/badge/Helm-v3.22-0F1689?logo=helm&logoColor=white" alt="Helm"></a>
  <img src="https://img.shields.io/badge/IAM-IRSA%20(no%20static%20keys)-2ECC71" alt="IRSA">
  <img src="https://img.shields.io/badge/License-Apache%202.0-blue" alt="License">
</p>

---

## 🎯 Overview

**EKS GitOps** is a phased, declarative platform that bootstraps a complete GitOps stack on Amazon EKS. Every component, from Argo CD itself to AWS infrastructure controllers to application workloads, is defined as code and reconciled automatically.

This repository was adapted from an OpenShift/Hive/ACM hub-spoke model ([`hive-through-gitops`](hive-through-gitops/)) to run natively on Amazon EKS, replacing 23 OpenShift-specific resource types with Kubernetes-native and AWS equivalents.

---

## ✨ Key Features

| | Feature | Description |
|---|---|---|
| 🔒 | **Zero static credentials** | All AWS access uses IRSA (IAM Roles for Service Accounts) via OIDC federation |
| 🔄 | **Full GitOps reconciliation** | Argo CD auto-syncs, prunes, and self-heals every component |
| 🏗️ | **Crossplane AWS provider** | Manage AWS resources (S3, EC2, etc.) as Kubernetes CRDs |
| ⚖️ | **App-of-apps pattern** | Single bootstrap Application deploys the entire infrastructure layer |
| 📦 | **Helm-native** | All components deployed via Helm charts with declarative values |
| 🌐 | **AWS ALB Ingress** | Internet-facing Application Load Balancers via the AWS Load Balancer Controller |
| 💾 | **gp3 by default** | EBS CSI Driver with encrypted gp3 StorageClass replacing deprecated gp2 |
| 🔑 | **External Secrets ready** | External Secrets Operator pre-installed for AWS Secrets Manager integration |

---

## 🏛️ Architecture

```
                                    ┌──────────────────────────────────────────────┐
                                    │              Amazon EKS Cluster               │
                                    │          public-endpoint-cluster              │
                                    │              (eu-west-1)                      │
                                    │                                              │
  ┌──────────┐    OIDC / IRSA       │  ┌────────────┐      ┌────────────────────┐  │
  │          │◄─────────────────────┤  │  Argo CD   │─────►│  App-of-Apps       │  │
  │   AWS    │                      │  │  Server    │      │  Bootstrap         │  │
  │   IAM    │  AssumeRoleWith      │  └─────┬──────┘      └────────┬───────────┘  │
  │          │  WebIdentity         │        │ manages              │ deploys      │
  └──────────┘                      │        ▼                      ▼              │
       │                            │  ┌─────────────────────────────────────────┐  │
       │                            │  │          Argo CD Applications           │  │
       │ IRSA Roles                 │  │                                         │  │
       │  ├─ eks-crossplane-role    │  │  ┌──────────┐ ┌───────┐ ┌───────────┐  │  │
       │  ├─ eks-alb-controller     │  │  │Crossplane│ │ALB Ctl│ │EBS CSI    │  │  │
       │  └─ eks-ebs-csi-role       │  │  │+provider │ │       │ │Driver     │  │  │
       │                            │  │  │ aws-s3   │ │       │ │(gp3)      │  │  │
       │                            │  │  └────┬─────┘ └───┬───┘ └─────┬─────┘  │  │
       │                            │  │       │           │           │         │  │
       │                            │  └───────┼───────────┼───────────┼─────────┘  │
       │                            │          │           │           │            │
       │                            │  ┌───────▼───────────▼───────────▼─────────┐  │
       │                            │  │             Workloads                   │  │
       │                            │  │  ┌────────────────────────────────────┐ │  │
       │                            │  │  │  phpinfo (ApplicationSet)          │ │  │
       │                            │  │  │  Deployment → Service → Ingress    │ │  │
       │                            │  │  └──────────────────────┬─────────────┘ │  │
       │                            │  └─────────────────────────┼───────────────┘  │
       │                            └─────────────────────────────┼────────────────┘
       │                                                          │
       ▼                                                          ▼
  ┌──────────┐                                           ┌──────────────┐
  │ AWS APIs │                                           │   AWS ALB    │
  │ S3, EC2  │                                           │ (internet-   │
  │ EBS, ELB │                                           │  facing)     │
  └──────────┘                                           └──────┬───────┘
                                                                │
                                                                ▼
                                                         🌐 End Users
```

---

## 📋 Prerequisites

| Tool | Version | Purpose |
|---|---|---|
| `aws` CLI | v2.x | IAM roles, OIDC provider, subnet tagging |
| `kubectl` | v1.28+ | Cluster access and manifest validation |
| `helm` | v3.12+ | Argo CD installation and chart templating |
| **EKS Cluster** | v1.28+ | Target cluster with OIDC issuer configured |
| **IAM Permissions** | — | `iam:CreateRole`, `iam:CreateOpenIDConnectProvider`, `ec2:CreateTags` |

> 💡 **Tip:** The scripts in `prereqs/` are idempotent — safe to re-run if a step fails partway through.

---

## 🚀 Quick Start

### Phase 0 — AWS Prerequisites

```bash
# 1. Create the IAM OIDC provider for IRSA
bash prereqs/00-create-oidc-provider.sh

# 2. Tag subnets for ALB auto-discovery
bash prereqs/01-tag-subnets.sh

# 3. Create IRSA roles (Crossplane, ALB Controller, EBS CSI)
bash prereqs/02-create-irsa-roles.sh
```

### Phase 1 — Install Argo CD

```bash
# Runs: namespace creation → helm install → prints admin password and URL
bash apps/01-gitops-install/install.sh
```

<details>
<summary>📌 Manual steps (if you prefer not to use the script)</summary>

```bash
kubectl apply -f apps/01-gitops-install/namespace.yaml
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update argo
helm install argocd argo/argo-cd \
  --namespace argocd \
  --values apps/01-gitops-install/argocd-helm-values.yaml \
  --wait --timeout 5m
```

</details>

### Phase 2 — Install Crossplane + AWS Provider

```bash
# Install Crossplane via Argo CD Application
kubectl apply -f apps/02-crossplane-setup/Application_crossplane.yaml

# Wait for Crossplane to be ready
kubectl -n crossplane-system wait --for=condition=Ready pods --all --timeout=180s

# Apply IRSA config, provider, and provider config
kubectl apply -f apps/02-crossplane-setup/manifests/DeploymentRuntimeConfig_irsa.yaml
kubectl apply -f apps/02-crossplane-setup/manifests/Provider_upjet-aws.yaml

# Wait for provider to become healthy
kubectl wait --for=condition=Healthy provider/provider-aws-s3 --timeout=300s

kubectl apply -f apps/02-crossplane-setup/manifests/ProviderConfig_default.yaml
```

### Phase 3 — Deploy Infrastructure (App-of-Apps)

```bash
# Deploy the repo secret and infrastructure Applications
kubectl apply -f apps/03-infra-deploy/infra/Secret_repo-gitops.yaml
kubectl apply -f apps/03-infra-deploy/infra/Application_alb-controller.yaml
kubectl apply -f apps/03-infra-deploy/infra/Application_ebs-csi-driver.yaml
kubectl apply -f apps/03-infra-deploy/infra/Application_external-secrets.yaml
```

> 🔄 **Note:** Argo CD auto-syncs these Applications. Watch progress with:
> ```bash
> kubectl -n argocd get applications -w
> ```

### Phase 4 — Deploy Applications

```bash
kubectl apply -f apps/04-apps-deploy/install/ApplicationSet_phpinfo.yaml
```

---

## 🧪 Testing & Verification

### Verify All Components

```bash
# Argo CD — all Applications should show Synced / Healthy
kubectl -n argocd get applications

# Crossplane — providers should show INSTALLED: True, HEALTHY: True
kubectl get providers

# Infrastructure pods
kubectl -n kube-system get pods -l app.kubernetes.io/name=aws-load-balancer-controller
kubectl -n kube-system get pods -l app.kubernetes.io/name=aws-ebs-csi-driver

# Application workload
kubectl -n phpinfo get deploy,svc,ingress,pods
```

### Access the phpinfo Application

```bash
# Get the ALB DNS name
kubectl -n phpinfo get ingress phpinfo \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'

# Test with curl
curl http://$(kubectl -n phpinfo get ingress phpinfo \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')/index.php
```

### Access the Argo CD Dashboard

```bash
# Get the NLB DNS name
kubectl -n argocd get svc argocd-server \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'

# Get the admin password
kubectl -n argocd get secret argocd-initial-admin-secret \
  -o jsonpath='{.data.password}' | base64 -d; echo
```

| Credential | Value |
|---|---|
| **Username** | `admin` |
| **Password** | _output of the command above_ |

### Test Crossplane (create an S3 bucket)

```bash
kubectl apply -f - <<'EOF'
apiVersion: s3.aws.upbound.io/v1beta2
kind: Bucket
metadata:
  name: crossplane-demo-test
spec:
  forProvider:
    region: eu-west-1
    tags:
      managed-by: crossplane
  providerConfigRef:
    name: default
EOF

# Verify (SYNCED: True, READY: True)
kubectl get buckets.s3.aws.upbound.io crossplane-demo-test

# Clean up
kubectl delete buckets.s3.aws.upbound.io crossplane-demo-test
```

---

## 🔒 Security Model

All pod-to-AWS authentication uses **IRSA** (IAM Roles for Service Accounts). No static `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` values exist anywhere in this repository.

| IRSA Role | Kubernetes SA | Namespace | Permissions |
|---|---|---|---|
| `eks-crossplane-role` | `provider-aws-*` | `crossplane-system` | S3 management, EC2 read |
| `eks-alb-controller-role` | `aws-load-balancer-controller` | `kube-system` | ELB, EC2, WAF, Shield |
| `eks-ebs-csi-role` | `ebs-csi-controller-sa` | `kube-system` | `AmazonEBSCSIDriverPolicy` |

Each trust policy uses OIDC conditions to pin to a specific ServiceAccount and namespace:

```json
{
  "Condition": {
    "StringEquals": {
      "<oidc-issuer>:sub": "system:serviceaccount:<namespace>:<sa-name>",
      "<oidc-issuer>:aud": "sts.amazonaws.com"
    }
  }
}
```

> ⚠️ **Warning:** The Crossplane trust policy uses `StringLike` with a wildcard (`provider-aws-*`) because Crossplane creates a new ServiceAccount per provider revision. Review `prereqs/iam-trust-policies/crossplane-trust-policy.json` to understand the scope.

---

## 📁 Repository Structure

```
eks-gitops/
│
├── prereqs/                              # Phase 0: AWS prerequisites
│   ├── 00-create-oidc-provider.sh        #   Create IAM OIDC identity provider
│   ├── 01-tag-subnets.sh                 #   Tag VPC subnets for ALB discovery
│   ├── 02-create-irsa-roles.sh           #   Create all IRSA roles
│   ├── iam-policies/                     #   IAM permission policies
│   │   ├── alb-controller-policy.json    #     AWS Load Balancer Controller
│   │   └── crossplane-policy.json        #     Crossplane (least-privilege S3 + EC2)
│   └── iam-trust-policies/               #   OIDC trust policies
│       ├── alb-controller-trust-policy.json
│       ├── crossplane-trust-policy.json
│       └── ebs-csi-trust-policy.json
│
├── apps/                                 # Phased deployment manifests
│   ├── 01-gitops-install/                # Phase 1: Argo CD
│   │   ├── namespace.yaml                #   argocd namespace
│   │   ├── argocd-helm-values.yaml       #   Helm values (NLB, single replica)
│   │   └── install.sh                    #   Install script
│   │
│   ├── 02-crossplane-setup/              # Phase 2: Crossplane
│   │   ├── Application_crossplane.yaml   #   Argo CD Application for Crossplane
│   │   └── manifests/
│   │       ├── DeploymentRuntimeConfig_irsa.yaml  # IRSA annotation
│   │       ├── Provider_upjet-aws.yaml            # provider-aws-s3
│   │       └── ProviderConfig_default.yaml        # credentials: IRSA
│   │
│   ├── 03-infra-deploy/                  # Phase 3: Infrastructure
│   │   ├── bootstrap/
│   │   │   └── Application_bootstrap.yaml  # App-of-apps root
│   │   └── infra/
│   │       ├── Application_alb-controller.yaml     # AWS Load Balancer Controller
│   │       ├── Application_ebs-csi-driver.yaml     # EBS CSI + gp3 StorageClass
│   │       ├── Application_external-secrets.yaml   # External Secrets Operator
│   │       └── Secret_repo-gitops.yaml             # Git repo credentials
│   │
│   └── 04-apps-deploy/                  # Phase 4: Applications
│       └── install/
│           └── ApplicationSet_phpinfo.yaml  # phpinfo via list generator
│
├── gitops/                               # Shared Helm charts
│   └── components/apps/phpinfo/chart/
│       ├── Chart.yaml
│       ├── values.yaml                   # ALB Ingress enabled by default
│       └── templates/
│           ├── deployment.yaml           # PHP 8.1 + init container
│           ├── service.yaml              # ClusterIP
│           ├── ingress.yaml              # ALB annotations
│           ├── serviceaccount.yaml
│           └── RoleBinding.yaml          # Argo CD admin access
│
└── hive-through-gitops/                  # Original OpenShift/Hive/ACM source
    └── provider-aws/                     # Reference: OCP cluster provisioning
```

---

## 🔄 Offline Validation

Run these before any live apply to catch errors early:

```bash
# Validate IAM policy JSON
for f in $(find prereqs -name '*.json'); do
  python3 -I -c "import json,sys; json.load(open(sys.argv[1]))" "$f" \
    && echo "PASS: $f" || echo "FAIL: $f"
done

# Validate Argo CD Helm template renders
helm template argocd argo/argo-cd -n argocd \
  -f apps/01-gitops-install/argocd-helm-values.yaml > /dev/null \
  && echo "PASS: argo-cd"

# Validate phpinfo chart renders
helm template phpinfo gitops/components/apps/phpinfo/chart \
  -n phpinfo > /dev/null \
  && echo "PASS: phpinfo"

# Dry-run Kubernetes-native manifests
kubectl apply --dry-run=client -f apps/01-gitops-install/namespace.yaml
kubectl apply --dry-run=client -f apps/03-infra-deploy/infra/Secret_repo-gitops.yaml
```

---

## 🗺️ Origin: OpenShift to EKS Migration

This repository was adapted from [`hive-through-gitops/provider-aws`](hive-through-gitops/) which manages OpenShift clusters on AWS via Hive + ACM. The following mapping was applied:

| OpenShift / ACM Resource | EKS Equivalent |
|---|---|
| `ClusterDeployment` (Hive) | Existing EKS cluster (no provisioning needed) |
| `ManagedCluster`, `Placement`, `Policy` (ACM) | Removed (single-cluster, no hub-spoke) |
| `Subscription` (OLM) | Helm charts via Argo CD |
| `Route` (OpenShift) | `Ingress` + AWS ALB Controller |
| `openshift-gitops` namespace | `argocd` namespace |
| `openshift-gitops-argocd-*` SAs | `argocd-*` SAs |
| `clusterDecisionResource` generator | `list` generator |
| Static AWS credentials in Secrets | IRSA (zero static keys) |
| ODF `StorageCluster` | EBS CSI Driver + `gp3` |
| OADP `DataProtectionApplication` | Velero (optional, not in scope) |

---

## 🤝 Contributing

1. Fork the repository
2. Create a feature branch (`git checkout -b feature/my-change`)
3. Run offline validation (see above)
4. Commit your changes (`git commit -m "Add feature"`)
5. Push to the branch (`git push origin feature/my-change`)
6. Open a Pull Request

---

## 📄 License

This project is licensed under the [Apache License 2.0](hive-through-gitops/LICENSE).
