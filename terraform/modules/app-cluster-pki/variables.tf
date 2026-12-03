# --- From k8s/root.hcl --------------------------------------------------------------------

variable "env_name" {
  description = "Environment name (lab, CRGS00, ...). Builds the default kubeconfig path."
  type        = string
}

# --- Cluster access and the certificate tree ------------------------------------------------

variable "kubeconfig_path" {
  description = "Admin kubeconfig of the application cluster, written on the control node by the Ansible play rke2_app.yml after the first node joined. Default: ~/.kube/<env_name>-app-cluster.yaml."
  type        = string
  default     = null
}

variable "certificate_dir" {
  description = "This environment's folder in the certificate tree on the control node, e.g. /srv/security/certificates/files/lab.local. Read: ca/ca.cert.pem (the internal root CA, the bundle's source) and <issuer_ca_name>/ (the sub-CA)."
  type        = string
}

# --- Issuer and trust bundle ---------------------------------------------------------------

variable "issuer_ca_name" {
  description = "Name of the cluster's sub-CA made by scripts/certificates/subCA/init-sub-ca.sh (its SUBCA_NAME): certificate_dir/<name>/<name>.fullchain.crt and <name>.key. null: no ClusterIssuer (and no secret)."
  type        = string
  default     = null
}

variable "pki_base_url" {
  description = "Where maestro serves the PKI's revocation lists and CA certificates, e.g. http://pki.lab.local (scripts/certificates/crl/). Every certificate the ClusterIssuer issues then carries <url>/crl/<issuer_ca_name>.crl (CRL distribution point) and <url>/certs/<issuer_ca_name>.crt (issuing certificate). Empty: neither."
  type        = string
  default     = ""

  validation {
    condition     = can(regex("^(https?://[A-Za-z0-9.-]+(:[0-9]+)?)?$", var.pki_base_url))
    error_message = "pki_base_url is empty or a scheme and host without a path or trailing slash, e.g. http://pki.lab.local."
  }
}

variable "cluster_issuer_name" {
  description = "Name of the ClusterIssuer (type CA) backed by the sub-CA. Its secret is <name>-ca in the cert-manager namespace."
  type        = string
  default     = "internal-ca"
}

variable "extra_cluster_issuers" {
  description = "More ClusterIssuers of type CA, for workloads that expect a given name: issuer name => sub-CA (its folder under certificate_dir, made by scripts/certificates/subCA/init-sub-ca.sh with that SUBCA_NAME). Each gets its own secret <name>-ca in the cert-manager namespace, its sub-CA's revocation list and certificate addresses, and a ClusterRole cert-manager-referencer:<name> allowing the verb reference on that signer only (nothing is bound to it). Names must differ from cluster_issuer_name."
  type        = map(string)
  default     = {}
}

variable "trust_bundle_name" {
  description = "Name of trust-manager's Bundle, and of the ConfigMap it writes into every namespace with the internal root CA. Its source ConfigMap is <name>-source in the cert-manager namespace."
  type        = string
  default     = "internal-ca-bundle"
}

variable "trust_bundle_key" {
  description = "Key of the root CA in each namespace's trust ConfigMap."
  type        = string
  default     = "ca.crt"
}

variable "certificate_duration" {
  description = "Lifetime of the certificates cert-manager issues to pods (decided by the user: 7 years). cert-manager has no cluster-wide default, so every Certificate sets spec.duration to this, and every Ingress the annotation cert-manager.io/duration (module README). Hours, as cert-manager writes durations."
  type        = string
  default     = "61320h"

  validation {
    condition     = can(regex("^[0-9]+h$", var.certificate_duration))
    error_message = "certificate_duration is a number of hours, e.g. 61320h (7 years)."
  }
}

variable "trust_bundle_enabled" {
  description = "Create the trust Bundle (the internal root CA in every namespace). Needs trust-manager, installed by app-cluster-config while its trust_manager_chart_path is set."
  type        = bool
  default     = true
}
