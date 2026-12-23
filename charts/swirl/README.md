
# Swirl Helm Chart

Deploy Swirl AI-powered search platform on Azure Kubernetes Service (AKS).

## Overview

Swirl is an AI-powered search and retrieval augmented generation (RAG) platform that unifies multiple data sources into a single, intelligent search interface. This Helm chart deploys the complete Swirl stack on Azure AKS, including:

- Swirl search application
- Celery workers for async task processing
- Redis for caching and message brokering
- Apache Tika for document processing
- Qdrant, S3 object storage (SeaweedFS) and Ollama, which SWIRL 5 needs
- Topic Text Matcher, for SWIRL 4 images only (off by default)
- MCP (Model Context Protocol) server, built into SWIRL 5
- Horizontal Pod Autoscaling (HPA)
- Azure-native persistent storage

## Prerequisites

- Kubernetes cluster (AKS) running version 1.25.0 or higher
- Helm 3.x
- Azure CLI configured with appropriate permissions
- PostgreSQL database (external)
- Docker registry credentials (if using private images)

### Autoscaling support
Autoscaling uses the celery queue depth and busy workers ratio to control scaling of pods and
nodes (provided the cluster node pools support this)

Swirl pod's main container provides a metrics endport at `/swirl/metrics/celery` providing:
-  `celery_queue_depth`: the number of tasks waiting in the queue.
- `celery_workers_busy_ratio`: the proportion of workers that are actively processing tasks.

#### Prometheus

* **Prometheus** is the monitoring system responsible for **collecting and storing metrics**.
* It scrapes metrics from the swirl pod at regular intervals (`15s`).
* In our setup, an **extra scrape job** is configured specifically for Celery:

```yaml
job_name: 'swirl-celery-activity'
metrics_path: /swirl/metrics/celery
scrape_interval: 15s
targets:
  - 'swirl-service.swirl.svc.cluster.local:8000'
```

* Once collected, these metrics are stored in Prometheus’ time-series database, making them queryable for downstream systems.

#### Prometheus Adapter

* Kubernetes HPAs cannot consume raw Prometheus metrics directly.
* The **Prometheus Adapter** acts as a **bridge** between Prometheus and Kubernetes.
* It **translates Prometheus queries into Kubernetes External Metrics API objects**.
* In our setup, we configure adapter rules so that:
    * `celery_queue_depth` from Prometheus → available to HPA as `external.metrics.k8s.io/celery_queue_depth`
    * `celery_workers_busy_ratio` → available as `external.metrics.k8s.io/celery_workers_busy_ratio`

Example rule:

```yaml
- seriesQuery: 'celery_queue_depth{job="swirl-celery-activity"}'
  name: { as: 'celery_queue_depth' }
  metricsQuery: 'avg(celery_queue_depth)'
```

> **NOTE:** Without this adapter, Kubernetes would not be able to see the Celery metrics.

#### Horizontal Pod Autoscaler (HPA)

* The **HPA is the Kubernetes controller that performs the scaling action**.
* It queries the metrics API (populated by the adapter) to decide when to increase or decrease the number of pods.
* In our Helm configuration, we define:
    * `minReplicas`/`maxReplicas`: the lower and upper limits of scaling.
    * `queueDepthTarget`: the maximum acceptable queue size per worker.
    * `busyRatioTarget`: the acceptable threshold of worker utilization.
    * `behavior`: cooldown periods to avoid rapid up/down fluctuations.

By combining these rules, the HPA can, for example:

* Add pods when the queue grows beyond the target.
* Reduce pods during low activity, saving resources.

#### End to End interaction flow

**1 Swirl exposes metrics**

→ The Celery workers publish queue and worker activity data at `/swirl/metrics/celery`.

**2 Prometheus scrapes data**

→ Every 15 seconds, Prometheus collects these metrics and stores them.

**3 Adapter transforms data**

→ The Prometheus Adapter converts Prometheus queries into metrics the Kubernetes API can expose.

**4 HPA consumes metrics**

→ The HPA queries the Kubernetes metrics API and compares values (queue depth, worker ratio) against the desired targets defined in Helm.

**5 Scaling action happens**

→ If the queue is too deep or workers are overloaded, pods are scaled up.
→ If queues are empty and workers idle, pods are scaled down.

#### Troubleshooting & Verification

* Check metrics exposed to Kubernetes:

  ```bash
  kubectl get --raw "/apis/external.metrics.k8s.io/v1beta1/namespaces/swirl/celery_queue_depth" | jq
  ```
* Inspect HPA decisions:

  ```bash
  kubectl describe hpa -n swirl
  ```
* Validate Prometheus queries directly:

  ```bash
  avg(celery_queue_depth)
  avg(celery_workers_busy_ratio)
  ```



### Helm chart configuration

The **Swirl Helm chart** encapsulates all scaling configuration. For example:

```
swirl:
  autoscaling:
    enabled: true
    minReplicas: 1
    maxReplicas: 3
    queueDepthTarget: "10.0"
    busyRatioTarget: "1.0"
    behavior:
      scaleUp:
        stabilizationWindowSeconds: 300
      scaleDown:
        stabilizationWindowSeconds: 300
```

* Enabling autoscaling allows the chart to deploy an HPA.
* The HPA is automatically wired to the external metrics from the adapter.
### Required Azure Resources

- Azure Kubernetes Service (AKS) cluster
- Azure PostgreSQL Flexible Server
- Azure Storage Account (for persistent volumes)
- Azure Key Vault (recommended for secrets management)
- Azure Container Registry or Docker Hub access

## Installation

### 1. Add the Helm Repository

```bash
helm repo add swirlai https://swirlai.github.io/helm-charts
helm repo update
```

### 2. Create Required Secrets
kubectl create namespace swirl

kubectl create secret docker-registry docker-secret \
--docker-server=<your-registry-server> \
--docker-username=<your-username> \
--docker-password=<your-password-or-personal-access-token> \
--namespace=swirl

**Note:** 

### 3. Create values.yaml to override default values for your environment

Values under `swirl.secret.envSecrets` are stored in a Kubernetes Secret. Values under `swirl.configMap.envConfig` are stored in a ConfigMap, in plain text: put passwords, keys and the license under `envSecrets`, never under `envConfig`.

```yaml
swirl:
  secret:
    envSecrets:
      SWIRL_LICENSE: "<json text of the SWIRL Enterprise license>"
      # Password of the admin user, used once by the set-up job
      ADMIN_PASSWORD: "<admin-password>"
      SQL_PASSWORD: "<database-password>"
      # Optional: AI/LLM API keys
      # OPENAI_API_KEY: "<api-key>"
      # AZURE_OPENAI_API_KEY: "<api-key>"
      # Optional: sign-in with Microsoft
      # MICROSOFT_CLIENT_SECRET: "<client-secret>"
  configMap:
    envConfig:
      # E-mail address of the admin user (the set-up job needs one)
      ADMIN_USER_EMAIL: "<admin-email>"
      # Database
      SQL_HOST: "your-postgres-server.postgres.database.azure.com"
      SQL_PORT: "5432"
      SQL_DATABASE: "swirl"
      SQL_USER: "swirluser"
      # Optional: sign-in
      # GOOGLE_AUTH_CLIENT_ID: "<client-id>"
      # MS_AUTH_CLIENT_ID: "<client-id>"
      # MS_TENANT_ID: "<tenant-id>"
```

Setting any key under `swirl.configMap.envConfig` replaces nothing else: Helm merges your keys with the chart's defaults.


# Examples
## Minimal Production Setup
```
# production-values.yaml
namespace: swirl-prod

swirl:
  replicaCount: null
  image:
    tag: "v4_3_0_0"
  
  autoscaling:
    enabled: true
    minReplicas: 1
    maxReplicas: 2

  resources:
    limits:
      cpu: 4
      memory: 8Gi
    requests:
      cpu: 2
      memory: 4Gi

celeryWorker:
  enabled: true
  replicaCount: null
  
  autoscaling:
    enabled: true
    minReplicas: 1
    maxReplicas: 5

redis:
  enabled: true

tika:
  enabled: true
  replicaCount: 1

topicTextMatcher:
  enabled: true
  replicaCount: 1
```

## Development/Testing Setup
```bash
# dev-values.yaml
namespace: swirl-dev

swirl:
  replicaCount: 1
  
  resources:
    limits:
      cpu: 2
      memory: 4Gi
    requests:
      cpu: 1
      memory: 2Gi

celeryWorker:
  enabled: true
  replicaCount: 1

redis:
  enabled: true

tika:
  enabled: false

topicTextMatcher:
  enabled: false
```

## With the MCP Server

SWIRL 5 includes a built-in MCP (Model Context Protocol) server. The chart runs it from the SWIRL image as its own deployment, serving the streamable HTTP transport at `/mcp` on port 8675. It replaces the MCP proxy, which is retired as of SWIRL 5.0.

### Inside the cluster (static token, the default)

Every MCP caller acts as one SWIRL user, identified by an API token. There is no inbound authentication in this mode, so the service is a `ClusterIP` and is reachable only from inside the cluster.

```bash
# mcp-values.yaml
mcp:
  enabled: true

swirl:
  secret:
    envSecrets:
      # At most 40 characters, for example: openssl rand -hex 20
      SWIRL_MCP_TOKEN: "<api-key>"
```

A hook job provisions the token in SWIRL for the `admin` user on install and on upgrade. The MCP endpoint is then available in the cluster at `http://mcp.<namespace>.svc.cluster.local:8675/mcp`.

### Public endpoint (OIDC)

To expose the MCP server outside the cluster, use OIDC mode. Callers present their own bearer token, which the MCP server validates against your identity provider and SWIRL maps to the caller's own user. The chart refuses to render a `LoadBalancer` service in static mode.

```bash
# mcp-public-values.yaml
mcp:
  enabled: true
  auth:
    mode: oidc
    oidc:
      issuer: "https://<idp-host>/realms/<realm>"
      jwksUri: "https://<idp-host>/realms/<realm>/protocol/openid-connect/certs"
      audience: "https://<mcp-host>"
      resourceUrl: "https://<mcp-host>"
  service:
    type: LoadBalancer
    loadBalancer:
      azureResourceGroup: "my-resource-group"
      azurePublicIPName: "swirl-mcp-public-ip"
```

## Security settings

| Setting | Default | What it does |
|---|---|---|
| `networkPolicy.enabled` | `true` | Only the SWIRL pods of the release can connect to Redis, Tika, Qdrant, the object storage, Ollama and the topic text matcher. Needs a network plugin that enforces NetworkPolicy; other clusters ignore it. Add other callers with `networkPolicy.extraFrom`. |
| `<component>.podSecurityContext`, `<component>.securityContext` | empty | Security context of the pod and of its container, for `swirl`, `celeryWorker`, `redisCache`, `redisBroker`, `tika`, `topicTextMatcher` and `mcp`. |
| `<component>.automountServiceAccountToken` | `false` | For `redisCache`, `redisBroker`, `tika`, `topicTextMatcher` and `mcp`: no service account token in the pod. |
| `swirl.serviceAccount.automountToken` | `true` | Service account token in the SWIRL and Celery worker pods. SWIRL does not call the Kubernetes API, so `false` is safe unless something you add to the pods needs the token. |
| `swirl.logs.hostPath` | `true` | `true` keeps `/app/logs` of the SWIRL pod in `/var/log/<name>-logs` on the node. `false` keeps it in the pod, for namespaces that do not allow host paths. |
| `mcp.auth.tokenUser` | `admin` | Static mode: the SWIRL user every MCP caller acts as. Prefer a user with only the access the callers need. |

Other points:

- **The images are pinned.** Each chart version names the SWIRL release it was prepared for: this one sets `swirl.image.tag` and the Redis and Tika image tags to `v5_1_0_0`, beside the pinned Qdrant, SeaweedFS and Ollama versions. A pod restart therefore cannot bring in a different version. To run another release, set the tags yourself; to move to a newer SWIRL, upgrade the chart or change the tags as a planned step, after a backup. The topic text matcher image (off by default, for SWIRL 4 only) stays on `latest`.
- **Behind an ingress or load balancer**, set `SWIRL_TRUSTED_PROXY_COUNT` in `swirl.configMap.envConfig` to the number of proxies in front of SWIRL that add the client address to `X-Forwarded-For` (SWIRL 5.1 and later). With the default of `0` SWIRL takes the proxy's address for the client's, and the sign-in lockout and rate limits treat all users as one.
- **The MCP service in static mode** has no inbound authentication, so the chart accepts only `ClusterIP` for it. Any pod that can reach the service acts as the token's user.

### Upgrading to 0.7.0

Chart 0.7.0 is the chart for SWIRL Enterprise 5.1.0.0.

- **The SWIRL, Redis and Tika image tags now default to `v5_1_0_0`**, where earlier charts defaulted to `latest`. If your values already set these tags, nothing changes for you. If they do not, the upgrade moves your pods from whatever `latest` was on each node to 5.1.0.0. Take a backup of the database first, as for any SWIRL upgrade; the 5.1 migrations run at start-up.
- **To stay on another SWIRL release**, set `swirl.image.tag`, `redisCache.image.tag`, `redisBroker.image.tag` and `tika.image.tag` in your values.
- **With `celeryWorker.enabled: false`** the SWIRL pod now also starts the corpus worker when the image has one. Before, nothing consumed the corpus queue in that set-up and documents were never indexed into the Semantic Cache. The default, separate worker pods, already ran it.
- `appVersion` now carries the SWIRL release, `5.1.0.0`, in place of `stable`.
- **`ADMIN_USER_EMAIL` now has a default**, `admin@swirl.today`, in `swirl.configMap.envConfig`. The set-up job that creates the admin user needs an address and failed without one; earlier charts neither set nor documented it. Set your own address in your values.

### Upgrading to 0.6.0

Chart 0.6.0 is the first that deploys what SWIRL 5 needs. Earlier charts had no Qdrant, no object storage, no Ollama and no workers for two of SWIRL 5's queues, so a SWIRL 5 image installed from them could not complete a search or use the Semantic Cache.

An upgrade does the following:

- **Three services are added, each on by default:** Qdrant (`qdrant`), SeaweedFS as S3 object storage (`storage`) and Ollama (`ollama`). SWIRL is pointed at them through `SWIRL_QDRANT_MODE`, `SWIRL_QDRANT_URL`, `SWIRL_STORAGE_MODE`, `SWIRL_STORAGE_BACKEND`, `SWIRL_STORAGE_ENDPOINT` and `SWIRL_OLLAMA_URL`, which the chart adds to the environment unless you set them in `swirl.configMap.envConfig`. To use a service of your own, set `<service>.enabled: false` and give its address in `qdrant.externalUrl`, `storage.externalEndpoint` or `ollama.externalUrl`.
- **Two persistent volumes are requested**, 10Gi for Qdrant and 20Gi for the object storage, from the cluster's default storage class unless `persistence.storageClass` names another. They are kept when the release is uninstalled.
- **The object storage gets its own key pair.** The chart generates it on install, stores it in the Secret `<name>-storage-keys`, and keeps it on upgrade and uninstall, as it does for the Django `SECRET_KEY`. SeaweedFS refuses any other key. Supply `SWIRL_STORAGE_ACCESS_KEY` and `SWIRL_STORAGE_SECRET_KEY` in `swirl.secret.envSecrets` to choose the pair yourself; tools that render the chart without a cluster (`helm template`, some GitOps controllers) must do this, or they produce new keys on every render.
- **Two Celery worker deployments are added:** `celery-worker-corpus` and `celery-worker-orchestrator`. SWIRL 5 does not complete a search without the second.
- **The topic text matcher is off by default.** SWIRL 5 does this work in its own processes. Its pod and network policy are removed by the upgrade; set `topicTextMatcher.enabled: true` if you run a SWIRL 4 image.
- **SWIRL's start-up runs three more commands** (`search_only_sync`, `init_qdrant`, `init_storage`) and the post-install job one more (`reconcile_ollama_url`). Each is safe to repeat. On a SWIRL 4 image they do not exist and only print a warning.
- **Network policies are created** for the three new services, on the same terms as for Redis and Tika.

Check before you upgrade:

- **Capacity.** With default values the new pods request 2.75 CPU and 9.5Gi of memory between them (Qdrant 0.5 CPU and 1Gi, object storage 0.25 CPU and 0.5Gi, Ollama 1 CPU and 4Gi, two workers 0.5 CPU and 2Gi each), less the topic text matcher's 4 CPU and 5Gi.
- **Ollama's image is large**: about 9 GB to download, because the models are built in. The pod's first start on a node takes as long as that pull, and the node needs the disk space for it. The image is public and needs no pull secret. SWIRL 5 uses Ollama by default for three things of its own, besides any chat or RAG provider you choose: labels for pinned results, working out a document's date when it is added to the Semantic Cache, and the nightly improvement run. Set `ollama.enabled: false` only for a search-only installation (`SWIRL_SEARCH_ONLY`), or after you have given those three roles to other AI providers.
- **A SWIRL 4 release** that should stay as it is: set `qdrant.enabled`, `storage.enabled` and `ollama.enabled` to `false`, `topicTextMatcher.enabled` to `true`, and `celeryWorker.queues.corpus.enabled` and `celeryWorker.queues.orchestrator.enabled` to `false`.
- **A licence for SWIRL 5** must include the Semantic Cache for the cache to be used.

### Upgrading to 0.5.0

Chart 0.5.0 changes what an upgrade does in three places:

- **Network policies are created** for Redis, Tika and the topic text matcher. They match the SWIRL pods by labels those pods already have, so nothing needs a restart. If something of your own connects to these services (a Redis metrics exporter, for example), add it to `networkPolicy.extraFrom` or set `networkPolicy.enabled: false`.
- **Redis, Tika, the topic text matcher and MCP pods no longer get a service account token.** They restart once for this. Set `<component>.automountServiceAccountToken: true` to keep the token.
- **`mcp.service.type: NodePort` is refused in static mode**, as `LoadBalancer` already was. Use `ClusterIP`, or `mcp.auth.mode: oidc`.

The hook jobs now wait for SWIRL with the SWIRL image and no longer pull `curlimages/curl`. `swirl.serviceAccount.create: true` now works: the account is named after the deployment (or `swirl.serviceAccount.name`) and the SWIRL and Celery worker pods use it. Everything else keeps its previous behaviour until you change a value.

### Upgrading to 0.4.0

Chart 0.4.0 gives each release its own Django `SECRET_KEY`. Until now a release that did not set `SECRET_KEY` in `swirl.secret.envSecrets` ran on the key built into the SWIRL image, which is the same in every copy of SWIRL.

- On the first install or upgrade with 0.4.0 the chart generates a key, stores it in the Secret `<name>-django-secret-key` and gives it to every SWIRL pod. Later upgrades read it back and keep it. The Secret is kept on uninstall.
- **The first upgrade of an existing release signs every user out once**, and password-reset links that are still open stop working. Nothing else changes.
- To choose the key yourself, set `SECRET_KEY` in `swirl.secret.envSecrets`; the chart then generates nothing.
- To keep the previous behaviour, set `swirl.secret.generateSecretKey: false`.
- If you render the chart without cluster access (`helm template`, some GitOps controllers), set `SECRET_KEY` in `swirl.secret.envSecrets`. Those tools cannot read the stored key back, so the chart would generate a new one on every render and sign everyone out each time.

### Upgrading to 0.3.0

Chart 0.3.0 changes the `mcp` values incompatibly. If you have `mcp.enabled: true`:

| Removed | Replace with |
|---|---|
| `mcp.image.*` | Nothing. The MCP server runs from `swirl.image`. |
| `mcp.host` | Nothing. |
| `mcp.port: 9000` | `mcp.port: 8675` (the default) |
| `mcp.swirl.api_base` | `mcp.baseUrl`, or leave empty for the in-cluster SWIRL service |
| `mcp.swirl.api_base_path`, `mcp.swirl.api_timeout` | Nothing. |
| `mcp.loadBalancer.*` | `mcp.service.loadBalancer.*`, with `mcp.service.type: LoadBalancer` and `mcp.auth.mode: oidc` |
| `mcp.probe.*.execCommand` | Nothing. The probes are TCP checks. |
| secrets `SWIRL_MCP_USERNAME`, `SWIRL_MCP_PASSWORD` | secret `SWIRL_MCP_TOKEN` |
| config `SWIRL_MCP_ENABLED`, `SWIRL_MCP_HOST`, `SWIRL_MCP_PORT` | Nothing. SWIRL 5 does not read them. |

The chart stops with an error if the removed `mcp.image`, `mcp.swirl` or `mcp.host` values are still set while MCP is enabled. MCP clients must change too: the proxy spoke a raw TCP protocol on port 9000; the built-in server speaks streamable HTTP at `http://<host>:8675/mcp`.

The built-in MCP server requires SWIRL 5.0 or later. To keep running the MCP proxy with SWIRL 4.x, stay on chart 0.2.5.

# Upgrading
```bash
# Update repository
helm repo update

# Check for changes
helm diff upgrade swirl swirlai/swirl -f values.yaml

# Upgrade
helm upgrade swirl swirlai/swirl \
  --namespace swirl \
  -f secrets.yaml \
  -f custom-values.yaml
```

# Uninstalling
```bash
helm uninstall swirl --namespace swirl
```

Removing all data including PVCs (impacts the Azure File Shares)
```bash
kubectl delete pvc -n swirl --all
```

# Troubleshooting
## Check Pod Status
```bash
kubectl get pods -n swirl
kubectl describe pod <pod-name> -n swirl
kubectl logs <pod-name> -n swirl
```

## Check Celery Workers
```bash
# View worker logs
kubectl logs -n swirl -l app.kubernetes.io/name=celery-worker

# Check worker health
kubectl exec -it -n swirl <celery-pod> -- celery -A swirl_server inspect active
```

## Storage Issues
```bash
# Check PVC status
kubectl get pvc -n swirl

# Check storage class
kubectl get storageclass
```

# Common Issues
1. ImagePullBackOff: Ensure Docker registry secret is created correctly
2. CrashLoopBackOff: Check logs for database connection or configuration errors
3. Pending PVCs: Verify Azure storage account and CSI driver are configured
4. HPA not scaling: Ensure metrics-server is installed in the cluster

# Support
Documentation: https://docs.swirl.today
Email: support@swirlaiconnect.com
Website: https://swirl.today
