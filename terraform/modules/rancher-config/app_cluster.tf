# The application cluster, `app`, defined in Rancher as a custom cluster: Rancher installs
# and manages RKE2 on each node once the node runs the cluster's registration command. Defining it
# joins no node; the app nodes are reinstalled without the standalone RKE2 and registered in a later
# phase (ansible/docs/app-cluster.md, section 6). Its settings follow the standalone cluster built
# by roles/rke2_server: same RKE2 version, Canal, networks, SELinux, etcd snapshots and registry.

locals {
  app_cluster_hostname = coalesce(var.app_cluster_hostname, "${var.app_cluster_name}.${var.dns_domain}")

  # Values for RKE2's rke2-traefik chart (40.1.x, Traefik 3.7), each part only when its setting is
  # on (merge() skips the nulls). Rancher writes them into the HelmChartConfig kube-system/rke2-traefik.
  #   - tlsStore: the application cluster's certificate as Traefik's default (app_cluster_certificate_name).
  #   - Gateway API (app_cluster_gateway_enabled, decided by the user 2026-12-04): Traefik's
  #     kubernetesGateway provider, the chart's GatewayClass and one shared Gateway in kube-system.
  #     Its listener websecure (port 8443, Traefik's websecure entry point behind 443) terminates
  #     HTTPS with the same certificate and takes HTTPRoutes from every namespace. The chart's
  #     listener web (8000) stays as the chart sets it, open to kube-system's routes only. The
  #     Ingress provider stays on, so Ingresses keep working during the move.
  app_traefik_values = merge(
    var.app_cluster_certificate_name == null ? null : {
      tlsStore = { default = { defaultCertificate = { secretName = "tls-default-certificate" } } }
    },
    var.app_cluster_gateway_enabled ? {
      providers = { kubernetesGateway = { enabled = true } }
      gateway = {
        name = var.app_cluster_gateway_name
        listeners = {
          websecure = {
            port            = 8443
            protocol        = "HTTPS"
            namespacePolicy = { from = "All" }
            certificateRefs = [{ name = "tls-default-certificate" }]
          }
        }
      }
    } : null,
  )
}

# Harbor login for the nodes: Rancher writes it into each node's registries.yaml. The project
# rancher is private.
resource "rancher2_secret_v2" "app_registry_auth" {
  count = var.app_cluster_enabled ? 1 : 0

  cluster_id = "local"
  namespace  = "fleet-default"
  name       = "${var.app_cluster_name}-registry-auth"
  type       = "kubernetes.io/basic-auth"
  data = {
    username = var.registry_username
    password = var.harbor_k8s_pull_secret
  }

  lifecycle {
    precondition {
      condition     = var.harbor_k8s_pull_secret != null
      error_message = "The application cluster needs TF_VAR_harbor_k8s_pull_secret (vault_harbor_robot_secrets['k8s-pull'])."
    }
  }
}

resource "rancher2_cluster_v2" "app" {
  count = var.app_cluster_enabled ? 1 : 0

  name               = var.app_cluster_name
  kubernetes_version = var.app_cluster_kubernetes_version

  # Authorized Cluster Endpoint: Rancher's kubeconfig also gets a direct context to the cluster's
  # API through lb-app, which keeps working while Rancher is down.
  local_auth_endpoint {
    enabled  = true
    fqdn     = "${local.app_cluster_hostname}:6443"
    # The cluster's own RKE2 server CA: lb-app passes TLS through, so this is what the API server's
    # certificate chains to. Unknown until the first node joins (app_cluster_ace_ca_file).
    ca_certs = var.app_cluster_ace_ca_file == null ? null : file(pathexpand(var.app_cluster_ace_ca_file))
  }

  rke_config {
    # RKE2 settings on every node, as in roles/rke2_server/templates/config.yaml.j2. Images come
    # from Harbor through Rancher's systemDefaultRegistry.
    machine_global_config = yamlencode({
      cni            = "canal"
      selinux        = true
      "cluster-cidr" = var.app_cluster_cidr
      "service-cidr" = var.app_service_cidr
      "tls-san"      = distinct(concat([local.app_cluster_hostname], var.app_cluster_tls_sans))
    })

    # Traefik's default certificate (the secret below) and Gateway API: local.app_traefik_values.
    # Rancher passes these values to the rke2-traefik chart, as the rancher-server unit's
    # HelmChartConfig does on the Rancher cluster.
    chart_values = length(local.app_traefik_values) == 0 ? null : yamlencode({
      "rke2-traefik" = local.app_traefik_values
    })

    etcd {
      snapshot_schedule_cron = var.app_etcd_snapshot_schedule
      snapshot_retention     = var.app_etcd_snapshot_retention
    }

    # As roles/rke2_server/templates/registries.yaml.j2: docker.io is mirrored to Harbor, and the
    # nodes log in to Harbor as the robot. They trust Harbor's certificate through the system CA
    # bundle, which holds the internal CA (roles/certificates).
    registries {
      mirrors {
        hostname  = "docker.io"
        endpoints = ["https://${local.registry}"]
      }
      mirrors {
        hostname  = local.registry
        endpoints = ["https://${local.registry}"]
      }
      configs {
        hostname                = local.registry
        auth_config_secret_name = rancher2_secret_v2.app_registry_auth[0].name
      }
    }
  }

  lifecycle {
    precondition {
      condition     = !var.app_cluster_gateway_enabled || var.app_cluster_certificate_name != null
      error_message = "app_cluster_gateway_enabled needs app_cluster_certificate_name: the Gateway's HTTPS listener uses its secret, kube-system/tls-default-certificate."
    }
  }

  depends_on = [rancher2_auth_config_activedirectory.ad]
}

# The application cluster's certificate (full chain) and key, in kube-system where the Traefik
# chart creates its TLSStore. Only once the cluster runs: Rancher writes it through the cluster's
# agent.
resource "rancher2_secret_v2" "app_traefik_default_certificate" {
  count = var.app_cluster_enabled && var.app_cluster_certificate_name != null ? 1 : 0

  cluster_id = rancher2_cluster_v2.app[0].cluster_v1_id
  namespace  = "kube-system"
  name       = "tls-default-certificate"
  type       = "kubernetes.io/tls"
  data = {
    "tls.crt" = file("${var.certificate_dir}/${var.app_cluster_certificate_name}/${var.app_cluster_certificate_name}.fullchain.crt")
    "tls.key" = file("${var.certificate_dir}/${var.app_cluster_certificate_name}/${var.app_cluster_certificate_name}.key")
  }
}
