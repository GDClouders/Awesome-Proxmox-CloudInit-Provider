output "vms" {
  description = "Map of VM name to its connection details. Contains every VM managed by this configuration."
  value = {
    for name, vm in module.vm : name => {
      vm_id         = vm.vm_id
      vm_name       = vm.vm_name
      vm_fqdn       = vm.vm_fqdn
      vm_ip_address = vm.vm_ip_address
      ssh_command   = vm.ssh_command
    }
  }
}

output "cloud_image_volume_ids" {
  description = "Map of image identity (node|datastore|file_name) to its Proxmox volume ID, or null when every VM using it is adopted."
  value       = local.image_ids
}
