locals {
  name      = "reminders-${var.environment}"
  is_prod   = var.environment == "prod"
  pod_cidr  = "10.112.0.0/16"
  svc_cidr  = "10.113.0.0/16"
  db_shards = { for i in range(var.db_shard_count) : format("%02d", i) => i }
}

resource "yandex_vpc_network" "reminders" {
  name = local.name
}

resource "yandex_vpc_gateway" "nat" {
  name = "${local.name}-nat"

  shared_egress_gateway {}
}

resource "yandex_vpc_route_table" "private" {
  name       = "${local.name}-private"
  network_id = yandex_vpc_network.reminders.id

  static_route {
    destination_prefix = "0.0.0.0/0"
    gateway_id         = yandex_vpc_gateway.nat.id
  }
}

resource "yandex_vpc_subnet" "zones" {
  for_each = var.zones

  name           = "${local.name}-${each.key}"
  zone           = each.key
  network_id     = yandex_vpc_network.reminders.id
  v4_cidr_blocks = [each.value]
  route_table_id = yandex_vpc_route_table.private.id
}

resource "yandex_vpc_address" "ingress" {
  name = "${local.name}-ingress"

  external_ipv4_address {
    zone_id = keys(var.zones)[0]
  }
}

resource "yandex_vpc_security_group" "kubernetes" {
  name       = "${local.name}-kubernetes"
  network_id = yandex_vpc_network.reminders.id

  ingress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
  }

  ingress {
    protocol       = "ANY"
    v4_cidr_blocks = [local.pod_cidr, local.svc_cidr]
  }

  ingress {
    protocol          = "TCP"
    from_port         = 0
    to_port           = 65535
    predefined_target = "loadbalancer_healthchecks"
  }

  ingress {
    protocol       = "TCP"
    port           = 32443
    v4_cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    protocol       = "TCP"
    port           = 6443
    v4_cidr_blocks = var.admin_cidrs
  }

  ingress {
    protocol       = "TCP"
    port           = 443
    v4_cidr_blocks = var.admin_cidrs
  }

  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "database" {
  name       = "${local.name}-postgres"
  network_id = yandex_vpc_network.reminders.id

  ingress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
  }

  ingress {
    protocol          = "TCP"
    port              = 6432
    security_group_id = yandex_vpc_security_group.kubernetes.id
  }

  ingress {
    protocol       = "TCP"
    port           = 6432
    v4_cidr_blocks = [local.pod_cidr]
  }

  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}
