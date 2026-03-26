#!/bin/bash
# ============================================================
# Gitleaks K8s Job Setup & Execution Script
# Purpose : Secret scanning for Git repositories
# Image   : zricethezav/gitleaks:latest
# ============================================================

set -e

# ---- Default Variables ----
REPORT_ROOT="${REPORT_ROOT:-/var/security-reports}"
JOB_NAME="${JOB_NAME:-gitleaks-scan}"
BUILD_TAG="${BUILD_TAG:-${GIT_COMMIT:-$(git rev-parse --short HEAD 2>/dev/null || echo "local")}}"
GITLEAKS_IMAGE="${GITLEAKS_IMAGE:-zricethezav/gitleaks:latest}"
NAMESPACE="${NAMESPACE:-devsecops}"
SOURCE_REPO="${SOURCE_REPO:-.}"          # Local repo or git URL
REPORT_OUTPUT="${REPORT_OUTPUT:-${REPORT_ROOT}/${BUILD_TAG}/gitleaks/gitleaks-report.json}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"

# ---- Colors ----
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo "Options:"
    echo "  --setup-only       Only create the Job YAML, do not apply"
    echo "  --run              Run the Gitleaks scan job immediately"
    echo "  --watch            Watch job progress"
    echo "  --cleanup          Delete the Gitleaks Job after run"
    echo "  --namespace NS     Kubernetes namespace  (default: devsecops)"
    echo "  --build-tag TAG    Build/Commit tag      (default: ${BUILD_TAG})"
    echo "  --image IMAGE      Gitleaks Docker image  (default: ${GITLEAKS_IMAGE})"
    echo "  --source PATH      Source repo path       (default: .)"
    echo "  --context CTX      kubectl context        (default: current)"
    echo "  --help             Show this help"
}

log()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC}  $*"; }
err()  { echo -e "${RED}[ERROR]${NC} $*" >&2; }

# ---- Parse Arguments ----
ACTION="setup-run"

while [[ $# -gt 0 ]]; do
    case $1 in
        --setup-only) ACTION="setup"; shift ;;
        --run)       ACTION="run";   shift ;;
        --watch)     ACTION="watch";  shift ;;
        --cleanup)   ACTION="cleanup"; shift ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        --build-tag) BUILD_TAG="$2"; shift 2 ;;
        --image)     GITLEAKS_IMAGE="$2"; shift 2 ;;
        --source)    SOURCE_REPO="$2"; shift 2 ;;
        --context)   KUBE_CONTEXT="$2"; shift 2 ;;
        --help)      usage; exit 0 ;;
        *)           err "Unknown option: $1"; usage; exit 1 ;;
    esac
done

KUBECTL_BASE="kubectl"
[[ -n "$KUBE_CONTEXT" ]] && KUBECTL_BASE="kubectl --context $KUBE_CONTEXT"

# ============================================================
# Generate the Kubernetes Job Manifest
# ============================================================
generate_job_manifest() {
    cat << 'MANIFEST_EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: gitleaks-scan
  namespace: devsecops
  labels:
    app: gitleaks
    tool: secret-scanner
    build-tag: BUILD_TAG_PLACEHOLDER
    managed-by: devsecops-cicd
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: gitleaks
        tool: secret-scanner
    spec:
      restartPolicy: Never
      containers:
      - name: gitleaks
        image: IMAGE_PLACEHOLDER
        imagePullPolicy: IfNotPresent
        command: ["gitleaks", "detect", "--no-git", "--source=/repo", "--report-format=json", "--report-path=/reports/gitleaks-report.json", "--exit-code=1"]
        env:
        - name: BUILD_TAG
          value: "BUILD_TAG_PLACEHOLDER"
        resources:
          requests:
            cpu: 100m
            memory: 128Mi
          limits:
            cpu: 1000m
            memory: 1Gi
        volumeMounts:
        - name: source
          mountPath: /repo
        - name: reports
          mountPath: /reports
        - name: workdir
          mountPath: /workspace
      volumes:
      - name: source
        emptyDir: {}
      - name: reports
        emptyDir: {}
      - name: workdir
        emptyDir: {}
MANIFEST_EOF
}

# ============================================================
# Build & Apply Job
# ============================================================
build_manifest() {
    generate_job_manifest \
        | sed "s|BUILD_TAG_PLACEHOLDER|${BUILD_TAG}|g" \
        | sed "s|IMAGE_PLACEHOLDER|${GITLEAKS_IMAGE}|g"
}

apply_job() {
    log "Applying Gitleaks Job to namespace '${NAMESPACE}'..."
    build_manifest | $KUBECTL_BASE apply -f -
}

delete_job() {
    log "Deleting Gitleaks Job..."
    $KUBECTL_BASE -n "$NAMESPACE" delete job gitleaks-scan --ignore-not-found=true
}

# ============================================================
# Run & Wait
# ============================================================
run_scan() {
    apply_job
    log "Waiting for Gitleaks Job to complete..."
    if $KUBECTL_BASE -n "$NAMESPACE" wait --for=condition=complete job/gitleaks-scan --timeout=300s 2>/dev/null; then
        log "Gitleaks scan completed successfully."
    else
        warn "Job did not complete in expected time or failed. Checking status..."
        $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=gitleaks
        $KUBECTL_BASE -n "$NAMESPACE" logs -l app=gitleaks --tail=50 || true
    fi
}

watch_job() {
    log "Watching Gitleaks Job..."
    $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=gitleaks --watch
}

# ============================================================
# Main Dispatch
# ============================================================
case $ACTION in
    setup)
        log "Generating Gitleaks Job manifest..."
        build_manifest
        ;;
    run)
        run_scan
        ;;
    watch)
        apply_job
        watch_job
        ;;
    cleanup)
        delete_job
        ;;
    *)
        err "Unknown action: $ACTION"
        exit 1
        ;;
esac
