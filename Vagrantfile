# frozen_string_literal: true

# Lab for ansible-bastion-openbsd. Boxes come from scripts/build-*-box.sh.
Vagrant.configure("2") do |config|
  config.vm.synced_folder ".", "/vagrant", disabled: true
  config.ssh.shell = "/bin/ksh -l"
  config.ssh.sudo_command = "/usr/bin/doas %c"

  config.vm.define "builder" do |b|
    b.vm.box = "bastion-builder-8.0"
    b.vm.hostname = "builder"
    b.vm.network "private_network", ip: "192.168.57.10"
    b.vm.provider "libvirt" do |lv|
      # Rust builds of the recording tools want more than the defaults.
      lv.cpus = Integer(ENV.fetch("BUILDER_CPUS", "2"))
      lv.memory = Integer(ENV.fetch("BUILDER_MEMORY", "2048"))
      # sd1: scratch disk for build-inner tests
      lv.storage :file, size: "20G", bus: "virtio"
    end
  end

  # Boots the custom miniroot, which installs the outer system unattended and
  # reboots into it. Vagrant gets in as root with the lab admin key once the
  # installed sshd is up.
  config.vm.define "target", autostart: false do |t|
    t.vm.box = "bastion-target"
    t.vm.boot_timeout = 3600
    t.vm.network "private_network", ip: "192.168.57.20", auto_config: false
    t.ssh.username = "root"
    t.ssh.private_key_path = ".vagrant/lab_ed25519"
    t.ssh.insert_key = false
    t.vm.provider "libvirt" do |lv|
      lv.cpus = 2
      lv.memory = 2048
      # Hetzner Cloud disks are virtio-scsi, which OpenBSD attaches as sd0.
      lv.disk_bus = "scsi"
      lv.disk_controller_model = "virtio-scsi"
    end
  end
end
