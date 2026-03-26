# Trivy Repository Scanner - Kubernetes Setup & Configuration Guide

## Overview

**Trivy Repository Scan** (`trivy fs`) scans the filesystem of your source code for:
- **Vulnerabilities** (CVEs) in OS packages and application dependencies
- **Misconfigurations** (Infrastructure as Code security issues)
- **Secrets** (exposed credentials, API keys, passwords)

It runs as a Kubernetes Job using the official `aquasec/trivy:0.63.0` Docker image. It mirrors the `trivyrepo-scan.yml` template from your Azure DevOps pipeline.

## Prerequisites

Before deploying Trivy Repo Scanner on Kubernetes, ensure you have:

- [ ] `kubectl` configured with access to your cluster
- [ ] Docker Hub access (for `aquasec/trivy:0.63.0`)
- [ ] Source code available in the Job pod (via `emptyDir` volume mount)
- [ ] Sufficient cluster memory (recommended: 4Gi limit for large repos)

## Step-by-Step Configuration

### Step 1: Create the Namespace

```bash
kubectl create namespace devsecops
```

### Step 2: Verify kubectl Context

```bash
kubectl cluster-info
kubectl config get-contexts
```

### Step 3: Review the Trivy Repo Job Manifest

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: trivy-repo-scan
  namespace: devsecops
  labels:
    app: trivy
    tool: repository-scanner
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: trivy-repo
        image: aquasec/trivy:0.63.0
        command: ["sh", "-c"]
        args:
          - |
            mkdir -p /reports && \
            trivy fs /repo \
              --scanners vuln,misconfig,secret \
              --skip-files '**/stimulsoft.reports.js' \
              --format json \
              --output /reports/trivy-repo-report-${BUILD_TAG}.json \
              --severity HIGH,CRITICAL \
              --exit-code 1 /repo
```

## Scanners Explained

| Scanner | What it detects |
|---------|----------------|
| `vuln` | OS and application dependency vulnerabilities (CVEs) |
| `misconfig` | IaC security misconfigurations (Dockerfile, Kubernetes manifests, Terraform) |
| `secret` | Exposed secrets in config files, source code, and dotfiles |

All three are enabled by default to match your pipeline configuration.

## Step-by-Step Configuration

### Step 1: Generate & Review the Manifest

```bash
cd k8s-setup/trivy-repo

# Generate manifest without applying
./setup-trivy-repo.sh --setup-only \
  --build-tag v1.0.0 \
  --namespace devsecops
```

### Step 2: Run the Trivy Repository Scan

```bash
# Basic run
./setup-trivy-repo.sh --run \
  --build-tag v1.0.0 \
  --namespace devsecops
```

### Step 3: Monitor Job Execution

```bash
# Watch pod status
kubectl get pods -n devsecops -l app=trivy --watch

# Stream logs
kubectl logs -n devsecops -l app=trivy -f

# Check job status
kubectl get job trivy-repo-scan -n devsecops
```

### Step 4: Retrieve the Scan Report

```bash
# Get pod name
POD_NAME=$(kubectl get pod -n devsecops -l app=trivy -o jsonpath='{.items[0].metadata.name}')

# Copy report locally
kubectl cp devsecops/${POD_NAME}:/reports/trivy-repo-report-${BUILD_TAG}.json ./trivy-repo-report.json
```

### Step 5: Parse and Analyze the Report

```bash
# View summary by severity
echo "Critical: $(cat trivy-repo-report.json | jq '[.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL")] | length')"
echo "High:     $(cat trivy-repo-report.json | jq '[.Results[]?.Vulnerabilities[]? | select(.Severity == "HIGH")] | length')"

# List all vulnerable files
cat trivy-repo-report.json | jq '.Results[] | select(.Vulnerabilities != null) | .Target'

# Show only critical findings with fix versions
cat trivy-repo-report.json | jq '[.Results[]?.Vulnerabilities[]? | select(.Severity == "CRITICAL") | {file: .File, pkg: .PkgName, ver: .InstalledVersion, fix: .FixedVersion, title: .Title}]'
```

## Configuration Options

| Parameter | Env Var | Default | Description |
|-----------|---------|---------|-------------|
| `--build-tag` | `BUILD_TAG` | git SHA | Build/commit identifier |
| `--namespace` | `NAMESPACE` | `devsecops` | Target K8s namespace |
| `--image` | `TRIVY_IMAGE` | `aquasec/trivy:0.63.0` | Trivy Docker image |
| `--scanners` | - | `vuln,misconfig,secret` | Comma-separated scanner list |
| `--severity` | - | `HIGH,CRITICAL` | CVE severity filter |
| `--source` | - | `.` | Source code path |
| `--context` | `KUBE_CONTEXT` | (current) | kubectl context |

## Advanced Configuration

### Scan Only Specific File Types

```bash
./setup-trivy-repo.sh --run \
  --build-tag v1.0.0 \
  --image aquasec/trivy:0.63.0 \
  --scanners vuln,misconfig \
  --severity MEDIUM,HIGH,CRITICAL
```

### Ignore Specific Files or Paths

Add `--skip-dirs` or `--skip-files`:

```bash
--skip-dirs '**/node_modules/**,**/.git/**' \
--skip-files '**/stimulsoft.reports.js'
```

### Scan with Custom Vulnerability Database Cache

For air-gapped environments, pre-load the vulnerability database:

```bash
# Download DB on a machine with internet
docker run --rm aquasec/trivy:0.63.0 \
  trivy image --download-db-only

# Save to a PersistentVolume or ConfigMap
kubectl create configmap trivy-db \
  --from-file=trivy.db=/path/to/trivy.db
```

Then mount it in the Job:

```yaml
volumeMounts:
- name: trivy-cache
  mountPath: /root/.cache/trivy
volumes:
- name: trivy-cache
  configMap:
    name: trivy-db
```

### Trivy Cache (Persistent Between Runs)

To avoid re-downloading the vulnerability database on every scan:

```yaml
initContainers:
- name: download-db
  image: aquasec/trivy:0.63.0
  command: ["trivy", "image", "--download-db-only"]
  volumeMounts:
  - name: trivy-cache
    mountPath: /root/.cache/trivy
```

## Trivy Exit Codes

| Code | Meaning |
|------|---------|
| `0` | Scan completed, no vulnerabilities found |
| `1` | Vulnerabilities found (pipeline blocked) |
| `2` | Scan error (e.g., file not found) |

The Job uses `--exit-code 1` so vulnerabilities block the pipeline.

## Troubleshooting

| Issue | Cause | Solution |
|-------|-------|---------|
| `quarantine: failed to initialize the vaccine` | Database not downloaded | Run `trivy image --download-db-only` first |
| `stat /repo: no such file or directory` | Source volume not mounted | Verify volume mounts in the Job spec |
| `write temp file: no space left` | Not enough tmp storage | Increase `/tmp` storage or set `TMPDIR` env var |
| `FATAL: database error` | Corrupt/missing DB | Delete and re-download: `trivy image --download-db-only --reset` |
| Very slow scans | Large repo, no cache | Enable Trivy cache with PVC or ConfigMap |
| `permission denied` on `/reports` | Volume mount issue | Ensure `emptyDir` is used with `readWrite` access |

## Comparing with Pipeline Template

This K8s Job mirrors the `templates/trivyrepo-scan.yml` Azure DevOps template:

| Pipeline Parameter | K8s Script Equivalent |
|-------------------|----------------------|
| `buildTag` | `--build-tag` |
| `reportRoot` | (always `/reports` in container) |
| `trivyImage` | `--image` |
| Scanners `vuln,misconfig,secret` | `--scanners vuln,misconfig,secret` |
| Severity `HIGH,CRITICAL` | `--severity HIGH,CRITICAL` |
