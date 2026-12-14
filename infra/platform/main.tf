terraform {
  required_version = ">= 1.10.0, < 2.0.0"

  required_providers {
    helm = {
      source  = "registry.terraform.io/hashicorp/helm"
      version = "3.1.2"
    }
  }

  backend "s3" {}
}

provider "helm" {
  kubernetes = {
    config_path    = pathexpand(var.kubeconfig_path)
    config_context = var.kube_context
  }
}

variable "environment" {
  type = string
}

variable "kubeconfig_path" {
  type = string
}

variable "kube_context" {
  type = string
}

variable "monitoring_values_file" {
  type = string
}

variable "ingress_public_ip" {
  type    = string
  default = null
}

locals {
  istio_repository         = "https://istio-release.r2.istio.io/charts"
  istio_version            = "1.31.4"
  monitoring_repository    = "https://prometheus-community.github.io/helm-charts"
  monitoring_version       = "77.13.0"
  ingress_values           = yamldecode(file("${path.module}/gateway-values-${var.environment}.yaml"))
  ingress_service          = merge(local.ingress_values.service, var.ingress_public_ip == null ? {} : { loadBalancerIP = var.ingress_public_ip })
  effective_ingress_values = merge(local.ingress_values, { service = local.ingress_service })
}

resource "helm_release" "istio_base" {
  name             = "istio-base"
  repository       = local.istio_repository
  chart            = "base"
  version          = local.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
  timeout          = 600
  values           = [file("${path.module}/base-values.yaml")]
}

resource "helm_release" "istiod" {
  name             = "istiod"
  repository       = local.istio_repository
  chart            = "istiod"
  version          = local.istio_version
  namespace        = "istio-system"
  create_namespace = true
  wait             = true
  timeout          = 600
  values           = [file("${path.module}/istiod-values-${var.environment}.yaml")]

  depends_on = [helm_release.istio_base]
}

resource "helm_release" "ingress" {
  name             = "istio-ingressgateway"
  repository       = local.istio_repository
  chart            = "gateway"
  version          = local.istio_version
  namespace        = "istio-ingress"
  create_namespace = true
  wait             = true
  timeout          = 600
  values           = [yamlencode(local.effective_ingress_values)]

  depends_on = [helm_release.istiod]
}

resource "helm_release" "monitoring" {
  name             = "monitoring"
  repository       = local.monitoring_repository
  chart            = "kube-prometheus-stack"
  version          = local.monitoring_version
  namespace        = "monitoring"
  create_namespace = true
  wait             = true
  timeout          = 900
  values           = [file("${path.module}/${var.monitoring_values_file}")]
}
