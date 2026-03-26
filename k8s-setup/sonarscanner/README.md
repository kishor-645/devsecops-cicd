# SonarScanner - Kubernetes Setup & Configuration Guide

## Overview

**SonarScanner** is the CLI scanner for SonarQube static code analysis. It analyzes source code for bugs, code smells, security vulnerabilities, and code coverage. It runs as a Kubernetes Job using the official `sonarsource/sonar-scanner-cli:latest` Docker image and connects to a SonarQube server.

## Prerequisites

Before deploying SonarScanner on Kubernetes, ensure you have:

- [ ] `kubectl` configured with access to your cluster
- [ ] A running SonarQube server (on-prem or cloud)
- [ ] A SonarQube **project** created with a **project key**
- [ ] A SonarQube **authentication token** (not the login password)
- [ ] Network access from K8s cluster to SonarQube server

## Step-by-Step Configuration

### Step 1: Create the SonarQube Project

1. Log in to your SonarQube instance (e.g., `https://sonarqube.mycompany.com`)
2. Go to **Projects** → **Create Project** → **Manual**
3. Set a **Project Key** (e.g., `myapp-backend`) and **Display Name**
4. Note the **Project Key** — you'll need it for `--project-key`

### Step 2: Generate a SonarQube Token

1. In SonarQube, go to **My Account** → **Security**
2. Under **Tokens**, enter a name (e.g., `k8s-scanner`) and click **Generate**
3. **Copy the token immediately** — it won't be shown again

> Store this token securely (e.g., in Azure Key Vault, GitHub Secrets, or a Kubernetes Secret). Never commit it to source control.

### Step 3: Verify Network Connectivity

From a pod in your cluster, test connectivity to SonarQube:

```bash
kubectl run curl-test --image=curlimages/curl -it --rm -- \
  curl -s -u "<token>:" "https://sonarqube.mycompany.com/api/system/status"
```

Expected response: `{"id":"...","version":"...","status":"UP"}`

### Step 4: Review the SonarScanner Job Manifest

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: sonarscanner-scan
  namespace: devsecops
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      containers:
      - name: sonar-scanner
        image: sonarsource/sonar-scanner-cli:latest
        args:
          - |
            sonar-scanner \
              -Dsonar.token=TOKEN \
              -Dsonar.host.url=HOST_URL \
              -Dsonar.projectKey=PROJECT_KEY
        env:
          - name: SONAR_TOKEN
            value: "your-token-here"
          - name: SONAR_HOST_URL
            value: "https://sonarqube.mycompany.com"
```

### Step 5: Generate & Review the Manifest

```bash
cd k8s-setup/sonarscanner

# Generate manifest without applying
./setup-sonarscanner.sh --setup-only \
  --project-key myapp-backend \
  --host-url https://sonarqube.mycompany.com \
  --token "$SONAR_TOKEN" \
  --build-tag v1.0.0 \
  --namespace devsecops
```

### Step 6: Run the SonarScanner Job

```bash
# Run with required parameters
./setup-sonarscanner.sh --run \
  --project-key myapp-backend \
  --host-url https://sonarqube.mycompany.com \
  --token "$SONAR_TOKEN" \
  --build-tag v1.0.0 \
  --namespace devsecops
```

### Step 7: Monitor Job Execution

```bash
# Watch pod status
kubectl get pods -n devsecops -l app=sonarqube --watch

# Stream logs
kubectl logs -n devsecops -l app=sonarqube -f

# Check job completion
kubectl get job sonarscanner-scan -n devsecops
```

### Step 8: View Results in SonarQube

Open your SonarQube dashboard and navigate to your project:

```
https://sonarqube.mycompany.com/dashboard?id=myapp-backend
```

### Step 9: Fetch the Issues Report

```bash
# Download the issues JSON from SonarQube API
curl -s -u "$SONAR_TOKEN:" \
  "https://sonarqube.mycompany.com/api/issues/search?componentKeys=myapp-backend&ps=500" \
  > sonarqube-report.json

# Count issues by severity
echo "Critical: $(cat sonarqube-report.json | jq '.issues | map(select(.severity == "CRITICAL")) | length')"
echo "High:     $(cat sonarqube-report.json | jq '.issues | map(select(.severity == "HIGH")) | length')"
echo "Medium:   $(cat sonarqube-report.json | jq '.issues | map(select(.severity == "MEDIUM")) | length')"
echo "Low:      $(cat sonarqube-report.json | jq '.issues | map(select(.severity == "LOW")) | length')"
```

## Configuration Options

| Parameter | Env Var | Required | Description |
|-----------|---------|---------|-------------|
| `--project-key` | - | **Yes** | SonarQube project key |
| `--host-url` | - | **Yes** | SonarQube server URL |
| `--token` | `SONAR_TOKEN` | **Yes** | SonarQube auth token |
| `--build-tag` | `BUILD_TAG` | No | Build identifier (default: git SHA) |
| `--namespace` | `NAMESPACE` | No | K8s namespace (default: `devsecops`) |
| `--image` | - | No | Scanner image (default: `sonarsource/sonar-scanner-cli:latest`) |
| `--context` | `KUBE_CONTEXT` | No | kubectl context |

## Advanced Configuration

### Additional SonarScanner Properties

Add extra analysis parameters by modifying the scanner command:

```bash
./setup-sonarscanner.sh --run \
  --project-key myapp-backend \
  --host-url https://sonarqube.mycompany.com \
  --token "$SONAR_TOKEN" \
  --build-tag v1.0.0 \
  -- extra-properties "-Dsonar.sources=src -Dsonar.tests=tests -Dsonar.coverage.jacoco.xmlReportPaths=coverage/report.xml"
```

> The `--` separator passes remaining args as extra properties to `sonar-scanner`.

### Using a sonar-project.properties File

If your repo has a `sonar-project.properties` at the root:

```bash
# Ensure the source volume is mounted and workingDir is set to /repo
# The sonar-scanner will auto-detect sonar-project.properties
```

### Multi-Module Projects

For Maven/Gradle multi-module projects, add these flags:

```bash
-Dsonar.projectKey=parent-project \
-Dsonar.modules=module1,module2 \
-Dsonar.projectName="My App"
```

### Excluding Files from Analysis

```bash
-Dsonar.exclusions=**/*.test.java,**/test/**/* \
-Dsonar.coverage.exclusions=**/*.generated.java
```

## Troubleshooting

| Issue | Cause | Solution |
|-------|-------|---------|
| `401 Unauthorized` | Token invalid or expired | Regenerate token in SonarQube Security settings |
| `Connection refused` | Network / firewall issue | Verify cluster can reach SonarQube host |
| `Project not found` | Wrong project key | Double-check project key matches SonarQube exactly |
| `No files analyzed` | Source not mounted | Ensure source volume is correctly mounted at `/repo` |
| `Scanner exits with code 1` | Quality gate failed | Project has blocker issues; fix in SonarQube or add `--skip-quality-gate` |

### Skip Quality Gate (for testing only)

```bash
# Add this to the args in the Job
-Dsonar.qualitygate.skip=true
```

> **Warning:** Skipping quality gate is not recommended for production.

## Using Kubernetes Secrets for Token

Create a Secret for the token instead of passing it on the command line:

```bash
kubectl create secret generic sonar-credentials \
  --from-literal=token=your-sonarqube-token \
  -n devsecops
```

Then mount it in the Job (modify the script to add):

```yaml
env:
- name: SONAR_TOKEN
  valueFrom:
    secretKeyRef:
      name: sonar-credentials
      key: token
```

## Exit Codes

| Code | Meaning |
|------|---------|
| `0` | Analysis successful, quality gate passed |
| Non-zero | Analysis failed or quality gate blocked |

## SonarQube Quality Gate Integration

The SonarScanner automatically evaluates the project's Quality Gate at the end of analysis. If the gate fails, the scanner exits with a non-zero code. To view the quality gate result:

```bash
# Get quality gate status via API
curl -s -u "$SONAR_TOKEN:" \
  "https://sonarqube.mycompany.com/api/qualitygates/project_status?projectKey=myapp-backend"
```
