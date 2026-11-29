#
##
# prompt installations
Read README.md file and execute installations, here is a clear way to answer the CLI assistant's prompt depending on where you are in setting up your eks-gitops environment:


# Environment Prerequisites Checklist (`eks-gitops`)

Before running the setup phases, verify that your local/EC2 environment meets the assumed requirements:

- [ ] **AWS CLI v2 configured with active credentials**
    - Check identity: `aws sts get-caller-identity`
    - Check version: `aws --version`
- [ ] **`kubectl` configured to access your target EKS cluster**
    - Check active context: `kubectl config current-context`
    - Check cluster connectivity: `kubectl get nodes`
- [ ] **Helm v3.12+ installed**
    - Check version: `helm version --short`
- [ ] **Repository & Git access ready**
    - Confirm you are in the `eks-gitops` working directory and your branch/remote is up to date: `git status`
#
##


````
Some problems: 
the trust policy is using 50BE73D1B58C0790514782354762D9E7 but the cluster's current OIDC provider is 49ED8A6D6A163F5DFB0F75F698208C89. 
So these are two different OIDC providers. Lets update the trust policies to use the correct provider:

- Great! Now let me restart the ALB controller and EBS CSI to pick up the updated credentials:

- The pods are still having issues. Let me check the actual ServiceAccount annotations in the cluster:

- The ServiceAccounts have the correct role ARN annotations. The issue is that the ALB controller pod still has cached credentials. Let me delete the pod to force it to get a fresh token:

- Good! The pod is starting fresh. Let me wait a bit and check if the ALB is now provisioning:

- The ALB controller still isn't getting the credentials. Let me check if the OIDC provider chain is working correctly by examining the actual cluster configuration:

- 

Recap the problem is clear:
- Cluster's OIDC: 49ED8A6D6A163F5DFB0F75F698208C89
- Registered OIDC Provider in AWS IAM: 50BE73D1B58C0790514782354762D9E7 (mismatch!)
- Role trust policy: Updated to 49ED8A6D6A163F5DFB0F75F698208C89, but the OIDC provider ARN doesn't exist in AWS IAM yet
````



