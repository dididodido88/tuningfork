# The application cluster's PKI objects, after terraform/k8s/<ENV>/app-cluster-config has installed
# cert-manager and trust-manager (decided by the user, 2026-11-28; split into this unit 2026-12-02):
#   - cert-manager signs with a ClusterIssuer of type CA, backed by the cluster's own subordinate
#     CA (scripts/certificates/subCA/init-sub-ca.sh), never the root's key. The sub-CA is
#     name-constrained to the environment's domains and can sign leaf certificates only.
#   - trust-manager copies the internal root CA (public certificate only) into every namespace as
#     a ConfigMap, so pods can trust Harbor, Rancher, the NAS, AD and each other.
#   - Certificates for pods are valid for certificate_duration (7 years). cert-manager has no
#     cluster-wide default (v1.21.3: no controller flag), so each Certificate sets spec.duration
#     and each Ingress the annotation cert-manager.io/duration (module README).
#
# A unit of its own because the ClusterIssuer and the Bundle are custom resources: Terraform's
# kubernetes_manifest checks their CRDs while it plans, so they must already be installed. In one
# unit with the charts, a new cluster could not be planned at all.

locals {
  kubeconfig = pathexpand(coalesce(var.kubeconfig_path, "~/.kube/${var.env_name}-app-cluster.yaml"))

  # The release namespace of cert-manager and trust-manager in app-cluster-config. cert-manager
  # runs with --cluster-resource-namespace=$(POD_NAMESPACE) and trust-manager with
  # --trust-namespace=cert-manager, so a ClusterIssuer's secret and a Bundle's sources live there.
  cert_manager_namespace = "cert-manager"

  root_ca_file = "${var.certificate_dir}/ca/ca.cert.pem"
  issuer_dir   = var.issuer_ca_name == null ? null : "${var.certificate_dir}/${var.issuer_ca_name}"

  issuer_enabled = var.issuer_ca_name != null

  # Every ClusterIssuer of this module and the sub-CA behind it: the main one (cluster_issuer_name,
  # issuer_ca_name) and each of extra_cluster_issuers. Each signs with its own secret <name>-ca.
  issuers = merge(
    local.issuer_enabled ? { (var.cluster_issuer_name) = var.issuer_ca_name } : {},
    var.extra_cluster_issuers,
  )

  # With pki_base_url, every certificate cert-manager issues names its sub-CA's revocation list and
  # the sub-CA's own certificate, both served by maestro (scripts/certificates/crl/). Fields of
  # cert-manager v1.21.3's ClusterIssuer (kubectl explain clusterissuer.spec.ca).
  issuer_specs = {
    for name, ca in local.issuers : name => {
      ca = merge(
        { secretName = "${name}-ca" },
        var.pki_base_url == "" ? tomap({}) : tomap({
          crlDistributionPoints  = ["${var.pki_base_url}/crl/${ca}.crl"]
          issuingCertificateURLs = ["${var.pki_base_url}/certs/${ca}.crt"]
        }),
      )
    }
  }
}

# --- Issuer: the cluster's sub-CA -----------------------------------------------------------
# tls.crt is the sub-CA followed by the root (the script's fullchain), so every certificate
# cert-manager issues carries the full chain and its ca.crt is the root. The key is unencrypted
# (cert-manager needs it so) and lands in this unit's local state, like Traefik's key in
# rancher-config: keep terraform/state/ as protected as the vault.
resource "kubernetes_secret_v1" "issuer_ca" {
  count = local.issuer_enabled ? 1 : 0

  metadata {
    name      = "${var.cluster_issuer_name}-ca"
    namespace = local.cert_manager_namespace
  }
  type = "kubernetes.io/tls"
  # try(): a missing file is reported by the precondition below, with what to do about it.
  data = {
    "tls.crt" = try(file("${local.issuer_dir}/${var.issuer_ca_name}.fullchain.crt"), "")
    "tls.key" = try(file("${local.issuer_dir}/${var.issuer_ca_name}.key"), "")
  }

  lifecycle {
    precondition {
      condition = alltrue([
        for f in ["fullchain.crt", "key"] : fileexists("${local.issuer_dir}/${var.issuer_ca_name}.${f}")
      ])
      error_message = "The sub-CA's files aren't in certificate_dir/<issuer_ca_name>/. Run scripts/certificates/subCA/init-sub-ca.sh first (SUBCA_NAME = issuer_ca_name)."
    }
    # Rancher adds the namespace's project to secrets as this annotation.
    ignore_changes = [metadata[0].annotations["field.cattle.io/projectId"]]
  }
}

resource "kubernetes_manifest" "cluster_issuer" {
  count = local.issuer_enabled ? 1 : 0

  manifest = {
    apiVersion = "cert-manager.io/v1"
    kind       = "ClusterIssuer"
    metadata   = { name = var.cluster_issuer_name }
    spec       = local.issuer_specs[var.cluster_issuer_name]
  }

  depends_on = [kubernetes_secret_v1.issuer_ca]
}

# --- Extra issuers, each on its own sub-CA (extra_cluster_issuers) ----------------------------
# For workloads that expect a given ClusterIssuer name. Lab: local-ca-issuer on
# app-cluster-local-ca, a sub-CA without name constraints or key-usage limits (decided by the user
# 2026-12-03: the workload's names are outside app-cluster-ca's permitted domains). Same layout
# as the main issuer: the secret <name>-ca holds the sub-CA's fullchain and key.
resource "kubernetes_secret_v1" "extra_issuer_ca" {
  for_each = var.extra_cluster_issuers

  metadata {
    name      = "${each.key}-ca"
    namespace = local.cert_manager_namespace
  }
  type = "kubernetes.io/tls"
  data = {
    "tls.crt" = try(file("${var.certificate_dir}/${each.value}/${each.value}.fullchain.crt"), "")
    "tls.key" = try(file("${var.certificate_dir}/${each.value}/${each.value}.key"), "")
  }

  lifecycle {
    precondition {
      condition = alltrue([
        for f in ["fullchain.crt", "key"] : fileexists("${var.certificate_dir}/${each.value}/${each.value}.${f}")
      ])
      error_message = "The sub-CA's files aren't in certificate_dir/<sub-CA>/ for an entry of extra_cluster_issuers. Run scripts/certificates/subCA/init-sub-ca.sh first (SUBCA_NAME = the entry's value)."
    }
    ignore_changes = [metadata[0].annotations["field.cattle.io/projectId"]]
  }
}

resource "kubernetes_manifest" "cluster_issuer_alias" {
  for_each = var.extra_cluster_issuers

  manifest = {
    apiVersion = "cert-manager.io/v1"
    kind       = "ClusterIssuer"
    metadata   = { name = each.key }
    spec       = local.issuer_specs[each.key]
  }

  depends_on = [kubernetes_secret_v1.extra_issuer_ca]
}

# A ClusterRole per extra issuer that allows referencing only that issuer (verb reference on
# cert-manager.io signers, as the workload's documentation gives it). Nothing is bound here: the
# workload that needs it binds its own ServiceAccount (user, 2026-12-03).
resource "kubernetes_cluster_role_v1" "issuer_referencer" {
  for_each = var.extra_cluster_issuers

  metadata {
    name = "cert-manager-referencer:${each.key}"
  }

  rule {
    api_groups     = ["cert-manager.io"]
    resources      = ["signers"]
    verbs          = ["reference"]
    resource_names = [each.key]
  }
}

# --- Trust: the root CA in every namespace ----------------------------------------------------
# The source holds only the root (servers send their intermediates in their chains); public CAs
# stay out (useDefaultCAs not set; trust-manager's default package off in app-cluster-config).
# With no namespaceSelector, trust-manager writes the ConfigMap <trust_bundle_name> into every
# namespace, new ones included.
resource "kubernetes_config_map_v1" "root_ca" {
  count = var.trust_bundle_enabled ? 1 : 0

  metadata {
    name      = "${var.trust_bundle_name}-source"
    namespace = local.cert_manager_namespace
  }
  data = {
    "ca.crt" = file(local.root_ca_file)
  }

  lifecycle {
    ignore_changes = [metadata[0].annotations["field.cattle.io/projectId"]]
  }
}

resource "kubernetes_manifest" "trust_bundle" {
  count = var.trust_bundle_enabled ? 1 : 0

  # Bundle trust.cert-manager.io/v1alpha1: the only version trust-manager v0.26.0 serves.
  manifest = {
    apiVersion = "trust.cert-manager.io/v1alpha1"
    kind       = "Bundle"
    metadata   = { name = var.trust_bundle_name }
    spec = {
      sources = [{
        configMap = {
          name = kubernetes_config_map_v1.root_ca[0].metadata[0].name
          key  = "ca.crt"
        }
      }]
      target = {
        configMap = { key = var.trust_bundle_key }
      }
    }
  }
}
