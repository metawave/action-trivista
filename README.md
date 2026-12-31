# action-trivista

GitHub Actions that scan a repository with [Trivy](https://trivy.dev) and upload the result to [Trivista](https://github.com/metawave/trivista).

## Source scan

`source-scan` scans the checked-out repository and uploads the commit's CycloneDX SBOM, its scan (misconfigurations and secrets) and the repository's `.trivyignore.yaml` to `POST /api/commits`. Trivista evaluates vulnerabilities and licenses itself. Findings never fail the job; the job fails only when scanning or uploading fails.

```yaml
name: Trivista
on:
  push:
    branches: [main] # the default branch

permissions:
  contents: read

jobs:
  scan:
    runs-on: ubuntu-latest
    environment: trivista # holds the TRIVISTA_TOKEN secret, limited to the default branch
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: metawave/action-trivista/source-scan@<commit SHA> # replace with a release commit
        with:
          url: https://trivista.example.com
          token: ${{ secrets.TRIVISTA_TOKEN }}
          # product: shop # default: the repository name
```

| Input | Required | Description |
|---|---|---|
| `url` | yes | Trivista base URL, `https://...` |
| `token` | yes | Trivista upload token |
| `product` | no | Product in Trivista; default the repository name |

The repository name, commit and branch come from the GitHub context. A build of a Git tag uploads its commit on the default branch, because a commit lands on a branch.

### Maven

When the checkout contains a `pom.xml`, the action resolves the dependency tree with Maven before scanning (`mvnw` if the project or a parent directory has it, otherwise `mvn`), so the SBOM includes transitive dependencies and versions inherited from parent POMs and BOMs. It runs `dependency:collect` in every Maven project root, a directory with a `pom.xml` whose parent directories have none, and installs the POMs of the project's own modules into a local repository under `RUNNER_TEMP`, which is cached by the hashes of all `pom.xml` files. If resolving fails, the job fails, so an incomplete SBOM is never uploaded unnoticed. Java must be available on the runner; GitHub's Ubuntu runners include it.

Limits:

- Gradle projects need a `gradle.lockfile` for Trivy to see their dependencies.
- Trivy reads Maven settings from the default locations only; mirrors configured elsewhere are not used.
- A module whose parent POM lies outside the project and is not in a repository Maven can reach fails resolving.

### Security

- Runs on Linux runners only.
- Logs show only the number of SBOM components and counts of misconfigurations and secrets per severity, never finding details or file paths. Nothing is uploaded as a workflow artifact.
- Use a dedicated upload token: a token can write to every product of its owner. Store it as an environment secret limited to the default branch.
- Pull requests from forks and from Dependabot get no secrets. Do not use `pull_request_target` to work around that.
- The token is masked in the log and passed to curl through a header file, not on its command line.
- Uploads use `--form-string` for text fields, require HTTPS (plain HTTP only to a mock on localhost), use a connect timeout, and are retried after connection errors, `429` and `5xx`.
- Trivy is downloaded from its GitHub release, pinned by version and SHA-256 checksum. Third-party actions are pinned by commit SHA.

## Development

```sh
shellcheck scripts/*.sh tests/*.sh
actionlint
tests/upload.test.sh
```

## Image scan

`image-scan` scans a pushed image by its digest with `trivy image` and uploads the image version's CycloneDX SBOM, its scan (misconfigurations and secrets, including those of the image configuration) and the checkout's `.trivyignore.yaml` to `POST /api/image_versions`, with the commit and the branch or Git tag of the run. Run it after the workflow has pushed the image, in a separate job that receives the digest, so that a failed upload does not block the rest of the release and can be rerun on its own. It uses the registry login of the workflow, so private images work after `docker/login-action`.

```yaml
name: Release
on:
  push:
    tags: ['v*.*.*']

permissions:
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    outputs:
      digest: ${{ steps.push.outputs.digest }}
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4.8.0
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - id: push
        uses: docker/build-push-action@c3c9e263c25d99ce0380d002d59b67737d91b0dc # v7.4.0
        with:
          push: true
          tags: ghcr.io/${{ github.repository }}:${{ github.ref_name }}

  scan-image:
    needs: build
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: read # pull the pushed image from GHCR
    environment: trivista
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550 # v4.8.0
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - uses: metawave/action-trivista/image-scan@<commit SHA> # replace with a release commit
        with:
          url: https://trivista.example.com
          token: ${{ secrets.TRIVISTA_TOKEN }}
          image: ghcr.io/${{ github.repository }}
          digest: ${{ needs.build.outputs.digest }}
          # platform: linux/amd64 # for a multi-platform image, the platform it runs on
```

| Input | Required | Description |
|---|---|---|
| `url` | yes | Trivista base URL, `https://...` |
| `token` | yes | Trivista upload token |
| `image` | yes | Image name with its registry; a tag or digest is dropped |
| `digest` | yes | The digest the registry knows the pushed image by; for a multi-platform image the digest of its index |
| `platform` | no | Platform to scan in a multi-platform image, for example `linux/arm64` |
| `product` | no | Product in Trivista; default the repository name |

The job fails when the digest is missing or not `sha256:` followed by 64 hex digits. A build of a Git tag uploads the image with `tag`, a branch build with `branch`.
