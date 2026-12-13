# CI/CD

This document explains how to run this project from a pipeline (GitHub Actions
or GitLab CI) against a real Proxmox cluster, and what has to live outside the
working directory: state, credentials, SSH public keys, and environment values.

The configuration itself needs no change: `tofu plan/apply` behaves the same on a
runner. What changes is **where state is stored**, **how secrets are supplied**,
and **who is allowed to apply or destroy**.

## What must leave the workstation

| Item | Local today | In CI |
|---|---|---|
| `terraform.tfstate` | local file, gitignored | remote backend (S3/MinIO, GitLab-managed, Terraform Cloud) |
| `proxmox_api_token` | `terraform.tfvars` or `TF_VAR_*` | CI secret as `TF_VAR_proxmox_api_token` |
| `vm_password` | `terraform.tfvars`, plain text in state | omit (defaults to `null`) or CI secret; Ansible rotates real credentials |
| SSH public key | `file(pathexpand(ssh_public_key_path))` **at plan time** | `ssh_public_key` inline (public keys are not secret) |
| `.terraform.lock.hcl` | committed (see below) | same file, pinned provider version |
| Image files | downloaded by the Proxmox node from `cloud_image_url` | nothing to do; nodes need egress or an internal mirror |
| Environment values | `terraform.tfvars` | `envs/<environment>/cluster.tfvars` |

## Files used by automation

| Path | Purpose |
|---|---|
| `backend.tf.example` | partial `backend "s3" {}`; all settings come from `-backend-config` |
| `backend.tf` | generated locally and in CI by copying the example; gitignored |
| `ci/backend-staging.hcl`, `ci/backend-prod.hcl` | non-secret state config (bucket, key, region, locking) |
| `envs/staging/cluster.tfvars.example` | template for the `vms` map per environment |
| `envs/prod/cluster.tfvars.example` | same for production |
| `.github/workflows/tofu.yml` | GitHub Actions pipeline |
| `.gitlab-ci.yml` | GitLab CI pipeline |
| `.terraform.lock.hcl` | now committed: pins `bpg/proxmox` and its hashes |

The real `envs/*/cluster.tfvars` files are gitignored, exactly like
`terraform.tfvars`. Copy the example, then keep it out of git.

`backend.tf` is deliberately not committed: a clone without object storage must
still be usable with local state (`tofu init` and go). CI copies the example
before initializing, so pipelines always use remote state.

## State backend

### S3-compatible storage (recommended)

Enable it in the working copy, then initialize:

```bash
cp backend.tf.example backend.tf
tofu init -backend-config=ci/backend-prod.hcl
```

`backend.tf.example` contains an empty S3 backend:

```hcl
terraform {
  backend "s3" {}
}
```

Each environment has its own config file, `ci/backend-<env>.hcl`:

```hcl
bucket   = "company-tofu-state"
key      = "proxmox/prod/terraform.tfstate"
region   = "us-east-1"
use_lockfile = true   # OpenTofu >= 1.10: native locking, no DynamoDB
encrypt      = true
```

For MinIO or another S3-compatible endpoint, add:

```hcl
endpoints                   = { s3 = "https://minio.example.com" }
use_path_style              = true
skip_credentials_validation = true
skip_region_validation      = true
skip_requesting_account_id  = true
skip_metadata_api_check     = true
```

With Terraform or OpenTofu older than 1.10, `use_lockfile` does not exist and
locking needs a DynamoDB table:

```hcl
dynamodb_table = "tofu-state-lock"
```

Requirements for the bucket:

- **Versioning on.** It is the undo button for a corrupted or truncated state.
- **Encryption on** (SSE-S3 or SSE-KMS). State contains Cloud-Init user data,
  including SSH keys and, if set, the `vm_password` hash.
- **Access restricted** to the CI identity only; no public read, no broad IAM
  write. The state object is effectively cluster root.

Initialize with the config file:

```bash
tofu init -backend-config=ci/backend-prod.hcl
tofu plan -var-file=envs/prod/cluster.tfvars
```

### GitLab-managed state

GitLab can host the state itself through the HTTP backend. Add a file with:

```hcl
terraform {
  backend "http" {}
}
```

and configure the job with:

```yaml
variables:
  TF_HTTP_ADDRESS:        "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/terraform/state/prod"
  TF_HTTP_LOCK_ADDRESS:   "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/terraform/state/prod/lock"
  TF_HTTP_UNLOCK_ADDRESS: "${CI_API_V4_URL}/projects/${CI_PROJECT_ID}/terraform/state/prod/lock"
  TF_HTTP_USERNAME:       "gitlab-ci-token"
  TF_HTTP_PASSWORD:       "${CI_JOB_TOKEN}"
```

Then `tofu init` without `-backend-config`. Protect the state with a protected
environment tied to a protected branch, otherwise every merge request pipeline
can overwrite production state.

### One state per cluster

The provider block (endpoint + token) is per state. Two clusters, or one cluster
with two independent teams, need two states — not two workspaces pointing at the
same provider. Use a distinct backend `key` (or a distinct directory) per
cluster:

```
proxmox/cluster-a/prod/terraform.tfstate
proxmox/cluster-b/prod/terraform.tfstate
```

Workspaces are acceptable for short-lived experiments, not for production
isolation: a stale `tofu workspace select` is one typo away from applying to the
wrong environment.

### Local development against remote state

Without `backend.tf`, the project uses local state and nothing changes for a lab.
Sharing one state between CI and developers prevents "works on my laptop"
divergence:

```bash
cp backend.tf.example backend.tf
tofu init -backend-config=ci/backend-prod.hcl
```

For syntax-only work that must not touch remote state:

```bash
tofu init -backend=false
tofu fmt -check -recursive
tofu validate
```

`-backend=false` is only enough for `fmt`/`validate`: `plan` refuses to run until
the declared backend is initialized, with `Backend initialization required`. Never
mix local and remote state in one working copy: after switching, re-run
`tofu init` with the right backend before any plan.

### Migrating an existing local state

```bash
cp terraform.tfstate /tmp/terraform.tfstate.backup
cp backend.tf.example backend.tf
tofu init -backend-config=ci/backend-prod.hcl
# answer yes when asked to copy existing state to the new backend
tofu plan -var-file=envs/prod/cluster.tfvars   # must be No changes
```

Keep the local file until the remote plan is clean; it is the only copy of the
old state if the upload fails.

## Secrets

| Variable | How to supply | Notes |
|---|---|---|
| `proxmox_endpoint` | `TF_VAR_proxmox_endpoint` | not secret, but keep it out of git for environment isolation |
| `proxmox_api_token` | `TF_VAR_proxmox_api_token` secret | format `user@realm!token=secret` |
| `proxmox_insecure` | `TF_VAR_proxmox_insecure` | default `false`; `true` only with self-signed certificates |
| `vm_password` | leave unset | defaults to `null`; if set it is stored in state |
| State credentials | `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` (or OIDC) | scope to the state bucket only |

`proxmox_api_token` is declared `sensitive`, so it is redacted from plan output.
It still lands in state on refresh only as a provider config reference, but do not
put it in `*.tfvars` files that are committed.

### API token privileges

The token must be able to:

- allocate, configure, start/stop/destroy VMs (`VM.Allocate`, `VM.Config.*`,
  `VM.Audit`, `VM.PowerMgmt`);
- import into the image datastore and allocate disks (`Datastore.Allocate`,
  `Datastore.AllocateSpace`, `Datastore.AllocateTemplate`, `Datastore.Audit`);
- read the cluster/storage tree (`Sys.Audit` at `/`).

Some Proxmox versions additionally require `Sys.Modify` on `/storage/<store>` for
`download-url`. A token that can plan but not import fails only at apply — test
one real apply in staging before wiring production.

### Rotation

Terraform reads the token on every run, so rotating it is a CI secret change plus
a new apply (the provider reconfigures). Nothing in state needs rewriting.

## SSH public keys and the plan-time file read

Each entry's `ssh_public_key_path` (default `~/.ssh/id_ed25519.pub`) is read with
`file(pathexpand(...))` **during plan**. A runner has no such file, so the plan
fails with a read error.

Two options:

1. **Preferred:** set `ssh_public_key` in the environment var-file (public keys
   are not secrets):

   ```hcl
   ssh_public_key = "ssh-ed25519 AAAAC3Nza... ci@example"
   ```

2. Materialize the file before planning, from a CI variable:

   ```bash
   mkdir -p ~/.ssh
   printf '%s\n' "$SSH_PUBKEY" > ~/.ssh/id_ed25519.pub
   ```

Private keys never belong in Terraform, state, or the repository. They stay with
Ansible and the operators.

## Provider lockfile

`.terraform.lock.hcl` is committed now (it was ignored before). Reasons:

- CI and developers resolve the same provider version instead of the newest patch
  matching `~> 0.117`.
- The file records provider hashes, so a tampered release is rejected.

Caveats:

- The committed lock is for `registry.opentofu.org`. Switching to HashiCorp
  Terraform requires a fresh `terraform init`, which rewrites the source
  addresses. Do not mix `tofu init` and `terraform init` in one working copy.
- Upgrade intentionally with `tofu init -upgrade`, then plan and review; commit
  the new lockfile with the change.
- If CI runs on a different OS/architecture than the workstation, run `tofu init`
  once per platform (or `tofu providers lock -platform=...`) to add hashes.

## Environment layout

```
backend.tf.example                 # copied to backend.tf when using remote state
envs/
  staging/cluster.tfvars.example   # small, disposable VMs
  prod/cluster.tfvars.example      # real machines
ci/
  backend-staging.hcl
  backend-prod.hcl
```

Everything that differs between environments lives in `envs/<env>/cluster.tfvars`:
VM IDs, IPs, hostnames, image names, node names, sizing. Everything shared stays
in the root modules. Endpoint, token, and password come from the environment, so
the same commit can target staging or production.

`terraform.tfvars` in the repository root is **not** loaded in CI (it is not
committed). Always pass `-var-file=envs/<env>/cluster.tfvars`; without it `vms`
is empty and validation fails with "must contain at least one VM", which is a
safe failure but an avoidable one.

## Pipelines

### GitHub Actions

`.github/workflows/tofu.yml`:

| Trigger | Environment | Action |
|---|---|---|
| Pull request | `staging` | `plan` |
| Push to `main` | `prod` | `plan` |
| Manual (`workflow_dispatch`) | chosen | `plan`, `apply`, or `destroy` with typed confirmation |

- `setup` resolves the environment and action, so branch push and manual runs use
  the same jobs.
- Every job copies `backend.tf.example` to `backend.tf` before `init`, so the
  pipeline always uses remote state regardless of what is committed.
- `plan` runs `fmt -check`, `validate`, then writes `tfplan` as an artifact
  (3-day retention).
- `apply` downloads that exact plan and applies it, so what was reviewed is what
  runs. Gate it with a GitHub **environment** that has required reviewers.
- `destroy` requires the dispatch input `confirmation` to equal
  `destroy-<environment>` and a second environment approval.
- `concurrency` serializes runs per environment and never cancels in progress: an
  interrupted apply is worse than a slow one.
- Jobs default to `runs-on: self-hosted`. GitHub-hosted runners cannot reach a
  private Proxmox endpoint; use a self-hosted runner in the LAN or a VPN/tunnel.

Repository configuration:

- Secrets: `PROXMOX_ENDPOINT`, `PROXMOX_API_TOKEN`,
  `STATE_S3_ACCESS_KEY`, `STATE_S3_SECRET_KEY`.
- Variables: `PROXMOX_INSECURE` (default `false`), `STATE_S3_REGION`.
- Environments `staging` and `prod` with required reviewers on `prod`.

### GitLab CI

`.gitlab-ci.yml`:

| Stage | Job | Trigger |
|---|---|---|
| validate | `validate` | merge requests, default branch; no backend, no secrets |
| plan | `plan:staging`, `plan:prod` | merge request / default branch and web |
| apply | `apply:staging`, `apply:prod` | manual, after the matching plan |
| destroy | `destroy:prod` | manual, web pipeline only, `CONFIRM_DESTROY=destroy-prod` |

- `resource_group` replaces the GitHub `concurrency` block: one operation per
  environment at a time.
- `environment: name: prod` plus protected environments gives approvals and an
  audit trail.
- The runner image is `ghcr.io/opentofu/opentofu`; it needs network access to the
  Proxmox API, so use a runner in the LAN or a Docker runner with routing.
- Optional `TF_VAR_proxmox_insecure: "true"` only for self-signed certificates.
  Leave it undefined otherwise: an empty string is not a valid boolean.

## Safety

- **Plan artifacts contain state.** `tfplan` embeds the previous state and
  planned values. Keep retention short and artifact visibility restricted.
- **Apply only a saved plan** (`tofu apply tfplan`), never a fresh plan inside the
  apply job: otherwise the reviewed output and the executed action can differ.
- **Two destruction barriers**: environment approval plus the typed confirmation
  (or the GitLab manual job with `CONFIRM_DESTROY`). On top of that, set
  Proxmox's `protection` flag on VMs that must never disappear
  (`qm set <vmid> --protection 1`): the API then refuses to destroy them.
- **Never force-unlock while an apply is running.** Find the holder in the
  Proxmox task log or your runner list first.
- **Do not cancel a running apply.** Image imports and VM creation are not
  transactional; a killed apply leaves the next plan reconciling half-created
  resources.
- **Job timeout > `cloud_image_download_timeout`**, otherwise the runner kills a
  legitimate download.
- **Protect `main`** and require pull requests; the plan is the review artifact.
- **State bucket versioning** plus a short retention on old versions: rollback
  from a corrupted state without touching the cluster.

## Real-cluster considerations

- **Network path**: runners must reach `https://<pve>:8006` (and, for some
  operations, nodes' hostnames). No runner reachability means no plan.
- **TLS**: set `proxmox_insecure = false` and use certificates from a real CA;
  `insecure` is for labs only.
- **Nodes download the images**, not the runner. Each `proxmox_node` +
  `image_datastore` pair needs egress to the image URL or an internal mirror.
  A cluster without internet needs `cloud_image_skip_download = true` and
  pre-uploaded files.
- **Shared import datastore collision**: image identity is
  `proxmox_node|image_datastore|cloud_image_file_name`, but the file path belongs
  to the datastore. If two nodes share one NFS/CephFS import datastore and use the
  same file name, Terraform creates two resources pointing at one path and the
  second download fails with `File already exists in the datastore`. Use a
  per-node import datastore, or unique file names per node.
- **Pin images**: `latest` URLs plus `cloud_image_overwrite = false` never detect
  upgrades. Use dated URLs and a checksum per entry.
- **Unique IDs and IPs per state**: two environments on the same cluster need
  distinct `vm_id` and `vm_ipv4_address`; validation only checks uniqueness inside
  one state.
- **Datastore content types**: `image_datastore` needs `import`,
  `vm_datastore` needs `images`. Verify with
  `pvesh get /nodes/<node>/storage --output-format json`.
- **Disk size**: `vm_disk_size_gb` must be at least the image's virtual size or
  the import fails.
- **Cloud-Init is first-boot only**: changing `ssh_public_key`, `vm_password`,
  `vm_ipv4_address`, or `dns_servers` in Terraform does not reconfigure a running
  guest. Recreate the VM or change it inside the guest with Ansible.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `Backend initialization required, please run "terraform init"` | run `cp backend.tf.example backend.tf` and `tofu init -backend-config=ci/backend-<env>.hcl`, or remove `backend.tf` to go back to local state |
| `Error acquiring the state lock` | another run holds it. Wait, or find and stop the holder; `tofu force-unlock <id>` only when certain |
| `Missing envs/<env>/cluster.tfvars` | copy the `.example` file |
| `Invalid value for variable proxmox_insecure` | empty CI variable mapped to a bool; unset it or set `true`/`false` |
| `401`/`403` from the API | token format `user@realm!token=secret`, or missing privileges for download-url/import |
| `Failed to read file ... id_ed25519.pub` | set `ssh_public_key` inline or materialize the file before plan |
| `File already exists in the datastore` | use `cloud_image_skip_download = true` or `cloud_image_overwrite = true` |
| Plan wants to replace a VM after a backend change | the state was not migrated; re-check `tofu init -migrate-state` and `tofu state list` |
| Lockfile error mentioning `registry.terraform.io` | the lock was created by `tofu` (or `terraform`); re-run `init` with the same binary |
| Apply times out at the runner | raise the job timeout above `cloud_image_download_timeout` |

## First-run checklist

1. Create the bucket (versioning, encryption, private) and two backend config
   files under `ci/`.
2. Copy `envs/staging/cluster.tfvars.example` to `envs/staging/cluster.tfvars`,
   set IDs/IPs, and use inline `ssh_public_key`.
3. Create the Proxmox API token with the privileges above; test it with
   `curl -sk -H "Authorization: PVEAPIToken=<token>" https://<pve>:8006/api2/json/version`.
4. Configure secrets and, for `prod`, a protected environment with reviewers.
5. Run the pipeline with action `plan`; confirm the plan matches
   `cp backend.tf.example backend.tf && tofu init -backend-config=ci/backend-staging.hcl`
   plus `tofu plan -var-file=envs/staging/cluster.tfvars` from a workstation.
6. Apply to staging, verify SSH and Cloud-Init in the guest.
7. Only then create `envs/prod/cluster.tfvars` and apply production.
8. Set `protection` on production VMs that must never be destroyed.
