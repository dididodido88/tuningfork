# cert-manager and trust-manager (decided by the user, 2026-11-28): the two charts and their CRDs.
# The ClusterIssuer (backed by the cluster's sub-CA) and the trust Bundle (the internal root CA in
# every namespace) are in the separate unit terraform/k8s/<ENV>/app-cluster-pki, applied after
# this one: they are custom resources, and Terraform's kubernetes_manifest checks their CRDs when
# it plans, which on a new cluster happens before this unit has installed them.
# Both charts build every image from imageRegistry/imageNamespace/<name> (chart values of v1.21.3
# and v0.26.0), so pointing those at Harbor covers all their images.

locals {
  jetstack_images = {
    imageRegistry  = local.registry
    imageNamespace = "${var.image_project}/quay.io/jetstack"
  }

  # cert-manager runs with --cluster-resource-namespace=$(POD_NAMESPACE) and trust-manager with
  # --trust-namespace=cert-manager (their deployments' arguments), so a ClusterIssuer's secret and
  # a Bundle's sources live in the release namespace (app-cluster-pki uses the same name).
  cert_manager_namespace = "cert-manager"

  trust_manager_enabled = var.cert_manager_chart_path != null && var.trust_manager_chart_path != null
}

resource "helm_release" "cert_manager" {
  count = var.cert_manager_chart_path == null ? 0 : 1

  name             = "cert-manager"
  namespace        = local.cert_manager_namespace
  create_namespace = true
  chart            = pathexpand(var.cert_manager_chart_path)
  wait             = true
  timeout          = var.helm_timeout

  values = [yamlencode(merge(local.jetstack_images, {
    # The chart leaves its CRDs out by default.
    crds = { enabled = true }
    # A ServiceMonitor for the cluster's Prometheus (monitoring.tf), which picks up every
    # ServiceMonitor: certificate expiry and renewal metrics. It needs the Prometheus Operator's
    # CRDs, so only with monitoring.
    prometheus = { servicemonitor = { enabled = local.monitoring_enabled } }
  }))]

  # The ServiceMonitor CRD comes with kube-prometheus-stack.
  depends_on = [helm_release.kube_prometheus_stack]
}

resource "helm_release" "trust_manager" {
  count = local.trust_manager_enabled ? 1 : 0

  name      = "trust-manager"
  namespace = local.cert_manager_namespace
  chart     = pathexpand(var.trust_manager_chart_path)
  wait      = true
  timeout   = var.helm_timeout

  values = [yamlencode(merge(local.jetstack_images, {
    crds           = { enabled = true }
    defaultPackage = { enabled = var.trust_manager_default_package }
  }))]

  # trust-manager's webhook gets its certificate from cert-manager.
  depends_on = [helm_release.cert_manager]
}
