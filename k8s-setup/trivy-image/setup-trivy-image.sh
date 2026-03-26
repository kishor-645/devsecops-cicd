#!/bin/bash
# ============================================================
# Trivy Container Image Scanner - K8s Job Setup & Execution
# Purpose : Scan Docker/OCI images for OS & app vulnerabilities
# Image   : aquasec/trivy:0.63.0  (CLI-based, runs trivy image)
# ============================================================

set -e

# ---- Default Variables ----
BUILD_TAG="${BUILD_TAG:-local}"
TRIVY_IMAGE="${TRIVY_IMAGE:-aquasec/trivy:0.63.0}"
NAMESPACE="${NAMESPACE:-devsecops}"
IMAGE_TO_SCAN="${IMAGE_TO_SCAN:-}"           # e.g. myacr.azurecr.io/myapp:1.0.0
TRIVY_TMP_DIR="${TRIVY_TMP_DIR:-/mnt/trivy-temp}"
SEVERITY="${SEVERITY:-CRITICAL,HIGH}"
SKIP_FILES="${SKIP_FILES:-opt/bitnami/odoo/addons/base_document_reports_spreadsheet/static/src/libs/stimulsoft/stimulsoft.reports.js}"
TIMEOUT="${TIMEOUT:-25m}"
KUBE_CONTEXT="${KUBE_CONTEXT:-}"

# Python deps for Excel conversion
PYTHON_DEPS="${PYTHON_DEPS:-pandas openpyxl}"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

usage() {
    echo "Usage: $0 [OPTIONS]"
    echo "Options:"
    echo "  --setup-only       Only create the Job YAML"
    echo "  --run              Run the Trivy image scan immediately"
    echo "  --watch            Watch job progress"
    echo "  --cleanup          Delete the Trivy Image Job"
    echo "  --namespace NS     Kubernetes namespace   (default: devsecops)"
    echo "  --build-tag TAG    Image tag              (required)"
    echo "  --image-full URI   Full image to scan     (required, e.g. myacr.azurecr.io/app:tag)"
    echo "  --image IMG        Trivy CLI image        (default: ${TRIVY_IMAGE})"
    echo "  --severity LEVEL   Severity filter         (default: ${SEVERITY})"
    echo "  --timeout DURATION Scan timeout            (default: ${TIMEOUT})"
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
        --image-full)  IMAGE_TO_SCAN="$2"; shift 2 ;;
        --image)       TRIVY_IMAGE="$2"; shift 2 ;;
        --severity)    SEVERITY="$2"; shift 2 ;;
        --timeout)     TIMEOUT="$2"; shift 2 ;;
        --context)     KUBE_CONTEXT="$2"; shift 2 ;;
        --help)        usage; exit 0 ;;
        *)             err "Unknown option: $1"; usage; exit 1 ;;
    esac
done

if [[ -z "$IMAGE_TO_SCAN" ]]; then
    err "--image-full is required"
    usage; exit 1
fi

KUBECTL_BASE="kubectl"
[[ -n "$KUBE_CONTEXT" ]] && KUBECTL_BASE="kubectl --context $KUBE_CONTEXT"

generate_job_manifest() {
    cat << 'MANIFEST_EOF'
apiVersion: batch/v1
kind: Job
metadata:
  name: trivy-image-scan
  namespace: devsecops
  labels:
    app: trivy
    tool: image-scanner
    build-tag: BUILD_TAG_PLACEHOLDER
    managed-by: devsecops-cicd
spec:
  ttlSecondsAfterFinished: 300
  backoffLimit: 0
  template:
    metadata:
      labels:
        app: trivy
        tool: image-scanner
    spec:
      restartPolicy: Never
      containers:
      - name: trivy-image
        image: IMAGE_PLACEHOLDER
        imagePullPolicy: IfNotPresent
        command: ["sh", "-c"]
        args:
        - |
          python3 -m pip install --upgrade pip -q && \
          pip3 install pandas openpyxl -q && \
          mkdir -p /reports /tmp/trivy && \
          export TMPDIR=/tmp/trivy && \
          trivy image \
            --format json \
            --timeout TIMEOUT_PLACEHOLDER \
            --output /reports/trivy-image-report-BUILD_TAG_PLACEHOLDER.json \
            --skip-files 'SKIP_FILES_PLACEHOLDER' \
            --severity SEVERITY_PLACEHOLDER \
            --exit-code 1 IMAGE_TO_SCAN_PLACEHOLDER && \
          python3 -c "
          import pandas as pd, json
          try:
              with open('/reports/trivy-image-report-BUILD_TAG_PLACEHOLDER.json') as f:
                  data = json.load(f)
              if data.get('Results'):
                  pd.json_normalize(data['Results'][0]['Vulnerabilities'])\
                    .to_excel('/reports/trivy-image-report-BUILD_TAG_PLACEHOLDER.xlsx', index=False)
          except Exception as e:
              print('Excel conversion error:', e)
          " && \
          echo "Critical: $(jq '[.Results[0].Vulnerabilities[] | select(.Severity == \"CRITICAL\")] | length' /reports/trivy-image-report-BUILD_TAG_PLACEHOLDER.json)" && \
          echo "High: $(jq '[.Results[0].Vulnerabilities[] | select(.Severity == \"HIGH\")] | length' /reports/trivy-image-report-BUILD_TAG_PLACEHOLDER.json)
        env:
        - name: BUILD_TAG
          value: "BUILD_TAG_PLACEHOLDER"
        - name: TMPDIR
          value: "/tmp/trivy"
        resources:
          requests:
            cpu: 500m
            memory: 512Mi
          limits:
            cpu: 2000m
            memory: 8Gi
        volumeMounts:
        - name: reports
          mountPath: /reports
        - name: trivy-tmp
          mountPath: /tmp/trivy
      volumes:
      - name: reports
        emptyDir: {}
      - name: trivy-tmp
        emptyDir: {}
MANIFEST_EOF
}

build_manifest() {
    generate_job_manifest \
        | sed "s|BUILD_TAG_PLACEHOLDER|${BUILD_TAG}|g" \
        | sed "s|IMAGE_PLACEHOLDER|${TRIVY_IMAGE}|g" \
        | sed "s|IMAGE_TO_SCAN_PLACEHOLDER|${IMAGE_TO_SCAN}|g" \
        | sed "s|SEVERITY_PLACEHOLDER|${SEVERITY}|g" \
        | sed "s|TIMEOUT_PLACEHOLDER|${TIMEOUT}|g" \
        | sed "s|SKIP_FILES_PLACEHOLDER|${SKIP_FILES}|g"
}

apply_job() {
    log "Applying Trivy Image Job to namespace '${NAMESPACE}'..."
    build_manifest | $KUBECTL_BASE apply -f -
}

delete_job() {
    log "Deleting Trivy Image Job..."
    $KUBECTL_BASE -n "$NAMESPACE" delete job trivy-image-scan --ignore-not-found=true
}

run_scan() {
    apply_job
    log "Waiting for Trivy Image scan to complete (timeout: ${TIMEOUT})..."
    if $KUBECTL_BASE -n "$NAMESPACE" wait --for=condition=complete job/trivy-image-scan --timeout=3600s 2>/dev/null; then
        log "Trivy image scan completed successfully."
    else
        warn "Job did not complete in expected time. Checking status..."
        $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=trivy
        $KUBECTL_BASE -n "$NAMESPACE" logs -l app=trivy --tail=50 || true
    fi
}

watch_job() {
    apply_job
    log "Watching Trivy Image Job..."
    $KUBECTL_BASE -n "$NAMESPACE" get pods -l app=trivy --watch
}

case "${ACTION:-setup}" in
    setup)   log "Generating Trivy Image Job manifest..."; build_manifest ;;
    run)     run_scan ;;
    watch)   watch_job ;;
    cleanup) delete_job ;;
    *)       err "Unknown action: ${ACTION}"; exit 1 ;;
esac
