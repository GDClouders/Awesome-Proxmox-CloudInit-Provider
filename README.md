# Generic Cloud-Init VMs on Proxmox VE 9

This project creates Cloud-Init VMs from a cloud image on Proxmox VE 9. Each VM is
described by a fully self-contained entry in the `vms` map, so different VMs can
live on different nodes or datastores, use different images, and have their own SSH
keys. The image is downloaded once per node/datastore/file combination and shared
by every VM that references it.

It does not install any application: it only prepares the operating system,
network, DNS, and SSH access.

## Prerequisites

- Terraform 1.6 or later
- Proxmox VE 9
- Image datastore with the `Import` content type enabled
- Cloud image compatible with Cloud-Init and QEMU/KVM
- Proxmox API token with the required privileges
- Local SSH public key
- Internet connectivity from each Proxmox node to its image URL

## Variables

Only the provider connection and the optional Cloud-Init password are global.
Everything else lives inside a `vms` entry.

| Variable | Type | Default | Description |
| --- | --- | --- | --- |
| `proxmox_endpoint` | `string` | required | Proxmox VE API endpoint, for example `https://172.168.100.10:8006/`. Shared by every VM (a Terraform provider is per state, not per resource). |
| `proxmox_api_token` | `string` | required | Proxmox API token in the format `user@realm!token=secret`. Pass it via `TF_VAR_proxmox_api_token`. |
| `proxmox_insecure` | `bool` | `false` | Allow the Proxmox API's self-signed TLS certificate. Set to `true` only with untrusted certificates. |
| `vm_password` | `string` | `null` | Optional Cloud-Init password shared by all VMs. It is stored in plain text in the state. Use per-VM SSH keys for different access. |
| `vms` | `map(object)` | required | One entry per VM. The key is the VM name used in state and outputs. |

### `vms` entry fields

| Field | Type | Default | Description |
| --- | --- | --- | --- |
| `proxmox_node` | `string` | required | Proxmox node where this VM is created. |
| `vm_datastore` | `string` | required | Datastore for the disk, Cloud-Init, and optional EFI disk. Must support `images`, for example `local-lvm`; stock `local` does not. |
| `image_datastore` | `string` | required | Datastore used to download/import this VM's image. Must support `import`. |
| `cloud_image_url` | `string` | required | URL of the Cloud-Init compatible image. |
| `cloud_image_file_name` | `string` | required | Image file name on Proxmox. For QCOW2 images published as `.img`, use a final `.qcow2` name. |
| `cloud_image_checksum` | `string` | `null` | Optional hexadecimal checksum, without algorithm prefix. Requires `cloud_image_checksum_algorithm`. |
| `cloud_image_checksum_algorithm` | `string` | `null` | `md5`, `sha1`, `sha224`, `sha256`, `sha384`, or `sha512`. Required with the checksum. |
| `cloud_image_overwrite` | `bool` | `false` | Re-download when the remote/local size changes and replace a same-named file Terraform does not manage. With `false` an existing unmanaged file is an error and is never replaced. |
| `cloud_image_skip_download` | `bool` | `false` | Use the image that already exists on `image_datastore` instead of downloading it. No download resource is created. |
| `cloud_image_download_timeout` | `number` | `1800` | Download timeout in seconds. |
| `vm_id` | `number` | required | Numeric VM ID. Must be unique inside the map. |
| `vm_hostname` | `string` | required | Guest hostname. Must be unique inside the map. |
| `vm_domain` | `string` | required | DNS/search domain, used for the FQDN. |
| `vm_description` | `string` | `"VM managed by Terraform"` | Proxmox description. |
| `vm_tags` | `list(string)` | `["terraform"]` | Proxmox tags. |
| `vm_started` | `bool` | `true` | Start the VM after creation. |
| `vm_stop_on_destroy` | `bool` | `true` | Stop the VM before destruction. |
| `vm_startup_order` | `number` | `3` | Proxmox boot order. |
| `vm_startup_up_delay` | `number` | `30` | Boot delay in seconds. |
| `vm_startup_down_delay` | `number` | `30` | Shutdown delay in seconds. |
| `vm_machine` | `string` | `"q35"` | QEMU machine type. |
| `vm_bios` | `string` | `"seabios"` | Firmware: `seabios` or `ovmf`. |
| `vm_efi_disk_enabled` | `bool` | `false` | Create an EFI disk. Must be `true` when `vm_bios = "ovmf"`. |
| `vm_operating_system_type` | `string` | `"l26"` | Proxmox OS type, for example `l26` for Linux. |
| `vm_cpu_cores` | `number` | `2` | Cores per socket. |
| `vm_cpu_sockets` | `number` | `1` | Number of virtual sockets. |
| `vm_cpu_type` | `string` | `"x86-64-v2-AES"` | QEMU CPU type. |
| `vm_memory_mb` | `number` | `2048` | Dedicated RAM in MB. |
| `vm_memory_balloon_mb` | `number` | `2048` | Minimum ballooning RAM in MB. Use the same value as `vm_memory_mb` to prevent ballooning. |
| `qemu_agent_enabled` | `bool` | `false` | Enable the QEMU Guest Agent on the Proxmox side. `true` only if the agent runs in the guest. |
| `qemu_agent_timeout` | `string` | `"15m"` | Maximum wait for the QEMU Guest Agent, for example `15m` or `90s`. |
| `vm_disk_size_gb` | `number` | `20` | Disk size in GB. Must not be smaller than the imported image. |
| `vm_disk_interface` | `string` | `"virtio0"` | `ide`, `sata`, `scsi`, or `virtio` plus an index, for example `virtio0` or `scsi0`. |
| `vm_disk_cache` | `string` | `"none"` | Cache mode: `none`, `writeback`, `writethrough`, `directsync`, or `unsafe`. |
| `vm_disk_iothread` | `bool` | `true` | Enable the IO thread on the disk. |
| `vm_disk_discard` | `string` | `"on"` | Discard/TRIM mode. |
| `vm_disk_ssd` | `bool` | `false` | Expose the disk as an SSD. Ignored with `virtio`: use `scsi` to enable it. |
| `network_bridge` | `string` | required | Proxmox bridge. |
| `network_model` | `string` | `"virtio"` | Virtual network card model. |
| `network_vlan_id` | `number` | `null` | VLAN tag; `null` if the network is presented untagged. |
| `network_firewall_enabled` | `bool` | `false` | Enable the Proxmox firewall on the virtual NIC. |
| `vm_ipv4_mode` | `string` | `"static"` | `static` or `dhcp`. |
| `vm_ipv4_address` | `string` | `null` | Static IPv4 address (dotted quad, without prefix); `null` with DHCP. |
| `vm_ipv4_prefix` | `number` | `24` | IPv4 CIDR prefix. |
| `vm_ipv4_gateway` | `string` | `null` | IPv4 gateway (dotted quad); `null` with DHCP. |
| `dns_servers` | `list(string)` | `[]` | VM DNS servers. With a static address Cloud-Init does not inherit DNS from the gateway. |
| `vm_username` | `string` | required | Administrative user created/configured by Cloud-Init. |
| `vm_adopt_existing` | `bool` | `false` | Adopt an existing VM instead of creating it. Its disk is not imported from the image. Import it first (see below). |
| `ssh_public_key` | `string` | `null` | Public key contents. Takes precedence over `ssh_public_key_path`. |
| `ssh_public_key_path` | `string` | `"~/.ssh/id_ed25519.pub"` | Local path to the public key, used only when `ssh_public_key` is `null`. Read at plan time. |

`proxmox_api_token` and `vm_password` are sensitive: provide them through
`TF_VAR_proxmox_api_token` and `TF_VAR_vm_password` instead of committing them.

## Setup

Set the token without saving it in Terraform files:

```bash
export TF_VAR_proxmox_api_token='terraform@pve!terraform=SECRET_TOKEN'
```

With a self-signed TLS certificate, set `proxmox_insecure = true`; the default
`false` verifies the certificate.

State is local by default. To use the remote backend that CI expects, copy the
example backend and initialize with an environment config:

```bash
cp backend.tf.example backend.tf
tofu init -backend-config=ci/backend-prod.hcl
```

`backend.tf` is gitignored, so a fresh clone keeps working with local state.
Remote state (versioned, encrypted, locked) is what a pipeline needs; see
`CI-CD.md` for the backend files, credentials, and migration.

Every entry reads its SSH key at plan time. Check that each configured file exists:

```bash
test -f ~/.ssh/id_ed25519.pub
```

In CI, or when a key is not available as a file, set the entry's `ssh_public_key`
to the key contents.

## User password (optional)

`vm_password` is the one value still shared by all VMs:

```bash
export TF_VAR_vm_password='changeme'
```

It stays in plain text in the state. With `vm_password = null` access uses only the
SSH keys. The Debian cloud image sets `PasswordAuthentication no`; the password is
still usable from the Proxmox console, not over SSH.

## Running

```bash
# local state (lab): no backend.tf present
tofu init

# or, after `cp backend.tf.example backend.tf`, remote state shared with CI
# tofu init -backend-config=ci/backend-prod.hcl

tofu fmt -recursive
tofu validate
tofu plan -out=.tfplan
tofu apply .tfplan
```

Locally the plan reads `terraform.tfvars`; for a specific environment pass
`-var-file=envs/<env>/cluster.tfvars` (see `CI-CD.md`).

## Multiple machines

Each `vms` entry is standalone: node, datastore, image, SSH key, hardware, and
network can all differ. Entries that point at the **same** `proxmox_node`,
`image_datastore`, and `cloud_image_file_name` share one downloaded image and must
use the same URL and checksum settings (validated at plan time).

```hcl
vms = {
  passbolt = {
    proxmox_node    = "pve-01"
    vm_datastore    = "local-lvm"
    image_datastore = "local"

    cloud_image_url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    cloud_image_file_name = "debian-13-genericcloud-amd64.qcow2"

    vm_id       = 100
    vm_hostname = "passbolt"
    vm_domain   = "passbolt.local"
    vm_tags     = ["terraform", "debian", "passbolt"]

    vm_cpu_cores         = 2
    vm_memory_mb         = 1024
    vm_memory_balloon_mb = 0
    vm_disk_size_gb      = 10

    network_bridge  = "vmbr0"
    vm_ipv4_address = "192.168.122.100"
    vm_ipv4_gateway = "192.168.122.1"
    dns_servers     = ["192.168.122.1"]

    vm_username         = "debian"
    ssh_public_key_path = "~/.ssh/proxmox_test_ssh.pub"
  }

  worker-1 = {
    # A different node, its own image copy, and its own SSH key.
    proxmox_node    = "pve-02"
    vm_datastore    = "local-lvm"
    image_datastore = "local"

    cloud_image_url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    cloud_image_file_name = "debian-13-genericcloud-amd64.qcow2"

    vm_id       = 208
    vm_hostname = "worker-1"
    vm_domain   = "workers.local"
    vm_tags     = ["terraform", "debian", "worker"]

    vm_cpu_cores    = 4
    vm_memory_mb    = 2048
    vm_disk_size_gb = 40

    network_bridge  = "vmbr0"
    vm_ipv4_address = "192.168.122.208"
    vm_ipv4_gateway = "192.168.122.1"
    dns_servers     = ["192.168.122.1"]

    vm_username         = "debian"
    ssh_public_key_path = "~/.ssh/worker_ed25519.pub"
  }
}
```

Adding an entry creates that VM; removing one destroys it. The image is kept while
at least one non-adopted VM still references it.

The provider block itself is global (one Proxmox cluster per state). To manage VMs
on a second cluster with a different endpoint/token, use a separate directory/state.

## Outputs

- `vms` – map of VM key to `vm_id`, `vm_name`, `vm_fqdn`, `vm_ip_address`, and
  `ssh_command`.
- `cloud_image_volume_ids` – map of `node|datastore|file_name` to the Proxmox image
  volume ID, or `null` for an image whose VMs are all adopted.

```bash
tofu output vms
tofu output -json vms | jq -r '."worker-1".ssh_command'
```

## Verifying a VM

```bash
ssh debian@172.168.100.103
cloud-init status --wait
hostname --fqdn
ip -4 address
ip route
cat /etc/resolv.conf
```

## Changing distribution

Per VM, change at least `cloud_image_url`, `cloud_image_file_name`, and
`vm_username`; also set `vm_bios`/`vm_efi_disk_enabled` for UEFI images, and
`vm_disk_interface`/`vm_disk_ssd` if the image needs them.

Ubuntu 24.04 example for one entry:

```hcl
cloud_image_url       = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
cloud_image_file_name = "ubuntu-24.04-noble-server-cloudimg-amd64.qcow2"
vm_username           = "ubuntu"
```

## Image checksum

```hcl
cloud_image_checksum           = "<hash>"
cloud_image_checksum_algorithm = "sha256"
```

## Existing image file

Once `proxmox_download_file` is in the state, later applies do not download the
image again: with `cloud_image_overwrite = false` they perform no size checks and
leave the file untouched.

A file with the same name that exists on the datastore **but is not in the state**
is not reused silently. With the default `cloud_image_overwrite = false`, apply
fails with `File already exists in the datastore` and leaves the file untouched. To
reuse that file set `cloud_image_skip_download = true`; no download resource is
created and the existing file is used for the disk import. To replace it instead
set `cloud_image_overwrite = true` (destructive: the existing file is deleted and
downloaded again).

Importing the image resource is not useful: Proxmox does not store the source URL,
so the next plan wants to replace it. Use `cloud_image_skip_download` instead.

`cloud_image_skip_download` reuses whatever file matches `cloud_image_file_name`:
it cannot verify `cloud_image_checksum` or the remote size without downloading.
Only point it at a file whose provenance you trust.

If a managed image file is deleted outside Terraform, the next plan re-creates it;
running VM disks are not affected, only the source image is downloaded again.

## Adopting an existing VM

If the state is lost but the VM still exists, import it first and set that entry's
`vm_adopt_existing = true`, which omits `import_from` so the existing disk is not
re-imported:

```bash
tofu import 'module.vm["passbolt"].proxmox_virtual_environment_vm.this' pve-01/100
tofu plan
```

The module key is the `vms` map key. Run `tofu state list` or `tofu output vms` to
see the keys. After the import, ordinary variable changes (description, tags, CPU,
memory, ...) work in place.

Do not plan before importing: Terraform would create a new VM. Also note that
adopting every VM on a state that owns an image drops the image resource, so
Terraform deletes the downloaded file on apply. To keep the file, remove it from
state first:

```bash
tofu state rm 'proxmox_download_file.cloud_image["pve-01|local|debian-13-genericcloud-amd64.qcow2"]'
```

### Migrating from the single-VM layout

Older versions kept the image inside the module and used an unkeyed VM address. If
your state still has the old addresses, move them once:

```bash
tofu state mv 'module.vm.proxmox_virtual_environment_vm.this' \
  'module.vm["passbolt"].proxmox_virtual_environment_vm.this'
tofu state mv 'module.vm.proxmox_download_file.cloud_image[0]' \
  'proxmox_download_file.cloud_image["pve-01|local|debian-13-genericcloud-amd64.qcow2"]'
```

The image key is `proxmox_node|image_datastore|cloud_image_file_name` from the
entry that uses it. Without these moves Terraform would plan to destroy the old
objects and recreate them.

## VLAN

Use `network_vlan_id = 200` when `vmbr0` is VLAN-aware and carries VLAN 200 tagged.
Use `network_vlan_id = null` when the bridge already presents the correct network
untagged.

## QEMU Guest Agent

The default is `false`. After installing and starting the agent in the guest:

```bash
sudo apt update
sudo apt install -y qemu-guest-agent
sudo systemctl enable --now qemu-guest-agent
```

set `qemu_agent_enabled = true` in that VM's entry.

## CI/CD

The project runs unchanged in a pipeline; state, secrets, and environment values
move out of the checkout:

- `backend.tf.example`, copied to the gitignored `backend.tf`, plus
  `ci/backend-<env>.hcl`: remote S3/MinIO state with locking, encryption, and
  versioning. GitLab-managed state over HTTP is documented too.
- `envs/<env>/cluster.tfvars.example`: per-environment `vms` maps (copy to the
  gitignored `cluster.tfvars`). Endpoint, token, and password come from CI
  secrets as `TF_VAR_*`.
- `.github/workflows/tofu.yml` and `.gitlab-ci.yml`: plan on pull/merge requests,
  apply and destroy only through manual, approved jobs.
- `.terraform.lock.hcl` is committed so runners use the same provider version.

Full details, including API token privileges, the plan-time SSH key read, shared
import datastores, and first-run steps: [CI-CD.md](CI-CD.md).

## Safety and limitations

What is enforced:

- Inputs are validated before touching Proxmox: unique `vm_id`/`vm_hostname`,
  hostname pattern, `vm_ipv4_mode`/`vm_ipv4_prefix`, dotted-quad IPv4 addresses,
  disk interface pattern, checksum pair and algorithm, `vm_bios`, and the
  UEFI/EFI-disk pairing.
- Entries that share an image file must agree on its URL, checksum, skip, and
  overwrite settings, so one file is never described two ways.
- A same-named image file that Terraform does not own is never overwritten
  silently; it fails unless `cloud_image_overwrite = true` or
  `cloud_image_skip_download = true` is set.
- A VM is never silently adopted or replaced: importing is an explicit step.

What to keep in mind:

- One state manages one provider endpoint/token. Different clusters need separate
  states.
- Every state downloads its own copy of an image. Identical entries inside one
  state share one download, but two states on the same node/datastore still
  download it twice unless one uses `cloud_image_skip_download`.
- State is not committed and holds secrets. `vm_password` is stored in plaintext
  in `terraform.tfstate`; `proxmox_api_token` is supplied via environment. Beyond
  a lab use the remote backend in `backend.tf` + `ci/backend-<env>.hcl`
  (versioned, encrypted, locked): local state cannot be shared safely.
  See [CI-CD.md](CI-CD.md).
- `cloud_image_skip_download` trusts the file name: no checksum or size check.
- Adopting every VM on a state that owns the image deletes that image resource on
  apply; remove it from state first if the file must stay.
- Changing Cloud-Init values (`vm_ipv4_address`, `dns_servers`, `vm_username`,
  `vm_password`, ...) updates the Cloud-Init drive, but guests only apply it on a
  first boot. A running guest keeps its current configuration until it boots with
  a new instance ID or you change it inside the guest.
- The image file is only a source for `import_from`; deleting it never damages an
  existing VM disk, it only forces a re-download on the next apply.

The module handles already-installed cloud disks, not installation ISOs. ISOs
require a separate flow with a blank disk, CD-ROM, and unattended installation.
