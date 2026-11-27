# 🏛️ Architecture — EKS GitOps Platform

This document describes every component in the EKS GitOps platform: what it is, why it exists, how it connects to the rest of the system, and the design decisions behind it.

---

## Table of Contents

- [High-Level Architecture](#high-level-architecture)
- [Deployment Phases](#deployment-phases)
- [Network & Traffic Flow](#network--traffic-flow)
- [Component Deep Dive](#component-deep-dive)
  - [Amazon EKS Cluster](#1--amazon-eks-cluster)
  - [IAM OIDC Provider & IRSA](#2--iam-oidc-provider--irsa)
  - [Argo CD](#3--argo-cd)
  - [Crossplane & provider-aws-s3](#4--crossplane--provider-aws-s3)
  - [AWS Load Balancer Controller](#5--aws-load-balancer-controller)
  - [Amazon EBS CSI Driver](#6--amazon-ebs-csi-driver)
  - [External Secrets Operator](#7--external-secrets-operator)
  - [phpinfo Application](#8--phpinfo-application)
- [IAM & Security Architecture](#iam--security-architecture)
- [GitOps Reconciliation Model](#gitops-reconciliation-model)
- [Design Decisions](#design-decisions)

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────────────────────────────────┐
│                                      AWS Account (992382824243)                         │
│                                         eu-west-1                                       │
│                                                                                         │
│  ┌────────────────────┐         ┌──────────────────────────────────────────────────────┐ │
│  │     AWS IAM        │         │               Amazon EKS Cluster                     │ │
│  │                    │  OIDC   │          public-endpoint-cluster (v1.35)              │ │
│  │  ┌──────────────┐  │◄───────┤                                                      │ │
│  │  │ OIDC Provider │  │  IRSA  │   ┌─────────────────────────────────────────────┐    │ │
│  │  └──────────────┘  │        │   │             CONTROL PLANE                    │    │ │
│  │                    │        │   │                                               │    │ │
│  │  ┌──────────────┐  │        │   │  ┌──────────┐  ┌────────────┐  ┌──────────┐  │    │ │
│  │  │  IAM Roles   │  │        │   │  │ Argo CD  │  │ Crossplane │  │  ALB     │  │    │ │
│  │  │              │  │        │   │  │ Server   │  │  + AWS S3  │  │  Ctrl    │  │    │ │
│  │  │ • crossplane │◄─┼────────┤   │  │ AppCtrl  │  │  Provider  │  │          │  │    │ │
│  │  │ • alb-ctrl   │  │        │   │  │ AppSet   │  │            │  │          │  │    │ │
│  │  │ • ebs-csi    │  │        │   │  │ Repo Srv │  │            │  │          │  │    │ │
│  │  └──────────────┘  │        │   │  └────┬─────┘  └─────┬──────┘  └────┬─────┘  │    │ │
│  └────────────────────┘        │   │       │              │              │         │    │ │
│                                │   │       │   manages    │   manages    │ manages │    │ │
│  ┌────────────────────┐        │   │       ▼              ▼              ▼         │    │ │
│  │    AWS Services    │        │   │  ┌─────────────────────────────────────────┐  │    │ │
│  │                    │        │   │  │           DATA PLANE                    │  │    │ │
│  │  ┌─────┐ ┌──────┐ │        │   │  │                                         │  │    │ │
│  │  │ S3  │ │ EBS  │ │◄───────┤   │  │  ┌──────────┐  ┌──────────┐  ┌──────┐  │  │    │ │
│  │  │     │ │ gp3  │ │        │   │  │  │ phpinfo  │  │ EBS CSI  │  │ ESO  │  │  │    │ │
│  │  └─────┘ └──────┘ │        │   │  │  │ Deploy   │  │ Driver   │  │      │  │  │    │ │
│  │                    │        │   │  │  │ Service  │  │ Node     │  │      │  │  │    │ │
│  │  ┌──────────────┐  │        │   │  │  │ Ingress  │  │          │  │      │  │  │    │ │
│  │  │     ALB      │  │        │   │  │  └────┬─────┘  └──────────┘  └──────┘  │  │    │ │
│  │  │ (internet-   │◄─┼────────┤   │  └───────┼───────────────────────────────┘  │    │ │
│  │  │  facing)     │  │        │   └──────────┼──────────────────────────────────┘    │ │
│  │  └──────┬───────┘  │        └──────────────┼──────────────────────────────────────┘ │
│  └─────────┼──────────┘                       │                                        │
│            │                                  │                                        │
└────────────┼──────────────────────────────────┼────────────────────────────────────────┘
             │               Internet           │
             ▼                                  │
        🌐 End Users ◄─────────────────────────┘
              HTTP :80 via ALB DNS name
```

---

## Deployment Phases

The platform is deployed in a strict phase order. Each phase depends on the previous one being healthy.

```
 Phase 0          Phase 1         Phase 2          Phase 3            Phase 4
┌──────────┐    ┌──────────┐    ┌──────────┐    ┌──────────────┐    ┌──────────┐
│   AWS    │───►│ Argo CD  │───►│Crossplane│───►│ Infra Apps   │───►│ Workload │
│ Prereqs  │    │ Install  │    │ + AWS    │    │ ALB / EBS /  │    │  Apps    │
│          │    │          │    │ Provider │    │ Ext Secrets  │    │ phpinfo  │
│ OIDC     │    │ Helm     │    │          │    │              │    │          │
│ Subnets  │    │ install  │    │ Argo CD  │    │ Argo CD      │    │ Argo CD  │
│ IRSA     │    │          │    │ manages  │    │ auto-syncs   │    │ AppSet   │
└──────────┘    └──────────┘    └──────────┘    └──────────────┘    └──────────┘
  Shell           Shell +         kubectl          kubectl            kubectl
  scripts         Helm CLI        apply            apply              apply
```

| Phase | Method | What It Creates | Why This Order |
|---|---|---|---|
| **0** | Shell scripts (`prereqs/`) | OIDC provider, subnet tags, IAM roles | IRSA requires OIDC. ALB requires subnet tags. Everything else requires IAM roles. |
| **1** | Helm CLI | Argo CD (server, controller, repo-server, redis, appset) | Argo CD must exist before it can manage anything else. |
| **2** | `kubectl apply` (Argo CD manages) | Crossplane, provider-aws-s3, ProviderConfig | Crossplane needs Argo CD running. Infrastructure apps in Phase 3 do not depend on Crossplane, but Crossplane is a platform service that should be available early. |
| **3** | `kubectl apply` (Argo CD auto-syncs) | ALB Controller, EBS CSI Driver, External Secrets | ALB Controller must exist before Ingress resources in Phase 4 can provision load balancers. EBS CSI is needed for persistent storage. |
| **4** | `kubectl apply` (Argo CD auto-syncs) | phpinfo Deployment, Service, Ingress | Application workloads deploy last, after all infrastructure is healthy. |

---

## Network & Traffic Flow

```
                        End User
                           │
                           │  HTTP :80
                           ▼
                  ┌─────────────────┐
                  │  AWS ALB        │  Internet-facing Application Load Balancer
                  │  (auto-created  │  Created by ALB Controller when it sees
                  │   by ALB Ctrl)  │  an Ingress with ingressClassName: alb
                  └────────┬────────┘
                           │  Forwards to target group
                           │  Target type: IP (pod IPs directly)
                           ▼
              ┌────────────────────────┐
              │  VPC / EKS ENI        │
              │  Pod Network (AWS VPC  │
              │  CNI, pod IPs from     │
              │  subnet CIDRs)         │
              └────────────┬───────────┘
                           │
                           ▼
              ┌────────────────────────┐
              │  phpinfo Service       │  ClusterIP — no external exposure
              │  (ClusterIP :80)       │  ALB targets pods directly via IP
              └────────────┬───────────┘
                           │
                           ▼
              ┌────────────────────────┐
              │  phpinfo Pods (x2)     │  PHP 8.1 built-in server on :8080
              │  10.0.x.x:8080         │  Runs phpinfo() via init-container
              └────────────────────────┘


    Argo CD Dashboard (admin access):

                        Operator
                           │
                           │  HTTP :80 / HTTPS :443
                           ▼
                  ┌─────────────────┐
                  │  AWS NLB        │  Network Load Balancer (Layer 4)
                  │  (created by    │  Created by K8s cloud-controller-manager
                  │   service type  │  for service.type: LoadBalancer
                  │   LoadBalancer) │
                  └────────┬────────┘
                           │
                           ▼
              ┌────────────────────────┐
              │  argocd-server Pod     │  Argo CD UI + API
              │  10.0.x.x:8080        │  --insecure mode (TLS offloaded to LB)
              └────────────────────────┘
```

**Why NLB for Argo CD and ALB for applications?**

Argo CD is deployed in Phase 1 *before* the ALB Controller exists (Phase 3). Using `service.type: LoadBalancer` creates an NLB via the built-in Kubernetes cloud-controller-manager, which requires no additional controller. Application workloads deployed in Phase 4 use the ALB Controller for richer HTTP routing (path-based routing, host-based routing, health checks).

---

## Component Deep Dive

### 1. 🖥️ Amazon EKS Cluster

| Property | Value |
|---|---|
| **Name** | `public-endpoint-cluster` |
| **Region** | `eu-west-1` (Ireland) |
| **Kubernetes version** | v1.35.9 |
| **Nodes** | 1 (single node) |
| **VPC** | `vpc-0948befa3a062e054` |
| **OIDC Issuer** | `oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7` |
| **CNI** | Amazon VPC CNI (pod IPs from VPC subnets) |

**What it is:** Amazon Elastic Kubernetes Service — a managed Kubernetes control plane. AWS manages the API server, etcd, and control plane nodes. You manage only the worker nodes and workloads.

**Why it exists:** EKS is the foundation. Every other component runs as a workload inside this cluster. The managed control plane removes the operational burden of maintaining Kubernetes itself (upgrades, etcd backups, API server availability).

**Why this configuration:**
- **Single node:** This is a development/demo cluster. Production deployments should use 3+ nodes across availability zones.
- **Public endpoint:** The API server is accessible from the internet (secured by IAM + RBAC). This simplifies CI/CD and operator access. Production should use private endpoints with VPN/bastion access.
- **VPC CNI:** Pods receive real VPC IP addresses. This is critical for the ALB Controller's IP target type (ALB routes directly to pod IPs without NodePort overhead).

**Key files:** No files in this repo create the EKS cluster — it is assumed to already exist.

---

### 2. 🔐 IAM OIDC Provider & IRSA

| Property | Value |
|---|---|
| **OIDC Provider ARN** | `arn:aws:iam::992382824243:oidc-provider/oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7` |
| **Authentication flow** | Pod → projected SA token → STS `AssumeRoleWithWebIdentity` → temporary AWS credentials |
| **Static keys used** | None — zero static credentials in the entire platform |

**What it is:** IRSA (IAM Roles for Service Accounts) bridges Kubernetes ServiceAccounts to AWS IAM Roles using OIDC (OpenID Connect) federation. When a pod with an annotated ServiceAccount makes an AWS API call, the AWS SDK automatically:

1. Reads the projected JWT token from the pod's filesystem (`/var/run/secrets/eks.amazonaws.com/serviceaccount/token`)
2. Calls `sts:AssumeRoleWithWebIdentity` with the token
3. Receives short-lived (15 min – 12 hr) AWS credentials
4. Uses those credentials for the actual API call

**Why it exists:** Every controller in this platform (Crossplane, ALB Controller, EBS CSI) needs to call AWS APIs. The traditional approach is to inject `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` into pods via Kubernetes Secrets — but those are long-lived credentials that must be rotated, can be leaked, and grant permanent access.

IRSA eliminates all of that:
- **No static credentials** — tokens are auto-rotated and short-lived
- **Least privilege** — each pod gets only the IAM permissions it needs
- **Audit trail** — every AWS API call is logged in CloudTrail with the specific pod identity
- **Namespace/SA pinning** — IAM trust policies use OIDC conditions to ensure only the intended ServiceAccount in the intended namespace can assume the role

**Why an OIDC Provider must be created first:** EKS clusters ship with an OIDC issuer URL but do *not* automatically create the corresponding IAM OIDC Identity Provider. The `00-create-oidc-provider.sh` script registers the cluster's OIDC issuer with IAM so that `sts:AssumeRoleWithWebIdentity` calls can be validated.

**Key files:**

| File | Purpose |
|---|---|
| `prereqs/00-create-oidc-provider.sh` | Creates the IAM OIDC Identity Provider |
| `prereqs/02-create-irsa-roles.sh` | Creates all three IRSA roles and attaches policies |
| `prereqs/iam-trust-policies/*.json` | OIDC trust policies (who can assume each role) |
| `prereqs/iam-policies/*.json` | Permission policies (what each role can do) |

---

### 3. 🔄 Argo CD

| Property | Value |
|---|---|
| **Version** | v3.6.3 |
| **Helm chart** | `argo/argo-cd` |
| **Namespace** | `argocd` |
| **Components** | Server, Application Controller, Repo Server, ApplicationSet Controller, Redis |
| **Exposure** | NLB (internet-facing, HTTP :80) |

**What it is:** Argo CD is a declarative GitOps continuous delivery tool for Kubernetes. It watches Git repositories for Kubernetes manifests and ensures the live cluster state matches the desired state declared in Git. When drift is detected (manual changes, failed deployments), Argo CD automatically reconciles.

**Why it exists:** Argo CD is the orchestration engine for the entire platform. After Phase 1 (Argo CD installation), every subsequent component is deployed and managed *by* Argo CD:

- Phase 2: Crossplane is an Argo CD `Application` pointing to the Crossplane Helm chart
- Phase 3: ALB Controller, EBS CSI, and External Secrets are each Argo CD `Applications`
- Phase 4: phpinfo is deployed via an Argo CD `ApplicationSet`

This means:
- **Self-healing:** If someone manually deletes a pod or modifies a ConfigMap, Argo CD detects the drift and restores the declared state
- **Auditability:** Every change flows through Git. The commit log is the deployment log
- **Rollback:** Reverting a Git commit automatically reverts the cluster state

**Why these Argo CD sub-components exist:**

| Component | Pod | Purpose |
|---|---|---|
| **Server** | `argocd-server` | The UI and API. Provides the web dashboard and the `argocd` CLI endpoint. |
| **Application Controller** | `argocd-application-controller` | The core reconciliation engine. Watches Application resources, compares desired vs. live state, and executes sync operations. |
| **Repo Server** | `argocd-repo-server` | Clones Git repositories, renders Helm templates and Kustomize overlays, and returns the rendered manifests to the Application Controller. |
| **ApplicationSet Controller** | `argocd-applicationset-controller` | Generates multiple Application resources from a single ApplicationSet template. Used in Phase 4 to deploy phpinfo across clusters from a list generator. |
| **Redis** | `argocd-redis` | In-memory cache for the Application Controller. Caches resource state and Git repo metadata to reduce API server load and Git clone frequency. |

**Why single replicas:** This is a single-node development cluster. Running multiple replicas would just schedule them on the same node with no availability benefit. Production should use `replicas: 3` with pod anti-affinity.

**Why NLB, not ALB:** Argo CD is installed in Phase 1, but the ALB Controller is installed in Phase 3 — a classic chicken-and-egg problem. The NLB is provisioned by the built-in Kubernetes cloud-controller-manager (always present in EKS), so it works without any additional controller.

**Why `--insecure` mode:** In this configuration, TLS is offloaded to the load balancer (or not used for demo purposes). This avoids the complexity of managing TLS certificates for the Argo CD server. Production should use TLS termination at the ALB or configure Argo CD with proper TLS certificates.

**Key files:**

| File | Purpose |
|---|---|
| `apps/01-gitops-install/namespace.yaml` | Creates the `argocd` namespace |
| `apps/01-gitops-install/argocd-helm-values.yaml` | Helm values: single replica, NLB service, ApplicationSet enabled, Dex disabled |
| `apps/01-gitops-install/install.sh` | End-to-end install script (namespace + helm install + credential output) |

---

### 4. ⚙️ Crossplane & provider-aws-s3

| Property | Value |
|---|---|
| **Crossplane version** | v1.17.x |
| **Provider** | `upbound/provider-aws-s3` v1.16.0 |
| **Family provider** | `upbound/provider-family-aws` v2.10.0 (auto-installed) |
| **Namespace** | `crossplane-system` |
| **Auth** | IRSA via `DeploymentRuntimeConfig` |
| **IAM Role** | `eks-crossplane-role` |

**What it is:** Crossplane is a Kubernetes-native infrastructure-as-code framework. It extends the Kubernetes API with Custom Resource Definitions (CRDs) that represent cloud resources. When you create a Crossplane `Bucket` resource, Crossplane calls the AWS S3 API to create a real S3 bucket. When you delete the Kubernetes resource, Crossplane deletes the AWS resource.

**Why it exists:** Crossplane brings the GitOps model to cloud infrastructure. Instead of using Terraform in a CI pipeline (which runs outside the cluster and requires separate state management), Crossplane manages AWS resources the same way Kubernetes manages pods — with declarative manifests, reconciliation loops, and drift detection.

This means:
- **Unified tooling:** One tool (Argo CD + Crossplane) manages both Kubernetes workloads and AWS infrastructure
- **Continuous reconciliation:** If someone manually modifies an S3 bucket in the AWS console, Crossplane detects the drift and reverts it
- **Kubernetes-native:** Standard `kubectl`, RBAC, and admission webhooks apply to cloud resources
- **Git-driven:** Infrastructure changes flow through the same Git pull request workflow as application code

**Why `provider-aws-s3` (family provider) instead of the monolithic `provider-aws`:**

The monolithic `provider-aws` package installs CRDs for 1,000+ AWS resource types and can consume 2+ GB of memory. On a single-node development cluster, this would exhaust available resources. The family provider architecture lets you install only the resource types you need:

| Provider Package | CRDs Installed | Memory | Use Case |
|---|---|---|---|
| `provider-aws` (monolithic) | ~1,200 | 2–4 GB | Full AWS coverage |
| `provider-aws-s3` (family) | ~15 | ~200 MB | S3 buckets, policies, notifications |
| `provider-aws-ec2` (family) | ~80 | ~400 MB | VPCs, subnets, security groups |

The `provider-family-aws` package is automatically installed as a dependency — it contains the shared AWS SDK client and authentication logic used by all family providers.

**How IRSA works for Crossplane:**

```
DeploymentRuntimeConfig          Provider                      ProviderConfig
┌────────────────────────┐      ┌──────────────────────┐      ┌─────────────────────┐
│ Annotates the provider │      │ Installs the CRDs    │      │ credentials:        │
│ ServiceAccount with:   │─────►│ and controller pod   │─────►│   source: IRSA      │
│ eks.amazonaws.com/     │      │ using the runtime    │      │                     │
│ role-arn: ...          │      │ config               │      │ Tells the provider  │
└────────────────────────┘      └──────────────────────┘      │ to use the IRSA     │
                                                               │ projected token     │
                                                               └─────────────────────┘
```

The `DeploymentRuntimeConfig` annotates the provider's ServiceAccount with the IAM role ARN. When the provider pod starts, the EKS pod identity webhook injects the projected token and AWS environment variables. The `ProviderConfig` with `source: IRSA` tells the provider to use this token-based authentication instead of static credentials.

**Why the Crossplane IAM policy is scoped to `crossplane-demo-*`:** The S3 permission policy restricts bucket operations to buckets whose names start with `crossplane-demo-`. This is a least-privilege boundary — Crossplane cannot accidentally modify production buckets. Expand the resource ARN pattern as your use cases grow.

**Key files:**

| File | Purpose |
|---|---|
| `apps/02-crossplane-setup/Application_crossplane.yaml` | Argo CD Application that installs Crossplane via Helm |
| `apps/02-crossplane-setup/manifests/DeploymentRuntimeConfig_irsa.yaml` | Annotates provider SA with IRSA role ARN |
| `apps/02-crossplane-setup/manifests/Provider_upjet-aws.yaml` | Installs the `provider-aws-s3` package |
| `apps/02-crossplane-setup/manifests/ProviderConfig_default.yaml` | Configures the provider to use IRSA for authentication |
| `prereqs/iam-trust-policies/crossplane-trust-policy.json` | OIDC trust policy (uses `StringLike` with `provider-aws-*` wildcard) |
| `prereqs/iam-policies/crossplane-policy.json` | Least-privilege S3 + EC2 read permissions |

---

### 5. 🌐 AWS Load Balancer Controller

| Property | Value |
|---|---|
| **Version** | v1.11.x |
| **Helm chart** | `aws/aws-load-balancer-controller` from `eks-charts` |
| **Namespace** | `kube-system` |
| **IAM Role** | `eks-alb-controller-role` |

**What it is:** The AWS Load Balancer Controller is a Kubernetes controller that provisions AWS Elastic Load Balancers in response to Kubernetes Ingress and Service resources. When you create an Ingress with `ingressClassName: alb`, the controller:

1. Creates an Application Load Balancer (ALB) in AWS
2. Creates target groups pointing to the pod IPs
3. Configures listeners, rules, and health checks
4. Updates the Ingress `.status.loadBalancer.ingress` with the ALB DNS name

**Why it exists:** Kubernetes does not natively know how to create AWS load balancers for Ingress resources. The built-in cloud-controller-manager only handles `service.type: LoadBalancer` (which creates NLBs). For HTTP-aware routing (path-based, host-based, redirects, WAF integration), you need the ALB Controller.

**Why ALB instead of NLB for applications:**

| Feature | ALB (Layer 7) | NLB (Layer 4) |
|---|---|---|
| Path-based routing | Yes (`/api/*` → service A, `/web/*` → service B) | No |
| Host-based routing | Yes (`api.example.com` → service A) | No |
| Health check path | Configurable (`/index.php`) | TCP only |
| WAF integration | Yes | No |
| Target type | IP (direct to pod) | Instance or IP |
| TLS termination | Built-in with ACM | Passthrough or TLS |

**Why IP target type:** With `alb.ingress.kubernetes.io/target-type: ip`, the ALB routes directly to pod IPs without going through a NodePort. This is more efficient (fewer network hops) and works with the VPC CNI where pods have routable VPC IPs.

**Why subnet tagging is required:** The ALB Controller discovers which subnets to place the ALB in by looking for specific tags:
- `kubernetes.io/role/elb=1` → public subnets (internet-facing ALBs)
- `kubernetes.io/role/internal-elb=1` → private subnets (internal ALBs)
- `kubernetes.io/cluster/<name>=shared` → confirms the subnet belongs to this cluster

Without these tags, the controller cannot create ALBs and Ingress resources will remain without an address.

**Key files:**

| File | Purpose |
|---|---|
| `apps/03-infra-deploy/infra/Application_alb-controller.yaml` | Argo CD Application with inline Helm values (cluster name, VPC ID, IRSA role) |
| `prereqs/01-tag-subnets.sh` | Tags public and private subnets for ALB discovery |
| `prereqs/iam-trust-policies/alb-controller-trust-policy.json` | OIDC trust (pinned to `kube-system:aws-load-balancer-controller`) |
| `prereqs/iam-policies/alb-controller-policy.json` | Standard AWS-published ALB controller policy (~90 actions) |

---

### 6. 💾 Amazon EBS CSI Driver

| Property | Value |
|---|---|
| **Version** | v2.37.x |
| **Helm chart** | `kubernetes-sigs/aws-ebs-csi-driver` |
| **Namespace** | `kube-system` |
| **IAM Role** | `eks-ebs-csi-role` |
| **Default StorageClass** | `gp3` (encrypted, `WaitForFirstConsumer`) |

**What it is:** The Amazon EBS CSI (Container Storage Interface) Driver enables Kubernetes to provision, attach, and mount Amazon EBS volumes as PersistentVolumes. When a pod requests a PersistentVolumeClaim, the CSI driver:

1. Calls the EC2 API to create an EBS volume
2. Attaches it to the node where the pod is scheduled
3. Formats and mounts the volume into the pod's filesystem

**Why it exists:** EKS ships with a legacy in-tree `kubernetes.io/aws-ebs` provisioner that creates `gp2` volumes. This provisioner is deprecated and has limitations:

| Feature | In-tree (gp2) | CSI Driver (gp3) |
|---|---|---|
| Volume type | gp2 only | Any (gp3, io1, io2, sc1, st1) |
| Encryption | Manual | Enabled by default |
| Snapshots | Not supported | CSI VolumeSnapshot support |
| Volume resizing | Limited | Full online resize |
| Kubernetes support | Deprecated, frozen | Actively maintained |

**Why gp3 as default:** gp3 volumes are 20% cheaper than gp2 at baseline performance, offer configurable IOPS and throughput independent of volume size, and support encryption by default. The EBS CSI Driver Argo CD Application creates a `gp3` StorageClass with:

```yaml
parameters:
  type: gp3
  encrypted: "true"
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
```

- **`encrypted: "true"`** — all volumes are encrypted at rest using the default AWS KMS key
- **`WaitForFirstConsumer`** — the volume is not created until a pod is scheduled, ensuring it is created in the correct availability zone

**Key files:**

| File | Purpose |
|---|---|
| `apps/03-infra-deploy/infra/Application_ebs-csi-driver.yaml` | Argo CD Application with inline Helm values (IRSA role, gp3 StorageClass) |
| `prereqs/iam-trust-policies/ebs-csi-trust-policy.json` | OIDC trust (pinned to `kube-system:ebs-csi-controller-sa`) |

The EBS CSI role uses the AWS managed policy `AmazonEBSCSIDriverPolicy` instead of a custom JSON policy — this is AWS's officially maintained least-privilege policy for the driver.

---

### 7. 🔑 External Secrets Operator

| Property | Value |
|---|---|
| **Version** | v0.12.x |
| **Helm chart** | `charts.external-secrets.io/external-secrets` |
| **Namespace** | `external-secrets` |

**What it is:** The External Secrets Operator (ESO) synchronizes secrets from external secret management systems (AWS Secrets Manager, AWS Parameter Store, HashiCorp Vault, etc.) into Kubernetes Secrets. You declare a `SecretStore` (how to connect to the provider) and an `ExternalSecret` (what secret to fetch), and ESO creates and auto-refreshes the corresponding Kubernetes Secret.

**Why it exists:** Kubernetes Secrets are base64-encoded, not encrypted. Storing sensitive values (database passwords, API keys, TLS certificates) in Git — even as SealedSecrets — has risks. External Secrets Operator provides a bridge:

- **Secrets stay in AWS Secrets Manager** (encrypted, audited, access-controlled)
- **Kubernetes Secrets are auto-populated** from the external source
- **Auto-rotation** — when the secret changes in AWS, ESO updates the Kubernetes Secret
- **No secrets in Git** — only references to secret paths

**Why it is pre-installed but not configured:** ESO is included as infrastructure readiness. No `SecretStore` or `ExternalSecret` resources are created by default because there are no secrets to manage in the demo setup. When you need to consume AWS Secrets Manager values, the operator is already running.

**Key files:**

| File | Purpose |
|---|---|
| `apps/03-infra-deploy/infra/Application_external-secrets.yaml` | Argo CD Application with inline Helm values |

---

### 8. 📱 phpinfo Application

| Property | Value |
|---|---|
| **Image** | `docker.io/library/php:8.1-alpine` |
| **Replicas** | 2 |
| **Port** | 8080 (PHP built-in server) |
| **Service** | ClusterIP :80 |
| **Ingress** | ALB, internet-facing, IP target type |
| **Security** | `runAsNonRoot: true`, `runAsUser: 82` (www-data) |

**What it is:** A minimal PHP application that serves the output of `phpinfo()` — a diagnostic page showing PHP configuration, environment variables, server information, and loaded modules. It is deployed as a demonstration workload.

**Why it exists:** phpinfo serves as an end-to-end smoke test for the entire platform stack:

- **Argo CD:** The ApplicationSet creates the Application, Argo CD syncs it
- **ALB Controller:** The Ingress resource triggers ALB creation with health checks
- **Pod networking:** Pods receive VPC IPs, ALB targets them directly
- **RBAC:** The RoleBinding grants Argo CD admin access to the phpinfo namespace
- **DNS/connectivity:** Accessing the ALB DNS name proves the full network path works

**How it works (init container pattern):**

```
┌─────────────────────────┐     ┌─────────────────────────┐
│   Init Container        │     │   Main Container        │
│   busybox:latest        │     │   php:8.1-alpine        │
│                         │     │                         │
│   Writes index.php to   │────►│   Runs:                 │
│   shared emptyDir       │     │   php -f index.php      │
│                         │     │       -S 0.0.0.0:8080   │
│   echo '<?php           │     │                         │
│    phpinfo();?>'        │     │   Serves phpinfo() on   │
│    > /src/index.php     │     │   port 8080             │
└─────────────────────────┘     └─────────────────────────┘
            │                               ▲
            └───── emptyDir (Memory) ───────┘
                   /src/ (1Mi max)
```

The init container runs first, writes `<?php phpinfo();?>` to a shared in-memory volume, then exits. The main container starts the PHP built-in web server and serves the file.

**Why `runAsUser: 82`:** The `php:8.1-alpine` image defaults to running as root (UID 0). The `securityContext.runAsNonRoot: true` policy rejects root containers. UID 82 is the `www-data` user in Alpine-based PHP images — a standard non-root user for web servers.

**Why ApplicationSet instead of a plain Application:** The ApplicationSet with a list generator demonstrates the pattern for multi-cluster or multi-environment deployment. While this single-cluster setup has only one element in the list, the same template scales to multiple clusters by adding elements:

```yaml
generators:
  - list:
      elements:
        - cluster: production
          url: https://prod-cluster-api.example.com
        - cluster: staging
          url: https://staging-cluster-api.example.com
```

**Key files:**

| File | Purpose |
|---|---|
| `apps/04-apps-deploy/install/ApplicationSet_phpinfo.yaml` | ApplicationSet with list generator |
| `gitops/components/apps/phpinfo/chart/Chart.yaml` | Helm chart metadata |
| `gitops/components/apps/phpinfo/chart/values.yaml` | Default values (ALB Ingress enabled, ClusterIP service) |
| `gitops/components/apps/phpinfo/chart/templates/deployment.yaml` | PHP deployment with init container pattern |
| `gitops/components/apps/phpinfo/chart/templates/service.yaml` | ClusterIP service on port 80 |
| `gitops/components/apps/phpinfo/chart/templates/ingress.yaml` | ALB Ingress (internet-facing, IP target) |
| `gitops/components/apps/phpinfo/chart/templates/serviceaccount.yaml` | ServiceAccount for the phpinfo pods |
| `gitops/components/apps/phpinfo/chart/templates/RoleBinding.yaml` | Grants Argo CD admin access to the namespace |

---

## IAM & Security Architecture

```
                           AWS IAM
                              │
              ┌───────────────┼───────────────┐
              │               │               │
              ▼               ▼               ▼
    ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
    │ eks-cross-   │ │ eks-alb-     │ │ eks-ebs-     │
    │ plane-role   │ │ controller-  │ │ csi-role     │
    │              │ │ role         │ │              │
    │ Trust:       │ │ Trust:       │ │ Trust:       │
    │ StringLike   │ │ StringEquals │ │ StringEquals │
    │ provider-    │ │ aws-load-    │ │ ebs-csi-     │
    │ aws-*        │ │ balancer-    │ │ controller-  │
    │              │ │ controller   │ │ sa           │
    │ Namespace:   │ │ Namespace:   │ │ Namespace:   │
    │ crossplane-  │ │ kube-system  │ │ kube-system  │
    │ system       │ │              │ │              │
    ├──────────────┤ ├──────────────┤ ├──────────────┤
    │ Permissions:  │ │ Permissions:  │ │ Permissions:  │
    │              │ │              │ │              │
    │ S3 CRUD on   │ │ Full ALB/    │ │ AmazonEBS-  │
    │ crossplane-  │ │ NLB/TG life- │ │ CSIDriver-  │
    │ demo-* only  │ │ cycle mgmt   │ │ Policy      │
    │              │ │ (standard    │ │ (AWS managed │
    │ EC2 read     │ │  AWS policy) │ │  policy)     │
    │ STS identity │ │              │ │              │
    └──────────────┘ └──────────────┘ └──────────────┘
           │                │                │
           ▼                ▼                ▼
    ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
    │ Crossplane   │ │ ALB Ctrl     │ │ EBS CSI      │
    │ provider pod │ │ pod          │ │ controller   │
    │              │ │              │ │ pod          │
    │ crossplane-  │ │ kube-system  │ │ kube-system  │
    │ system ns    │ │ ns           │ │ ns           │
    └──────────────┘ └──────────────┘ └──────────────┘
```

**Key security principles:**

1. **No static credentials anywhere.** The entire repository contains zero `AWS_ACCESS_KEY_ID` or `AWS_SECRET_ACCESS_KEY` values. All authentication is token-based via IRSA.

2. **Namespace isolation.** Each trust policy pins to a specific namespace. A ServiceAccount named `aws-load-balancer-controller` in the `default` namespace cannot assume `eks-alb-controller-role` — only the one in `kube-system`.

3. **Service account pinning.** Trust policies use `StringEquals` conditions on the `:sub` claim to match a specific ServiceAccount name. The exception is Crossplane, which uses `StringLike` with `provider-aws-*` because Crossplane creates a unique SA per provider revision (e.g., `provider-aws-s3-fa70e7e29590`).

4. **Audience validation.** All trust policies require `:aud` equals `sts.amazonaws.com`, preventing tokens issued for other audiences from being used.

5. **Least-privilege permissions.** The Crossplane policy is scoped to `arn:aws:s3:::crossplane-demo-*` — it cannot touch buckets outside that naming convention. The EBS CSI role uses the AWS-managed `AmazonEBSCSIDriverPolicy` which is maintained by AWS to be minimal.

---

## GitOps Reconciliation Model

```
         Git Repository                     Argo CD                        EKS Cluster
    ┌─────────────────────┐          ┌─────────────────────┐         ┌──────────────────┐
    │                     │  clone   │   Repo Server       │         │                  │
    │  apps/              │─────────►│   (renders Helm     │         │                  │
    │  gitops/            │  every   │    templates)        │         │                  │
    │                     │  180s    │         │            │         │                  │
    │  Desired State      │          │         ▼            │  apply  │  Live State      │
    │  (declarative)      │          │   App Controller    │────────►│  (actual)        │
    │                     │          │   (compares desired  │         │                  │
    │                     │          │    vs live, syncs)   │  watch  │                  │
    │                     │          │         ▲            │◄────────│                  │
    │                     │          │         │            │         │                  │
    │                     │          │   Diff detected?     │         │                  │
    │                     │          │   Yes → auto-sync    │         │                  │
    │                     │          │   No  → healthy      │         │                  │
    └─────────────────────┘          └─────────────────────┘         └──────────────────┘
```

**Reconciliation settings applied to all Applications:**

| Setting | Value | Meaning |
|---|---|---|
| `automated.prune` | `true` | Resources removed from Git are deleted from the cluster |
| `automated.selfHeal` | `true` | Manual changes to cluster resources are reverted |
| `ServerSideApply` | `true` | Uses Kubernetes server-side apply for conflict resolution |
| `CreateNamespace` | `true` | Namespaces are created automatically if they don't exist |
| `timeout.reconciliation` | `180s` | Argo CD polls Git every 3 minutes |

---

## Design Decisions

| Decision | Rationale |
|---|---|
| **Phased deployment (0–4)** | Each phase's components depend on the previous phase being healthy. IRSA before Argo CD, Argo CD before Crossplane, ALB Controller before Ingress workloads. |
| **NLB for Argo CD, ALB for apps** | Argo CD installs before the ALB Controller exists. NLB uses the built-in cloud-controller-manager. Apps benefit from ALB's HTTP-layer features. |
| **Family Crossplane providers** | Monolithic `provider-aws` installs 1,000+ CRDs and uses 2+ GB RAM. `provider-aws-s3` installs ~15 CRDs and uses ~200 MB. Critical on a single-node cluster. |
| **gp3 as default StorageClass** | 20% cheaper than gp2, configurable IOPS/throughput, encrypted by default. gp2 in-tree provisioner is deprecated. |
| **ApplicationSet for phpinfo** | Demonstrates the multi-cluster deployment pattern even on a single cluster. Adding clusters requires only adding list elements, not new manifests. |
| **Init container for phpinfo** | The base `php:8.1-alpine` image has no application code. The init container writes the script at startup, keeping the deployment self-contained with no custom image build. |
| **`runAsUser: 82`** | The PHP Alpine image runs as root by default. Pod security policies require `runAsNonRoot`. UID 82 is the standard `www-data` user in Alpine. |
| **External Secrets pre-installed** | Included as infrastructure readiness. No secrets to manage in the demo, but the operator is ready when needed. Avoids a Phase 3 re-deployment later. |
| **Single-node cluster** | Development/demo scope. All manifests are parameterized for production scaling (replica counts, pod anti-affinity, multi-AZ). |
| **`StringLike` for Crossplane trust** | Crossplane creates a unique ServiceAccount per provider revision (e.g., `provider-aws-s3-fa70e7e29590`). A `StringEquals` match would break on every provider upgrade. |
