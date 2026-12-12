variable "proxmox_endpoint" {
  description = "Proxmox VE API endpoint, for example https://172.168.100.10:8006/."
  type        = string
}

variable "proxmox_api_token" {
  description = "Proxmox API token in the format user@realm!token=secret. Pass it via TF_VAR_proxmox_api_token."
  type        = string
  sensitive   = true
}

variable "proxmox_insecure" {
  description = "Allow the Proxmox API's self-signed TLS certificate. Set to true only with untrusted certificates."
  type        = bool
  default     = false
}

variable "vm_password" {
  description = "Optional Cloud-Init user password shared by all VMs. Terraform stores it in plain text in the state. Set per-VM credentials inside the guest instead if they must differ."
  type        = string
  default     = null
  nullable    = true
  sensitive   = true
}

variable "vms" {
  description = "Map of VMs to create. Each entry is fully self-contained: Proxmox node, datastores, image, SSH key, and VM settings. Only the provider endpoint/token and vm_password are shared. The key is the VM name used in state and outputs."
  type = map(object({
    proxmox_node = string
    vm_datastore = string

    image_datastore                = string
    cloud_image_url                = string
    cloud_image_file_name          = string
    cloud_image_checksum           = optional(string)
    cloud_image_checksum_algorithm = optional(string)
    cloud_image_overwrite          = optional(bool, false)
    cloud_image_skip_download      = optional(bool, false)
    cloud_image_download_timeout   = optional(number, 1800)

    vm_id       = number
    vm_hostname = string
    vm_domain   = string

    vm_description           = optional(string, "VM managed by Terraform")
    vm_tags                  = optional(list(string), ["terraform"])
    vm_started               = optional(bool, true)
    vm_stop_on_destroy       = optional(bool, true)
    vm_startup_order         = optional(number, 3)
    vm_startup_up_delay      = optional(number, 30)
    vm_startup_down_delay    = optional(number, 30)
    vm_machine               = optional(string, "q35")
    vm_bios                  = optional(string, "seabios")
    vm_efi_disk_enabled      = optional(bool, false)
    vm_operating_system_type = optional(string, "l26")
    vm_cpu_cores             = optional(number, 2)
    vm_cpu_sockets           = optional(number, 1)
    vm_cpu_type              = optional(string, "x86-64-v2-AES")
    vm_memory_mb             = optional(number, 2048)
    vm_memory_balloon_mb     = optional(number, 2048)
    qemu_agent_enabled       = optional(bool, false)
    qemu_agent_timeout       = optional(string, "15m")
    vm_disk_size_gb          = optional(number, 20)
    vm_disk_interface        = optional(string, "virtio0")
    vm_disk_cache            = optional(string, "none")
    vm_disk_iothread         = optional(bool, true)
    vm_disk_discard          = optional(string, "on")
    vm_disk_ssd              = optional(bool, false)

    network_bridge           = string
    network_model            = optional(string, "virtio")
    network_vlan_id          = optional(number)
    network_firewall_enabled = optional(bool, false)

    vm_ipv4_mode    = optional(string, "static")
    vm_ipv4_address = optional(string)
    vm_ipv4_prefix  = optional(number, 24)
    vm_ipv4_gateway = optional(string)
    dns_servers     = optional(list(string), [])

    vm_username         = string
    vm_adopt_existing   = optional(bool, false)
    ssh_public_key      = optional(string)
    ssh_public_key_path = optional(string, "~/.ssh/id_ed25519.pub")
  }))
  nullable = false

  validation {
    condition     = length(var.vms) > 0
    error_message = "vms must contain at least one VM."
  }

  validation {
    condition     = length(distinct([for name, cfg in var.vms : cfg.vm_id])) == length(var.vms)
    error_message = "vms entries must have unique vm_id values."
  }

  validation {
    condition     = length(distinct([for name, cfg in var.vms : cfg.vm_hostname])) == length(var.vms)
    error_message = "vms entries must have unique vm_hostname values."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : can(regex("^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$", cfg.vm_hostname))])
    error_message = "vms vm_hostname may contain only letters, numbers, and hyphens, and must not start with a hyphen."
  }

  validation {
    condition = alltrue([
      for name, cfg in var.vms : (
        (cfg.vm_ipv4_address == null ? true : can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", cfg.vm_ipv4_address)) && can(cidrhost("${cfg.vm_ipv4_address}/32", 0))) &&
        (cfg.vm_ipv4_gateway == null ? true : can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", cfg.vm_ipv4_gateway)) && can(cidrhost("${cfg.vm_ipv4_gateway}/32", 0)))
      )
    ])
    error_message = "vms vm_ipv4_address and vm_ipv4_gateway must be valid IPv4 addresses without a prefix."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : cfg.vm_ipv4_prefix >= 1 && cfg.vm_ipv4_prefix <= 32])
    error_message = "vms vm_ipv4_prefix must be between 1 and 32."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : can(regex("^(ide|sata|scsi|virtio)[0-9]+$", cfg.vm_disk_interface))])
    error_message = "vms vm_disk_interface must look like scsi0, virtio0, sata0, or ide0."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : (cfg.cloud_image_checksum == null) == (cfg.cloud_image_checksum_algorithm == null)])
    error_message = "vms cloud_image_checksum and cloud_image_checksum_algorithm must be set together."
  }

  validation {
    condition = alltrue([
      for name, cfg in var.vms : cfg.cloud_image_checksum_algorithm == null || contains(["md5", "sha1", "sha224", "sha256", "sha384", "sha512"], cfg.cloud_image_checksum_algorithm)
    ])
    error_message = "vms cloud_image_checksum_algorithm must be md5, sha1, sha224, sha256, sha384, or sha512."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : contains(["seabios", "ovmf"], cfg.vm_bios)])
    error_message = "vms vm_bios must be seabios or ovmf."
  }

  validation {
    condition     = alltrue([for name, cfg in var.vms : contains(["static", "dhcp"], cfg.vm_ipv4_mode)])
    error_message = "vms vm_ipv4_mode must be static or dhcp."
  }

  validation {
    condition = alltrue([
      for name, cfg in var.vms : alltrue([
        for other, ocfg in var.vms : (
          name == other ||
          cfg.proxmox_node != ocfg.proxmox_node ||
          cfg.image_datastore != ocfg.image_datastore ||
          cfg.cloud_image_file_name != ocfg.cloud_image_file_name ||
          (
            cfg.cloud_image_url == ocfg.cloud_image_url &&
            cfg.cloud_image_checksum == ocfg.cloud_image_checksum &&
            cfg.cloud_image_checksum_algorithm == ocfg.cloud_image_checksum_algorithm &&
            cfg.cloud_image_skip_download == ocfg.cloud_image_skip_download &&
            cfg.cloud_image_overwrite == ocfg.cloud_image_overwrite
          )
        )
      ])
    ])
    error_message = "vms entries that share proxmox_node, image_datastore, and cloud_image_file_name must use the same cloud_image_url, checksum, skip, and overwrite settings; identical images are downloaded once."
  }
}
