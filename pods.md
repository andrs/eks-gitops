```
ubuntu@ip-10-0-10-176:~/src/eks-gitops$ kubectl get pods -A
NAMESPACE           NAME                                                        READY   STATUS    RESTARTS   AGE
argocd              argocd-application-controller-0                             1/1     Running   0          159m
argocd              argocd-applicationset-controller-554b4dbdf5-tpdvt           1/1     Running   0          159m
argocd              argocd-redis-5c6c6db5f4-6hxd9                               1/1     Running   0          159m
argocd              argocd-repo-server-75f597649d-l6bkn                         1/1     Running   0          159m
argocd              argocd-server-6c8db46b45-v4nkm                              1/1     Running   0          159m
crossplane-system   crossplane-86685dbb5b-h5p4q                                 1/1     Running   0          150m
crossplane-system   crossplane-rbac-manager-f9446c8ff-v5299                     1/1     Running   0          150m
crossplane-system   provider-aws-s3-fa70e7e29590-69f5b44b4b-ddv6j               1/1     Running   0          149m
crossplane-system   upbound-provider-family-aws-760bf7ebcab5-5dd4fbf55f-rvt82   1/1     Running   0          149m
external-secrets    external-secrets-7bb7c897f5-rw8rl                           1/1     Running   0          147m
external-secrets    external-secrets-cert-controller-59c65786b8-qmvs7           1/1     Running   0          147m
external-secrets    external-secrets-webhook-67dd65fc8d-6czxn                   1/1     Running   0          147m
kube-system         aws-load-balancer-controller-8f7998955-f6p9v                1/1     Running   0          138m
kube-system         aws-node-n6tff                                              2/2     Running   0          3h13m
kube-system         coredns-7f65cdbf59-qvkd9                                    1/1     Running   0          3h15m
kube-system         coredns-7f65cdbf59-vmnpg                                    1/1     Running   0          3h15m
kube-system         ebs-csi-controller-847dc74d8d-hd4bc                         5/5     Running   0          147m
kube-system         ebs-csi-node-nnxvb                                          3/3     Running   0          147m
kube-system         kube-proxy-6jqb2                                            1/1     Running   0          3h13m
phpinfo             phpinfo-phpinfo-helm-6b869fd598-xfhgb                       1/1     Running   0          130m
phpinfo             phpinfo-phpinfo-helm-6b869fd598-zmbpl                       1/1     Running   0          130m
ubuntu@ip-10-0-10-176:~/src/eks-gitops$
```