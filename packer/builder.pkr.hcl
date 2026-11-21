packer {
  required_plugins {
    qemu = {
      version = ">= 1.0.0"
      source  = "github.com/hashicorp/qemu"
    }
  }
}

variable "mirror" {
  type    = string
  default = "https://cdn.openbsd.org/pub/OpenBSD/8.0/amd64"
}

variable "output_directory" {
  type    = string
  default = "../.packer/builder"
}

source "qemu" "builder" {
  vm_name          = "builder.qcow2"
  iso_url          = "${var.mirror}/install80.iso"
  iso_checksum     = "file:${var.mirror}/SHA256"
  output_directory = var.output_directory
  http_directory   = "http"

  disk_size      = "12G"
  memory         = 2048
  cpus           = 2
  accelerator    = "kvm"
  disk_interface = "virtio"
  net_device     = "virtio-net"
  format         = "qcow2"

  headless         = true
  vnc_bind_address = "127.0.0.1"

  # (A)utoinstall, then the response file served by Packer.
  boot_wait = "45s"
  boot_command = [
    "A<enter><wait40>",
    "http://{{ .HTTPIP }}:{{ .HTTPPort }}/builder-install.conf<enter>",
  ]

  ssh_username           = "root"
  ssh_password           = "vagrant"
  ssh_timeout            = "45m"
  ssh_handshake_attempts = 200
  shutdown_command       = "/sbin/halt -p"
}

build {
  sources = ["source.qemu.builder"]

  provisioner "shell" {
    inline = [
      "echo 'https://cdn.openbsd.org/pub/OpenBSD' > /etc/installurl",
      "pkg_add -I python%3",
      "syspatch || true",
      "printf '%s\\n' 'permit nopass keepenv vagrant as root' > /etc/doas.conf",
      "chmod 0600 /etc/doas.conf",
      "sed -i '/^PermitRootLogin/d' /etc/ssh/sshd_config",
      "printf '%s\\n' 'PermitRootLogin no' >> /etc/ssh/sshd_config",
    ]
  }

  provisioner "shell" {
    inline = [
      "rm -rf /tmp/* /var/tmp/*",
      "dd if=/dev/zero of=/EMPTY bs=1m || true",
      "rm -f /EMPTY",
      "sync",
    ]
  }
}
