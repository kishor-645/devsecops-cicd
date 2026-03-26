#!/bin/bash
# ============================================================
# DevSecOps Tools - Kubernetes Cluster Setup
# Sets up namespace, RBAC, and runs all scan jobs
# ============================================================

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="${NAMESPACE:-devsecops}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

log()   { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*"; }
err()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }
step()  { echo -e "${BLUE}[STEP]${NC}  $*"; }

usage() {
    echo "Usage: $0 <COMMAND> [OPTIONS]"
    echo ""
    echo "Commands:"
    echo "  setup-namespace   Create the devsecops namespace & RBAC"
    echo "  gitleaks          Run Gitleaks scan job"
    echo "  sonarscanner      Run SonarScanner scan job"
    echo "  trivy-repo        Run Trivy repository scan job"
    echo "  trivy-image       Run Trivy container image scan job"
    echo "  all               Run all scan jobs sequentially"
    echo "  manifest          Generate all manifests to stdout"
    echo "  clean             Delete all DevSecOps jobs from the namespace"
    echo ""
    echo "Examples:"
    echo "  $0 setup-namespace"
    echo "  $0 gitleaks --build-tag v1.2.3"
    echo "  $0 trivy-image --build-tag v1.2.3 --image-full myacr.azurecr.io/app:v1.2.3"
    echo "  $0 all --build-tag v1.2.3 --project-key myapp --host-url https://sonarqube.mycompany.com --token \$SONAR_TOKEN --image-full myacr.azurecr.io/app:v1.2.3"
    echo ""
    echo "Environment Variables:"
    echo "  NAMESPACE     Kubernetes namespace   (default: devsecops)"
    echo "  KUBE_CONTEXT  kubectl context         (default: current)"
}

# ---- Shared: build kubectl base ----
KUBECTL_BASE="kubectl"
[[ -n "$KUBE_CONTEXT" ]] && KUBECTL_BASE="kubectl --context $KUBE_CONTEXT"

# ============================================================
# Setup Namespace + RBAC
# ============================================================
setup_namespace() {
    step "Creating namespace '${NAMESPACE}'..."
    $KUBECTL_BASE get ns "$NAMESPACE" &>/dev/null || \
        $KUBECTL_BASE create ns "$NAMESPACE"

    step "Applying ServiceAccount, Role, RoleBinding..."
    $KUBECTL_BASE -n "$NAMESPACE" apply -f - << 'RBAC_EOF'
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: devsecops-runner
  namespace: NAMESPACE_PLACEHOLDER
---
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: devsecops-job-role
  namespace: NAMESPACE_PLACEHOLDER
rules:
- apiGroups: [""]
  resources: ["pods", "pods/log"]
  verbs: ["get", "list"]
- apiGroups: ["batch"]
  resources: ["jobs"]
  verbs: ["get", "create", "delete", "list", "watch"]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: devsecops-job-binding
  namespace: NAMESPACE_PLACEHOLDER
subjects:
- kind: ServiceAccount
  name: devsecops-runner
  namespace: NAMESPACE_PLACEHOLDER
roleRef:
  kind: Role
  name: devsecops-job-role
  apiGroup: rbac.authorization.k8s.io
RBAC_EOF

    log "Namespace & RBAC setup complete."
}

# ============================================================
# Generate all manifests
# ============================================================
generate_manifests() {
    log "Generating all DevSecOps manifests..."
    echo "=== NAMESPACE & RBAC ==="
    setup_namespace 2>/dev/null || true
    echo ""

    echo "=== GITLEAKS JOB ==="
    bash "${SCRIPT_DIR}/gitleaks/setup-gitleaks.sh" --namespace "$NAMESPACE"

    echo ""
    echo "=== TRIVY REPO JOB ==="
    bash "${SCRIPT_DIR}/trivy-repo/setup-trivy-repo.sh" --namespace "$NAMESPACE"

    echo ""
    echo "=== SONARSCANNER JOB ==="
    bash "${SCRIPT_DIR}/sonarscanner/setup-sonarscanner.sh" --namespace "$NAMESPACE"

    echo ""
    echo "=== TRIVY IMAGE JOB ==="
    bash "${SCRIPT_DIR}/trivy-image/setup-trivy-image.sh" --namespace "$NAMESPACE"
}

# ============================================================
# Clean up all jobs
# ============================================================
cleanup_all() {
    step "Deleting all DevSecOps scan jobs..."
    for job in gitleaks-scan trivy-repo-scan sonarscanner-scan trivy-image-scan; do
        $KUBECTL_BASE -n "$NAMESPACE" delete job "$job" --ignore-not-found=true 2>/dev/null
        log "Deleted job: $job"
    done
}

# ============================================================
# Wait for jobs helper
# ============================================================
wait_for_job() {
    local job_name=$1
    local timeout=${2:-600}
    log "Waiting for job '${job_name}' to complete..."
    if $KUBECTL_BASE -n "$NAMESPACE" wait --for=condition=complete "job/${job_name}" --timeout=${timeout}s 2>/dev/null; then
        log "Job '${job_name}' completed successfully."
    else
        warn "Job '${job_name}' status uncertain. Fetching logs..."
        $KUBECTL_BASE -n "$NAMESPACE" get pods -l "job-name=${job_name}"
        $KUBECTL_BASE -n "$NAMESPACE" logs "job-name=${job_name}" --tail=30 || true
    fi
}

# ============================================================
# Main
# ============================================================
COMMAND="${1:-}"
[[ -z "$COMMAND" ]] && { usage; exit 1; }
shift || true

# Forward all remaining args to sub-scripts
SUB_ARGS="$*"

case "$COMMAND" in
    setup-namespace)
        setup_namespace
        ;;

    gitleaks)
        bash "${SCRIPT_DIR}/gitleaks/setup-gitleaks.sh" --run $SUB_ARGS
        ;;

    sonarscanner)
        bash "${SCRIPT_DIR}/sonarscanner/setup-sonarscanner.sh" --run $SUB_ARGS
        ;;

    trivy-repo)
        bash "${SCRIPT_DIR}/trivy-repo/setup-trivy-repo.sh" --run $SUB_ARGS
        ;;

    trivy-image)
        bash "${SCRIPT_DIR}/trivy-image/setup-trivy-image.sh" --run $SUB_ARGS
        ;;

    all)
        step "Running ALL DevSecOps scan jobs..."
        log "1/4 Gitleaks..."
        bash "${SCRIPT_DIR}/gitleaks/setup-gitleaks.sh" --run $SUB_ARGS
        wait_for_job gitleaks-scan

        log "2/4 Trivy Repo..."
        bash "${SCRIPT_DIR}/trivy-repo/setup-trivy-repo.sh" --run $SUB_ARGS
        wait_for_job trivy-repo-scan

        log "3/4 SonarScanner..."
        bash "${SCRIPT_DIR}/sonarscanner/setup-sonarscanner.sh" --run $SUB_ARGS
        wait_for_job sonarscanner-scan

        log "4/4 Trivy Image..."
        bash "${SCRIPT_DIR}/trivy-image/setup-trivy-image.sh" --run $SUB_ARGS
        wait_for_job trivy-image-scan 1800

        log "All DevSecOps scan jobs completed!"
        ;;

    manifest)
        generate_manifests
        ;;

    clean)
        cleanup_all
        ;;

    --help|-h|help)
        usage
        ;;

    *)
        err "Unknown command: '$COMMAND'"
        usage
        exit 1
        ;;
esac
