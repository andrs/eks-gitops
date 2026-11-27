# Service Accounts, IRSA, IAM & OIDC — How Everything Connects

This document explains every identity and networking component in the EKS GitOps platform, why each one exists, and how they relate to each other. The goal is that you can follow the chain from a pod running inside Kubernetes all the way to an AWS API call, and understand why every link in that chain is necessary.

---

## Table of Contents

- [The Problem: Pods Need AWS Permissions](#the-problem-pods-need-aws-permissions)
- [The Solution: The Trust Chain](#the-solution-the-trust-chain)
- [Component 1: Kubernetes Service Account](#component-1-kubernetes-service-account)
- [Component 2: IAM OIDC Provider](#component-2-iam-oidc-provider)
- [Component 3: IRSA (IAM Roles for Service Accounts)](#component-3-irsa-iam-roles-for-service-accounts)
- [Component 4: IAM Policies (Permissions)](#component-4-iam-policies-permissions)
- [Component 5: IAM Trust Policies (Who Can Assume)](#component-5-iam-trust-policies-who-can-assume)
- [Component 6: Subnet Tags](#component-6-subnet-tags)
- [How Everything Connects: End-to-End Flow](#how-everything-connects-end-to-end-flow)
- [The Three IRSA Chains in This Platform](#the-three-irsa-chains-in-this-platform)
- [What Happens Without Each Component](#what-happens-without-each-component)

---

## The Problem: Pods Need AWS Permissions

The controllers in this platform need to call AWS APIs:

| Controller | What It Needs to Do in AWS |
|---|---|
| **Crossplane** | Create/delete S3 buckets |
| **ALB Controller** | Create/modify Application Load Balancers, target groups, listeners |
| **EBS CSI Driver** | Create/attach/delete EBS volumes |

Kubernetes pods run inside the cluster. AWS APIs live outside the cluster. The pod must prove to AWS that it is authorized to perform the action. The question is: **how does a pod authenticate to AWS?**

### The Old Way (Static Credentials) — Don't Do This

```
Pod → reads AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY from a Kubernetes Secret → calls AWS API
```

Problems:
- The credentials are **long-lived** (they never expire unless you rotate them manually)
- They are **stored in etcd** (the Kubernetes Secret), which may not be encrypted
- They can be **leaked** through logs, environment dumps, or compromised pods
- **Any pod** that can read the Secret gets the same permissions — no pod-level isolation
- You must build a **rotation process** or the credentials live forever

### The New Way (IRSA) — What We Use

```
Pod → presents a short-lived JWT token → AWS STS validates it via OIDC → returns temporary credentials → pod calls AWS API
```

Benefits:
- Credentials are **short-lived** (15 minutes to 12 hours, automatically refreshed)
- **No secrets stored** anywhere — not in Git, not in Kubernetes, not in environment variables
- **Pod-level isolation** — each ServiceAccount gets its own IAM role
- **Auditable** — every API call in CloudTrail shows which pod identity made it
- **Automatic rotation** — the token is re-projected by the kubelet before it expires

IRSA is the mechanism that makes this work. But IRSA is not one thing — it is a **chain of five components** that must all be in place.

---

## The Solution: The Trust Chain

Here are the five components and how they form a chain:

```
┌──────────────────┐    ┌──────────────────┐    ┌──────────────────┐    ┌──────────────────┐    ┌──────────────────┐
│   1. Kubernetes  │    │   2. IAM OIDC    │    │   3. IRSA        │    │   4. IAM Trust   │    │   5. IAM         │
│   Service        │───►│   Provider       │───►│   Annotation     │───►│   Policy         │───►│   Permission     │
│   Account        │    │                  │    │   on the SA      │    │   on the Role    │    │   Policy         │
│                  │    │                  │    │                  │    │                  │    │                  │
│ "I am this pod"  │    │ "AWS, trust      │    │ "This SA maps    │    │ "Only this SA    │    │ "This role can   │
│                  │    │  tokens from     │    │  to this IAM     │    │  can assume      │    │  do these AWS    │
│                  │    │  this cluster"   │    │  role"           │    │  this role"      │    │  actions"        │
└──────────────────┘    └──────────────────┘    └──────────────────┘    └──────────────────┘    └──────────────────┘
     Kubernetes               AWS IAM                Kubernetes              AWS IAM                 AWS IAM
     (in-cluster)            (global)              (in-cluster)             (global)                (global)
```

If **any single link** is missing, the chain breaks and the pod cannot authenticate to AWS.

---

## Component 1: Kubernetes Service Account

### What It Is

A ServiceAccount is a Kubernetes-native identity assigned to pods. Every pod runs as a ServiceAccount — if you don't specify one, Kubernetes assigns the `default` ServiceAccount in that namespace.

### Why It Exists

The ServiceAccount serves two purposes:

1. **Kubernetes RBAC identity** — determines what the pod can do inside the cluster (read Secrets, list Pods, etc.)
2. **IRSA identity** — the JWT token projected into the pod carries the ServiceAccount name and namespace, which AWS uses to decide which IAM role the pod can assume

### Where It Is Configured

Each controller creates its own ServiceAccount during Helm installation:

| Controller | ServiceAccount Name | Namespace | Created By |
|---|---|---|---|
| Crossplane provider | `provider-aws-s3-<revision>` | `crossplane-system` | Crossplane (auto-generated per provider revision) |
| ALB Controller | `aws-load-balancer-controller` | `kube-system` | Helm chart (`serviceAccount.create: true`) |
| EBS CSI Driver | `ebs-csi-controller-sa` | `kube-system` | Helm chart |

### What the Pod Sees

When a pod starts, Kubernetes projects a JWT token into the filesystem at:

```
/var/run/secrets/eks.amazonaws.com/serviceaccount/token
```

This token contains claims like:

```json
{
  "iss": "https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7",
  "sub": "system:serviceaccount:kube-system:aws-load-balancer-controller",
  "aud": "sts.amazonaws.com",
  "exp": 1732752000
}
```

Key fields:
- **`iss`** (issuer) — the EKS cluster's OIDC URL. Tells AWS which cluster issued this token.
- **`sub`** (subject) — `system:serviceaccount:<namespace>:<name>`. The pod's identity.
- **`aud`** (audience) — `sts.amazonaws.com`. Proves the token was issued for AWS STS, not for some other service.
- **`exp`** (expiration) — the token expires and is automatically re-projected before expiry.

### Relationship to Other Components

```
ServiceAccount ──────► JWT token (projected into pod)
                            │
                            │  contains "sub" = "system:serviceaccount:kube-system:aws-load-balancer-controller"
                            │
                            ▼
                       AWS STS checks this "sub" against the IAM Trust Policy
```

**Without a ServiceAccount:** The pod has no identity. No JWT token is projected. The AWS SDK has no token to present to STS. All AWS API calls fail with `NoCredentialProviders`.

---

## Component 2: IAM OIDC Provider

### What It Is

An IAM OIDC (OpenID Connect) Identity Provider is an AWS IAM entity that tells AWS: **"I trust tokens issued by this external identity system."** In our case, the external identity system is the EKS cluster's Kubernetes API server.

### Why It Exists

AWS IAM does not natively understand Kubernetes ServiceAccount tokens. The OIDC provider is the **bridge** between the two identity systems. It tells AWS:

> "When someone presents a JWT signed by `https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7`, that token is legitimate. You can trust the claims inside it (the `sub`, `aud`, etc.) and use them to authorize IAM role assumption."

### How It Is Created

```bash
# prereqs/00-create-oidc-provider.sh

# 1. Get the OIDC issuer URL from the EKS cluster
OIDC_URL=$(aws eks describe-cluster --name public-endpoint-cluster \
  --query 'cluster.identity.oidc.issuer' --output text)
# Returns: https://oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7

# 2. Get the TLS thumbprint (AWS verifies the OIDC server's TLS certificate)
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

The `--client-id-list sts.amazonaws.com` tells AWS that tokens with audience `sts.amazonaws.com` are valid — this matches the `aud` claim in the projected ServiceAccount token.

### Why EKS Doesn't Create It Automatically

EKS creates the OIDC issuer URL (every cluster gets one), but does **not** register the IAM OIDC provider. This is intentional — not every cluster needs IRSA, and creating an OIDC provider is a one-way trust declaration that the cluster admin should explicitly authorize.

### Relationship to Other Components

```
EKS Cluster  ───creates───►  OIDC Issuer URL
                                    │
                                    │  "I sign tokens at this URL"
                                    ▼
IAM OIDC Provider  ───tells AWS───►  "Trust tokens signed by this URL"
                                    │
                                    │  "Validate their aud = sts.amazonaws.com"
                                    ▼
AWS STS  ───uses during───►  AssumeRoleWithWebIdentity
```

**Without the OIDC Provider:** AWS STS has no way to validate the JWT token. The `AssumeRoleWithWebIdentity` call returns `InvalidIdentityToken: No OpenIDConnect provider found for issuer`. The pod cannot get AWS credentials.

---

## Component 3: IRSA (IAM Roles for Service Accounts)

### What It Is

IRSA is not a single resource — it is the **pattern** of linking a Kubernetes ServiceAccount to an AWS IAM Role through an annotation. The annotation is the glue:

```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: aws-load-balancer-controller
  namespace: kube-system
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::992382824243:role/eks-alb-controller-role
```

### Why It Exists

The annotation tells the **EKS Pod Identity Webhook** (a mutating admission webhook that runs automatically in every EKS cluster) to inject AWS credential configuration into any pod using this ServiceAccount. When the webhook sees a pod with an annotated ServiceAccount, it mutates the pod spec to add:

1. An environment variable `AWS_ROLE_ARN=arn:aws:iam::992382824243:role/eks-alb-controller-role`
2. An environment variable `AWS_WEB_IDENTITY_TOKEN_FILE=/var/run/secrets/eks.amazonaws.com/serviceaccount/token`
3. A projected volume mount that places the OIDC JWT token at that path

The AWS SDK (in any language) automatically detects these environment variables and uses them to call `sts:AssumeRoleWithWebIdentity`.

### How It Is Configured for Each Controller

**ALB Controller** — configured via Helm values in `Application_alb-controller.yaml`:

```yaml
serviceAccount:
  create: true
  name: aws-load-balancer-controller
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::992382824243:role/eks-alb-controller-role
```

**EBS CSI Driver** — configured via Helm values in `Application_ebs-csi-driver.yaml`:

```yaml
controller:
  serviceAccount:
    annotations:
      eks.amazonaws.com/role-arn: arn:aws:iam::992382824243:role/eks-ebs-csi-role
```

**Crossplane** — configured via `DeploymentRuntimeConfig` (because Crossplane manages its own ServiceAccounts):

```yaml
# DeploymentRuntimeConfig_irsa.yaml
apiVersion: pkg.crossplane.io/v1beta1
kind: DeploymentRuntimeConfig
metadata:
  name: irsa-config
spec:
  serviceAccountTemplate:
    metadata:
      annotations:
        eks.amazonaws.com/role-arn: arn:aws:iam::992382824243:role/eks-crossplane-role
```

Crossplane creates a new ServiceAccount for each provider revision (e.g., `provider-aws-s3-fa70e7e29590`). The `DeploymentRuntimeConfig` is a template that tells Crossplane to add the IRSA annotation to whatever ServiceAccount it creates.

### The Authentication Flow (Step by Step)

```
1. Pod starts with an annotated ServiceAccount
         │
         ▼
2. EKS Pod Identity Webhook mutates the pod:
   - Injects AWS_ROLE_ARN env var
   - Injects AWS_WEB_IDENTITY_TOKEN_FILE env var
   - Mounts projected JWT token at /var/run/secrets/eks.amazonaws.com/serviceaccount/token
         │
         ▼
3. AWS SDK inside the pod detects the env vars
         │
         ▼
4. SDK reads the JWT token from the mounted file
         │
         ▼
5. SDK calls AWS STS: AssumeRoleWithWebIdentity(
     RoleArn = "arn:aws:iam::992382824243:role/eks-alb-controller-role",
     WebIdentityToken = "<the JWT>",
     RoleSessionName = "botocore-session-..."
   )
         │
         ▼
6. AWS STS validates:
   a. Is there an IAM OIDC Provider for the token's "iss"?    → YES (we created it in step 00)
   b. Does the token's "aud" match the OIDC provider's client-id-list?  → YES ("sts.amazonaws.com")
   c. Does the IAM Role's trust policy allow this "sub"?    → YES (trust policy condition matches)
   d. Is the token expired?    → NO (kubelet refreshes it)
         │
         ▼
7. STS returns temporary credentials:
   {
     AccessKeyId: "ASIA...",
     SecretAccessKey: "...",
     SessionToken: "...",
     Expiration: "2026-11-27T13:00:00Z"
   }
         │
         ▼
8. SDK uses these temporary credentials for the actual AWS API call
   (e.g., s3:CreateBucket, elasticloadbalancing:CreateLoadBalancer)
         │
         ▼
9. AWS checks the IAM Permission Policy attached to the role
   → If allowed: success
   → If denied: AccessDenied error
```

### Relationship to Other Components

IRSA is the **central link** that connects everything:

```
Kubernetes ServiceAccount ──(annotation)──► IAM Role ARN
         │                                       │
         ▼                                       ▼
    JWT Token (iss, sub, aud)              Trust Policy (who can assume)
         │                                       │
         ▼                                       ▼
    OIDC Provider (validates iss)          Permission Policy (what they can do)
```

**Without the IRSA annotation:** The EKS Pod Identity Webhook does not inject anything. The pod has no `AWS_ROLE_ARN`, no `AWS_WEB_IDENTITY_TOKEN_FILE`, no projected token. The AWS SDK finds no credentials and all API calls fail.

---

## Component 4: IAM Policies (Permissions)

### What They Are

IAM Permission Policies define **what actions** a role is allowed to perform on **which AWS resources**. They are the authorization layer — after the pod has proven its identity (via IRSA + OIDC), the permission policy decides whether the specific API call is allowed.

### Why They Exist

Each controller needs a different set of AWS permissions. Giving all controllers the same broad policy would violate the principle of least privilege — a compromised Crossplane pod should not be able to create load balancers, and a compromised ALB Controller pod should not be able to create S3 buckets.

### The Three Permission Policies

#### Crossplane — `prereqs/iam-policies/crossplane-policy.json`

```json
{
  "Statement": [
    {
      "Sid": "CrossplaneS3",
      "Effect": "Allow",
      "Action": [
        "s3:CreateBucket",
        "s3:DeleteBucket",
        "s3:GetBucketLocation",
        "s3:GetBucketTagging",
        "s3:PutBucketTagging",
        "s3:ListBucket",
        ... (26 total S3 actions)
      ],
      "Resource": "arn:aws:s3:::crossplane-demo-*"    ← SCOPED to buckets named crossplane-demo-*
    },
    {
      "Sid": "CrossplaneS3List",
      "Effect": "Allow",
      "Action": ["s3:ListAllMyBuckets"],
      "Resource": "*"                                   ← Must be * (S3 API limitation)
    },
    {
      "Sid": "CrossplaneEC2Read",
      "Effect": "Allow",
      "Action": [
        "ec2:DescribeVpcs",
        "ec2:DescribeSubnets",
        "ec2:DescribeSecurityGroups",
        "sts:GetCallerIdentity"
      ],
      "Resource": "*"                                   ← Read-only, no mutations
    }
  ]
}
```

**Why these actions:** Crossplane needs to create, observe (read all properties), update, and delete S3 buckets. The 26 S3 actions cover every bucket property that the Crossplane S3 provider observes during reconciliation (CORS, versioning, encryption, logging, lifecycle, etc.). If even one `Get*` action is missing, Crossplane can create the bucket but its observe loop fails with AccessDenied, and the resource never reaches `READY: True`.

**Why scoped to `crossplane-demo-*`:** This prevents Crossplane from modifying any bucket outside the demo naming convention. If the Crossplane pod is compromised, the blast radius is limited to demo buckets only.

#### ALB Controller — `prereqs/iam-policies/alb-controller-policy.json`

This is the **standard AWS-published policy** (~90 actions) covering:
- `elasticloadbalancing:*` — full lifecycle of ALBs, NLBs, target groups, listeners, rules
- `ec2:Describe*`, `ec2:AuthorizeSecurityGroupIngress` — read VPC info, manage security groups for the ALB
- `iam:CreateServiceLinkedRole` — creates the `AWSServiceRoleForElasticLoadBalancing` role (one-time)
- `wafv2:*`, `shield:*` — optional WAF and Shield integration
- `acm:DescribeCertificate`, `acm:ListCertificates` — TLS certificate discovery for HTTPS listeners

**Why not a custom policy:** AWS maintains this policy and updates it when the controller adds new features. Using the upstream policy avoids breakage when upgrading the controller.

#### EBS CSI Driver — AWS Managed Policy `AmazonEBSCSIDriverPolicy`

```
arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy
```

This is an **AWS-managed policy** (not a JSON file in this repo). AWS maintains it. It includes:
- `ec2:CreateVolume`, `ec2:DeleteVolume`, `ec2:AttachVolume`, `ec2:DetachVolume`
- `ec2:CreateSnapshot`, `ec2:DeleteSnapshot`
- `ec2:DescribeVolumes`, `ec2:DescribeInstances`, `ec2:DescribeAvailabilityZones`
- `kms:CreateGrant`, `kms:Decrypt` — for encrypted volumes using KMS

**Why a managed policy:** AWS updates this policy automatically when the CSI driver spec changes. Using an inline JSON policy would require manual updates.

---

## Component 5: IAM Trust Policies (Who Can Assume)

### What They Are

An IAM Trust Policy is attached to an IAM Role and answers the question: **"Who is allowed to call `sts:AssumeRole` (or `AssumeRoleWithWebIdentity`) for this role?"**

It is the **authentication** side of IAM (proving identity), while the Permission Policy is the **authorization** side (granting actions).

### Why They Exist

Without a trust policy, any AWS principal could assume the role. The trust policy restricts role assumption to a specific pod identity from a specific Kubernetes cluster.

### The Three Trust Policies

All three follow the same structure — the differences are in the `Condition` block:

#### Crossplane — `prereqs/iam-trust-policies/crossplane-trust-policy.json`

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": {
      "Federated": "arn:aws:iam::992382824243:oidc-provider/oidc.eks.eu-west-1.amazonaws.com/id/50BE73D1B58C0790514782354762D9E7"
    },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringLike": {
        "...:sub": "system:serviceaccount:crossplane-system:provider-aws-*"
      },
      "StringEquals": {
        "...:aud": "sts.amazonaws.com"
      }
    }
  }]
}
```

**Key detail — `StringLike` with wildcard:** Crossplane generates a unique ServiceAccount name per provider revision, like `provider-aws-s3-fa70e7e29590`. The hash changes on every provider upgrade. Using `StringEquals` with a specific SA name would break every time you upgrade the provider. `StringLike` with `provider-aws-*` matches all current and future provider revision SAs.

#### ALB Controller — `prereqs/iam-trust-policies/alb-controller-trust-policy.json`

```json
{
  "Condition": {
    "StringEquals": {
      "...:sub": "system:serviceaccount:kube-system:aws-load-balancer-controller",
      "...:aud": "sts.amazonaws.com"
    }
  }
}
```

**Key detail — `StringEquals` (exact match):** The ALB Controller always uses a fixed ServiceAccount name (`aws-load-balancer-controller`). No wildcard is needed.

#### EBS CSI Driver — `prereqs/iam-trust-policies/ebs-csi-trust-policy.json`

```json
{
  "Condition": {
    "StringEquals": {
      "...:sub": "system:serviceaccount:kube-system:ebs-csi-controller-sa",
      "...:aud": "sts.amazonaws.com"
    }
  }
}
```

Same pattern as ALB Controller — fixed ServiceAccount name, exact match.

### Anatomy of a Trust Policy

```
{
  "Principal": {
    "Federated": "<OIDC Provider ARN>"        ← Which identity provider issued the token
  },
  "Action": "sts:AssumeRoleWithWebIdentity",  ← The STS action being allowed
  "Condition": {
    "StringEquals": {
      "<OIDC URL>:sub": "system:serviceaccount:<namespace>:<sa-name>",  ← Which pod identity
      "<OIDC URL>:aud": "sts.amazonaws.com"                             ← Token audience check
    }
  }
}
```

**What each condition means:**

| Condition | Checks | Purpose |
|---|---|---|
| `:sub` (subject) | `system:serviceaccount:<namespace>:<name>` | Ensures only the intended ServiceAccount can assume this role. A pod in a different namespace or with a different SA name is rejected. |
| `:aud` (audience) | `sts.amazonaws.com` | Ensures the token was issued for AWS STS. Prevents tokens issued for other services (Kubernetes API, internal auth) from being used to assume IAM roles. |

### Namespace Isolation

The `:sub` condition includes the **namespace**:

```
system:serviceaccount:kube-system:aws-load-balancer-controller
                      ^^^^^^^^^^^
                      This is the namespace
```

An attacker who creates a ServiceAccount named `aws-load-balancer-controller` in the `default` namespace cannot assume `eks-alb-controller-role` because the `:sub` claim would be `system:serviceaccount:default:aws-load-balancer-controller` — which does not match `kube-system:aws-load-balancer-controller`.

---

## Component 6: Subnet Tags

### What They Are

Tags on VPC subnets that tell the AWS Load Balancer Controller which subnets to place load balancers in.

### Why They Exist

When you create a Kubernetes Ingress with `ingressClassName: alb`, the ALB Controller needs to create an Application Load Balancer. An ALB must be placed in at least two subnets in different availability zones. But the VPC might have dozens of subnets — how does the controller know which ones to use?

**Subnet tags** are the discovery mechanism:

| Tag | Value | Meaning |
|---|---|---|
| `kubernetes.io/role/elb` | `1` | Use this subnet for **internet-facing** ALBs (public subnets) |
| `kubernetes.io/role/internal-elb` | `1` | Use this subnet for **internal** ALBs (private subnets) |
| `kubernetes.io/cluster/<name>` | `shared` | This subnet is associated with this EKS cluster |

### How They Are Applied

```bash
# prereqs/01-tag-subnets.sh

# Public subnets — for internet-facing ALBs
aws ec2 create-tags --resources subnet-0851a00c2fd289f51 subnet-089d5865c431ae902 \
  --tags "Key=kubernetes.io/role/elb,Value=1" \
         "Key=kubernetes.io/cluster/public-endpoint-cluster,Value=shared"

# Private subnets — for internal ALBs
aws ec2 create-tags --resources subnet-09d23f0056aefb692 subnet-0075a6c22e0403d0f \
  --tags "Key=kubernetes.io/role/internal-elb,Value=1" \
         "Key=kubernetes.io/cluster/public-endpoint-cluster,Value=shared"
```

### Why `shared` and Not `owned`

The `kubernetes.io/cluster/<name>` tag has two valid values:
- **`owned`** — the cluster exclusively owns this subnet. The cluster lifecycle (creation/deletion) manages the subnet.
- **`shared`** — the subnet is shared with other resources. The cluster uses it but does not manage its lifecycle.

We use `shared` because the subnets existed before this platform was deployed and may be used by other workloads. `owned` would imply that deleting the cluster should delete the subnets — which is not our intent.

### Relationship to Other Components

```
Subnet Tags ──(discovery)──► ALB Controller ──(creates)──► ALB in tagged subnets
                                                                    │
                                                                    ▼
                                                              Ingress resource
                                                              gets ALB DNS name
```

**Without subnet tags:** The ALB Controller logs `failed to find eligible subnets` and the Ingress resource never gets an address. The phpinfo application is unreachable from the internet.

**Without the cluster tag:** Even with the `elb` tag, the controller filters subnets by the cluster tag to avoid using subnets that belong to a different EKS cluster in the same VPC.

---

## How Everything Connects: End-to-End Flow

Here is the complete flow from "pod starts" to "AWS API call succeeds", showing every component:

```
                           ┌────────────────────────────────────────────────────────────┐
                           │                     AWS IAM                                │
                           │                                                            │
                           │  ┌──────────────┐    ┌──────────────┐    ┌──────────────┐  │
                           │  │ OIDC Provider │    │  IAM Role    │    │  Permission  │  │
                           │  │              │    │              │    │  Policy      │  │
                           │  │ Validates    │    │ Trust Policy │    │              │  │
                           │  │ JWT issuer   │    │ checks :sub  │    │ Checks if    │  │
                           │  │ and audience │    │ and :aud     │    │ action is    │  │
                           │  │              │    │              │    │ allowed      │  │
                           │  └──────┬───────┘    └──────┬───────┘    └──────┬───────┘  │
                           │         │                   │                   │          │
                           └─────────┼───────────────────┼───────────────────┼──────────┘
                                     │                   │                   │
   Step 6a: Is the           ────────┘                   │                   │
   issuer trusted?                              Step 6c: Does the    Step 9: Is the
                                                trust policy         action allowed?
   Step 6b: Is the aud                          allow this :sub?
   = sts.amazonaws.com?                                  │
                                                         │
                                                         │
     ┌────────────────────────────────────────────────────┼─────────────────────────┐
     │                       EKS Cluster                  │                         │
     │                                                    │                         │
     │  ┌──────────────┐    ┌──────────────┐    ┌────────┴─────┐    ┌───────────┐  │
     │  │ ServiceAcct  │    │ Pod Identity │    │   AWS SDK    │    │   AWS     │  │
     │  │              │    │ Webhook      │    │   inside     │    │   API     │  │
     │  │ Has IRSA     │───►│              │───►│   the pod    │───►│   call    │  │
     │  │ annotation   │    │ Injects:     │    │              │    │           │  │
     │  │ eks.ama...   │    │ - env vars   │    │ Reads token  │    │ Uses temp │  │
     │  │ /role-arn    │    │ - token vol  │    │ Calls STS    │    │ creds     │  │
     │  └──────────────┘    └──────────────┘    └──────────────┘    └───────────┘  │
     │                                                                             │
     │  Step 1: Pod         Step 2: Webhook      Step 3-5: SDK      Step 7-8:     │
     │  scheduled with      mutates pod spec     discovers creds    Actual API    │
     │  annotated SA                             via env vars,      call with     │
     │                                           calls STS          temp creds    │
     └─────────────────────────────────────────────────────────────────────────────┘
```

**Detailed step-by-step:**

| Step | Where | What Happens |
|---|---|---|
| 1 | Kubernetes | Pod is scheduled. Its spec references a ServiceAccount that has the `eks.amazonaws.com/role-arn` annotation. |
| 2 | Kubernetes | The EKS Pod Identity Webhook (mutating admission controller) intercepts the pod creation. It sees the annotation and injects: `AWS_ROLE_ARN` env var, `AWS_WEB_IDENTITY_TOKEN_FILE` env var, and a projected volume with the OIDC JWT token. |
| 3 | Pod | The controller starts and uses the AWS SDK. The SDK detects the two env vars and enters the `WebIdentityTokenCredentialProvider` credential chain. |
| 4 | Pod | The SDK reads the JWT token from `/var/run/secrets/eks.amazonaws.com/serviceaccount/token`. |
| 5 | Pod → AWS | The SDK calls `sts:AssumeRoleWithWebIdentity` with `RoleArn` from the env var and the JWT as the `WebIdentityToken`. |
| 6a | AWS IAM | STS looks up the IAM OIDC Provider matching the token's `iss` claim. If not found → `InvalidIdentityToken`. |
| 6b | AWS IAM | STS checks that the token's `aud` matches the OIDC provider's client-id-list (`sts.amazonaws.com`). If not → `InvalidIdentityToken`. |
| 6c | AWS IAM | STS reads the IAM Role's trust policy and checks the `Condition` block against the token's `sub` and `aud` claims. If the `:sub` doesn't match → `AccessDenied`. |
| 7 | AWS STS | All checks pass. STS returns temporary credentials (AccessKeyId, SecretAccessKey, SessionToken) valid for 1 hour (default). |
| 8 | Pod | The SDK caches the temporary credentials and uses them for the actual API call (e.g., `s3:CreateBucket`). |
| 9 | AWS IAM | IAM evaluates the Permission Policy attached to the role. If the action is allowed on the resource → success. If not → `AccessDenied`. |
| 10 | Pod | The SDK automatically refreshes credentials before they expire by repeating steps 4-7. |

---

## The Three IRSA Chains in This Platform

### Chain 1: Crossplane → S3

```
ServiceAccount                     IAM Role                          Permission Policy
provider-aws-s3-<hash>     ──►    eks-crossplane-role         ──►   S3 CRUD on crossplane-demo-*
namespace: crossplane-system       Trust: StringLike                 EC2 read-only
annotation: eks-crossplane-role    provider-aws-* in                 STS GetCallerIdentity
                                   crossplane-system
```

**Used for:** Creating, observing, updating, and deleting S3 buckets via Crossplane managed resources.

### Chain 2: ALB Controller → Elastic Load Balancing

```
ServiceAccount                     IAM Role                          Permission Policy
aws-load-balancer-controller ──►   eks-alb-controller-role    ──►   Full ALB/NLB lifecycle
namespace: kube-system             Trust: StringEquals               EC2 security groups
annotation: eks-alb-controller-    exact SA name in                  ACM certificates
  role                             kube-system                       WAF, Shield
```

**Used for:** Creating ALBs when Ingress resources are created, managing target groups, configuring listeners and rules, managing security groups for the ALB.

### Chain 3: EBS CSI Driver → EC2 (EBS)

```
ServiceAccount                     IAM Role                          Permission Policy
ebs-csi-controller-sa       ──►   eks-ebs-csi-role            ──►   AmazonEBSCSIDriverPolicy
namespace: kube-system             Trust: StringEquals               (AWS managed)
annotation: eks-ebs-csi-role       exact SA name in                  Volume create/delete/attach
                                   kube-system                       Snapshot create/delete
                                                                     KMS for encryption
```

**Used for:** Provisioning gp3 EBS volumes when PersistentVolumeClaims are created, attaching/detaching volumes to nodes, creating snapshots.

---

## What Happens Without Each Component

This table shows the exact failure when each component is missing:

| Missing Component | Error | Where You See It |
|---|---|---|
| **Kubernetes ServiceAccount** | `serviceaccount "<name>" not found` | Pod events (`kubectl describe pod`) |
| **IRSA annotation on SA** | `NoCredentialProviders: no valid providers in chain` | Controller pod logs |
| **IAM OIDC Provider** | `InvalidIdentityToken: No OpenIDConnect provider found in this account for <issuer>` | Controller pod logs (STS error) |
| **IAM Role** | `AccessDenied: Not authorized to perform sts:AssumeRoleWithWebIdentity` | Controller pod logs (STS error) |
| **IAM Trust Policy (:sub mismatch)** | `AccessDenied: An explicit deny in a resource-based policy` | Controller pod logs (STS error) |
| **IAM Trust Policy (:aud mismatch)** | `InvalidIdentityToken: Incorrect token audience` | Controller pod logs (STS error) |
| **IAM Permission Policy** | `AccessDenied: User: arn:aws:sts::992382824243:assumed-role/eks-crossplane-role/... is not authorized to perform: s3:GetBucketCORS` | Controller pod logs (AWS API error) |
| **Subnet tags** | `failed to find eligible subnets for ALB` | ALB Controller pod logs |
| **Subnet cluster tag** | Subnets found but filtered out — same `no eligible subnets` error | ALB Controller pod logs |

---

## Summary Diagram

```
┌─────────────────────────────────────────────────────────────────────────────┐
│                              THE TRUST CHAIN                                │
│                                                                             │
│  Kubernetes Side                           AWS Side                         │
│  ──────────────                            ────────                         │
│                                                                             │
│  ┌─────────────────┐                       ┌──────────────────────┐         │
│  │ ServiceAccount  │──── annotation ──────►│ IAM Role             │         │
│  │ (pod identity)  │                       │                      │         │
│  └────────┬────────┘                       │  ┌────────────────┐  │         │
│           │                                │  │ Trust Policy   │  │         │
│           │ projected JWT                  │  │ "who can       │  │         │
│           │ with iss, sub, aud             │  │  assume me"    │  │         │
│           │                                │  └───────┬────────┘  │         │
│           ▼                                │          │           │         │
│  ┌─────────────────┐    validates token    │          │ checks    │         │
│  │ OIDC JWT Token  │───────────────────────┼──►       │ :sub     │         │
│  │ (auto-projected │                       │          │ :aud     │         │
│  │  by kubelet)    │                       │          ▼           │         │
│  └─────────────────┘                       │  ┌────────────────┐  │         │
│                                            │  │ OIDC Provider  │  │         │
│                                            │  │ "trust tokens  │  │         │
│                                            │  │  from this     │  │         │
│                                            │  │  EKS cluster"  │  │         │
│                                            │  └────────────────┘  │         │
│                                            │                      │         │
│                                            │  ┌────────────────┐  │         │
│                                            │  │ Permission     │  │         │
│                                            │  │ Policy         │  │         │
│                                            │  │ "what actions  │  │         │
│                                            │  │  are allowed"  │  │         │
│                                            │  └────────────────┘  │         │
│                                            └──────────────────────┘         │
│                                                                             │
│  Subnet Tags                                                                │
│  ────────────                                                               │
│  Separate from IRSA. Not about identity.                                    │
│  Tags on VPC subnets tell the ALB Controller                                │
│  WHERE to place load balancers.                                             │
│                                                                             │
│  kubernetes.io/role/elb=1          → public subnets → internet-facing ALBs  │
│  kubernetes.io/role/internal-elb=1 → private subnets → internal ALBs        │
│  kubernetes.io/cluster/<name>=shared → "this subnet belongs to this cluster"│
│                                                                             │
└─────────────────────────────────────────────────────────────────────────────┘
```
