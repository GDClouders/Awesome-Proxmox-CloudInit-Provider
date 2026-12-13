# State backend for the staging environment.
#
# Used by CI and by developers who share state:
#
#   tofu init -backend-config=ci/backend-staging.hcl
#
# Edit bucket, endpoint, and region for your cluster. Credentials are NOT stored
# here: set AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (or MinIO equivalents) in
# the environment or in CI secrets.
#
# OpenTofu >= 1.10 locks with `use_lockfile`. Terraform < 1.10 or OpenTofu < 1.10
# needs `dynamodb_table` instead.

bucket   = "CHANGEME-tofu-state"
key      = "proxmox/staging/terraform.tfstate"
region   = "us-east-1"

# MinIO / other S3-compatible storage: uncomment and adjust.
# endpoints                   = { s3 = "https://minio.example.com" }
# use_path_style              = true
# skip_credentials_validation = true
# skip_region_validation      = true
# skip_requesting_account_id  = true
# skip_metadata_api_check     = true

use_lockfile = true
encrypt      = true
