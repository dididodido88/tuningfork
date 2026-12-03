# Outputs of the module, shown by `terragrunt output` in terraform/k8s/<ENV>/app-cluster-pki.
output "cluster_issuer" {
  description = "Name of the ClusterIssuer backed by the cluster's sub-CA, or null."
  value       = one(kubernetes_manifest.cluster_issuer[*].manifest.metadata.name)
}

output "issuer_crl_url" {
  description = "Revocation list the ClusterIssuer's certificates name, or null."
  value       = local.issuer_enabled && var.pki_base_url != "" ? "${var.pki_base_url}/crl/${coalesce(var.issuer_ca_name, "-")}.crl" : null
}

output "trust_bundle" {
  description = "ConfigMap (name and key) holding the internal root CA in every namespace, or null."
  value       = var.trust_bundle_enabled ? { name = var.trust_bundle_name, key = var.trust_bundle_key } : null
}

output "certificate_duration" {
  description = "Lifetime every Certificate on this cluster sets in spec.duration (and every Ingress in cert-manager.io/duration)."
  value       = var.certificate_duration
}

output "cluster_issuer_aliases" {
  description = "Other ClusterIssuers signing with the same sub-CA, each with its referencer ClusterRole."
  value = {
    for name, issuer in kubernetes_manifest.cluster_issuer_alias :
    name => kubernetes_cluster_role_v1.issuer_referencer[name].metadata[0].name
  }
}
