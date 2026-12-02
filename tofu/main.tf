terraform {
  required_providers {
    proxmox = { source = "bpg/proxmox", version = "~> 0.107" }
  }
  backend "local" { path = "/var/lib/iac/m190-iac.tfstate" }
}

locals {
  template_id = 100
  gateway     = "172.29.0.1"
  dns         = ["172.29.1.10"]
}

variable "pve_api_token" {
  type      = string
  sensitive = true
}

variable "vms" {
  type = map(object({
    id     = number
    node   = string
    cores  = optional(number, 2)
    memory = optional(number, 2048)
    disk   = optional(number, 32) # template disk is 32 GB, only grows
    ip     = string                   # static, /16 is added below
  }))
}

provider "proxmox" {
  endpoint  = "https://172.29.69.1:8006/"
  api_token = var.pve_api_token
  insecure  = true
}

resource "proxmox_virtual_environment_vm" "vm" {
  for_each  = var.vms
  name      = each.key
  node_name = each.value.node
  vm_id     = each.value.id

  clone {
    vm_id     = local.template_id
    node_name = "pve-01"
    full      = true
  }

  agent { enabled = true }
  memory { dedicated = each.value.memory }
  cpu {
    cores = each.value.cores
    type  = "x86-64-v3"
  }
  network_device { bridge = "vmbr0" } # PVE generates a random MAC
  disk {
    datastore_id = "ha-ceph-rbd"
    interface    = "scsi0"
    size         = each.value.disk
    discard      = "on"
    ssd          = true
  }
  initialization {
    datastore_id = "ha-ceph-rbd"
    dns {
      domain  = "fish.local"
      servers = local.dns
    }
    ip_config {
      ipv4 {
        address = "${each.value.ip}/16"
        gateway = local.gateway
      }
    }
  }
  lifecycle {
    ignore_changes = [
      node_name,                        # HA may migrate VMs
      initialization[0].user_account,   # root + SSH keys come from the template
      cpu[0].architecture,              # read from PVE, only root@pam may set it
    ]
  }
}

resource "proxmox_virtual_environment_haresource" "vm" {
  for_each    = var.vms
  resource_id = "vm:${each.value.id}"
  state       = "started"
  depends_on  = [proxmox_virtual_environment_vm.vm]
}
