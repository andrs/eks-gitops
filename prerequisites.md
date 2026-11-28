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