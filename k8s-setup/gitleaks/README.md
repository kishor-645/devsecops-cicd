# Gitleaks - Kubernetes Setup & Configuration Guide

## Overview

**Gitleaks** is a SAST tool that scans source code repositories for secrets, credentials, API keys, passwords, and other sensitive data committed to version control. It runs as a Kubernetes Job and uses the official `zricethezav/gitleaks:latest` Docker image.

## Prerequisites

Before deploying Gitleaks on Kubernetes, ensure you have:

- [ ] `kubectl` configured with access to your cluster
- [ ] A Kubernetes namespace created (or use the default `devsecops`)
- [ ] Docker image pull access (for `zricethezav/gitleaks:latest` from Docker Hub)
- [ ] Source code accessible from the Job pod (via `emptyDir` volume or git clone)

## Step-by-Step Configuration

### Step 1: Create the Kubernetes Namespace

```bash
kubectl create namespace devsecops
```

Or apply via manifest:

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: devsecops
```

### Step 2: Verify kubectl Context

```bash
# Confirm you're targeting the correct cluster
kubectl cluster-info

# List available contexts
kubectl config get-contexts

# Switch if needed
kubectl config use-context <your-context-name>
```

### Step 3: Review the Gitleaks Job Manifest

The shell script generates the following Kubernetes Job manifest:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: gitleaks-scan
  namespace: devsecops
  labels:
    app: gitleaks
    tool: secret-scanner
    managed-by: devsecops-cicd
spec:
  ttlSecondsAfterFinished: 300   # Auto-cleanup after 5 minutes
  backoffLimit: 0               # No retries - fail fast
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: gitleaks
        image: zricethezav/gitleaks:latest
        command: ["gitleaks", "detect",
          "--no-git",          # Scan working directory, not git history
          "--source=/repo",
          "--report-format=json",
          "--report-path=/reports/gitleaks-report.json",
          "--exit-code=1"]      # Fail on findings (blocks pipeline)
```

### Step 4: Generate & Review the Manifest

```bash
cd k8s-setup/gitleaks

# Generate manifest without applying
./setup-gitleaks.sh --setup-only \
  --build-tag v1.0.0 \
  --namespace devsecops
```

### Step 5: Run the Gitleaks Scan

```bash
# Basic run
./setup-gitleaks.sh --run \
  --build-tag v1.0.0 \
  --namespace devsecops
```

With a specific image:

```bash
./setup-gitleaks.sh --run \
  --build-tag v1.0.0 \
  --image zricethezav/gitleaks:9.5.0 \
  --namespace devsecops
```

With a specific kubectl context:

```bash
./setup-gitleaks.sh --run \
  --build-tag v1.0.0 \
  --context my-cluster-context \
  --namespace devsecops
```

### Step 6: Monitor Job Execution

```bash
# Watch pod status
kubectl get pods -n devsecops -l app=gitleaks --watch

# Stream logs in real-time
kubectl logs -n devsecops -l app=gitleaks -f

# Check job status
kubectl get job gitleaks-scan -n devsecops
```

### Step 7: Retrieve the Scan Report

```bash
# Get the pod name
POD_NAME=$(kubectl get pod -n devsecops -l app=gitleaks -o jsonpath='{.items[0].metadata.name}')
echo "Pod: $POD_NAME"

# Copy report locally
kubectl cp devsecops/${POD_NAME}:/reports/gitleaks-report.json ./gitleaks-report.json

# Or view logs directly (summary)
kubectl logs -n devsecops -l app=gitleaks
```

### Step 8: Parse the JSON Report

```bash
# View all findings
cat gitleaks-report.json | jq .

# Count total leaks found
cat gitleaks-report.json | jq '. | length'

# List only secrets found (jq)
cat gitleaks-report.json | jq '.[] | {file: .File, rule: .Rule, secret: .Secret}'
```

## Configuration Options

| Parameter | Env Var | Default | Description |
|-----------|---------|---------|-------------|
| `--build-tag` | `BUILD_TAG` | `git rev-parse --short HEAD` | Commit/branch identifier |
| `--namespace` | `NAMESPACE` | `devsecops` | Target K8s namespace |
| `--image` | `GITLEAKS_IMAGE` | `zricethezav/gitleaks:latest` | Docker image tag |
| `--source` | - | `.` | Source code path inside container |
| `--context` | `KUBE_CONTEXT` | (current) | kubectl context name |
| `--run` | - | (print only) | Apply and execute the Job |
| `--cleanup` | - | - | Delete the Job after run |

## Advanced Configuration

### Custom Gitleaks Config File

To use a custom `gitleaks.toml` config (e.g., custom rules, allowlist):

```bash
# Mount your gitleaks.toml as a configmap
kubectl create configmap gitleaks-config \
  --from-file=gitleaks.toml=/path/to/your/gitleaks.toml \
  -n devsecops

# Then modify the Job to use it:
# Add to container volumeMounts:
#   - name: gitleaks-config
#     mountPath: /config
# And add the flag:
#   --config=/config/gitleaks.toml
```

### Scan a Remote Git Repository

To clone and scan a remote repo instead of local source:

```bash
# Modify the args to include git clone step:
args:
  - |
    git clone https://github.com/myorg/myrepo.git /repo && \
    gitleaks detect --no-git --source=/repo \
      --report-format=json \
      --report-path=/reports/gitleaks-report.json \
      --exit-code 1
```

### Private Repository Access

For private repos, mount a GitHub token or SSH key:

```yaml
env:
- name: GIT_TOKEN
  valueFrom:
    secretKeyRef:
      name: git-credentials
      key: token
```

Then use it in the clone step: `https://${GIT_TOKEN}@github.com/myorg/myrepo.git`

## Integrating with CI/CD

In Azure DevOps (or other CI), call the script as a step:

```yaml
# In azure-pipelines.yml
- bash: |
    ./k8s-setup/gitleaks/setup-gitleaks.sh \
      --run \
      --build-tag $(Build.BuildNumber) \
      --namespace devsecops
  displayName: 'Run Gitleaks Secret Scan on K8s'
```

## Troubleshooting

| Issue | Cause | Solution |
|-------|-------|---------|
| `Job fails with exit code 1` | Secrets found | Expected behavior - secrets were detected. Fix and recommit |
| `image pull error` | No internet / image not found | Check image name, ensure Docker Hub access |
| `Report not found` | Pod not started properly | Check `kubectl describe pod` and `kubectl logs` |
| `Permission denied` | RBAC issue | Ensure namespace exists and RoleBinding is applied |
| `No findings` | Gitleaks not scanning files | Verify source volume is mounted correctly |

## Auto-Cleanup

The Job is configured with `ttlSecondsAfterFinished: 300` — the Job and its Pods are automatically deleted 5 minutes after completion. If you need immediate cleanup:

```bash
kubectl delete job gitleaks-scan -n devsecops
```

Or use the script:

```bash
./setup-gitleaks.sh --cleanup --namespace devsecops
```

## Exit Codes

| Code | Meaning |
|------|---------|
| `0` | No secrets found — scan passed |
| `1` | Secrets detected — scan failed (pipeline blocked) |

> **Note:** Gitleaks runs with `--exit-code 1` on findings to block the pipeline. Remove this flag if you only want reporting without blocking.
