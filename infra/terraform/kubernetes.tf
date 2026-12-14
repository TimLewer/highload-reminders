resource "yandex_iam_service_account" "control_plane" {
  name = "${local.name}-cluster"
}

resource "yandex_iam_service_account" "nodes" {
  name = "${local.name}-nodes"
}

resource "yandex_resourcemanager_folder_iam_member" "control_plane" {
  for_each = toset(["k8s.clusters.agent", "vpc.publicAdmin", "load-balancer.admin"])

  folder_id = var.folder_id
  role      = each.value
  member    = "serviceAccount:${yandex_iam_service_account.control_plane.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "registry" {
  folder_id = var.folder_id
  role      = "container-registry.images.puller"
  member    = "serviceAccount:${yandex_iam_service_account.nodes.id}"
}

resource "yandex_kubernetes_cluster" "reminders" {
  name                    = local.name
  network_id              = yandex_vpc_network.reminders.id
  service_account_id      = yandex_iam_service_account.control_plane.id
  node_service_account_id = yandex_iam_service_account.nodes.id
  release_channel         = "RAPID"
  network_policy_provider = "CALICO"
  cluster_ipv4_range      = local.pod_cidr
  service_ipv4_range      = local.svc_cidr

  master {
    version            = var.kubernetes_version
    public_ip          = true
    security_group_ids = [yandex_vpc_security_group.kubernetes.id]

    dynamic "master_location" {
      for_each = yandex_vpc_subnet.zones
      content {
        zone      = master_location.key
        subnet_id = master_location.value.id
      }
    }
  }

  depends_on = [
    yandex_resourcemanager_folder_iam_member.control_plane,
    yandex_resourcemanager_folder_iam_member.registry
  ]
}

resource "yandex_kubernetes_node_group" "zones" {
  for_each = yandex_vpc_subnet.zones

  cluster_id = yandex_kubernetes_cluster.reminders.id
  name       = "workers-${each.key}"
  version    = var.kubernetes_version

  instance_template {
    platform_id = "standard-v3"

    resources {
      cores         = var.node_cpu
      memory        = var.node_memory_gib
      core_fraction = 100
    }

    network_interface {
      nat                = false
      subnet_ids         = [each.value.id]
      security_group_ids = [yandex_vpc_security_group.kubernetes.id]
    }

    boot_disk {
      type = "network-ssd"
      size = var.node_disk_gib
    }
  }

  allocation_policy {
    location {
      zone = each.key
    }
  }

  scale_policy {
    fixed_scale {
      size = var.nodes_per_zone
    }
  }
}

output "cluster_id" {
  value = yandex_kubernetes_cluster.reminders.id
}

output "ingress_ip" {
  value = yandex_vpc_address.ingress.external_ipv4_address[0].address
}
