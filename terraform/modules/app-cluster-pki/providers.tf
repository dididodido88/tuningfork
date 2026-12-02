# The kubernetes provider talks to the application cluster directly, through the RKE2 admin
# kubeconfig that the Ansible play rke2_app.yml copies to the control node once the first node has
# joined, as in app-cluster-config.
provider "kubernetes" {
  config_path = local.kubeconfig
}
