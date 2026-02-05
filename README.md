# Reusable Security + Build Pipeline

This folder contains a reusable Azure DevOps pipeline that runs security scans, builds a Docker image, scans the image, uploads reports to Azure Blob Storage, emails a combined report, and optionally pushes the image.

## Contents

- `azure-pipelines.yml`: main pipeline entrypoint
- `templates/`: template stages for each scan and reporting step

## How It Works (High Level)

1. **Gitleaks**: secret scanning of the repo.
2. **SonarQube**: code analysis + issues report.
3. **Trivy Repo**: filesystem scan of the repo.
4. **Build**: Docker build using the repo `Dockerfile`.
5. **Trivy Image**: vulnerability scan of built image.
6. **Upload to Blob**: archives and uploads reports to Azure Storage.
7. **Email Report**: emails combined reports if critical CVEs are found.
8. **Push**: pushes the built image (runs even if scans fail).

## Usage

1. Copy the entire `myrepo/` folder into any target repository.
2. Point Azure DevOps to `myrepo/azure-pipelines.yml` as the pipeline YAML.
3. Update variables in `myrepo/azure-pipelines.yml`:
   - `dockerRegistryServiceConnection`
   - `containerRegistry`
   - `imageRepository`
   - `sonarProjectKey`
   - `sonarScannerPath` (if sonar-scanner is not already in PATH)
   - `azureSubscription`
   - `storageContainerName`
   - `smtpHost`, `smtpPort`, `smtpUser`, `emailFrom`, `emailTo`
   - `allowedCves` (comma-separated allowlist, or blank)
4. Create a variable group named `pipeline-secrets` (or change the group name) with:
   - `SONARQUBE_TOKEN`
   - `SONARQUBE_URL`
   - `AZURE_STORAGE_CONNECTION_STRING`
   - `SMTP_PASSWORD`

## Agent Requirements

The agent must have:

- Docker
- `jq`
- `curl`
- `python3` + `pip`
- `trivy` CLI installed (for image scans)
- SonarScanner CLI installed (or set `sonarScannerPath`)
- Azure CLI (`az`) for blob upload

## Key Variables (in `azure-pipelines.yml`)

- `buildTag`: derived from Git tag name; used for image tags and report folders.
- `reportRoot`: base folder where all reports are stored.
- `trivyTmpDir`: temp directory used by Trivy image scan.

## Notes

- The pipeline triggers on **tags only**.
- The **Push** stage runs `always()` to ensure images are pushed even if scans fail. Adjust this if you want the push blocked on security failures.
- All report artifacts are published under `SecurityReports`.

