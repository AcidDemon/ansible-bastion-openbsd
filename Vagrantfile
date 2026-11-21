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
      lv.cpus = 2
      lv.memory = 2048
      # sd1: scratch disk for build-inner tests
      lv.storage :file, size: "20G", bus: "virtio"
    end
  end
end
