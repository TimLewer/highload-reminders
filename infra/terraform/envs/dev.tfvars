environment        = "dev"
kubernetes_version = "1.34"
zones = {
  ru-central1-a = "10.21.1.0/24"
}
admin_cidrs      = ["198.51.100.10/32"]
nodes_per_zone   = 1
node_cpu         = 4
node_memory_gib  = 8
node_disk_gib    = 64
db_shard_count   = 1
db_host_class    = "s3-c2-m8"
db_disk_gib      = 10
