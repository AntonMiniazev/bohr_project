terraform {
  required_providers {
    libvirt = {
      source  = "dmacvicar/libvirt"
      version = "= 0.9.0"
    }

    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }

  }
}

provider "libvirt" {
  uri = var.libvirt.libvirt_uri
}

resource "null_resource" "ampere_pool_path" {
  triggers = {
    pool_id = libvirt_pool.ampere_pool.id
  }

  provisioner "local-exec" {
    command = <<EOT
      sudo mkdir -p /var/lib/libvirt/images/ampere
      sudo mkdir -p /var/lib/libvirt/images/ampere/cloudinit
      sudo chown -R libvirt-qemu:kvm /var/lib/libvirt/images/ampere
      sudo chmod -R 770 /var/lib/libvirt/images/ampere

      sudo tee /etc/tmpfiles.d/terraform-libvirt-cloudinit.conf > /dev/null <<'EOF'
L /tmp/terraform-provider-libvirt-cloudinit - - - - /var/lib/libvirt/images/ampere/cloudinit
EOF
    EOT
  }
}


resource "null_resource" "cloudinit_tmp_cleanup" {
  triggers = {
    cloudinit_path = "/tmp/terraform-provider-libvirt-cloudinit"
  }

  lifecycle {
    # Cleanup runs during initial provisioning. Re-running it is not a reason
    # to modify an established VM fleet.
    ignore_changes = [triggers]
  }

  provisioner "local-exec" {
    command = <<EOT
      if [ -d /tmp/terraform-provider-libvirt-cloudinit ] && [ ! -L /tmp/terraform-provider-libvirt-cloudinit ]; then
        sudo rm -rf /tmp/terraform-provider-libvirt-cloudinit
      fi
      sudo systemd-tmpfiles --create /etc/tmpfiles.d/terraform-libvirt-cloudinit.conf
    EOT
  }
}

resource "libvirt_network" "ampere_net" {
  name      = "ampere-net"
  mode      = "nat"
  autostart = true
  bridge    = "virbr10"

  ips = [{
    address = "192.168.11.1"
    prefix  = 24

    dhcp = {
      ranges = [{
        start = var.network.dchp_addresses_range.dhcp_start
        end   = var.network.dchp_addresses_range.dhcp_end
      }]
      hosts = concat(
        [
          {
            mac  = var.fleet.control_plane.mac
            ip   = var.fleet.control_plane.ip
            name = var.fleet.control_plane.hostname
          }
        ],
        [
          for hostname, node in var.fleet.worker_nodes : {
            mac  = node.mac
            ip   = node.ip
            name = hostname
          }
        ]
      )
    }
  }]
}

resource "libvirt_pool" "ampere_pool" {
  name = "ampere-pool"
  type = "dir"
  target = {
    path = "/var/lib/libvirt/images/ampere"
  }
}

resource "libvirt_volume" "ubuntu_base" {
  name   = "${var.identity.project_name}-ubuntu-base.qcow2"
  pool   = libvirt_pool.ampere_pool.name
  format = "qcow2"

  create = {
    content = {
      # Prefer local path; fall back to URL if left blank
      url = var.image.base_image_path != "" ? var.image.base_image_path : var.image.base_image_url
    }
  }
}

locals {
  kubeadm_init_raw = templatefile(
    "${path.module}/templates/kubeadm/kubeadm-init.yaml.tpl",
    {
      control_plane = var.fleet.control_plane
      packages      = var.packages
    }
  )

  bootstrap_init_script = templatefile(
    "${path.module}/templates/bootstrap/bootstrap-init.sh.tpl",
    {
      identity = var.identity
      network  = var.network
    }
  )

  bootstrap_master_script = templatefile(
    "${path.module}/templates/bootstrap/bootstrap-k8s.sh.tpl",
    {
      identity      = var.identity
      control_plane = var.fleet.control_plane
      packages      = var.packages
    }
  )

  bootstrap_addons_script = templatefile(
    "${path.module}/templates/bootstrap/bootstrap-addons.sh.tpl",
    {
      packages      = var.packages
      identity      = var.identity
      addons        = var.addons
      control_plane = var.fleet.control_plane
      network       = var.network
    }
  )

  control_plane_network_config = templatefile(
    "${path.module}/templates/bootstrap/netplan.yaml.tpl",
    {
      network = var.network
      ip      = var.fleet.control_plane.ip
    }
  )

  worker_network_config = {
    for name, cfg in var.fleet.worker_nodes :
    name => templatefile("${path.module}/templates/bootstrap/netplan.yaml.tpl", {
      network = var.network
      ip      = cfg.ip

    })
  }


  local_path_configmap_yaml           = indent(6, file("${path.module}/templates/bootstrap/k8s/local-path-configmap.yaml.tpl"))
  local_path_shared_storageclass_yaml = indent(6, file("${path.module}/templates/bootstrap/k8s/local-path-shared-storageclass.yaml.tpl"))
  kubeadm_init_indented               = indent(6, local.kubeadm_init_raw)
  bootstrap_init_script_indented      = indent(6, local.bootstrap_init_script)
  bootstrap_master_script_indented    = indent(6, local.bootstrap_master_script)
  bootstrap_addons_script_indented    = indent(6, local.bootstrap_addons_script)
  worker_user_data = {
    for name, cfg in var.fleet.worker_nodes :
    name => templatefile("${path.module}/templates/cloud-init/worker.tpl", {
      hostname      = name
      ssh           = var.ssh
      network       = var.network
      control_plane = var.fleet.control_plane
      join          = var.join
      registry      = var.registry
      identity      = var.identity
      packages      = var.packages
    })
  }

}

locals {
  cloudinit_cp = templatefile(
    "${path.module}/templates/cloud-init/control-plane.tpl",
    {
      control_plane                           = var.fleet.control_plane
      ssh                                     = var.ssh
      join                                    = var.join
      registry                                = var.registry
      identity                                = var.identity
      kubeadm_init_indented                   = local.kubeadm_init_indented
      bootstrap_init_script_indented          = local.bootstrap_init_script_indented
      bootstrap_master_script_indented        = local.bootstrap_master_script_indented
      bootstrap_addons_script_indented        = local.bootstrap_addons_script_indented
      local_path_configmap_indented           = local.local_path_configmap_yaml
      local_path_shared_storageclass_indented = local.local_path_shared_storageclass_yaml
    }
  )
}

locals {

}

resource "libvirt_volume" "control_plane_disk" {
  depends_on = [null_resource.ampere_pool_path]
  name       = "${var.fleet.control_plane.hostname}.qcow2"
  pool       = libvirt_pool.ampere_pool.name
  format     = "qcow2"
  capacity   = var.fleet.control_plane.disk_gb * 1024 * 1024 * 1024

  backing_store = {
    path   = libvirt_volume.ubuntu_base.path
    format = "qcow2"
  }
}

resource "libvirt_cloudinit_disk" "control_plane_seed" {
  depends_on     = [null_resource.cloudinit_tmp_cleanup]
  name           = "${var.fleet.control_plane.hostname}-seed.iso"
  user_data      = local.cloudinit_cp
  network_config = local.control_plane_network_config

  meta_data = yamlencode({
    "instance-id"    = var.fleet.control_plane.hostname
    "local-hostname" = var.fleet.control_plane.hostname
  })

  lifecycle {
    # Cloud-Init seed data is consumed on first boot. Replacing an attached
    # seed cannot upgrade the running node and needlessly changes the domain.
    ignore_changes = [user_data, network_config, meta_data]
  }
}


resource "null_resource" "cloudinit_persist" {
  triggers = {
    control_plane = libvirt_cloudinit_disk.control_plane_seed.id
    workers       = join(",", [for disk in libvirt_cloudinit_disk.worker_seed : disk.id])
  }

  provisioner "local-exec" {
    command = <<EOT
      sudo mkdir -p /var/lib/libvirt/images/ampere/cloudinit
      if [ -d /tmp/terraform-provider-libvirt-cloudinit ] && [ ! -L /tmp/terraform-provider-libvirt-cloudinit ]; then
        sudo cp -a /tmp/terraform-provider-libvirt-cloudinit/. /var/lib/libvirt/images/ampere/cloudinit/
        sudo rm -rf /tmp/terraform-provider-libvirt-cloudinit
      fi
      sudo systemd-tmpfiles --create /etc/tmpfiles.d/terraform-libvirt-cloudinit.conf
    EOT
  }
}

resource "libvirt_domain" "control_plane" {
  name      = var.fleet.control_plane.hostname
  memory    = var.fleet.control_plane.memory
  unit      = "MiB"
  vcpu      = var.fleet.control_plane.vcpu
  cpu       = var.fleet.control_plane.cpu_mode == null ? null : { mode = var.fleet.control_plane.cpu_mode }
  type      = "kvm"
  running   = true
  autostart = true
  features  = { acpi = true }

  os = {
    type         = "hvm"
    arch         = "x86_64"
    boot_devices = ["hd"]
  }

  devices = {
    disks = [
      {
        device = "disk"
        target = { dev = "vda", bus = "virtio" }
        source = {
          pool   = libvirt_pool.ampere_pool.name
          volume = libvirt_volume.control_plane_disk.name
        }
      },
      {
        device = "cdrom"
        target = { dev = "sda", bus = "sata" }
        source = {
          file = libvirt_cloudinit_disk.control_plane_seed.path
        }
      }
    ]
    interfaces = [
      {
        type   = "network"
        model  = "virtio"
        source = { network = libvirt_network.ampere_net.name }
      }
    ]
  }
}

resource "null_resource" "wait_for_control_plane" {
  depends_on = [libvirt_domain.control_plane]

  provisioner "local-exec" {
    command = <<EOT
      set -eu

      CONTROL_PLANE_HOSTNAME="${var.fleet.control_plane.hostname}" \
      CONTROL_PLANE_USER="${var.ssh.control_plane_ssh_user}" \
      KNOWN_HOSTS_PATH="${var.ssh.ssh_known_hosts_path}" \
      PROJECT_NAME="${var.identity.project_name}" \
      bash "${path.module}/scripts/wait_for_control_plane.sh"
    EOT
  }
}

resource "libvirt_volume" "worker_disk" {
  for_each   = var.fleet.worker_nodes
  depends_on = [null_resource.ampere_pool_path]
  name       = "${each.key}.qcow2"
  pool       = libvirt_pool.ampere_pool.name
  format     = "qcow2"
  capacity   = each.value.disk_gb * 1024 * 1024 * 1024

  backing_store = {
    path   = libvirt_volume.ubuntu_base.path
    format = "qcow2"
  }
}

resource "libvirt_cloudinit_disk" "worker_seed" {
  depends_on = [null_resource.cloudinit_tmp_cleanup]
  for_each   = var.fleet.worker_nodes

  name           = "${each.key}-seed.iso"
  user_data      = local.worker_user_data[each.key]
  network_config = local.worker_network_config[each.key]

  meta_data = yamlencode({
    "instance-id"    = each.key
    "local-hostname" = each.key
  })

  lifecycle {
    # Keep existing seed disks stable; newly created workers still receive the
    # current templates during their initial provisioning.
    ignore_changes = [user_data, network_config, meta_data]
  }
}

resource "libvirt_domain" "worker" {
  for_each = var.fleet.worker_nodes

  name      = each.key
  memory    = each.value.memory
  unit      = "MiB"
  vcpu      = each.value.vcpu
  cpu       = each.value.cpu_mode == null ? null : { mode = each.value.cpu_mode }
  type      = "kvm"
  running   = true
  autostart = true
  features  = { acpi = true }

  os = {
    type         = "hvm"
    arch         = "x86_64"
    boot_devices = ["hd"]
  }

  devices = {
    disks = [
      {
        device = "disk"
        target = { dev = "vda", bus = "virtio" }
        source = {
          pool   = libvirt_pool.ampere_pool.name
          volume = libvirt_volume.worker_disk[each.key].name
        }
      },
      {
        device = "cdrom"
        target = { dev = "sda", bus = "sata" }
        source = {
          file = libvirt_cloudinit_disk.worker_seed[each.key].path
        }
      }
    ]
    interfaces = [
      {
        type   = "network"
        model  = "virtio"
        source = { network = libvirt_network.ampere_net.name }
        mac    = lower(each.value.mac)
      }
    ]
  }
  depends_on = [null_resource.wait_for_control_plane]
}

resource "null_resource" "wait_for_workers" {
  depends_on = [libvirt_domain.worker]

  provisioner "local-exec" {
    command = <<EOT
      set -eu

      CONTROL_PLANE_HOSTNAME="${var.fleet.control_plane.hostname}" \
      CONTROL_PLANE_USER="${var.ssh.control_plane_ssh_user}" \
      KNOWN_HOSTS_PATH="${var.ssh.ssh_known_hosts_path}" \
      WORKER_NODES="${join(" ", keys(var.fleet.worker_nodes))}" \
      bash "${path.module}/scripts/wait_for_workers.sh"
    EOT
  }
}
