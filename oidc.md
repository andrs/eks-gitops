# Crossplane Provider & OIDC — Why They Are Used and How They Work

This document explains the three layers of Crossplane (framework, provider, config), why we chose the family provider architecture, why Crossplane is used instead of other infrastructure-as-code tools, and how the OIDC identity system works between EKS and AWS IAM.

---

## Table of Contents

- [Where Does OIDC Run — Inside or Outside the Cluster?](#where-does-oidc-run--inside-or-outside-the-cluster)
  - [The OIDC Issuer Endpoint (inside EKS)](#the-oidc-issuer-endpoint-inside-eks)
  - [The IAM OIDC Identity Provider (outside the cluster, in AWS IAM)](#the-iam-oidc-identity-provider-outside-the-cluster-in-aws-iam)
  - [The EKS Pod Identity Webhook (inside EKS)](#the-eks-pod-identity-webhook-inside-eks)
  - [How They Work Together](#how-they-work-together-step-by-step)
- [The Three Layers of Crossplane](#the-three-layers)
  - [Layer 1: Crossplane (the framework)](#layer-1-crossplane-the-framework)
  - [Layer 2: Provider (the AWS knowledge)](#layer-2-provider-the-aws-knowledge)
  - [Layer 3: ProviderConfig (the credentials)](#layer-3-providerconfig-the-credentials)
- [Why Family Provider Instead of Monolithic](#why-family-provider-provider-aws-s3-instead-of-monolithic-provider-aws)
- [Why Crossplane Instead of Terraform or CloudFormation](#why-crossplane-instead-of-terraform-or-cloudformation)

---

## Where Does OIDC Run — Inside or Outside the Cluster?

A common misconception is that the "OIDC provider" runs inside the EKS cluster. **It does not.** There are actually three separate components involved in the OIDC/IRSA system, and they live in different places:

```
Inside EKS (AWS-managed control plane)          AWS IAM (global service)
┌────────────────────────────────────┐          ┌────────────────────────────────┐
│                                    │          │                                │
│  1. OIDC Issuer Endpoint           │          │  2. IAM OIDC Identity Provider │
│                                    │          │                                │
│  - Part of the EKS control plane   │          │  - A configuration object in   │
│  - Signs JWT tokens for pods       │          │    your AWS account's IAM      │
│  - Publishes public keys at        │          │  - Tells IAM: "trust tokens    │
│    /.well-known/openid-config      │          │    signed by this issuer URL"  │
│  - Runs automatically on EVERY     │          │  - Stores the issuer URL and   │
│    EKS cluster                     │  "trust" │    the TLS thumbprint          │
│  - You do NOT create this          │─────────►│  - Validates tokens when STS   │
│                                    │          │    receives them               │
│                                    │          │  - YOU must create this        │
│  3. Pod Identity Webhook           │          │    (prereqs/00-create-oidc-    │
│                                    │          │     provider.sh)               │
│  - Mutating admission webhook      │          │                                │
│  - Runs automatically on EVERY     │          └────────────────────────────────┘
│    EKS cluster                     │
│  - Injects tokens + env vars into  │
│    pods with annotated SAs         │
│  - You do NOT create this          │
│                                    │
└────────────────────────────────────┘
```

### The OIDC Issuer Endpoint (inside EKS)

**What it is:** A web endpoint hosted by AWS as part of the EKS control plane. Every EKS cluster gets one automatically.

**URL:** `https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7`

**What it does:**

1. **Signs JWT tokens.** When the Kubernetes API server creates a ServiceAccount token for a pod, it signs it with a private key. The corresponding public key is published at the OIDC issuer endpoint.

2. **Publishes the OpenID Connect discovery document.** At the URL `<issuer>/.well-known/openid-configuration`, it publishes metadata including the JWKS (JSON Web Key Set) URL — the endpoint where AWS STS can download the public keys to verify token signatures.

You can inspect it yourself:

```bash
# The discovery document
curl -s https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7/.well-known/openid-configuration

# Returns:
# {
#   "issuer": "https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7",
#   "jwks_uri": "https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7/keys",
#   "authorization_endpoint": "urn:kubernetes:programmatic_authorization",
#   "response_types_supported": ["id_token"],
#   "subject_types_supported": ["public"],
#   "id_token_signing_alg_values_supported": ["RS256"]
# }

# The public keys (JWKS)
curl -s https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7/keys

# Returns the RSA public keys that STS uses to verify token signatures
```

**Key point:** This endpoint exists on every EKS cluster from the moment it's created. You don't create it, configure it, or manage it. It's a built-in feature of the EKS control plane.

### The IAM OIDC Identity Provider (outside the cluster, in AWS IAM)

**What it is:** An IAM resource in your AWS account that tells IAM: "I trust tokens signed by this external OIDC issuer."

**ARN:** `arn:aws:iam::992382824243:oidc-provider/oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7`

**What it does:**

When AWS STS receives an `AssumeRoleWithWebIdentity` call with a JWT token, it needs to verify the token is legitimate. STS does this by:

1. Reading the `iss` (issuer) claim from the token
2. Looking up the IAM OIDC Identity Provider that matches that issuer URL
3. If no matching provider exists → `InvalidIdentityToken: No OpenIDConnect provider found`
4. If it exists → STS downloads the public keys from the issuer's JWKS endpoint, verifies the token signature, and checks the `aud` (audience) claim matches the provider's client-id-list

**Why EKS doesn't create it automatically:**

EKS creates the OIDC issuer (the endpoint that signs tokens), but does **NOT** register the IAM OIDC Identity Provider (the trust declaration in IAM). This is intentional:

- Not every cluster needs IRSA — some clusters use node-level IAM roles or static credentials
- Creating an OIDC provider is a **trust declaration** — it says "any pod in this cluster that matches a trust policy can assume IAM roles." The cluster admin should explicitly authorize this
- It's a one-time setup per cluster, not something that needs to happen automatically

**How we create it:**

```bash
# prereqs/00-create-oidc-provider.sh

# 1. Get the OIDC issuer URL from the EKS cluster
OIDC_URL=$(aws eks describe-cluster --name public-endpoint-cluster \
  --query 'cluster.identity.oidc.issuer' --output text)
# Returns: https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7

# 2. Get the TLS thumbprint of the issuer's certificate
#    (AWS uses this to verify it's connecting to the real OIDC endpoint, not an impersonator)
THUMBPRINT=$(openssl s_client -servername "$OIDC_HOSTPATH" -showcerts \
  -connect "${OIDC_HOSTPATH}:443" </dev/null 2>/dev/null \
  | openssl x509 -fingerprint -sha1 -noout \
  | sed 's/.*=//; s/://g' | tr '[:upper:]' '[:lower:]')

# 3. Register the provider with IAM
aws iam create-open-id-connect-provider \
  --url "$OIDC_URL" \
  --client-id-list sts.amazonaws.com \
  --thumbprint-list "$THUMBPRINT"
```

The `--client-id-list sts.amazonaws.com` tells IAM that tokens with audience (`aud`) claim equal to `sts.amazonaws.com` are valid. This matches the audience that the EKS pod identity webhook injects into projected ServiceAccount tokens.

The `--thumbprint-list` provides the SHA-1 fingerprint of the TLS certificate used by the OIDC issuer endpoint. AWS uses this to verify it's downloading public keys from the legitimate issuer, not a man-in-the-middle.

### The EKS Pod Identity Webhook (inside EKS)

**What it is:** A mutating admission webhook that runs automatically in every EKS cluster. You don't install it, configure it, or manage it.

**What it does:**

When a pod is created with a ServiceAccount that has the `eks.amazonaws.com/role-arn` annotation, the webhook intercepts the pod creation request and **mutates** the pod spec to inject:

1. **Environment variable** `AWS_ROLE_ARN` — the IAM role ARN from the annotation
2. **Environment variable** `AWS_WEB_IDENTITY_TOKEN_FILE` — the path to the projected token (`/var/run/secrets/eks.amazonaws.com/serviceaccount/token`)
3. **A projected volume** — mounts a JWT token signed by the OIDC issuer into the pod

```
Before webhook (what you write):              After webhook (what actually runs):

apiVersion: v1                                apiVersion: v1
kind: Pod                                     kind: Pod
spec:                                         spec:
  serviceAccountName: my-sa                     serviceAccountName: my-sa
  containers:                                   containers:
  - name: app                                   - name: app
    image: my-image                               image: my-image
                                                  env:                              ← INJECTED
                                                  - name: AWS_ROLE_ARN              ← INJECTED
                                                    value: arn:aws:iam::...:role/x  ← INJECTED
                                                  - name: AWS_WEB_IDENTITY_TOKEN_FILE  ← INJECTED
                                                    value: /var/run/secrets/eks...     ← INJECTED
                                                  volumeMounts:                     ← INJECTED
                                                  - name: aws-iam-token             ← INJECTED
                                                    mountPath: /var/run/secrets/...  ← INJECTED
                                                volumes:                            ← INJECTED
                                                - name: aws-iam-token               ← INJECTED
                                                  projected:                        ← INJECTED
                                                    sources:                        ← INJECTED
                                                    - serviceAccountToken:          ← INJECTED
                                                        audience: sts.amazonaws.com ← INJECTED
                                                        expirationSeconds: 86400    ← INJECTED
```

**Key point:** You never see this mutation directly. When you `kubectl get pod -o yaml`, you'll see the injected env vars and volumes. This is the webhook doing its job transparently.

### How They Work Together (Step by Step)

Here is the complete flow showing where each component runs and what it does:

```
Step 1 (Kubernetes)
  Pod is created with ServiceAccount that has eks.amazonaws.com/role-arn annotation
       │
       ▼
Step 2 (EKS control plane — Pod Identity Webhook)
  Webhook mutates the pod: injects AWS_ROLE_ARN, AWS_WEB_IDENTITY_TOKEN_FILE, projected volume
       │
       ▼
Step 3 (EKS control plane — OIDC Issuer)
  The projected volume contains a JWT token SIGNED by the OIDC issuer's private key
  Token claims: iss=<OIDC URL>, sub=system:serviceaccount:<ns>:<sa>, aud=sts.amazonaws.com
       │
       ▼
Step 4 (Inside the pod — AWS SDK)
  The AWS SDK detects the env vars and reads the token from the mounted file
  SDK calls: sts:AssumeRoleWithWebIdentity(RoleArn=<from env>, WebIdentityToken=<the JWT>)
       │
       ▼
Step 5 (AWS STS — global service, outside the cluster)
  STS reads the token's "iss" claim
  STS looks for an IAM OIDC Identity Provider matching that issuer URL
  ┌─ NOT FOUND → "InvalidIdentityToken: No OpenIDConnect provider found" → FAIL
  └─ FOUND → continue
       │
       ▼
Step 6 (AWS STS — token validation)
  STS downloads the public keys from the OIDC issuer's JWKS endpoint
  STS verifies the JWT signature using those public keys
  STS checks: does the token's "aud" = "sts.amazonaws.com"?
  STS checks: is the token expired?
  ┌─ ANY CHECK FAILS → "InvalidIdentityToken" → FAIL
  └─ ALL CHECKS PASS → continue
       │
       ▼
Step 7 (AWS IAM — trust policy evaluation)
  IAM reads the IAM Role's trust policy
  IAM checks the Condition block:
    Does ":sub" match the token's "sub" claim?
    (e.g., "system:serviceaccount:kube-system:aws-load-balancer-controller")
  ┌─ NO MATCH → "AccessDenied" → FAIL
  └─ MATCH → continue
       │
       ▼
Step 8 (AWS STS — credential issuance)
  STS issues temporary credentials:
  {
    AccessKeyId: "ASIA...",
    SecretAccessKey: "...",
    SessionToken: "...",
    Expiration: "2026-11-27T13:00:00Z"   (default: 1 hour)
  }
       │
       ▼
Step 9 (Inside the pod — AWS SDK)
  SDK uses the temporary credentials for the actual AWS API call
  (e.g., s3:CreateBucket, elasticloadbalancing:CreateLoadBalancer)
       │
       ▼
Step 10 (AWS IAM — permission policy evaluation)
  IAM evaluates the Permission Policy attached to the role
  ┌─ ACTION DENIED → "AccessDenied: not authorized to perform s3:GetBucketCORS" → FAIL
  └─ ACTION ALLOWED → SUCCESS ✓
```

### What lives where — Summary

| Component | Location | Created by | Purpose |
|---|---|---|---|
| **OIDC Issuer Endpoint** | EKS control plane (AWS-managed) | AWS automatically (every EKS cluster) | Signs JWT tokens, publishes public keys |
| **IAM OIDC Identity Provider** | AWS IAM (global) | You (`prereqs/00-create-oidc-provider.sh`) | Tells IAM to trust tokens from this EKS cluster |
| **Pod Identity Webhook** | EKS control plane (AWS-managed) | AWS automatically (every EKS cluster) | Injects tokens + env vars into annotated pods |
| **IAM Roles** | AWS IAM (global) | You (`prereqs/02-create-irsa-roles.sh`) | Define who can assume (trust) and what they can do (permissions) |
| **ServiceAccount annotations** | Kubernetes (in-cluster) | Helm charts / DeploymentRuntimeConfig | Link a pod identity to an IAM role ARN |
| **JWT Token** | Pod filesystem (in-cluster) | Projected by kubelet + signed by OIDC issuer | The credential the pod presents to AWS STS |
| **AWS STS** | AWS global service | AWS (always available) | Validates tokens and issues temporary credentials |

### Common misconception: "The OIDC provider runs in the cluster"

This is incorrect. The term "OIDC provider" is confusing because it refers to two things:

1. **The OIDC issuer** (inside EKS) — the endpoint that **signs** tokens and **publishes** public keys. This is part of the EKS control plane.
2. **The IAM OIDC Identity Provider** (in AWS IAM) — the IAM resource that **trusts** tokens from that issuer. This is a configuration object in your AWS account.

The issuer exists automatically. The IAM provider must be created explicitly. Without the IAM provider, the issuer still signs tokens — but AWS has no idea those tokens are legitimate and rejects them all.

---

## The Three Layers

### Layer 1: Crossplane (the framework)

```yaml
# Application_crossplane.yaml
chart: crossplane
targetRevision: "1.17.*"
```

Crossplane is the **engine**. It extends the Kubernetes API so you can manage cloud resources the same way you manage pods — with YAML manifests, `kubectl`, and reconciliation loops.

But Crossplane by itself **knows nothing about AWS**. It is cloud-agnostic. It just provides the framework: the package manager, the reconciliation engine, the runtime for providers.

Think of it like a web browser — it can render pages, but without websites it does nothing.

---

### Layer 2: Provider (the AWS knowledge)

```yaml
# Provider_upjet-aws.yaml
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-aws-s3
spec:
  package: xpkg.upbound.io/upbound/provider-aws-s3:v1.16.0
  runtimeConfigRef:
    name: irsa-config
```

The **Provider** is a plugin that teaches Crossplane how to talk to a specific cloud. When you install `provider-aws-s3`, it does two things:

**1. Installs CRDs (Custom Resource Definitions):**

The Provider registers new Kubernetes resource types. After installation, the Kubernetes API server understands resources like:

```yaml
apiVersion: s3.aws.upbound.io/v1beta1
kind: Bucket
metadata:
  name: crossplane-demo-test
spec:
  forProvider:
    region: eu-west-1
```

Before the Provider is installed, `kubectl apply` on this YAML would return `error: the server doesn't have a resource type "Bucket"`. The Provider makes `Bucket` a first-class Kubernetes resource.

**2. Runs a controller pod:**

The Provider deploys a controller pod in `crossplane-system` that watches for these CRDs and translates them to AWS API calls:

```
Kubernetes                           Provider Controller                    AWS
                                     (runs in a pod)
┌──────────┐    watch              ┌──────────────────┐    API call       ┌─────┐
│  Bucket  │───────────────────────│  Sees new Bucket  │─────────────────│ S3  │
│  CR      │                      │  resource, calls  │                 │     │
│  created │                      │  s3:CreateBucket  │                 │     │
└──────────┘                      └──────────────────┘                 └─────┘
                                          │
                                          │  every 60s: observe
                                          │  calls s3:GetBucket*
                                          ▼
                                  Updates status:
                                  SYNCED: True
                                  READY: True
```

The controller runs a **continuous reconciliation loop**:

- **Create:** When you `kubectl apply` a Bucket, the controller calls `s3:CreateBucket`
- **Observe:** Every ~60 seconds, it reads the real state from AWS (`s3:GetBucketLocation`, `s3:GetBucketTagging`, `s3:GetBucketCORS`, etc.) and compares it to the spec
- **Update:** If someone changes the bucket in the AWS console, the controller detects drift and reverts it
- **Delete:** When you `kubectl delete` the Bucket, the controller calls `s3:DeleteBucket`

---

### Layer 3: ProviderConfig (the credentials)

```yaml
# ProviderConfig_default.yaml
apiVersion: aws.upbound.io/v1beta1
kind: ProviderConfig
metadata:
  name: default
spec:
  credentials:
    source: IRSA
```

The Provider knows **how** to call AWS APIs, but not **as whom**. ProviderConfig tells it which authentication method to use. `source: IRSA` means: "Use the OIDC token projected into this pod by the EKS Pod Identity Webhook to assume an IAM role."

The three layers summarized:

```
Crossplane          "I can manage cloud resources"        (the engine)
     │
     ▼
Provider            "I know how to talk to AWS S3"        (the knowledge)
     │
     ▼
ProviderConfig      "I authenticate as eks-crossplane-role via IRSA"  (the identity)
```

---

## Why Family Provider (`provider-aws-s3`) Instead of Monolithic (`provider-aws`)

There are two ways to install AWS support:

### Option A: Monolithic provider (we DON'T use this)

```yaml
package: xpkg.upbound.io/upbound/provider-aws:v1.16.0
```

Installs **everything**: S3, EC2, RDS, Lambda, DynamoDB, EKS, IAM, Route53, CloudFront, SQS, SNS... ~1,200 CRDs.

| Metric | Value |
|---|---|
| CRDs installed | ~1,200 |
| Memory usage | 2–4 GB |
| Startup time | 3–5 minutes (registers 1,200 CRDs with API server) |
| API server load | High (watches 1,200 resource types) |

### Option B: Family provider (what we use)

```yaml
package: xpkg.upbound.io/upbound/provider-aws-s3:v1.16.0
```

Installs **only S3**: Bucket, BucketPolicy, BucketNotification, BucketVersioning, etc. ~15 CRDs.

| Metric | Value |
|---|---|
| CRDs installed | ~15 |
| Memory usage | ~200 MB |
| Startup time | ~15 seconds |
| API server load | Minimal |

**Why this matters for us:** We have a single-node cluster with ~2 CPU and ~7 GB RAM. The monolithic provider would consume 30–50% of available memory just sitting idle. The family provider uses ~3%.

When you install `provider-aws-s3`, it automatically pulls `provider-family-aws` as a dependency — this is the shared package containing the AWS SDK client, IRSA authentication logic, and the `ProviderConfig` CRD. All family providers share this base:

```
                    ┌─────────────────────┐
                    │ provider-family-aws  │  Shared: AWS SDK, auth, ProviderConfig CRD
                    │ (auto-installed)     │
                    └──────────┬──────────┘
                               │
              ┌────────────────┼────────────────┐
              │                │                │
              ▼                ▼                ▼
     ┌──────────────┐ ┌──────────────┐ ┌──────────────┐
     │provider-aws- │ │provider-aws- │ │provider-aws- │
     │s3            │ │ec2           │ │rds           │
     │              │ │              │ │              │
     │ Bucket       │ │ VPC          │ │ Instance     │
     │ BucketPolicy │ │ Subnet       │ │ Cluster      │
     │ BucketACL    │ │ SecurityGroup│ │ SubnetGroup  │
     │ ...          │ │ ...          │ │ ...          │
     └──────────────┘ └──────────────┘ └──────────────┘
      We install       Need VPCs?       Need databases?
      this one         Add this later   Add this later
```

You can install more family providers later without reinstalling Crossplane. Just create another `Provider` resource:

```yaml
apiVersion: pkg.crossplane.io/v1
kind: Provider
metadata:
  name: provider-aws-ec2
spec:
  package: xpkg.upbound.io/upbound/provider-aws-ec2:v1.16.0
  runtimeConfigRef:
    name: irsa-config   # Same IRSA config, same IAM role
```

---

## Why Crossplane Instead of Terraform or CloudFormation

| Feature | Crossplane | Terraform | CloudFormation |
|---|---|---|---|
| **Where it runs** | Inside the cluster (pod) | Outside (CI pipeline, laptop) | AWS service |
| **State management** | Kubernetes etcd (automatic) | `.tfstate` file (you manage it) | AWS-managed |
| **Drift detection** | Continuous (every ~60s) | Only when you run `terraform plan` | Drift detection is opt-in |
| **Drift correction** | Automatic | Manual (`terraform apply`) | Manual |
| **GitOps compatible** | Native — it's a Kubernetes resource | Requires a wrapper (Atlantis, Flux TF controller) | Requires custom pipeline |
| **Auth model** | IRSA (pod identity) | Static credentials or env vars in CI | IAM role for CloudFormation service |
| **Rollback** | `git revert` → Argo CD syncs → Crossplane deletes/updates | `git revert` + `terraform apply` | Stack rollback |

### The key advantage

Crossplane turns AWS infrastructure into the same GitOps workflow as application deployments:

```
Change a YAML file in Git
        │
        ▼
Argo CD detects the change (polling every 180s)
        │
        ▼
Argo CD syncs the manifest to the cluster
        │
        ▼
Crossplane controller sees the new/updated resource
        │
        ▼
Crossplane calls the AWS API (s3:CreateBucket, s3:PutBucketTagging, etc.)
        │
        ▼
AWS resource created/updated/deleted
```

One tool, one workflow, one audit trail — for both applications (Deployments, Services, Ingresses) and infrastructure (S3 buckets, RDS instances, VPCs).

### How the reconciliation chain works end-to-end

```
Git repo                 Argo CD                 Crossplane              AWS
┌──────────┐           ┌──────────┐           ┌──────────────┐        ┌──────┐
│ Bucket   │  poll     │ Detects  │  sync     │ provider-aws │  API   │      │
│ manifest │──────────►│ change   │──────────►│ -s3 sees new │───────►│  S3  │
│ in Git   │  180s     │ OutOfSync│  apply    │ Bucket CR    │  call  │      │
└──────────┘           └──────────┘           └──────────────┘        └──────┘
                                                     │
                                                     │ observe every 60s
                                                     ▼
                                              Drift detected?
                                              Yes → revert to spec
                                              No  → SYNCED: True
```

There are **two reconciliation loops** working together:

1. **Argo CD loop (Git → Cluster):** Ensures the Kubernetes manifests in the cluster match Git. If someone deletes the Bucket CR from the cluster, Argo CD recreates it.

2. **Crossplane loop (Cluster → AWS):** Ensures the AWS resource matches the Kubernetes CR. If someone modifies the S3 bucket in the AWS console, Crossplane reverts it.

Together, they guarantee: **Git is the single source of truth for both the Kubernetes state and the AWS state.**
