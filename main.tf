locals {
  # Image identity: same node + datastore + file name means the same downloaded
  # file, shared by every VM that references it. The variable validation rejects
  # entries that disagree about the URL/checksum of a shared file.
  image_key_by_vm = {
    for name, cfg in var.vms :
    name => "${cfg.proxmox_node}|${cfg.image_datastore}|${cfg.cloud_image_file_name}"
  }

  images = {
    for key in toset(values(local.image_key_by_vm)) : key => [
      for name, cfg in var.vms : cfg if local.image_key_by_vm[name] == key
    ][0]
  }

  # An image is only needed when at least one VM using it is not adopted.
  image_needs = {
    for key in keys(local.images) : key => anytrue([
      for name, cfg in var.vms : local.image_key_by_vm[name] == key && !cfg.vm_adopt_existing
    ])
  }

  image_ids = merge(
    { for key in keys(local.images) : key => null if !local.image_needs[key] },
    { for key, image in data.proxmox_file.existing_cloud_image : key => image.id },
    { for key, image in proxmox_download_file.cloud_image : key => image.id },
  )
}

data "proxmox_file" "existing_cloud_image" {
  for_each = {
    for key, cfg in local.images : key => cfg
    if local.image_needs[key] && cfg.cloud_image_skip_download
  }

  content_type = "import"
  datastore_id = each.value.image_datastore
  file_name    = each.value.cloud_image_file_name
  node_name    = each.value.proxmox_node
}

resource "proxmox_download_file" "cloud_image" {
  for_each = {
    for key, cfg in local.images : key => cfg
    if local.image_needs[key] && !cfg.cloud_image_skip_download
  }

  content_type = "import"
  datastore_id = each.value.image_datastore
  node_name    = each.value.proxmox_node

  url                 = each.value.cloud_image_url
  file_name           = each.value.cloud_image_file_name
  checksum            = each.value.cloud_image_checksum
  checksum_algorithm  = each.value.cloud_image_checksum_algorithm
  overwrite           = each.value.cloud_image_overwrite
  overwrite_unmanaged = each.value.cloud_image_overwrite
  upload_timeout      = each.value.cloud_image_download_timeout
}

module "vm" {
  source   = "./modules/proxmox-cloud-vm"
  for_each = var.vms

  proxmox_node = each.value.proxmox_node

  cloud_image_volume_id = (
    each.value.vm_adopt_existing
    ? null
    : local.image_ids[local.image_key_by_vm[each.key]]
  )
  vm_adopt_existing = each.value.vm_adopt_existing

  vm_datastore             = each.value.vm_datastore
  vm_id                    = each.value.vm_id
  vm_hostname              = each.value.vm_hostname
  vm_domain                = each.value.vm_domain
  vm_description           = each.value.vm_description
  vm_tags                  = each.value.vm_tags
  vm_started               = each.value.vm_started
  vm_stop_on_destroy       = each.value.vm_stop_on_destroy
  vm_startup_order         = each.value.vm_startup_order
  vm_startup_up_delay      = each.value.vm_startup_up_delay
  vm_startup_down_delay    = each.value.vm_startup_down_delay
  vm_machine               = each.value.vm_machine
  vm_bios                  = each.value.vm_bios
  vm_operating_system_type = each.value.vm_operating_system_type
  vm_cpu_cores             = each.value.vm_cpu_cores
  vm_cpu_sockets           = each.value.vm_cpu_sockets
  vm_cpu_type              = each.value.vm_cpu_type
  vm_memory_mb             = each.value.vm_memory_mb
  vm_memory_balloon_mb     = each.value.vm_memory_balloon_mb
  qemu_agent_enabled       = each.value.qemu_agent_enabled
  qemu_agent_timeout       = each.value.qemu_agent_timeout
  vm_disk_size_gb          = each.value.vm_disk_size_gb
  vm_disk_interface        = each.value.vm_disk_interface
  vm_disk_cache            = each.value.vm_disk_cache
  vm_disk_iothread         = each.value.vm_disk_iothread
  vm_disk_discard          = each.value.vm_disk_discard
  vm_disk_ssd              = each.value.vm_disk_ssd
  vm_efi_disk_enabled      = each.value.vm_efi_disk_enabled
  network_bridge           = each.value.network_bridge
  network_model            = each.value.network_model
  network_vlan_id          = each.value.network_vlan_id
  network_firewall_enabled = each.value.network_firewall_enabled
  vm_ipv4_mode             = each.value.vm_ipv4_mode
  vm_ipv4_address          = each.value.vm_ipv4_address
  vm_ipv4_prefix           = each.value.vm_ipv4_prefix
  vm_ipv4_gateway          = each.value.vm_ipv4_gateway
  dns_servers              = each.value.dns_servers
  vm_username              = each.value.vm_username
  vm_password              = var.vm_password
  ssh_public_key           = each.value.ssh_public_key
  ssh_public_key_path      = each.value.ssh_public_key_path
}
