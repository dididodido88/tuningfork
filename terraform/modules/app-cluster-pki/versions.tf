# Provider requirements. The provider comes from the local plugin directory (air-gapped, see
# terraform/README.md); the Terragrunt unit records the exact version in .terraform.lock.hcl.
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.38.0, < 4.0.0"
    }
  }
}
