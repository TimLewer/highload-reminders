environment        = "prod"
kubernetes_version = "1.34"
zones = {
  ru-central1-a = "10.31.1.0/24"
  ru-central1-b = "10.31.2.0/24"
  ru-central1-d = "10.31.3.0/24"
}
admin_cidrs      = ["198.51.100.10/32"]
nodes_per_zone   = 2
node_cpu         = 8
node_memory_gib  = 32
node_disk_gib    = 64
db_shard_count   = 8
db_host_class    = "s3-c4-m16"
db_disk_gib      = 128
