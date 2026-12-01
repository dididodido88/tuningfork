# CRGS01: RKE2 cluster for the application workload (standalone or managed by Rancher Server:
# app_cluster_rancher_managed in the Ansible inventory, ansible/docs/app-cluster.md).
#   cd terraform/live/CRGS01/app-cluster && terragrunt plan
#
# Sizing per node: terraform/_envcommon/roles/rke2-app.hcl.
# Every field: terraform/modules/proxmox-vm/variables.tf.
# Applying writes ansible/inventories/CRGS01/terraform_app-cluster.yml.
#
# The host names and addresses are EXAMPLES (documentation addresses): replace them.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "os" {
  path = "${dirname(find_in_parent_folders("root.hcl"))}/_envcommon/rocky9.hcl"
  # deep: combine its terraform {} block with the one in root.hcl instead of replacing it.
  merge_strategy = "deep"
}

locals {
  role_config = read_terragrunt_config("${dirname(find_in_parent_folders("root.hcl"))}/_envcommon/roles/rke2-app.hcl").locals
  role        = local.role_config.profile

  # Scratch disk for workloads, mounted at /scratch on every node (the last data disk). Raise the
  # size whenever needed; the filesystem (ext4 or xfs) only applies when the disk is first formatted.
  scratch_size_gb = 20
  scratch_fstype  = "ext4"
  scratch_disk = merge(local.role_config.scratch_disk, {
    size_gb = local.scratch_size_gb
    fstype  = local.scratch_fstype
  })

  # Cluster size: 1 (single node) or 3 (highly available). Any other number fails the plan.
  # Going from 3 to 1 destroys nodes 02 and 03.
  server_count = 3

  # Nodes are named <name_prefix>01, 02, 03.
  name_prefix = "crgs01-rke"

  # One entry per node, in node order: its address, the Proxmox node it runs on and the storage
  # volume for its disks. With server_count = 1 only the first entry is used. Prefilled with the
  # environment's node and storage (env.hcl). Give each node its own Proxmox host, so that losing
  # one host still leaves two of the three etcd members. Changing node_name on an existing node
  # migrates it there (terraform/README.md, "Placement").
  servers = [
    { ipv4_cidr = "198.51.100.51/24", node_name = "pve01", datastore_id = "local-lvm" },
    { ipv4_cidr = "198.51.100.52/24", node_name = "pve01", datastore_id = "local-lvm" },
    { ipv4_cidr = "198.51.100.53/24", node_name = "pve01", datastore_id = "local-lvm" },
  ]
}

inputs = {
  allowed_vm_counts = [1, 3]

  vms = {
    for i in range(local.server_count) :
    format("%s%02d", local.name_prefix, i + 1) => merge(local.role, {
      ipv4_cidr    = local.servers[i].ipv4_cidr
      node_name    = local.servers[i].node_name
      datastore_id = local.servers[i].datastore_id
      # Appended last, so the slots of the other disks never move.
      data_disks = concat(local.role.data_disks, [local.scratch_disk])
    })
  }
}
