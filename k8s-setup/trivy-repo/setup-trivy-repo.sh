#!/bin/bash
# ============================================================
# Trivy Repository Scanner - K8s Job Setup & Execution
# Purpose : Scan filesystem for vulnerabilities, misconfigs, secrets
# Image   : aquasec/trivy:0.63.0
# ============================================================

set -e

# ---- Default Variables ----
REPORT_ROOT="${REPORT_ROOT:-/var/security-reports}"
JOB_NAME="${JOB_NAME:-trivy-repo-scan}"
BUILD_TAG="${BUILD_TAG:-$(git rev-parse --short HEAD 2>/dev/null || echo "local")}"
TRIVY_IMAGE="${TRIVY_IMAGE:-aquasec/trivy:0.63.0}"
NAMESPACE="${NAMESPACE:-devsecops}"
SOURCE_REPO="${SOURCE_REPO:-.}"
SKIP_FILES="${SKIP_FILES:-**/stimulsoft.reports.js}"
SEVERITY="${SEVERITY:-HIGH,CRITICAL}"
SCANNERS="${SCANNERS:-vuln,misconfig,secret}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo "Options:"
    echo "  --setup-only       Only create the Job YAML"
    echo "  --run              Run the Trivy repo scan immediately"
    echo "  --watch            Watch job progress"
    echo "  --cleanup          Delete the Trivy Repo Job"
    echo "  --namespace NS     Kubernetes namespace   (default: devsecops)"
    echo "  --build-tag TAG    Build/Commit tag       (default: ${BUILD_TAG})"
    echo "  --image IMAGE      Trivy Docker image     (default: ${TRIVY_IMAGE})"
    echo "  --source PATH      Source repo path       (default: .)"
    echo "  --scanners S       Trivy scanners         (default: ${SCANNERS})"
    echo "  --severity LEVEL   Severity filter        (default: ${SEVERITY})"
    echo "  --context CTX      kubectl context        (default: current)"
    echo "  --help             Show this help"
}

log()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC}  $*"; }
err()  { echo -e "${RED}[ERROR]${NC} $*" >&2; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --setup-only) ACTION="setup"; shift ;;
        --run)       ACTION="run";   shift ;;
        --watch)     ACTION="watch";  shift ;;
        --cleanup)   ACTION="cleanup"; shift ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        --build-tag) BUILD_TAG="$2"; shift 2 ;;
        --image)     TRIVY_IMAGE="$2"; shift 2 ;;
        --source)    SOURCE_REPO="$2"; shift 2 ;;
        --scanners)  SCANNERS="$2"; shift 2 ;;
        --severity)  SEVERITY="$2"; shift 2 ;;
        --context)   KUBE_CONTEXT="$2"; shift 2 ;;
        --help)      usage; exit 0 ;;
        *)           err "Unknown option: $1"; usage; exit 1 ;;
    esac
done

KUBECTL_BASE="kubectl"
[[ -n "$KUBE_CONTEXT" ]] && KUBECTL_BASE="kubectl --context $KUBE_CONTEXT"

generate_job_manifest() {
    cat << 'MANIFEST_EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: trivy-repo-scan
  namespace: devsecops
  labels:
    app: trivy
    tool: repository-scanner
    build-tag: BUILD_TAG_PLACEHOLDER
    managed-by: devsecops-cicd
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: trivy
        tool: repository-scanner
    spec:
      restartPolicy: Never
      containers:
      - name: trivy-repo
        image: IMAGE_PLACEHOLDER
        imagePullPolicy: IfNotPresent
        command: ["sh", "-c"]
        args:
        - |
          mkdir -p /reports && \
          trivy fs /repo \
            --scanners SCANNERS_PLACEHOLDER \
            --skip-files 'SKIP_FILES_PLACEHOLDER' \
            --format json \
            --output /reports/trivy-repo-report-BUILD_TAG_PLACEHOLDER.json \
            --severity SEVERITY_PLACEHOLDER \
            --exit-code 1 /repo
        env:
        - name: BUILD_TAG
          value: "BUILD_TAG_PLACEHOLDER"
        resources:
          requests:
            cpu: 250m
            memory: 256Mi
          limits:
            cpu: 2000m
            memory: 4Gi
        volumeMounts:
        - name: source
          mountPath: /repo
        - name: reports
          mountPath: /reports
      volumes:
      - name: source
        emptyDir: {}
      - name: reports
        emptyDir: {}
MANIFEST_EOF
}

build_manifest() {
    generate_job_manifest \
        | sed "s|BUILD_TAG_PLACEHOLDER|${BUILD_TAG}|g" \
        | sed "s|IMAGE_PLACEHOLDER|${TRIVY_IMAGE}|g" \
        | sed "s|SCANNERS_PLACEHOLDER|${SCANNERS}|g" \
        | sed "s|SEVERITY_PLACEHOLDER|${SEVERITY}|g" \
        | sed "s|SKIP_FILES_PLACEHOLDER|${SKIP_FILES}|g"
}

apply_job() {
    log "Applying Trivy Repo Job to namespace '${NAMESPACE}'..."
    build_manifest | $KUBECTL_BASE apply -f -
}

delete_job() {
    log "Deleting Trivy Repo Job..."
    $KUBECTL_BASE -n "$NAMESPACE" delete job trivy-repo-scan --ignore-not-found=true
}

run_scan() {
    apply_job
    log "Waiting for Trivy Repo scan to complete..."
    if $KUBECTL_BASE -n "$NAMESPACE" wait --for=condition=complete job/trivy-repo-scan --timeout=600s 2>/dev/null; then
        log "Trivy repo scan completed successfully."
    else
        warn "Job did not complete in expected time. Checking status..."
        $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=trivy
        $KUBECTL_BASE -n "$NAMESPACE" logs -l app=trivy --tail=50 || true
    fi
}

watch_job() {
    apply_job
    log "Watching Trivy Repo Job..."
    $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=trivy --watch
}

case "${ACTION:-setup}" in
    setup)   log "Generating Trivy Repo Job manifest..."; build_manifest ;;
    run)     run_scan ;;
    watch)   watch_job ;;
    cleanup) delete_job ;;
    *)       err "Unknown action: ${ACTION}"; exit 1 ;;
esac
