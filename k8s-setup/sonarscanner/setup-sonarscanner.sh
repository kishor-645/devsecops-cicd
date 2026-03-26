#!/bin/bash
# ============================================================
# SonarScanner K8s Job Setup & Execution Script
# Purpose : Static code analysis via SonarQube server
# Image   : sonarsource/sonar-scanner-cli:latest
# ============================================================

set -e

# ---- Default Variables ----
BUILD_TAG="${BUILD_TAG:-$(git rev-parse --short HEAD 2>/dev/null || echo "local")}"
SONAR_SCANNER_IMAGE="${SONAR_SCANNER_IMAGE:-sonarsource/sonar-scanner-cli:latest}"
NAMESPACE="${NAMESPACE:-devsecops}"
PROJECT_KEY="${PROJECT_KEY:-}"
SONAR_HOST_URL="${SONAR_HOST_URL:-}"      # e.g. https://sonarqube.mycompany.com
SONAR_TOKEN="${SONAR_TOKEN:-}"
SOURCE_REPO="${SOURCE_REPO:-.}"
REPORT_ROOT="${REPORT_ROOT:-/var/security-reports}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo "Options:"
    echo "  --setup-only       Only create the Job YAML"
    echo "  --run              Run the SonarScanner scan immediately"
    echo "  --watch            Watch job progress"
    echo "  --cleanup          Delete the SonarScanner Job"
    echo "  --namespace NS     Kubernetes namespace   (default: devsecops)"
    echo "  --build-tag TAG    Build/Commit tag       (default: ${BUILD_TAG})"
    echo "  --project-key KEY  SonarQube project key  (required)"
    echo "  --host-url URL     SonarQube server URL   (required)"
    echo "  --token TOKEN     SonarQube auth token   (required, use env: SONAR_TOKEN)"
    echo "  --image IMG        Scanner Docker image   (default: ${SONAR_SCANNER_IMAGE})"
    echo "  --context CTX      kubectl context        (default: current)"
    echo "  --help             Show this help"
}

log()  { echo -e "${GREEN}[INFO]${NC}  $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC}  $*"; }
err()  { echo -e "${RED}[ERROR]${NC} $*" >&2; }

while [[ $# -gt 0 ]]; do
    case $1 in
        --setup-only)   ACTION="setup"; shift ;;
        --run)         ACTION="run";   shift ;;
        --watch)       ACTION="watch";  shift ;;
        --cleanup)     ACTION="cleanup"; shift ;;
        --namespace)   NAMESPACE="$2"; shift 2 ;;
        --build-tag)   BUILD_TAG="$2"; shift 2 ;;
        --project-key) PROJECT_KEY="$2"; shift 2 ;;
        --host-url)     SONAR_HOST_URL="$2"; shift 2 ;;
        --token)       SONAR_TOKEN="$2"; shift 2 ;;
        --image)       SONAR_SCANNER_IMAGE="$2"; shift 2 ;;
        --context)     KUBE_CONTEXT="$2"; shift 2 ;;
        --help)        usage; exit 0 ;;
        *)             err "Unknown option: $1"; usage; exit 1 ;;
    esac
done

if [[ -z "$SONAR_HOST_URL" ]] || [[ -z "$SONAR_TOKEN" ]] || [[ -z "$PROJECT_KEY" ]]; then
    err "--host-url, --token, and --project-key are required"
    usage; exit 1
fi

KUBECTL_BASE="kubectl"
[[ -n "$KUBE_CONTEXT" ]] && KUBECTL_BASE="kubectl --context $KUBE_CONTEXT"

# We mount the source code as a volume and run analysis
generate_job_manifest() {
    cat << 'MANIFEST_EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: sonarscanner-scan
  namespace: devsecops
  labels:
    app: sonarqube
    tool: static-analysis
    build-tag: BUILD_TAG_PLACEHOLDER
    managed-by: devsecops-cicd
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: sonarqube
        tool: static-analysis
    spec:
      restartPolicy: Never
      containers:
      - name: sonar-scanner
        image: IMAGE_PLACEHOLDER
        imagePullPolicy: IfNotPresent
        command: ["sh", "-c"]
        args:
        - |
          mkdir -p /reports && \
          sonar-scanner \
            -Dsonar.token=SONAR_TOKEN_PLACEHOLDER \
            -Dsonar.host.url=SONAR_HOST_PLACEHOLDER \
            -Dsonar.projectKey=PROJECT_KEY_PLACEHOLDER \
            -Dsonar.sourceEncoding=UTF-8
        env:
        - name: BUILD_TAG
          value: "BUILD_TAG_PLACEHOLDER"
        - name: SONAR_TOKEN
          value: "TOKEN_PLACEHOLDER"
        - name: SONAR_HOST_URL
          value: "HOST_PLACEHOLDER"
        resources:
          requests:
            cpu: 250m
            memory: 512Mi
          limits:
            cpu: 2000m
            memory: 2Gi
        volumeMounts:
        - name: source
          mountPath: /repo
        workingDir: /repo
      volumes:
      - name: source
        emptyDir: {}
MANIFEST_EOF
}

build_manifest() {
    generate_job_manifest \
        | sed "s|BUILD_TAG_PLACEHOLDER|${BUILD_TAG}|g" \
        | sed "s|IMAGE_PLACEHOLDER|${SONAR_SCANNER_IMAGE}|g" \
        | sed "s|PROJECT_KEY_PLACEHOLDER|${PROJECT_KEY}|g" \
        | sed "s|SONAR_HOST_PLACEHOLDER|${SONAR_HOST_URL}|g" \
        | sed "s|TOKEN_PLACEHOLDER|${SONAR_TOKEN}|g" \
        | sed "s|HOST_PLACEHOLDER|${SONAR_HOST_URL}|g"
}

apply_job() {
    log "Applying SonarScanner Job to namespace '${NAMESPACE}'..."
    build_manifest | $KUBECTL_BASE apply -f -
}

delete_job() {
    log "Deleting SonarScanner Job..."
    $KUBECTL_BASE -n "$NAMESPACE" delete job sonarscanner-scan --ignore-not-found=true
}

run_scan() {
    apply_job
    log "Waiting for SonarScanner Job to complete..."
    if $KUBECTL_BASE -n "$NAMESPACE" wait --for=condition=complete job/sonarscanner-scan --timeout=600s 2>/dev/null; then
        log "SonarScanner analysis completed successfully."
    else
        warn "Job did not complete in expected time. Checking status..."
        $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=sonarqube
        $KUBECTL_BASE -n "$NAMESPACE" logs -l app=sonarqube --tail=50 || true
    fi
}

watch_job() {
    apply_job
    log "Watching SonarScanner Job..."
    $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=sonarqube --watch
}

case "${ACTION:-setup}" in
    setup)   log "Generating SonarScanner Job manifest..."; build_manifest ;;
    run)     run_scan ;;
    watch)   watch_job ;;
    cleanup) delete_job ;;
    *)       err "Unknown action: ${ACTION}"; exit 1 ;;
esac
