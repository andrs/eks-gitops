# Ciclo de Vida de Reconciliación GitOps

Este documento explica en detalle cómo un cambio en el chart de Helm se despliega automáticamente en el cluster EKS, desde el `git push` hasta que el tráfico llega a los nuevos pods.

---

## El Ciclo Completo

```
 Tú haces push       Argo CD             Argo CD               Kubernetes
 a Git               detecta cambio      aplica sync            actualiza pods
 ─────────────►      ─────────────►      ─────────────►        ─────────────►
   (cada 180s)        (compara live       (aplica los           (rolling update
                       vs desired)         manifests)            automático)
```

---

## Paso 1: Cambiar el chart y hacer push

Supongamos que cambias la imagen en `charts/phpinfo/values.yaml`:

```yaml
# ANTES
image:
  repository: docker.io/library/php
  tag: "8.1-alpine"

# DESPUÉS
image:
  repository: docker.io/library/php
  tag: "8.3-alpine"
```

Haces `git commit` + `git push` a `https://github.com/andrs/eks-gitops.git`.

---

## Paso 2: Argo CD detecta el cambio (polling cada 180 segundos)

Argo CD tiene un componente llamado **Repo Server** (`argocd-repo-server`). Cada 3 minutos (180s), el **Application Controller** le pide al Repo Server:

> "Clona el repo `https://github.com/andrs/eks-gitops.git`, ve al path `charts/phpinfo/`, renderiza el Helm chart con `values.yaml`, y devuélveme los manifests YAML resultantes."

El Repo Server ejecuta internamente algo equivalente a:

```bash
helm template phpinfo charts/phpinfo/ -f charts/phpinfo/values.yaml -n phpinfo
```

Esto produce los manifests renderizados (Deployment, Service, Ingress, ServiceAccount, RoleBinding) con los valores actuales — incluyendo la nueva imagen `php:8.3-alpine`.

---

## Paso 3: Argo CD compara "desired state" vs "live state"

El Application Controller compara:

| | Desired (Git) | Live (cluster) |
|---|---|---|
| **Deployment image** | `php:8.3-alpine` | `php:8.1-alpine` |

Detecta una diferencia → el Application pasa a estado **OutOfSync**.

---

## Paso 4: Auto-sync aplica los cambios

Esto es lo clave. En el ApplicationSet, tenemos esta configuración:

```yaml
syncPolicy:
  automated:        # ← ESTO activa el despliegue automático
    prune: true     # ← Elimina recursos que ya no están en Git
    selfHeal: true  # ← Revierte cambios manuales en el cluster
```

Sin `automated`, Argo CD solo mostraría "OutOfSync" en la UI y esperaría a que hagas clic en "Sync" manualmente. **Con `automated`, Argo CD ejecuta el sync inmediatamente sin intervención humana.**

El sync aplica los manifests renderizados al cluster usando `kubectl apply` (con `ServerSideApply=true`).

---

## Paso 5: Kubernetes ejecuta el rolling update

Kubernetes recibe el Deployment actualizado con la nueva imagen. El Deployment controller:

1. Crea un **nuevo ReplicaSet** con la imagen `php:8.3-alpine`
2. Escala el nuevo ReplicaSet **a 1 pod**
3. Espera a que el nuevo pod esté `Ready`
4. Escala el antiguo ReplicaSet (con `php:8.1-alpine`) **a 1 pod** (tenía 2)
5. Escala el nuevo ReplicaSet **a 2 pods**
6. Espera a que esté `Ready`
7. Escala el antiguo ReplicaSet **a 0 pods**

Esto es un **rolling update** — siempre hay pods sirviendo tráfico, nunca hay downtime.

```
Tiempo ──────────────────────────────────────────────────────►

Pod 1 (8.1)  ████████████████████████████████████░░░░░░░░░░░  (terminado)
Pod 2 (8.1)  ████████████████████████████████████████████░░░  (terminado)
Pod 1 (8.3)  ░░░░░░░░░░░░░░░░░░░░░░░░░░██████████████████████ (running)
Pod 2 (8.3)  ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░██████████████ (running)
                                        ▲
                                   Ambas versiones
                                   sirven tráfico
                                   simultáneamente
```

---

## Paso 6: ALB Controller actualiza los targets

El ALB Controller observa los pods. Cuando los pods nuevos pasan el health check (`/index.php` en puerto 8080), el controller:

1. Registra las IPs de los pods nuevos en el **target group** del ALB
2. Espera a que pasen el health check del ALB
3. Des-registra las IPs de los pods viejos (con un draining period)

El ALB DNS name no cambia — el tráfico fluye automáticamente a los pods nuevos.

---

## Qué más puedes cambiar y se despliega automáticamente

Cualquier archivo dentro de `charts/phpinfo/` que modifiques y hagas push:

| Cambio en el chart | Qué pasa en el cluster |
|---|---|
| Cambiar `image.tag` en `values.yaml` | Rolling update de los pods con la nueva imagen |
| Cambiar `replicaCount` en `values.yaml` | Kubernetes escala pods arriba o abajo |
| Cambiar `ingress.annotations` en `values.yaml` | ALB Controller reconfigura el ALB (health check, scheme, etc.) |
| Agregar un nuevo template en `templates/` | Argo CD crea el nuevo recurso |
| Eliminar un template de `templates/` | Argo CD **elimina** el recurso del cluster (`prune: true`) |
| Cambiar `service.port` | Service se actualiza, ALB Controller actualiza el target group |

---

## Self-Heal: Qué pasa si alguien cambia algo manualmente en el cluster

Gracias a `selfHeal: true`, Argo CD lo revierte. Por ejemplo:

```bash
# Alguien escala manualmente los pods a 5
kubectl -n phpinfo scale deployment phpinfo-phpinfo-helm --replicas=5
```

Argo CD detecta que el live state (5 replicas) no coincide con el desired state en Git (2 replicas). En el siguiente ciclo de reconciliación (~180s), **restaura a 2 replicas automáticamente**. Git es la fuente de verdad.

---

## Tiempo total desde push hasta tráfico servido

| Fase | Tiempo aproximado |
|---|---|
| Push a GitHub | Instantáneo |
| Argo CD detecta el cambio | 0 – 180 segundos (polling interval) |
| Helm template rendering | ~2 segundos |
| Sync (kubectl apply) | ~3 segundos |
| Pod scheduling + image pull | 5 – 30 segundos (depende del tamaño de la imagen) |
| Pod ready + ALB health check | 10 – 30 segundos |
| **Total** | **~30 segundos a ~4 minutos** |

El mayor factor de variación es el polling de 180 segundos. Si necesitas despliegues más rápidos, puedes configurar un **webhook de GitHub** que notifique a Argo CD inmediatamente en cada push, reduciendo el tiempo a ~30-60 segundos totales.

---

## Estado actual de la detección de cambios (Noviembre 2026)

Actualmente **no hay webhook configurado**. Argo CD funciona únicamente con polling.

| Componente | Estado |
|---|---|
| **Webhook en GitHub** | No existe — no hay webhook registrado en `github.com/andrs/eks-gitops` |
| **Webhook secret en Argo CD** (`argocd-cm`) | No configurado — no hay entrada `webhook.github.secret` |
| **Método de detección** | Polling cada **180s ± 60s de jitter** (~2 a 4 minutos) |

Configuración actual en el ConfigMap `argocd-cm`:

```yaml
timeout.reconciliation: 180s       # Cada 3 minutos, Argo CD clona el repo y compara
timeout.reconciliation.jitter: 60s # Añade hasta 60s aleatorios para evitar que todas
                                   # las Applications sincronicen al mismo tiempo
```

### Qué significa esto en la práctica

Cuando haces `git push`:

```
git push                     Argo CD polling                    Sync
   │                              │                               │
   ▼                              ▼                               ▼
   t=0s                     t=0s a 240s                     t=+5s después
                            (espera al próximo              de detectar
                             ciclo de polling)              el cambio
```

No hay notificación instantánea de GitHub a Argo CD. El despliegue depende de cuándo cae el próximo ciclo de polling.

### Cómo añadir un webhook para despliegues instantáneos

Para reducir el tiempo de detección de ~3 minutos a ~1 segundo, necesitas dos cosas:

**1. Configurar un webhook secret en Argo CD:**

```bash
kubectl -n argocd edit cm argocd-cm
```

Añadir:

```yaml
data:
  webhook.github.secret: "<un-secret-aleatorio>"
```

**2. Crear el webhook en GitHub:**

```
Repo → Settings → Webhooks → Add webhook

Payload URL:   https://<argocd-server-url>/api/webhook
Content type:  application/json
Secret:        <el-mismo-secret-de-arriba>
Events:        Just the push event
```

**Requisitos:**
- El Argo CD server debe ser accesible desde internet (lo es — está expuesto vía NLB)
- El secret debe coincidir en ambos lados (GitHub y `argocd-cm`)
- GitHub envía un POST a `/api/webhook` en cada push
- Argo CD valida la firma HMAC del payload y lanza un sync inmediato solo para las Applications que apuntan al repo modificado

**Con webhook el flujo cambia a:**

```
git push ──► GitHub envía POST ──► Argo CD recibe ──► Sync inmediato
  t=0s          t=~1s                 t=~2s             t=~5s
```

Tiempo total: **~30-60 segundos** en lugar de ~2-4 minutos.
