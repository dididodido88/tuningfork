# CRGS01: logging and observability VM (the SIEM: Wazuh, Prometheus, Grafana, log collectors).
#   cd terraform/live/CRGS01/siem && terragrunt plan
#
# Sizing: terraform/_envcommon/roles/siem.hcl. Every field: terraform/modules/proxmox-vm/variables.tf.
# Applying writes ansible/inventories/CRGS01/terraform_siem.yml.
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
  role = read_terragrunt_config("${dirname(find_in_parent_folders("root.hcl"))}/_envcommon/roles/siem.hcl").locals.profile

  # Placement: the Proxmox node this VM runs on and the storage volume for its disks. Prefilled
  # with the environment's values from env.hcl; change them to put the VM on another host.
  # Changing node_name on an existing VM migrates it there (terraform/README.md, "Placement").
  node_name    = "pve01"
  datastore_id = "local-lvm"
}

inputs = {
  vms = {
    "crgs01-siem01" = merge(local.role, {
      ipv4_cidr    = "198.51.100.14/24"
      node_name    = local.node_name
      datastore_id = local.datastore_id

      # Production sizes (ansible/docs/siem.md), replacing the lab sizes of the role profile.
      # Same disks in the same order as the profile; keep it that way.
      data_disks = [
        { size_gb = 10, mount = "/var/log", fstype = "ext4" },
        { size_gb = 20, mount = "/var/log/audit", fstype = "ext4" },
        { size_gb = 300, mount = "/var/lib/wazuh-indexer", fstype = "xfs" },
        { size_gb = 100, mount = "/var/ossec", fstype = "xfs" },
        { size_gb = 100, mount = "/var/lib/prometheus", fstype = "xfs" },
        { size_gb = 50, mount = "/var/log/remote", fstype = "xfs" },
        { size_gb = 20, mount = "/var/cache/tuningfork", fstype = "xfs" },
      ]
    })
  }
}
