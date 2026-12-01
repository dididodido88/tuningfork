# lab: support services (Keycloak and the basemap server, as Docker containers).
#   cd terraform/live/lab/support && terragrunt plan
#
# Sizing: terraform/_envcommon/roles/support.hcl. Every field: terraform/modules/proxmox-vm/variables.tf.
# Applying writes ansible/inventories/lab/terraform_support.yml.

include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "os" {
  path = "${dirname(find_in_parent_folders("root.hcl"))}/_envcommon/rocky9.hcl"
  # deep: combine its terraform {} block with the one in root.hcl instead of replacing it.
  merge_strategy = "deep"
}

locals {
  role = read_terragrunt_config("${dirname(find_in_parent_folders("root.hcl"))}/_envcommon/roles/support.hcl").locals.profile

  # Placement: the Proxmox node this VM runs on and the storage volume for its disks. Prefilled
  # with the environment's values from env.hcl; change them to put the VM on another host.
  # Changing node_name on an existing VM migrates it there (terraform/README.md, "Placement").
  node_name    = "pve4" # REPLACE
  datastore_id = "uxt-san-vol1"
}

inputs = {
  vms = {
    "pss" = merge(local.role, {
      ipv4_cidr    = "192.168.70.73/24"
      node_name    = local.node_name
      datastore_id = local.datastore_id
    })
  }
}
