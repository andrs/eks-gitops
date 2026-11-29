# ALB, Tags y Auto-Discovery en EKS GitOps

## ¿Por Qué Dos ALBs/NLBs?

En el deployment de EKS GitOps, se crean **dos load balancers diferentes**:

### 1. **ALB (Application Load Balancer) para phpinfo**
```
Ingress: phpinfo
Namespace: phpinfo
Type: ALB
Propósito: Servir aplicación web (phpinfo) a Internet
```

**Características:**
- Basado en rutas HTTP/HTTPS
- Layer 7 (Application Layer)
- Ideal para aplicaciones web
- Se crea automáticamente por el ALB Ingress Controller

### 2. **NLB (Network Load Balancer) para Argo CD**
```
Service: argocd-server
Namespace: argocd
Type: NLB (vía service.spec.type: LoadBalancer)
Propósito: Acceder al dashboard de Argo CD desde Internet
```

**Características:**
- Basado en puertos TCP/UDP
- Layer 4 (Transport Layer)
- Ultra alta performance
- Se crea automáticamente por los service controllers

---

## ¿Por Qué Se Necesitan Ambos?

| Componente | Type | Razón |
|---|---|---|
| **phpinfo** | ALB Ingress | Necesita routing HTTP sofisticado (host/path) |
| **Argo CD** | NLB Service | Solo necesita exposición TCP/puerto (acceso directo) |

**Conclusión:** No son "dos ALBs", sino dos tipos de load balancers según la necesidad de cada servicio.

---

## 📋 Tags de Subnets - Descubrimiento Automático

### Tag 1: `kubernetes.io/role/elb=1`

```bash
aws ec2 create-tags --resources subnet-0fab552692cee7b4f \
  --tags "Key=kubernetes.io/role/elb,Value=1"
```

**Propósito:**
- Marca que el subnet es para **internet-facing ALBs**
- El ALB Ingress Controller busca subnets con este tag automáticamente
- Se usa para ALBs públicos (accesibles desde Internet)

**Significado:**
- `kubernetes.io/role/` → Convención de Kubernetes para tagging
- `elb` → Elastic Load Balancer (ALB/NLB)
- `Value=1` → Este subnet está disponible para usar

**Alternativa para ALBs internos:**
```bash
Key=kubernetes.io/role/internal-elb,Value=1
```

---

### Tag 2: `kubernetes.io/cluster/public-endpoint-cluster=shared`

```bash
aws ec2 create-tags --resources subnet-0fab552692cee7b4f \
  --tags "Key=kubernetes.io/cluster/public-endpoint-cluster,Value=shared"
```

**Propósito:**
- Identifica qué **cluster EKS** puede usar este subnet
- Previene conflictos cuando múltiples clusters comparten una VPC
- Permite a Kubernetes conocer qué recursos AWS pertenecen al cluster

**Significado:**
- `kubernetes.io/cluster/` → Convención de Kubernetes
- `public-endpoint-cluster` → Nombre exacto del cluster EKS
- `Value=shared` → Puede ser compartido (vs. `Value=owned`)

---

## 🏷️ Annotations de ALB Ingress - Configuración del Balanceador

### Annotation 1: `alb.ingress.kubernetes.io/scheme: internet-facing`

```yaml
alb.ingress.kubernetes.io/scheme: internet-facing
```

**Propósito:** Determina si el ALB es **público o privado**

| Valor | Tipo | Comportamiento |
|---|---|---|
| `internet-facing` | Público | IP pública, accesible desde Internet |
| `internal` | Privado | Solo dentro de VPC/empresa |

**En nuestro caso:**
```yaml
alb.ingress.kubernetes.io/scheme: internet-facing
# → phpinfo está disponible en Internet
```

---

### Annotation 2: `alb.ingress.kubernetes.io/target-type: ip`

```yaml
alb.ingress.kubernetes.io/target-type: ip
```

**Propósito:** Cómo el ALB se conecta a los pods

| Valor | Significado | Uso |
|---|---|---|
| `ip` | Conecta a IPs de pods directamente | Moderna, recomendada |
| `instance` | Conecta a instancias EC2 (NodePort) | Legado |

**En nuestro caso:**
```yaml
alb.ingress.kubernetes.io/target-type: ip
# → ALB se conecta directamente a las IPs de los pods
# Pods phpinfo en: 10.0.3.174:8080, 10.0.3.173:8080
```

---

### Annotation 3: `alb.ingress.kubernetes.io/listen-ports`

```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}]'
```

**Propósito:** Qué puertos y protocolos escucha el ALB

| Formato | Ejemplo | Significado |
|---|---|---|
| HTTP | `[{"HTTP": 80}]` | Solo HTTP en puerto 80 |
| HTTPS | `[{"HTTPS": 443}]` | Solo HTTPS en puerto 443 |
| Ambos | `[{"HTTP": 80}, {"HTTPS": 443}]` | HTTP y HTTPS |

**En nuestro caso:**
```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP": 80}]'
# → ALB escucha HTTP en puerto 80
# → Acceso: http://<ALB-DNS>/
```

---

### Annotation 4: `alb.ingress.kubernetes.io/healthcheck-path`

```yaml
alb.ingress.kubernetes.io/healthcheck-path: /index.php
```

**Propósito:** Health checks para verificar si el servicio está vivo

**Cómo funciona:**
1. ALB hace requests periodicamente a `GET /index.php` en cada pod
2. Si responde 200-399 → Pod marcado como "Healthy"
3. Si no responde → Pod removido del balanceo
4. Si todos están unhealthy → ALB devuelve 503 Service Unavailable

**En nuestro caso:**
```yaml
alb.ingress.kubernetes.io/healthcheck-path: /index.php
# → ALB hace: GET http://10.0.3.174:8080/index.php
# → Si responde 200 OK → Vivo
# → Si falla → Muerto
```

---

### Annotation 5: `alb.ingress.kubernetes.io/subnets` (Nueva)

```yaml
alb.ingress.kubernetes.io/subnets: subnet-0fab552692cee7b4f,subnet-0f377a56f0bbc9969
```

**Propósito:** **Especificar explícitamente** qué subnets usar en lugar de auto-discovery

**Por qué es necesaria:**
1. **Auto-discovery mediante tags** falla si:
    - Tags no están aplicados correctamente
    - Cache del ALB Controller no se actualiza
    - Permisos IAM incorrectos

2. **Alternativa explícita:**
    - Especificar directamente los subnet IDs
    - No depende de tags
    - Más robusto

**En nuestro caso:**
```yaml
# Subnets específicos para phpinfo ALB
subnet-0fab552692cee7b4f  # eu-west-1b
subnet-0f377a56f0bbc9969  # eu-west-1a
```

---

## 🔄 Flujo Completo: De Tag a ALB Activo

```
┌─────────────────────────────────────────────────────────────┐
│ 1. TAGS EN SUBNETS (AWS EC2)                                │
├─────────────────────────────────────────────────────────────┤
│ subnet-0fab552692cee7b4f                                    │
│   ├─ kubernetes.io/role/elb=1                              │
│   └─ kubernetes.io/cluster/public-endpoint-cluster=shared  │
└──────────────────┬──────────────────────────────────────────┘
                   │
                   ↓
┌─────────────────────────────────────────────────────────────┐
│ 2. INGRESS MANIFEST (Kubernetes)                            │
├─────────────────────────────────────────────────────────────┤
│ apiVersion: networking.k8s.io/v1                            │
│ kind: Ingress                                               │
│ metadata:                                                   │
│   annotations:                                              │
│     alb.ingress.kubernetes.io/scheme: internet-facing      │
│     alb.ingress.kubernetes.io/target-type: ip              │
│     alb.ingress.kubernetes.io/listen-ports: ...            │
│     alb.ingress.kubernetes.io/subnets: subnet-0fab...      │
└──────────────────┬──────────────────────────────────────────┘
                   │
                   ↓
┌─────────────────────────────────────────────────────────────┐
│ 3. ALB INGRESS CONTROLLER (kube-system)                     │
├─────────────────────────────────────────────────────────────┤
│ Lee ingress.spec.ingressClassName: alb                      │
│ Parsea annotations                                          │
│ ✓ IRSA assumeRole eks-alb-controller-role                  │
│ ✓ Llama AWS ELB API                                         │
│ ✓ Crea Application Load Balancer                            │
└──────────────────┬──────────────────────────────────────────┘
                   │
                   ↓
┌─────────────────────────────────────────────────────────────┐
│ 4. AWS LOAD BALANCER CREADO                                 │
├─────────────────────────────────────────────────────────────┤
│ ALB Name: k8s-phpinfo-phpinfo-773be1c9f3                   │
│ Scheme: internet-facing                                    │
│ Subnets: [subnet-0fab552692cee7b4f, subnet-0f377a56...]   │
│ Listeners: HTTP:80 → Target Group                          │
│ Target Group:                                               │
│   ├─ 10.0.3.174:8080 (pod 1)                              │
│   └─ 10.0.3.173:8080 (pod 2)                              │
│ Health Check: GET /index.php every 15s                     │
└──────────────────┬──────────────────────────────────────────┘
                   │
                   ↓
┌─────────────────────────────────────────────────────────────┐
│ 5. INGRESS STATUS ACTUALIZADO                               │
├─────────────────────────────────────────────────────────────┤
│ status:                                                     │
│   loadBalancer:                                             │
│     ingress:                                                │
│     - hostname: k8s-phpinfo-phpinfo-773be1c9f3-...        │
│                 .eu-west-1.elb.amazonaws.com               │
│                                                             │
│ URL: http://k8s-phpinfo-phpinfo-773be1c9f3-...            │
│      .eu-west-1.elb.amazonaws.com/index.php               │
└─────────────────────────────────────────────────────────────┘
```

---

## 🔐 IRSA: ¿Cómo el ALB Controller obtiene permisos?

```
┌──────────────────┐
│ ALB Controller   │
│ Pod (kube-system)│
│                  │
│ ServiceAccount:  │
│ aws-load-...     │
└────────┬─────────┘
         │
         │ Annotation: eks.amazonaws.com/role-arn
         ↓
┌──────────────────────────────────────────────────────────┐
│ IRSA: IAM Roles for Service Accounts                     │
│                                                          │
│ 1. Pod monta JWT token desde:                            │
│    /var/run/secrets/eks.amazonaws.com/serviceaccount   │
│                                                          │
│ 2. Pod lo usa en header Authorization                    │
│                                                          │
│ 3. AWS STS valida JWT con OIDC provider                  │
│    "oidc.eks.eu-west-1.amazonaws.com/id/49ED8A6D..."   │
│                                                          │
│ 4. Si válido → Asume role "eks-alb-controller-role"    │
│                                                          │
│ 5. Role tiene permisos:                                  │
│    - elasticloadbalancing:*                              │
│    - ec2:Describe*                                       │
│    - ec2:CreateTags                                      │
│    - iam:CreateServiceLinkedRole                         │
└──────────────────────────────────────────────────────────┘
```

---

## 📊 Resumen: Tags vs Annotations

| Concepto | Dónde | Qué es | Ejemplo |
|---|---|---|---|
| **Tags AWS** | EC2 Subnets | Metadatos en infraestructura | `kubernetes.io/role/elb=1` |
| **Annotations K8s** | Ingress manifest | Instrucciones para controller | `alb.ingress.kubernetes.io/scheme: internet-facing` |

**Flujo:**
```
Tags (EC2) + Annotations (K8s) → ALB Controller → AWS API → ALB Creado
```

---

## 🛠️ Troubleshooting

### "unable to resolve at least one subnet (0 match VPC and tags)"

**Causa:**
- Tags no aplicados
- Cache no actualizado
- Subnets en VPC diferente

**Solución:**
```bash
# 1. Verificar tags
aws ec2 describe-subnets --subnet-ids subnet-0fab552692cee7b4f \
  --query 'Subnets[0].Tags'

# 2. Re-aplicar tags
aws ec2 create-tags --resources subnet-0fab552692cee7b4f \
  --tags "Key=kubernetes.io/role/elb,Value=1"

# 3. Usar annotation explícita
alb.ingress.kubernetes.io/subnets: subnet-0fab552692cee7b4f,subnet-0f377a56...

# 4. Reiniciar ALB Controller
kubectl rollout restart deployment -n kube-system aws-load-balancer-controller
```

---

## 📚 Referencias

- [AWS ALB Ingress Controller - Annotations](https://kubernetes-sigs.github.io/aws-load-balancer-controller/)
- [Kubernetes Subnet Tagging](https://docs.aws.amazon.com/eks/latest/userguide/alb-ingress.html)
- [IRSA (IAM Roles for Service Accounts)](https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html)
