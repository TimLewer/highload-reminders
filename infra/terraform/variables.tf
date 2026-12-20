variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "Use dev or prod."
  }
}

variable "cloud_id" {
  type = string
}

variable "folder_id" {
  type = string
}

variable "zones" {
  type = map(string)
  validation {
    condition     = contains([1, 3], length(var.zones))
    error_message = "Use one zone for dev and three zones for prod."
  }
}

variable "admin_cidrs" {
  type = list(string)
}

variable "kubernetes_version" {
  type = string
}

variable "nodes_per_zone" {
  type = number
}

variable "node_cpu" {
  type = number
}

variable "node_memory_gib" {
  type = number
}

variable "node_disk_gib" {
  type = number
}

variable "db_shard_count" {
  type = number
}

variable "db_host_class" {
  type = string
}

variable "db_disk_gib" {
  type = number
}

variable "db_passwords" {
  type      = map(string)
  sensitive = true
}
