# Bastion host: manages every Kubernetes cluster with kubectl, helm and k9s, and builds, pulls and
# pushes images with Docker CE. Ansible: roles/kubectl and roles/k8s_bastion, group k8s_bastions.
#
# No CPU or memory was specified: 2 cores and 4 GB are enough for client tools.
#
# Data disks become scsi1, scsi2, ... in this order: append new disks at the end, because removing
# or reordering changes the slot numbers of the disks after it.

locals {
  profile = {
    cores          = 2
    memory_mb      = 4096
    ansible_groups = ["k8s_bastions"]
    tags           = ["bastion"]

    data_disks = [
      { size_gb = 10, mount = "/var/log", fstype = "ext4" },
      { size_gb = 10, mount = "/var/log/audit", fstype = "ext4" },
      # Docker's images and their layers (containerd.io), as on the registry. Without it they
      # fill /var.
      { size_gb = 100, mount = "/var/lib/containerd", fstype = "xfs" },
    ]
  }
}
