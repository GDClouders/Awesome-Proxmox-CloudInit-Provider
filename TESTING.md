# Testing Guide

This document lists the tests you can run against the project in a lab, with the
commands needed at each step. It covers basic validation, VM lifecycle, multi-VM
and multi-node behavior, image safety, adoption, negative cases,
distribution/format compatibility, and cleanup.

Commands use `tofu` (OpenTofu). HashiCorp Terraform accepts the same HCL; replace
`tofu` with `terraform` if that is what you use.

## Scope and safety

- Run tests in a **separate workspace or a separate state**, never against the
  `default` state if it manages a real VM.
- Back up the state before destructive tests.
- Do not run two `tofu`/`terraform` commands at the same time in this directory:
  they contend for the local state lock.
- Use free VM IDs and IP addresses. Do not reuse IDs/IPs that belong to an
  existing VM.
- `cloud_image_overwrite = true`, `tofu destroy`, adoption without import, and
  state migration can all be destructive. Review the plan first.
- The optional global `vm_password` is stored in plaintext in the state. Prefer
  SSH keys and leave it `null` (see [Password and SSH hardening](#9-password-and-ssh-hardening)).

## 0. Preparation

### 0.1 Check the tools and the configuration

```bash
cd /home/filippo/workspace/github/GDClouders/Awesome-Proxmox-CloudInit-Provider

tofu version
tofu init
tofu fmt -check -recursive
tofu validate
```

Expected: `init` succeeds, `fmt` exits `0`, `validate` prints `Success!`.

If you created `backend.tf` for remote state, initialize with
`tofu init -backend-config=ci/backend-<env>.hcl` instead; these lab tests assume
the default local state. Never run two `tofu` commands at the same time.

### 0.2 Back up the real state and prepare the SSH key

```bash
[ -f terraform.tfstate ] && cp terraform.tfstate /tmp/terraform.tfstate.backup

# The test var-file below uses this key; create it if it does not exist.
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -f ~/.ssh/id_ed25519
test -f ~/.ssh/id_ed25519.pub && echo "SSH key ok"
```

Use a key that exists on this machine. If you prefer another key, set
`ssh_public_key_path` in the test entry to its public key, or set
`ssh_public_key` to the key material instead.

Only needed if the token is not already in `terraform.tfvars` (for example in CI):

```bash
export TF_VAR_proxmox_api_token='user@realm!tokenid=secret'
```

### 0.3 Create an isolated workspace

```bash
tofu workspace select test 2>/dev/null || tofu workspace new test
tofu workspace show        # must print: test
tofu state list            # fresh workspace: "No state file was found"
```

A workspace has no state file until the first apply, so `tofu state list`
reports `No state file was found` instead of printing an empty list. That is the
expected empty state.

### 0.4 Create the base test var-file

This file is used by most tests and is copied/edited per scenario.

```bash
cat > /tmp/test.tfvars <<'EOF'
vm_password = null

vms = {
  test-1 = {
    proxmox_node    = "pve-01"
    vm_datastore    = "local-lvm"
    image_datastore = "local"

    cloud_image_url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    cloud_image_file_name = "test-debian13.qcow2"

    vm_id       = 300
    vm_hostname = "test-1"
    vm_domain   = "test.local"

    vm_description = "Terraform test VM"
    vm_tags        = ["terraform", "test"]

    vm_cpu_cores         = 2
    vm_memory_mb         = 2048
    vm_memory_balloon_mb = 0
    vm_disk_size_gb      = 10

    network_bridge  = "vmbr0"
    vm_ipv4_mode    = "static"
    vm_ipv4_address = "192.168.122.230"
    vm_ipv4_prefix  = 24
    vm_ipv4_gateway = "192.168.122.1"
    dns_servers     = ["192.168.122.1"]

    vm_username         = "debian"
    ssh_public_key_path = "~/.ssh/id_ed25519.pub"
  }
}
EOF
```

Choose a free `vm_id` and `vm_ipv4_address`. `vm_datastore` needs the `images`
content type (`local-lvm` on a stock PVE); `image_datastore` needs `import`
(`local` on a stock PVE).

`terraform.tfvars` is still loaded automatically, including its `vms` map. A test
var-file passed with `-var-file` replaces the `vms` map entirely. Other global
values from `terraform.tfvars` (endpoint, token, `vm_password`) still apply unless
the test var-file overrides them; the base file sets `vm_password = null`.

### 0.5 Verify the plan before applying

```bash
tofu plan -var-file=/tmp/test.tfvars
```

Expected: one `proxmox_download_file` and one VM to add.

## 1. Quick tests

```bash
tofu fmt -check -recursive
tofu validate

# 0 = no changes, 2 = changes, 1 = error
tofu plan -var-file=/tmp/test.tfvars -detailed-exitcode
```

| Test | Command | Expected result |
|---|---|---|
| Formatting | `tofu fmt -check -recursive` | exit code `0` |
| Syntax | `tofu validate` | `Success!` |
| No pending changes | apply the base file, then `tofu plan -var-file=/tmp/test.tfvars -detailed-exitcode` | exit code `0` |
| Pending changes | change a tag, then `tofu plan -var-file=/tmp/test.tfvars -detailed-exitcode` | exit code `2` |
| Outputs | `tofu output vms` and `tofu output cloud_image_volume_ids` | populated maps |
| Read-only token | use a token without write permissions | apply fails with `403` |
| Wrong endpoint | set an unreachable `proxmox_endpoint` while a VM is in state | plan fails during refresh; with an empty state the plan succeeds without contacting Proxmox |

## 2. Single VM

### 2.1 Create

```bash
tofu plan  -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/test.tfvars
```

Expected: one image download (if it does not exist yet) and one VM.

### 2.2 Verify inside the guest

```bash
KEY=~/.ssh/id_ed25519

for i in $(seq 1 40); do
  ssh -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
    -o BatchMode=yes -o ConnectTimeout=5 debian@192.168.122.230 'true' && break
  sleep 3
done

ssh -i "$KEY" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 '
    cloud-init status --wait
    hostname --fqdn
    ip -4 address
    ip route
    resolvectl dns
    sudo -n true && echo sudo-ok
  '
```

Expected: `cloud-init status: done`, `test-1.test.local`, the configured IP,
default route, DNS server `192.168.122.1`, and passwordless sudo. Do not read
`/etc/resolv.conf` on these images: it points at the `127.0.0.53`
systemd-resolved stub, so `resolvectl dns` is what shows the configured server.

Reuse the retry loop after every fresh apply: `tofu apply` returns when Proxmox
has created the VM, not when the guest has finished booting, so the first SSH
attempt can be refused.

### 2.3 Check idempotency

```bash
tofu plan -var-file=/tmp/test.tfvars
```

Expected: `No changes`.

### 2.4 Change settings in place

```bash
cp /tmp/test.tfvars /tmp/test-changed.tfvars
$EDITOR /tmp/test-changed.tfvars
```

Change `vm_description`, `vm_tags`, `vm_memory_mb`, `vm_cpu_cores`, or
`vm_domain`, then:

```bash
tofu plan  -var-file=/tmp/test-changed.tfvars
tofu apply -var-file=/tmp/test-changed.tfvars
```

Expected: `0 to add, 1 to change, 0 to destroy` (no replacement).

### 2.5 Reboot

```bash
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'sudo reboot' || true
sleep 30
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'hostname --fqdn; ip -4 address'
```

Expected: the VM comes back with the same IP. On boot the guest reads the
current Cloud-Init drive, so the FQDN now reflects the domain from the last
apply (`test-1.changed.local` after 2.4). User and SSH-key changes are still
applied only on first boot and are not re-applied by a reboot.

### 2.6 Destroy

```bash
tofu destroy -var-file=/tmp/test-changed.tfvars
```

Verify in Proxmox that both the VM and its image are gone.

## 3. Multiple VMs and image sharing

### 3.1 Create a two-VM file

```bash
cp /tmp/test.tfvars /tmp/two-vms.tfvars
$EDITOR /tmp/two-vms.tfvars
```

Add a second entry before the final `}`:

```hcl
  test-2 = {
    proxmox_node    = "pve-01"
    vm_datastore    = "local-lvm"
    image_datastore = "local"

    cloud_image_url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    cloud_image_file_name = "test-debian13.qcow2"

    vm_id       = 301
    vm_hostname = "test-2"
    vm_domain   = "test.local"

    vm_cpu_cores         = 4
    vm_memory_mb         = 4096
    vm_memory_balloon_mb = 0
    vm_disk_size_gb      = 15

    network_bridge  = "vmbr0"
    vm_ipv4_mode    = "static"
    vm_ipv4_address = "192.168.122.231"
    vm_ipv4_prefix  = 24
    vm_ipv4_gateway = "192.168.122.1"
    dns_servers     = ["192.168.122.1"]

    vm_username         = "debian"
    ssh_public_key_path = "~/.ssh/id_ed25519.pub"
  }
```

### 3.2 Apply and verify the shared image

```bash
tofu plan  -var-file=/tmp/two-vms.tfvars
tofu apply -var-file=/tmp/two-vms.tfvars

tofu state list | grep proxmox_download_file
```

Expected: **one** image resource for the two VMs. Both entries use the same
`proxmox_node` + `image_datastore` + `cloud_image_file_name`.

Verify hardware and SSH access:

```bash
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null debian@192.168.122.230 \
  'nproc; free -m | head -2; hostname'
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null debian@192.168.122.231 \
  'nproc; free -m | head -2; hostname'
```

### 3.3 Different keys and map key vs. hostname

Cloud-Init writes authorized keys only on first boot, so a key changed in
Terraform does not reach an existing guest. Recreate the VMs with two different
keys:

```bash
# start from a clean state
tofu destroy -var-file=/tmp/two-vms.tfvars

# create a second key
rm -f /tmp/test-key /tmp/test-key.pub
ssh-keygen -q -t ed25519 -N '' -f /tmp/test-key

# replace the key path inside the test-2 block only (not in test-1)
$EDITOR /tmp/two-vms.tfvars
#   in the test-2 block: ssh_public_key_path = "/tmp/test-key.pub"

tofu apply -var-file=/tmp/two-vms.tfvars
```

Confirm that each key reaches only its own VM:

```bash
# original key must fail on test-2
ssh -i ~/.ssh/id_ed25519 -o BatchMode=yes -o ConnectTimeout=5 \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.231 'true' ; echo "exit=$?  (expected non-zero)"

# second key must work on test-2
ssh -i /tmp/test-key -o BatchMode=yes -o ConnectTimeout=5 \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.231 'echo key2-ok'

# second key must fail on test-1
ssh -i /tmp/test-key -o BatchMode=yes -o ConnectTimeout=5 \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'true' ; echo "exit=$?  (expected non-zero)"
```

To test the map key vs. guest hostname, change **only** the map key `test-2` to
`web`, keeping `vm_hostname = "test-2"`:

```bash
$EDITOR /tmp/two-vms.tfvars        # test-2 = {  ->  web = {
tofu plan -var-file=/tmp/two-vms.tfvars
```

The map key is the state address, so without a state move the plan destroys
`module.vm["test-2"]` and creates `module.vm["web"]`. Applying it **recreates**
the VM from the image: disk data is lost and the guest gets a new MAC address.

If recreating is acceptable, the apply works. Depending on timing, the first
apply may fail because Proxmox still holds the old VMID right after the destroy:

```
Error: VM create
#1: error creating VM: the requested resource already exists
received an HTTP 500 response - Reason: VM 301 already exists on node
```

In three repeated lab runs this happened every time; running `tofu apply` again
completed the create, and the recreated guest booted normally with the correct
hostname, IP, and `cloud-init status: done`. A retry is safe.

If you want to keep the existing VM and its data, move the state address
instead:

```bash
tofu state mv 'module.vm["test-2"].proxmox_virtual_environment_vm.this' \
              'module.vm["web"].proxmox_virtual_environment_vm.this'

tofu plan  -var-file=/tmp/two-vms.tfvars   # outputs change although no VM action
tofu apply -var-file=/tmp/two-vms.tfvars   # persists the new output key
tofu plan  -var-file=/tmp/two-vms.tfvars   # now: No changes

tofu state list | grep 'module.vm'          # keys: ["test-1"], ["web"]
tofu output -json vms | jq -r 'keys[]'      # test-1, web
ssh -i /tmp/test-key -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.231 'hostname --fqdn'   # test-2.test.local (guest unchanged)
```

The first plan after the move only rewrites the `vms` output key; `tofu apply`
persists it, and the next plan reports `No changes`. Repeating the same
`state mv` afterwards fails with `does not match anything in the current
state`, which is expected.

### 3.4 Scale down

```bash
cp /tmp/two-vms.tfvars /tmp/one-vm-left.tfvars
$EDITOR /tmp/one-vm-left.tfvars   # remove the test-2 block

tofu plan  -var-file=/tmp/one-vm-left.tfvars
tofu apply -var-file=/tmp/one-vm-left.tfvars

ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'echo test-1-still-up'
```

Expected: only `test-2` is destroyed; the image remains because `test-1` still
uses it.

Changing one entry's `cloud_image_file_name` while another entry still references
the old file is safe: the plan creates the new image and updates only that VM in
place, and the old image stays in state and on storage. Verified with two VMs
sharing `test-share.qcow2`: changing `test-1` to `test-share-b.qcow2` gave
`1 to add, 1 to change, 0 to destroy`; both guests kept their machine-id and
`test-2` was untouched.

Image sharing and deletion are scoped to **one state/workspace**, because the
code only sees that state's `vms` map. Do not let another state/workspace use a
file that this state manages: when this state removes its last reference, it
deletes the file, and the other state then fails on refresh with
`File '...' with content type 'import' not found in datastore 'local'`. Using
`cloud_image_skip_download` in the other state does not protect the file.

Now remove the **last** user of the shared image in this state while the
workspace still has a VM. `vms = {}` is rejected by validation, so switch the
remaining entry to a different image file name. The old image loses its last
user in this state and is deleted, the new one is downloaded:

```bash
cp /tmp/one-vm-left.tfvars /tmp/other-image.tfvars
$EDITOR /tmp/other-image.tfvars
#   test-1: cloud_image_file_name = "test-debian13-b.qcow2"

tofu plan  -var-file=/tmp/other-image.tfvars
tofu apply -var-file=/tmp/other-image.tfvars

tofu state list | grep proxmox_download_file
# only ...|test-debian13-b.qcow2 remains
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'true; echo exit=$?'   # VM still up, data preserved
```

Expected: the old image resource and file are destroyed and the new one is
downloaded. The VM is updated in place, not recreated: `cloud_image_volume_id`
is only used when the VM is created, so the existing disk and its data stay
intact. A marker file created before the change still exists afterwards.

### 3.5 Destroy

```bash
tofu destroy -var-file=/tmp/one-vm-left.tfvars
tofu destroy -var-file=/tmp/other-image.tfvars   # if you applied 3.4's last step
```

Use whichever var-file matches the last apply. Verify in Proxmox that no test VM
and no `test-debian13*.qcow2` file remain.


## 4. Multi-node

### 4.1 Create a two-node file

```bash
cp /tmp/test.tfvars /tmp/two-nodes.tfvars
$EDITOR /tmp/two-nodes.tfvars
```

Add a second entry before the final `}`, changing the node, ID, hostname, and IP
but keeping the same image file name:

```hcl
  test-2 = {
    proxmox_node    = "pve-02"
    vm_datastore    = "local-lvm"
    image_datastore = "local"

    cloud_image_url       = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    cloud_image_file_name = "test-debian13.qcow2"

    vm_id       = 302
    vm_hostname = "test-2"
    vm_domain   = "test.local"

    vm_cpu_cores         = 2
    vm_memory_mb         = 2048
    vm_memory_balloon_mb = 0
    vm_disk_size_gb      = 10

    network_bridge  = "vmbr0"
    vm_ipv4_mode    = "static"
    vm_ipv4_address = "192.168.122.232"
    vm_ipv4_prefix  = 24
    vm_ipv4_gateway = "192.168.122.1"
    dns_servers     = ["192.168.122.1"]

    vm_username         = "debian"
    ssh_public_key_path = "~/.ssh/id_ed25519.pub"
  }
```

### 4.2 Apply and verify per-node images

```bash
tofu plan  -var-file=/tmp/two-nodes.tfvars
tofu apply -var-file=/tmp/two-nodes.tfvars

tofu state list | grep proxmox_download_file
```

Expected: **two** image resources, one per node:

```
proxmox_download_file.cloud_image["pve-01|local|test-debian13.qcow2"]
proxmox_download_file.cloud_image["pve-02|local|test-debian13.qcow2"]
```

Verify both VMs and both files in the Proxmox UI (or with `pvesh get
/nodes/<node>/storage/local/content`).

### 4.3 Scale down one node

```bash
cp /tmp/two-nodes.tfvars /tmp/node1-only.tfvars
$EDITOR /tmp/node1-only.tfvars   # remove the pve-02 entry

tofu plan  -var-file=/tmp/node1-only.tfvars
tofu apply -var-file=/tmp/node1-only.tfvars
```

Expected: only the `pve-02` VM and its image are destroyed; the `pve-01` VM keeps
running.

### 4.4 Destroy

```bash
tofu destroy -var-file=/tmp/two-nodes.tfvars
```

## 5. Image safety

Run each scenario from a clean test state. After a scenario, destroy with the same
var-file before moving on.

### 5.1 Image already in state

```bash
tofu apply -var-file=/tmp/test.tfvars
tofu plan  -var-file=/tmp/test.tfvars
```

Expected: no download, `No changes`.

### 5.2 Same-named file not managed by Terraform

```bash
tofu apply -var-file=/tmp/test.tfvars

# Remove only the image from state, leaving the file in Proxmox
tofu state list
tofu state rm 'proxmox_download_file.cloud_image["pve-01|local|test-debian13.qcow2"]'

tofu plan -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/test.tfvars
```

Expected: the plan wants to create the image again, and the apply fails with
`File already exists in the datastore`; the file is not touched. The VM is not
replaced.

### 5.3 Reuse with `cloud_image_skip_download`

Continue from 5.2 (file still exists, image not in state):

```bash
cp /tmp/test.tfvars /tmp/skip.tfvars
$EDITOR /tmp/skip.tfvars   # add inside the test-1 block: cloud_image_skip_download = true

tofu plan  -var-file=/tmp/skip.tfvars
tofu apply -var-file=/tmp/skip.tfvars
```

Expected: no `proxmox_download_file` resource is added. Because the VM from 5.2
is still in state, the plan is a no-op; the existing file is only looked up with
the `proxmox_file` data source. Starting from an empty VM state, the same setup
creates the VM from a file that Terraform does not manage.

### 5.4 Skip with a missing file

```bash
cp /tmp/skip.tfvars /tmp/skip-missing.tfvars
$EDITOR /tmp/skip-missing.tfvars   # set cloud_image_file_name = "missing.qcow2"

tofu plan -var-file=/tmp/skip-missing.tfvars
```

Expected: error because the file does not exist.

### 5.5 Skip plus overwrite

```bash
cp /tmp/skip.tfvars /tmp/skip-overwrite.tfvars
$EDITOR /tmp/skip-overwrite.tfvars
# add: cloud_image_overwrite = true

tofu plan -var-file=/tmp/skip-overwrite.tfvars
```

Expected: **no error**. With `cloud_image_skip_download = true` no download
resource is created, so `cloud_image_overwrite` has no effect and the plan is a
no-op. The two options are not mutually exclusive; `overwrite` only matters when
the image is actually downloaded.

### 5.6 Overwrite an existing file

Continue from 5.2/5.3 (file exists, image not in state). Overwriting only applies
to an unmanaged file: with the image already in state, `overwrite` alone does not
replace it (the provider only uses it to detect a size change of the managed
file).

```bash
cp /tmp/test.tfvars /tmp/overwrite.tfvars
$EDITOR /tmp/overwrite.tfvars
# add inside the test-1 block: cloud_image_overwrite = true

tofu plan  -var-file=/tmp/overwrite.tfvars
tofu apply -var-file=/tmp/overwrite.tfvars

tofu state list | grep proxmox_download_file
```

Expected: the existing unmanaged file is deleted and downloaded again, and the
resource is back in state. This is destructive for that file.

### 5.7 Delete the image outside Terraform

```bash
tofu apply -var-file=/tmp/test.tfvars
```

Then delete `test-debian13.qcow2` from the `local` datastore in the Proxmox UI,
or call the API directly (the volume ID must be URL-encoded):

```bash
curl -sk -X DELETE \
  -H "Authorization: PVEAPIToken=<token>" \
  "https://<endpoint>:8006/api2/json/nodes/pve-01/storage/local/content/local%3Aimport%2Ftest-debian13.qcow2"
```

Then:

```bash
tofu plan  -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/test.tfvars
```

Expected: the image is re-created. The VM may show an in-place update but is not
replaced, keeps running, and its disk is not damaged.

### 5.8 Checksum tests

```bash
cp /tmp/test.tfvars /tmp/bad-checksum.tfvars
$EDITOR /tmp/bad-checksum.tfvars
# add only: cloud_image_checksum = "00"

tofu plan -var-file=/tmp/bad-checksum.tfvars
```

Expected: error because the algorithm is missing.

Then set both:

```hcl
cloud_image_checksum           = "0000000000000000000000000000000000000000000000000000000000000000"
cloud_image_checksum_algorithm = "sha256"
```

Apply from a clean state. Expected: download fails because the checksum is wrong.

Also test an invalid algorithm (`"foo"`), which must fail validation.

### 5.9 Unreachable image URL

```bash
tofu destroy -var-file=/tmp/test.tfvars

cp /tmp/test.tfvars /tmp/bad-url.tfvars
$EDITOR /tmp/bad-url.tfvars
# cloud_image_url = "https://invalid.example/nope.qcow2"

tofu plan -var-file=/tmp/bad-url.tfvars
tofu apply -var-file=/tmp/bad-url.tfvars
```

Expected: apply fails; no VM is created.

### 5.10 Short download timeout

```bash
cp /tmp/test.tfvars /tmp/short-timeout.tfvars
$EDITOR /tmp/short-timeout.tfvars
# add: cloud_image_download_timeout = 1

tofu apply -var-file=/tmp/short-timeout.tfvars
```

Expected: controlled download failure. Restore a normal timeout and retry.

## 6. Adopting an existing VM

This test simulates a lost state without creating a VM manually.

### 6.1 Create the VM and remove it from state

```bash
tofu apply -var-file=/tmp/test.tfvars

tofu state list
tofu state rm 'module.vm["test-1"].proxmox_virtual_environment_vm.this'
tofu state rm 'proxmox_download_file.cloud_image["pve-01|local|test-debian13.qcow2"]'
```

The VM keeps running and the image file stays on the datastore; Terraform simply
forgets both. This simulates a lost state.

### 6.2 Enable adoption and import

```bash
cp /tmp/test.tfvars /tmp/adopt.tfvars
$EDITOR /tmp/adopt.tfvars   # add inside the test-1 block: vm_adopt_existing = true
```

Import **before** planning, and pass the same var-file so the address exists in
the configuration:

```bash
tofu import -var-file=/tmp/adopt.tfvars \
  'module.vm["test-1"].proxmox_virtual_environment_vm.this' pve-01/300
```

Then:

```bash
tofu plan  -var-file=/tmp/adopt.tfvars
tofu apply -var-file=/tmp/adopt.tfvars
```

Expected: in-place changes only; no replacement and no new VM. Because the VM is
adopted, the image resource is not created; the file on the datastore stays
unmanaged.

If you plan **without** the import, Terraform tries to create a new VM with the
same `vm_id` and the apply fails.

### 6.3 Change and destroy

```bash
cp /tmp/adopt.tfvars /tmp/adopt-changed.tfvars
$EDITOR /tmp/adopt-changed.tfvars   # change vm_memory_mb or vm_tags

tofu apply -var-file=/tmp/adopt-changed.tfvars
tofu destroy -var-file=/tmp/adopt-changed.tfvars
```

Expected: the adopted VM is updated in place and then destroyed.

### 6.4 Per-entry adoption and adopt-all

- Per-entry: create two entries, set `vm_adopt_existing = true` on one only, and
  repeat 6.1–6.3 for that entry.
- Adopt-all: if every VM is adopted, the image resource is dropped. Remove it from
  state first if the file must stay:

  ```bash
  tofu state rm 'proxmox_download_file.cloud_image["pve-01|local|test-debian13.qcow2"]'
  ```

## 7. Negative validation tests

Create a working copy and change one field at a time:

```bash
cp /tmp/test.tfvars /tmp/negative.tfvars
$EDITOR /tmp/negative.tfvars
tofu plan -var-file=/tmp/negative.tfvars
```

Each case must fail at plan time with a clear error.

| Change | Expected error |
|---|---|
| `vms = {}` | "must contain at least one VM" |
| Duplicate `vm_id` in two entries | "unique vm_id" |
| Duplicate `vm_hostname` in two entries | "unique vm_hostname" |
| `vm_hostname = "bad_host"` or `"-bad"` | hostname pattern error |
| `vm_ipv4_address = "999.1.1.1"` or `"::1"` | valid IPv4 error |
| `vm_ipv4_prefix = 0` or `33` | prefix range error |
| `vm_disk_interface = "foo"` | disk interface pattern error |
| `vm_ipv4_mode = "static"` with `vm_ipv4_gateway = null` | module precondition error |
| `vm_bios = "ovmf"` with `vm_efi_disk_enabled = false` | UEFI/EFI precondition error |
| Only `cloud_image_checksum` or only the algorithm | "set together" error |
| Same image identity with different URL/checksum/skip/overwrite | shared-image consistency error |
| `ssh_public_key_path = "/nonexistent"` with `ssh_public_key = null` | plan fails reading the key |
| `vm_disk_size_gb = 1` | creation fails with `shrinking disks is not supported` (smaller than the image) |
| `vm_datastore = "local"` | apply fails with `storage 'local' does not support vm images` (no `images` content type) |
| Wrong VLAN on a flat bridge | VM loses network (optional, needs console) |

Example for duplicate IDs: duplicate the `test-1` block as `test-2`, change the
IP and hostname, keep the same `vm_id`, then run the plan. Expected:

```
Error: Invalid value for variable
vms entries must have unique vm_id values.
```

## 8. Distributions and formats

Verified in the lab:

| Distribution | Version | Format | Notes |
|---|---|---|---|
| Debian | 13 | `.qcow2` | user `debian` |
| AlmaLinux | 9.9 | `.qcow2` | user `almalinux` |
| AlmaLinux | 10.3 | `.qcow2` | requires `vm_cpu_type = "x86-64-v3"` or `host` |
| Ubuntu | 24.04 | `.img` renamed to `.qcow2` | user `ubuntu` |
| openSUSE Leap | 15.6 | `.qcow2` | user `opensuse`; SSH password auth enabled |

### 8.1 General workflow for another distribution

```bash
cp /tmp/test.tfvars /tmp/distro.tfvars
$EDITOR /tmp/distro.tfvars
# change at least:
#   cloud_image_url
#   cloud_image_file_name
#   vm_username
#   vm_disk_size_gb (>= image virtual size)
#   vm_cpu_type (if required)

tofu plan  -var-file=/tmp/distro.tfvars
tofu apply -var-file=/tmp/distro.tfvars

ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null <user>@192.168.122.230 '
  grep PRETTY_NAME /etc/os-release
  cloud-init status --wait
  hostname --fqdn
  ip -4 address
'

tofu destroy -var-file=/tmp/distro.tfvars
```

### 8.2 AlmaLinux 9

```hcl
cloud_image_url       = "https://repo.almalinux.org/almalinux/9/cloud/x86_64/images/AlmaLinux-9-GenericCloud-latest.x86_64.qcow2"
cloud_image_file_name = "test-alma9.qcow2"
vm_username           = "almalinux"
```

### 8.3 AlmaLinux 10

```hcl
cloud_image_url       = "https://repo.almalinux.org/almalinux/10/cloud/x86_64/images/AlmaLinux-10-GenericCloud-latest.x86_64.qcow2"
cloud_image_file_name = "test-alma10.qcow2"
vm_username           = "almalinux"
vm_cpu_type           = "x86-64-v3"
```

### 8.4 Ubuntu 24.04 (`.img` renamed)

```hcl
cloud_image_url       = "https://cloud-images.ubuntu.com/noble/current/noble-server-cloudimg-amd64.img"
cloud_image_file_name = "test-ubuntu2404.qcow2"
vm_username           = "ubuntu"
```

Always rename `.img` to `.qcow2`: Proxmox infers the format from the extension.

Optional negative test: keep the `.img` extension and confirm that the import
fails.

### 8.5 openSUSE Leap 15.6

```hcl
cloud_image_url       = "https://download.opensuse.org/distribution/leap/15.6/appliances/openSUSE-Leap-15.6-Minimal-VM.x86_64-Cloud.qcow2"
cloud_image_file_name = "test-opensuse156.qcow2"
vm_username           = "opensuse"
```

Note the password-auth behavior in section 9.

### 8.6 Rocky, Fedora, CentOS Stream

Use the same workflow with:

| Image | Default user |
|---|---|
| Rocky Linux 9 | `rocky` |
| Fedora Cloud | `fedora` |
| CentOS Stream 9 | `cloud-user` |

### 8.7 Uncompressed `.raw` or `.vmdk`

There is no direct URL download path for a preloaded file, so:

1. Upload the uncompressed file to the `import` datastore in the Proxmox UI.
2. Set in the var-file:

   ```hcl
   cloud_image_skip_download = true
   cloud_image_file_name     = "test.raw"   # or .vmdk
   ```

3. Run `tofu plan` and `tofu apply`.

### 8.8 Compressed images (`.qcow2.xz`, `.raw.xz`)

These are not supported directly: `proxmox_download_file` does not decompress.
Extract the file first, host it, or preload it and use
`cloud_image_skip_download = true`.

## 9. Password and SSH hardening

### 9.1 Key-only access

The base file sets `vm_password = null`.

```bash
tofu apply -var-file=/tmp/test.tfvars
ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no \
  -o BatchMode=yes -o NumberOfPasswordPrompts=0 \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  debian@192.168.122.230 'true'
```

Expected: `Permission denied (publickey)`. Debian 13 does not ship a Cloud-Init
SSH drop-in at all: `/etc/ssh/sshd_config` itself contains
`PasswordAuthentication no`. `BatchMode` keeps the test non-interactive; without
it SSH would wait at a password prompt.

### 9.2 Password access behavior per image

```bash
cp /tmp/test.tfvars /tmp/password.tfvars
$EDITOR /tmp/password.tfvars
# replace the existing `vm_password = null` line with:
#   vm_password = "changeme"
```

Create a **fresh** VM (Cloud-Init applies the password only on first boot), so
destroy the VM created in 9.1 first:

```bash
tofu destroy -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/password.tfvars
```

Check the effective SSH configuration (use the image's user: `debian`,
`almalinux`, `ubuntu`, or `opensuse`):

```bash
ssh -i ~/.ssh/id_ed25519 -o StrictHostKeyChecking=no \
  -o UserKnownHostsFile=/dev/null debian@192.168.122.230 '
  sudo sshd -T | grep -i "^passwordauthentication"
  sudo cat /etc/ssh/sshd_config.d/50-cloud-init.conf 2>/dev/null || echo absent
'
```

Expected:

- Debian: `passwordauthentication no`; the drop-in is absent and
  `/etc/ssh/sshd_config` contains `PasswordAuthentication no`. Password login
  fails even with `vm_password` set.
- AlmaLinux: `passwordauthentication no`, `50-cloud-init.conf` contains
  `PasswordAuthentication no`.
- Ubuntu: `passwordauthentication no`; the drop-in may be absent.
- openSUSE: `passwordauthentication yes`; password login succeeds.

Test password login with the user of the image you are testing (`opensuse` on an
openSUSE VM, `debian` on the Debian VM). This one is interactive, so do not use
`BatchMode`:

```bash
ssh -o PreferredAuthentications=password -o PubkeyAuthentication=no \
  -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  opensuse@192.168.122.230
```

### 9.3 Hardening with Ansible

On openSUSE, write a drop-in with `PasswordAuthentication no` (it has no
`50-cloud-init.conf`), then:

```bash
sudo sshd -t
sudo systemctl reload sshd
sudo sshd -T | grep -i "^passwordauthentication"
```

On AlmaLinux, manage the existing drop-in:

```bash
sudo vi /etc/ssh/sshd_config.d/50-cloud-init.conf
sudo sshd -t
sudo systemctl reload sshd
```

Do not change `vm_password` in Terraform expecting the running guest to update:
Cloud-Init only applies it on first boot. Rotate it inside the guest or with
Ansible.

## 10. Outputs and Ansible integration

### 10.1 Inspect outputs

```bash
tofu apply -var-file=/tmp/test.tfvars

tofu output vms
tofu output cloud_image_volume_ids
tofu output -json vms | jq
```

Check `vm_id`, `vm_fqdn`, `vm_ip_address`, and `ssh_command`.

### 10.2 Generate an inventory

```bash
tofu output -json vms > /tmp/vms.json

jq -r 'to_entries[] | "\(.key) ansible_host=\(.value.vm_ip_address)"' \
  /tmp/vms.json > /tmp/inventory.ini

printf '\n[all:vars]\nansible_user=debian\nansible_ssh_private_key_file=~/.ssh/id_ed25519\nansible_ssh_common_args=-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null\n' \
  >> /tmp/inventory.ini

cat /tmp/inventory.ini
```

Use the private key that matches the `ssh_public_key_path` in the var-file.
`ansible_ssh_common_args` avoids stale host-key failures after a VM is recreated.

### 10.3 Test Ansible

```bash
ansible -i /tmp/inventory.ini all -m ping

# The repository has no playbook; create a minimal one for the smoke test.
cat > /tmp/site.yml <<'EOF'
- name: smoke test
  hosts: all
  gather_facts: false
  tasks:
    - name: ping
      ansible.builtin.ping:
EOF

ansible-playbook -i /tmp/inventory.ini /tmp/site.yml
ansible-playbook -i /tmp/inventory.ini /tmp/site.yml   # must be idempotent
```

If a VM was recreated its host key changed; `ansible_ssh_common_args` from 10.2
already handles that, otherwise prefix the commands with
`ANSIBLE_HOST_KEY_CHECKING=False`.

For different users per VM, set `ansible_user` per host instead of in
`[all:vars]`.

### 10.4 Manage SSH configuration from Ansible

- AlmaLinux: manage `/etc/ssh/sshd_config.d/50-cloud-init.conf`.
- openSUSE: create a drop-in (for example `99-ansible.conf`) with
  `PasswordAuthentication no`.
- Always run `sshd -t` before reloading.

### 10.5 Cleanup

```bash
tofu destroy -var-file=/tmp/test.tfvars
```

## 11. State and migration

### 11.1 Inspect state addresses

```bash
tofu state list
```

Expected:

```
proxmox_download_file.cloud_image["<node>|<datastore>|<file>"]
module.vm["<key>"].proxmox_virtual_environment_vm.this
```

### 11.2 Back up the state

```bash
tofu state pull > /tmp/state-backup.json
```

### 11.3 Test a migration on a copy

Use a test workspace or a copy of an old state. With the old unkeyed addresses:

```bash
tofu state mv 'module.vm.proxmox_virtual_environment_vm.this' \
  'module.vm["test-1"].proxmox_virtual_environment_vm.this'

tofu state mv 'module.vm.proxmox_download_file.cloud_image[0]' \
  'proxmox_download_file.cloud_image["pve-01|local|test-debian13.qcow2"]'

tofu plan -var-file=/tmp/test.tfvars
```

Expected: `No changes` after both moves.

### 11.4 Workspace isolation

```bash
tofu workspace select default
tofu plan

tofu workspace select test
tofu plan -var-file=/tmp/test.tfvars
```

The `default` plan must not include the test VMs.

## 12. Resilience (optional)

### 12.1 Interrupted apply

```bash
tofu apply -var-file=/tmp/test.tfvars
# press Ctrl-C during the image download, then:
tofu plan  -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/test.tfvars
```

Check whether the download resumes or requires `cloud_image_overwrite = true`.

### 12.2 State lock

Open two terminals:

```bash
# terminal 1
tofu apply -var-file=/tmp/test.tfvars

# terminal 2, while terminal 1 is running
tofu plan -var-file=/tmp/test.tfvars
```

Expected: the second command waits for the lock or fails with
`Error acquiring the state lock` (in this lab it failed immediately). Do not
force-unlock while an apply is running.

### 12.3 Apply/destroy cycles

```bash
for i in 1 2; do
  tofu apply   -auto-approve -var-file=/tmp/test.tfvars
  tofu destroy -auto-approve -var-file=/tmp/test.tfvars
done
```

### 12.4 Delete the image while the VM is running

Delete the image in the Proxmox UI, then:

```bash
tofu plan  -var-file=/tmp/test.tfvars
tofu apply -var-file=/tmp/test.tfvars
```

Expected: the image is re-created (the VM may show an in-place update) and the
VM keeps running.

### 12.5 Provider upgrade

```bash
tofu init -upgrade
tofu plan -var-file=/tmp/test.tfvars
```

## 13. Cleanup

Use the var-file from the last apply (for example `/tmp/password.tfvars` if you
ran 9.2 last; `/tmp/test.tfvars` works after 10.1):

```bash
tofu destroy -var-file=/tmp/test.tfvars -auto-approve

# back to the real state
tofu workspace select default
tofu state list        # "No state file was found" is normal if never applied

# remove the test workspace
tofu workspace delete test
```

Check in Proxmox that no test VMs and no `test-debian13*.qcow2` files remain.

`tofu plan -detailed-exitcode` returns `0` only when the state matches the
configuration. If `terraform.tfvars` still defines a VM that is not in state, it
returns `2` because that VM would be created.

> If `terraform.tfvars` still defines a VM, a plain `tofu apply` will recreate it.
> Always use the test var-file during tests, or comment out the production entry.

Per-scenario cleanup, if you do not want to destroy everything:

```bash
tofu destroy -var-file=/tmp/two-vms.tfvars
tofu destroy -var-file=/tmp/two-nodes.tfvars
tofu destroy -var-file=/tmp/adopt.tfvars
```

## Appendix: troubleshooting

- `Destroy complete! Resources: 0 destroyed` in a test workspace means the real
  VM lives in another workspace. Check:

  ```bash
  tofu workspace show
  tofu state list
  ```

- `File already exists in the datastore`: use `cloud_image_skip_download = true`
  to reuse it, or `cloud_image_overwrite = true` to replace it destructively.
- `cloud_image_volume_id is required unless vm_adopt_existing=true`: the image
  resource was not created, for example because the VM is being adopted or the
  image lookup failed.
- `With vm_ipv4_mode=static you must specify vm_ipv4_address and vm_ipv4_gateway`:
  set both values.
- SSH unreachable: check the Proxmox console, `cloud-init status`, the guest IP,
  and whether the bridge/VLAN is correct.
- Wrong file extension: `.img` must be renamed to `.qcow2`; `.xz`/`.gz` archives
  are not supported directly.
