# Acceder a Argo CD desde Internet - Rutas y Load Balancers

## 📍 Estado Actual

| Componente | Estado | Ruta |
|---|---|---|
| **Argo CD Pod** | ✅ Running | `10.0.3.165:8080` (interno) |
| **Argo CD Service** | ⏳ Pending | Esperando NLB |
| **NLB (Network Load Balancer)** | ⏳ Provisioning | Bloqueado por subnet discovery |

---

## 🌐 Ruta 1: DESDE INTERNET via NLB (Cuando esté disponible)

### URL esperada:
```
https://<NLB-DNS-NAME>
```

### Ejemplo:
```
https://k8s-argocd-argocd-server-a1b2c3d4e5f6g7h8i.elb.eu-west-1.amazonaws.com
```

### Componentes:

```
┌──────────────────────────────────────────────────────────┐
│          INTERNET (Usuario con navegador)                │
└────────────────────┬─────────────────────────────────────┘
                     │
                     │ HTTPS:443
                     ↓
┌──────────────────────────────────────────────────────────┐
│   AWS NLB (Network Load Balancer)                        │
│   - Hostname: k8s-argocd-...elb.eu-west-1.amazonaws.com │
│   - Public IP: Dinámico (asignado por AWS)              │
│   - Type: NLB (Layer 4 - TCP/UDP)                        │
│   - Scheme: internet-facing                              │
└────────────────────┬─────────────────────────────────────┘
                     │
                     │ TCP:443 (dentro de VPC)
                     ↓
┌──────────────────────────────────────────────────────────┐
│   EKS Cluster (VPC: vpc-0f12a155356feff62)              │
│   ├─ Subnets (con tags kubernetes.io/role/elb=1)        │
│   │  ├─ subnet-0f377a56f0bbc9969 (eu-west-1a)          │
│   │  └─ subnet-0fab552692cee7b4f (eu-west-1b)          │
│   │                                                      │
│   └─ Argo CD Service (argocd-server)                     │
│      └─ Type: LoadBalancer                              │
│         ├─ Port: 443 (HTTPS)                            │
│         ├─ Port: 80 (HTTP)                              │
│         └─ TargetPort: 8080 (Argo CD Pod)              │
└────────────────────┬─────────────────────────────────────┘
                     │
                     │ TCP:8080
                     ↓
┌──────────────────────────────────────────────────────────┐
│   Argo CD Pod                                             │
│   - Namespace: argocd                                    │
│   - Pod IP: 10.0.3.165                                  │
│   - Port: 8080 (Argo CD API + UI)                        │
│   - Protocolo: HTTP/2 + TLS                              │
└──────────────────────────────────────────────────────────┘
```

### Credenciales:
```
Username: admin
Password: IVQNsd4L0ke1hh2V
```

---

## 🚀 Ruta 2: INMEDIATA via kubectl port-forward

**Cuando el NLB esté aún provisioning**, usa este método:

### Comando:
```bash
kubectl port-forward -n argocd svc/argocd-server 8443:443
```

### Resultado:
```
Forwarding from 127.0.0.1:8443 -> 8080
Forwarding from [::1]:8443 -> 8080
Waiting for connections...
```

### URL local:
```
https://localhost:8443
```

### Flujo:
```
┌──────────────────────────────┐
│ Tu Máquina Local             │
│ (127.0.0.1:8443)             │
└────────────────┬──────────────┘
                 │ kubectl port-forward
                 │
                 ↓
┌──────────────────────────────┐
│ kubectl (tu terminal)        │
│ Túnel SSH/gRPC               │
└────────────────┬──────────────┘
                 │ Encriptado
                 │
                 ↓
┌──────────────────────────────┐
│ Argo CD Pod                  │
│ 10.0.3.165:8080              │
└──────────────────────────────┘
```

---

## 🔧 Ruta 3: Especificar NLB explícitamente (Workaround)

Si el auto-discovery falla, especifica los subnets en el Service:

### Editar Service:
```bash
kubectl edit svc -n argocd argocd-server
```

### Agregar annotation:
```yaml
metadata:
  annotations:
    service.beta.kubernetes.io/aws-load-balancer-subnets: |
      subnet-0f377a56f0bbc9969,subnet-0fab552692cee7b4f
```

### Resultado esperado:
- NLB se creará en los subnets especificados
- DNS name aparecerá en `status.loadBalancer.ingress[0].hostname`

---

## 📊 Comparación de Acceso

| Método | Latencia | Disponibilidad | Setup | Costo |
|---|---|---|---|---|
| **NLB (Internet)** | Baja (<10ms) | 24/7 | Automático | $$ |
| **port-forward** | Alta (Variable) | Mientras corre | 1 comando | Gratis |
| **NodePort** | Media | 24/7 | Manual | $ |
| **VPN + Internal** | Media | 24/7 | Complejo | $ |

---

## 🔍 Verificar estado del NLB

### En Kubernetes:
```bash
# Ver si el NLB tiene hostname
kubectl get svc -n argocd argocd-server -o wide

# Ver detalles del servicio
kubectl describe svc -n argocd argocd-server

# Esperar a que esté listo
kubectl get svc -n argocd argocd-server --watch
```

### En AWS:
```bash
# Listar todos los load balancers
aws elbv2 describe-load-balancers \
  --region eu-west-1 \
  --query 'LoadBalancers[*].[LoadBalancerName, DNSName, State.Code]' \
  --output table

# Ver detalles de un NLB específico
aws elbv2 describe-load-balancers \
  --region eu-west-1 \
  --names k8s-argocd-argocd-server-XXXXX \
  --query 'LoadBalancers[0].DNSName' \
  --output text
```

---

## 🐛 Troubleshooting: NLB Stuck en "pending"

### Problema: `EXTERNAL-IP: <pending>`

```bash
$ kubectl get svc -n argocd argocd-server
NAME            TYPE           CLUSTER-IP     EXTERNAL-IP   PORT(S)
argocd-server   LoadBalancer   172.20.41.80   <pending>     443:32608/TCP
```

### Causas comunes:

#### 1. **Subnets no tienen tags**
```bash
# Verificar tags
aws ec2 describe-subnets \
  --subnet-ids subnet-0f377a56f0bbc9969 \
  --query 'Subnets[0].Tags' --output table

# Si faltan, agregar:
aws ec2 create-tags \
  --resources subnet-0f377a56f0bbc9969 \
  --tags Key=kubernetes.io/role/elb,Value=1
```

#### 2. **ALB/NLB Controller sin permisos IRSA**
```bash
# Verificar IRSA role
kubectl get sa -n kube-system aws-load-balancer-controller \
  -o jsonpath='{.metadata.annotations.eks\.amazonaws\.com/role-arn}'

# Debe devolver:
# arn:aws:iam::992382824243:role/eks-alb-controller-role
```

#### 3. **Controller logs con errores**
```bash
# Ver errores
kubectl logs -n kube-system \
  -l app.kubernetes.io/name=aws-load-balancer-controller \
  --tail=50 | grep -i error
```

#### 4. **Force reconciliation**
```bash
# Eliminar el service y recrearlo
kubectl delete svc -n argocd argocd-server
kubectl apply -f - <<'EOF'
apiVersion: v1
kind: Service
metadata:
  name: argocd-server
  namespace: argocd
spec:
  type: LoadBalancer
  ports:
  - name: http
    port: 80
    targetPort: 8080
  - name: https
    port: 443
    targetPort: 8080
  selector:
    app.kubernetes.io/name: argocd-server
EOF
```

---

## 📋 Resumen de Rutas

### Tabla de Rutas por Escenario:

```
┌────────────────────────────────────────────────────────────┐
│ Escenario 1: NLB Ya Disponible                             │
├────────────────────────────────────────────────────────────┤
│ Verificar:                                                 │
│ $ kubectl get svc -n argocd argocd-server                 │
│                                                            │
│ Si EXTERNAL-IP tiene un hostname (ej: k8s-argocd-...):   │
│                                                            │
│ ✅ Ruta: https://<NLB-DNS-NAME>                            │
│           https://k8s-argocd-...elb.eu-west-1.amazonaws.com
│                                                            │
│ Usuario: admin                                             │
│ Contraseña: IVQNsd4L0ke1hh2V                               │
└────────────────────────────────────────────────────────────┘

┌────────────────────────────────────────────────────────────┐
│ Escenario 2: NLB Aún Provisioning (<pending>)             │
├────────────────────────────────────────────────────────────┤
│ Solución rápida: port-forward                             │
│                                                            │
│ $ kubectl port-forward -n argocd svc/argocd-server \      │
│   8443:443                                                 │
│                                                            │
│ ✅ Ruta: https://localhost:8443                           │
│                                                            │
│ Usuario: admin                                             │
│ Contraseña: IVQNsd4L0ke1hh2V                             │
└────────────────────────────────────────────────────────────┘

┌────────────────────────────────────────────────────────────┐
│ Escenario 3: Error "unable to resolve subnet"             │
├────────────────────────────────────────────────────────────┤
│ 1. Verificar/aplicar tags:                                 │
│    aws ec2 create-tags --resources subnet-XXX \           │
│      --tags Key=kubernetes.io/role/elb,Value=1            │
│                                                            │
│ 2. Reiniciar ALB Controller:                              │
│    kubectl rollout restart deployment \                   │
│      -n kube-system aws-load-balancer-controller          │
│                                                            │
│ 3. Esperar 2-3 minutos                                    │
│                                                            │
│ 4. Verificar NLB:                                         │
│    kubectl get svc -n argocd argocd-server               │
│                                                            │
│ ✅ Ruta: https://<NLB-DNS-NAME>                           │
└────────────────────────────────────────────────────────────┘
```

---

## 🔐 Certificados SSL/TLS

### Certificado Self-Signed
Argo CD usa un certificado auto-firmado por defecto. Al acceder:

```
⚠️ Tu navegador mostrará:
"Your connection is not private"
"NET::ERR_CERT_AUTHORITY_INVALID"
```

### Opciones:

**1. Ignorar advertencia (Dev/Testing)**
```
click en "Advanced" → "Proceed to localhost"
```

**2. Usar certificado válido (Producción)**
```yaml
# Editar argocd-server service
kubectl patch svc -n argocd argocd-server -p '
{
  "metadata": {
    "annotations": {
      "cert-manager.io/cluster-issuer": "letsencrypt-prod"
    }
  }
}'
```

**3. Acceder vía HTTP (no recomendado)**
```
http://<NLB-DNS-NAME>  (puerto 80)
```

---

## 📚 Referencias

- [AWS NLB Documentation](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/)
- [Kubernetes Service LoadBalancer](https://kubernetes.io/docs/concepts/services-networking/service/#loadbalancer)
- [Argo CD Access Control](https://argo-cd.readthedocs.io/en/stable/operator-manual/security/)
- [kubectl port-forward](https://kubernetes.io/docs/tasks/access-application-cluster/port-forward-access-application-cluster/)