resource "yandex_mdb_postgresql_cluster" "shard" {
  for_each = local.db_shards

  name                = "${local.name}-pg-${each.key}"
  environment         = "PRODUCTION"
  network_id          = yandex_vpc_network.reminders.id
  security_group_ids  = [yandex_vpc_security_group.database.id]
  deletion_protection = local.is_prod

  config {
    version                   = "18"
    backup_retain_period_days = local.is_prod ? 14 : 7

    postgresql_config = {
      track_commit_timestamp = "true"
      synchronous_commit     = "on"
    }

    resources {
      resource_preset_id = var.db_host_class
      disk_type_id       = "network-ssd"
      disk_size          = var.db_disk_gib
    }

    pooler_config {
      pooling_mode = "SESSION"
    }
  }

  dynamic "host" {
    for_each = yandex_vpc_subnet.zones
    content {
      zone             = host.key
      subnet_id        = host.value.id
      assign_public_ip = false
    }
  }
}

resource "yandex_mdb_postgresql_user" "reminders" {
  for_each = yandex_mdb_postgresql_cluster.shard

  cluster_id = each.value.id
  name       = "reminders"
  password   = var.db_passwords[each.key]
}

resource "yandex_mdb_postgresql_database" "reminders" {
  for_each = yandex_mdb_postgresql_cluster.shard

  cluster_id = each.value.id
  name       = "reminders"
  owner      = yandex_mdb_postgresql_user.reminders[each.key].name
}

output "postgres_shard_hosts" {
  value = {
    for key, shard in yandex_mdb_postgresql_cluster.shard :
    key => join(",", sort([for host in shard.host : host.fqdn]))
  }
}
