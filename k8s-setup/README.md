# DevSecOps Pipeline - Kubernetes Setup Scripts

Shell scripts to deploy and run each DevSecOps scanning tool as a Kubernetes Job.

## Directory Structure

```
k8s-setup/
├── README.md                    # This file - overview & quick start
├── setup-all.sh                 # Master orchestrator
├── gitleaks/
│   ├── setup-gitleaks.sh        # Gitleaks Job deployment script
│   └── README.md                 # Gitleaks step-by-step configuration
├── sonarscanner/
│   ├── setup-sonarscanner.sh    # SonarScanner Job deployment script
│   └── README.md                 # SonarScanner step-by-step configuration
├── trivy-repo/
│   ├── setup-trivy-repo.sh       # Trivy filesystem scan Job script
│   └── README.md                 # Trivy repo step-by-step configuration
└── trivy-image/
    ├── setup-trivy-image.sh      # Trivy container image scan Job script
    └── README.md                 # Trivy image step-by-step configuration
```

## Tools Covered

| Tool | Directory | Purpose |
|------|-----------|---------|
| **Gitleaks** | `gitleaks/` | Secret / credential scanning in source code |
| **SonarScanner** | `sonarscanner/` | Static code analysis via SonarQube server |
| **Trivy (repo)** | `trivy-repo/` | Filesystem scan: vulns, misconfigs, secrets |
| **Trivy (image)** | `trivy-image/` | Container image vulnerability scanning |

## Prerequisites

- `kubectl` configured with access to your cluster
- A Kubernetes cluster (1.21+)
- Docker Hub access (for pulling scanner images)
- Network access from cluster to any external services (SonarQube server, container registry)

## Quick Start

### Step 1: Create namespace & RBAC

```bash
cd k8s-setup
./setup-all.sh setup-namespace
```

### Step 2: Run individual scans

```bash
# Gitleaks - secret scan
./setup-all.sh gitleaks --build-tag v1.0.0

# Trivy - repository scan
./setup-all.sh trivy-repo --build-tag v1.0.0

# SonarScanner - code analysis (requires SonarQube server)
./setup-all.sh sonarscanner \
  --project-key myapp \
  --host-url https://sonarqube.mycompany.com \
  --token "$SONAR_TOKEN"

# Trivy - container image scan
./setup-all.sh trivy-image \
  --build-tag v1.0.0 \
  --image-full myacr.azurecr.io/myapp:v1.0.0
```

### Step 3: Run all scans sequentially

```bash
./setup-all.sh all \
  --build-tag v1.0.0 \
  --project-key myapp \
  --host-url https://sonarqube.mycompany.com \
  --token "$SONAR_TOKEN" \
  --image-full myacr.azurecr.io/myapp:v1.0.0
```

### Step 4: Generate manifests without applying

```bash
./setup-all.sh manifest
```

### Step 5: Clean up all scan jobs

```bash
./setup-all.sh clean
```

## Common Options

| Option | Description | Default |
|--------|-------------|---------|
| `--namespace NS` | K8s namespace | `devsecops` |
| `--build-tag TAG` | Build/commit tag | `git short SHA` |
| `--setup-only` | Print manifest only, don't apply | - |
| `--run` | Create and run the Job immediately | (print only) |
| `--watch` | Apply and stream pod events | - |
| `--cleanup` | Delete the Job | - |
| `--context CTX` | kubectl context | current |

## Tool-Specific Options

### SonarScanner (required)
- `--project-key` — SonarQube project key
- `--host-url` — SonarQube server URL
- `--token` — SonarQube auth token

### Trivy Image (required)
- `--image-full` — Full container image URI with tag

## Environment Variables

| Variable | Description |
|----------|-------------|
| `NAMESPACE` | K8s namespace (default: `devsecops`) |
| `KUBE_CONTEXT` | kubectl context name |
| `SONAR_TOKEN` | SonarQube authentication token |
| `BUILD_TAG` | Build identifier |

## Per-Tool Documentation

Each tool directory contains a detailed `README.md` with:

- Step-by-step configuration
- Required prerequisites
- Advanced configuration options
- Troubleshooting guide
- CI/CD integration examples

```
gitleaks/README.md         → Secret scanning setup
sonarscanner/README.md     → SonarQube analysis setup
trivy-repo/README.md       → Filesystem vulnerability scanning
trivy-image/README.md      → Container image scanning
```

## Notes

- All jobs use `emptyDir: {}` volumes — no PVC required
- Jobs auto-cleanup 5 minutes after completion (`ttlSecondsAfterFinished: 300`)
- For private container registries, pre-create `imagePullSecrets` in the namespace
- For SonarScanner, the SonarQube server must already be running and accessible
