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

  # The spec every ClusterIssuer of this module shares: the main one and its aliases sign with the
  # same sub-CA secret. With pki_base_url, every certificate cert-manager issues names the sub-CA's
  # revocation list and the sub-CA's own certificate, both served by maestro
  # (scripts/certificates/crl/). Fields of cert-manager v1.21.3's ClusterIssuer (kubectl explain
  # clusterissuer.spec.ca).
  issuer_spec = {
    ca = merge(
      { secretName = "${var.cluster_issuer_name}-ca" },
      var.pki_base_url == "" ? tomap({}) : tomap({
        crlDistributionPoints  = ["${var.pki_base_url}/crl/${coalesce(var.issuer_ca_name, "-")}.crl"]
        issuingCertificateURLs = ["${var.pki_base_url}/certs/${coalesce(var.issuer_ca_name, "-")}.crt"]
      }),
    )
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
    spec       = local.issuer_spec
  }

  depends_on = [kubernetes_secret_v1.issuer_ca]
}

# Other names for the same issuer, for workloads that expect a given ClusterIssuer name (lab:
# local-ca-issuer, decided by the user 2026-12-03 instead of renaming internal-ca, so the secret
# and the renewal runbook stay as they are). Each signs with the same sub-CA secret.
resource "kubernetes_manifest" "cluster_issuer_alias" {
  for_each = local.issuer_enabled ? toset(var.cluster_issuer_aliases) : toset([])

  manifest = {
    apiVersion = "cert-manager.io/v1"
    kind       = "ClusterIssuer"
    metadata   = { name = each.key }
    spec       = local.issuer_spec
  }

  depends_on = [kubernetes_secret_v1.issuer_ca]
}

# A ClusterRole per alias that allows referencing only that issuer (verb reference on
# cert-manager.io signers, as the workload's documentation gives it). Nothing is bound here: the
# workload that needs it binds its own ServiceAccount (user, 2026-12-03).
resource "kubernetes_cluster_role_v1" "issuer_referencer" {
  for_each = local.issuer_enabled ? toset(var.cluster_issuer_aliases) : toset([])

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
