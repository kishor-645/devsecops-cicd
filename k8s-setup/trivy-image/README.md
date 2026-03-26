# Trivy Container Image Scanner - Kubernetes Setup & Configuration Guide

## Overview

**Trivy Image Scan** (`trivy image`) scans a built Docker/OCI container image for:
- **OS-level vulnerabilities** (CVEs in base images, installed packages)
- **Application dependency vulnerabilities** (e.g., vulnerable Python, Node.js packages)
- Filters by severity (default: `CRITICAL` and `HIGH`)

It runs as a Kubernetes Job using the `aquasec/trivy:0.63.0` Docker image in CLI mode (not the server). After scanning, it automatically converts the JSON report to Excel (`.xlsx`) for easier review, matching your `trivyimage-scan.yml` pipeline template.

## Prerequisites

Before deploying Trivy Image Scanner on Kubernetes, ensure you have:

- [ ] `kubectl` configured with access to your cluster
- [ ] Docker Hub access (for `aquasec/trivy:0.63.0`)
- [ ] A pre-built container image accessible from the cluster (in a container registry)
- [ ] Network access from cluster to your container registry
- [ ] Sufficient memory (recommended: 8Gi limit for large images)

## Step-by-Step Configuration

### Step 1: Create the Namespace

```bash
kubectl create namespace devsecops
```

### Step 2: Configure Registry Access (for Private Images)

If your image is in a **private container registry**, you need an `imagePullSecrets`:

```bash
# Create a registry secret (example for Azure Container Registry)
kubectl create secret docker-registry acr-secret \
  --docker-server=<your-registry>.azurecr.io \
  --docker-username=<service-principal-client-id> \
  --docker-password=<service-principal-client-secret> \
  --docker-email=<your-email> \
  -n devsecops
```

Then add this to the Job spec (modify `setup-trivy-image.sh`):

```yaml
imagePullSecrets:
- name: acr-secret
```

### Step 3: Review the Trivy Image Job Manifest

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: trivy-image-scan
  namespace: devsecops
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: trivy-image
        image: aquasec/trivy:0.63.0
        command: ["sh", "-c"]
        args:
          - |
            pip3 install pandas openpyxl -q && \
            mkdir -p /reports /tmp/trivy && \
            export TMPDIR=/tmp/trivy && \
            trivy image \
              --format json \
              --timeout 25m \
              --output /reports/trivy-image-report-${BUILD_TAG}.json \
              --skip-files 'opt/bitnami/odoo/...' \
              --severity CRITICAL,HIGH \
              --exit-code 1 IMAGE_TO_SCAN && \
            python3 -c "..." # JSON to Excel conversion
```

### Step 4: Generate & Review the Manifest

```bash
cd k8s-setup/trivy-image

# Generate manifest without applying
./setup-trivy-image.sh --setup-only \
  --build-tag v1.0.0 \
  --image-full myacr.azurecr.io/myapp:v1.0.0 \
  --namespace devsecops
```

### Step 5: Run the Trivy Image Scan

```bash
# Basic run
./setup-trivy-image.sh --run \
  --build-tag v1.0.0 \
  --image-full myacr.azurecr.io/myapp:v1.0.0 \
  --namespace devsecops
```

With a custom severity filter:

```bash
./setup-trivy-image.sh --run \
  --build-tag v1.0.0 \
  --image-full myacr.azurecr.io/myapp:v1.0.0 \
  --severity CRITICAL,HIGH,MEDIUM \
  --namespace devsecops
```

With extended timeout for large images:

```bash
./setup-trivy-image.sh --run \
  --build-tag v1.0.0 \
  --image-full myacr.azurecr.io/myapp:v1.0.0 \
  --timeout 40m \
  --namespace devsecops
```

### Step 6: Monitor Job Execution

```bash
# Watch pod status
kubectl get pods -n devsecops -l app=trivy --watch

# Stream logs
kubectl logs -n devsecops -l app=trivy -f

# Check job status
kubectl get job trivy-image-scan -n devsecops
```

### Step 7: Retrieve the Scan Reports

Two reports are generated inside the pod:

| Report | Path | Format |
|--------|------|--------|
| JSON Report | `/reports/trivy-image-report-{TAG}.json` | Full vulnerability data |
| Excel Report | `/reports/trivy-image-report-{TAG}.xlsx` | Human-readable spreadsheet |

```bash
# Get pod name
POD_NAME=$(kubectl get pod -n devsecops -l app=trivy -o jsonpath='{.items[0].metadata.name}')

# Copy both reports
kubectl cp devsecops/${POD_NAME}:/reports/trivy-image-report-${BUILD_TAG}.json ./trivy-image-report.json
kubectl cp devsecops/${POD_NAME}:/reports/trivy-image-report-${BUILD_TAG}.xlsx ./trivy-image-report.xlsx
```

### Step 8: Parse the JSON Report

```bash
# Count vulnerabilities by severity
echo "CRITICAL: $(cat trivy-image-report.json | jq '[.Results[0].Vulnerabilities[] | select(.Severity == "CRITICAL")] | length')"
echo "HIGH:     $(cat trivy-image-report.json | jq '[.Results[0].Vulnerabilities[] | select(.Severity == "HIGH")] | length')"
echo "MEDIUM:   $(cat trivy-image-report.json | jq '[.Results[0].Vulnerabilities[] | select(.Severity == "MEDIUM")] | length')"

# List packages with known fixes
cat trivy-image-report.json | jq '[.Results[0].Vulnerabilities[] | select(.FixedVersion != null) | {pkg: .PkgName, installed: .InstalledVersion, fixed: .FixedVersion, id: .VulnerabilityID}]'

# Export CVEs to a text file
cat trivy-image-report.json | jq -r '.Results[0].Vulnerabilities[] | "\(.VulnerabilityID)\t\(.PkgName)\t\(.InstalledVersion)\t\(.FixedVersion)"' > cve-list.txt
```

## Configuration Options

| Parameter | Env Var | Required | Description |
|-----------|---------|---------|-------------|
| `--image-full` | - | **Yes** | Full image URI with tag (e.g., `myacr.azurecr.io/app:v1.0`) |
| `--build-tag` | `BUILD_TAG` | No | Build identifier (default: `local`) |
| `--namespace` | `NAMESPACE` | No | K8s namespace (default: `devsecops`) |
| `--image` | `TRIVY_IMAGE` | No | Trivy image (default: `aquasec/trivy:0.63.0`) |
| `--severity` | - | No | Severity filter (default: `CRITICAL,HIGH`) |
| `--timeout` | - | No | Scan timeout (default: `25m`) |
| `--context` | `KUBE_CONTEXT` | No | kubectl context |

## Understanding the Scan Flow

```
1. Install Python deps (pandas, openpyxl) inside container
2. Create /reports and /tmp/trivy directories
3. Run `trivy image` scan → JSON report at /reports/
4. Convert JSON → Excel (.xlsx) using pandas
5. Print CRITICAL/HIGH counts to logs
6. Job completes (or fails if --exit-code 1 and vulns found)
7. Reports available at /reports/ in the pod
```

## Auto-CVE Allowlist

To allowlist known CVEs that cannot be fixed immediately, create an allowlist file and mount it:

```bash
# Create a configmap with allowed CVEs
kubectl create configmap cve-allowlist \
  --from-literal=allowed-cves="CVE-2021-12345,CVE-2022-67890" \
  -n devsecops
```

Then modify the scan command to use Trivy's `--ignorefile`:

```bash
# Create .trivyignore in the container
echo "CVE-2021-12345" > /repo/.trivyignore
echo "CVE-2022-67890" >> /repo/.trivyignore

# Trivy will skip these in the scan
trivy image --ignorefile /repo/.trivyignore ...
```

## Air-Gapped / Offline Scanning

For clusters without internet access, mirror the Trivy database and image:

```bash
# On a machine with internet, pull and save
docker pull aquasec/trivy:0.63.0

# Export to tar
docker save aquasec/trivy:0.63.0 -o trivy.tar

# Load into cluster nodes
docker load -i trivy.tar

# Pre-download vulnerability DB
kubectl run trivy-db-init --image=aquasec/trivy:0.63.0 --restart=Never \
  -- trivi image --download-db-only --cache-dir /tmp/trivy-db

# Copy DB from pod to persistent storage
kubectl cp devsecops/trivy-db-init-pod:/tmp/trivy-db ./trivy-db/
```

## Comparing with Pipeline Template

| Pipeline Parameter | K8s Script Equivalent |
|--------------------|------------------------|
| `containerRegistry` + `imageRepository` | `--image-full` (full URI) |
| `buildTag` | `--build-tag` |
| `reportRoot` | (always `/reports` in container) |
| `trivyTmpDir` | `--tmp-dir` (default: `/mnt/trivy-temp`) |
| Severity `CRITICAL,HIGH` | `--severity CRITICAL,HIGH` |
| `pip install pandas openpyxl` | Automatic in Job |
| Python JSON→Excel conversion | Automatic in Job |

## Troubleshooting

| Issue | Cause | Solution |
|-------|-------|---------|
| `ERROR: no such host` | Registry DNS failure | Check cluster DNS and registry URL |
| `401 Unauthorized` | Wrong credentials or missing `imagePullSecrets` | Create and reference the secret |
| `FABRICATED: ... manifest unknown` | Image tag not found | Verify the image tag exists in the registry |
| `write tmp: no space left` | Insufficient tmp storage | Increase `TRIVY_TMP_DIR` size or set `TMPDIR` env |
| `Timeout -t 25m0s` | Scan took too long | Increase `--timeout` (e.g., `--timeout 40m`) |
| Excel file not generated | Python pandas error | Check pod logs for Python exceptions |
| Very high memory usage | Large image with many layers | Increase memory limit to 16Gi |

## Exit Codes

| Code | Meaning |
|------|---------|
| `0` | Scan completed, no vulnerabilities found |
| `1` | Vulnerabilities found at or above threshold (pipeline blocked) |
| `2` | Scan error (e.g., image not found, timeout) |
