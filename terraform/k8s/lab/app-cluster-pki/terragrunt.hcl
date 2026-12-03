# lab: the application cluster's PKI objects (step 6 of an environment build, README.md, after
# ../app-cluster-config): cert-manager's ClusterIssuer internal-ca, backed by the cluster's sub-CA,
# and trust-manager's Bundle, which puts the internal root CA into every namespace. A unit of its
# own because both are custom resources whose CRDs app-cluster-config installs: Terraform checks
# them while it plans. Applied by hand; nothing is typed:
#   cd terraform/k8s/lab/app-cluster-pki && terragrunt init && terragrunt apply
#
# The sub-CA must exist first, made on maestro by
#   cd /srv/tuningfork/scripts/certificates/subCA && DOMAIN_NAME=lab.local ./init-sub-ca.sh
# (certificate_dir/app-cluster-ca/). Renewal: ansible/docs/cert-manager-sub-ca-renewal.md.
#
# Every field: terraform/modules/app-cluster-pki/variables.tf.

include "root" {
  path = find_in_parent_folders("root.hcl")
  # deep: combine the terraform {} block below with the one in k8s/root.hcl.
  merge_strategy = "deep"
}

terraform {
  source = "${dirname(find_in_parent_folders("root.hcl"))}/../modules/app-cluster-pki"
}

# cert-manager, trust-manager and their CRDs must be installed first.
dependencies {
  paths = ["../app-cluster-config"]
}

inputs = {
  # certificates_env_dir of this environment in the Ansible inventory (reads ca/ca.cert.pem and
  # the sub-CA's folder).
  certificate_dir = "/srv/security/certificates/files/lab.local"

  # ClusterIssuer internal-ca, backed by the sub-CA in certificate_dir/app-cluster-ca/.
  # trust-manager puts the root CA into every namespace as the ConfigMap internal-ca-bundle
  # (key ca.crt). Pods' certificates: 7 years (certificate_duration).
  issuer_ca_name = "app-cluster-ca"
  # Revocation: each certificate names http://pki.lab.local/crl/<issuer_ca_name>.crl, which maestro
  # serves and rebuilds daily (scripts/certificates/crl/).
  pki_base_url = "http://pki.lab.local"

  # ClusterIssuer local-ca-issuer, for a workload that expects that name, on its own sub-CA
  # app-cluster-local-ca (certificate_dir/app-cluster-local-ca/), made WITHOUT name constraints or
  # key-usage limits (PERMITTED_DNS=none SUBCA_EKU=none): the workload's names are outside
  # app-cluster-ca's permitted domains (decided by the user, 2026-12-03). Also the ClusterRole
  # cert-manager-referencer:local-ca-issuer, which the workload binds to its own ServiceAccount.
  extra_cluster_issuers = {
    "local-ca-issuer" = "app-cluster-local-ca"
  }

  # Defaults, shown for reference:
  #   kubeconfig_path      = "~/.kube/lab-app-cluster.yaml"
  #   cluster_issuer_name  = "internal-ca"
  #   trust_bundle_enabled = true
  #   trust_bundle_name    = "internal-ca-bundle"
  #   trust_bundle_key     = "ca.crt"
  #   certificate_duration = "61320h"
}
