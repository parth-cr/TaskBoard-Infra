# The same shape as AWS, built from containers so it costs nothing:
#   ALB -> nginx, EC2 -> systemd containers, RDS -> postgres, ECR -> registry
terraform {
  required_version = ">= 1.10"
  required_providers {
    docker = {
      source  = "kreuzwerker/docker"
      version = "~> 4.7"
    }
    local = {
      source  = "hashicorp/local"
      version = "~> 2.5"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "docker" {}

variable "server_count" {
  type    = number
  default = 2
}

variable "lb_port" {
  type    = number
  default = 8088
}

variable "registry_port" {
  type    = number
  default = 5001
}

locals {
  subnet = "10.77.0.0/24"
  # Fixed addresses: containers inside the servers cannot use this network's DNS names
  db_ip   = cidrhost(local.subnet, 10)
  servers = { for i in range(var.server_count) : "taskboard-app-${i + 1}" => cidrhost(local.subnet, 20 + i) }
}

resource "docker_network" "lab" {
  name = "taskboard-lab"
  ipam_config {
    subnet = local.subnet
    # Docker fills this in; without it here, Terraform would rebuild the network on every run
    gateway = cidrhost(local.subnet, 1)
  }
}

# --- "ECR" ---
resource "docker_image" "registry" {
  name         = "registry:3.1.5"
  keep_locally = true
}

resource "docker_volume" "registry" {
  name = "taskboard-lab-registry"
}

resource "docker_container" "registry" {
  name    = "taskboard-registry"
  image   = docker_image.registry.image_id
  restart = "unless-stopped"
  ports {
    internal = 5000
    external = var.registry_port
    ip       = "127.0.0.1"
  }
  volumes {
    volume_name    = docker_volume.registry.name
    container_path = "/var/lib/registry"
  }
  networks_advanced {
    name = docker_network.lab.name
  }
  lifecycle {
    # A network cannot be replaced while a container is still attached to it
    replace_triggered_by = [docker_network.lab.id]
  }
}

# --- "RDS" ---
resource "random_password" "db" {
  length  = 32
  special = false
}

resource "docker_image" "postgres" {
  name         = "postgres:16.4-alpine"
  keep_locally = true
}

resource "docker_volume" "db" {
  name = "taskboard-lab-db"
}

resource "docker_container" "db" {
  name    = "taskboard-rds"
  image   = docker_image.postgres.image_id
  restart = "unless-stopped"
  env = [
    "POSTGRES_DB=taskboard",
    "POSTGRES_USER=taskboard",
    "POSTGRES_PASSWORD=${random_password.db.result}",
  ]
  volumes {
    volume_name    = docker_volume.db.name
    container_path = "/var/lib/postgresql/data"
  }
  networks_advanced {
    name         = docker_network.lab.name
    ipv4_address = local.db_ip
  }
}

# --- "EC2" ---
resource "docker_image" "server" {
  name = "taskboard-server:24.04"
  build {
    context = "${path.module}/server"
  }
  triggers = {
    dockerfile = filesha256("${path.module}/server/Dockerfile")
  }
}

# Docker cannot store images on a container's own filesystem, so both of its data folders get a volume
resource "docker_volume" "server" {
  for_each = local.servers
  name     = "${each.key}-docker"
}

resource "docker_volume" "containerd" {
  for_each = local.servers
  name     = "${each.key}-containerd"
}

resource "docker_container" "server" {
  for_each = local.servers
  name     = each.key
  hostname = each.key
  image    = docker_image.server.image_id
  restart  = "unless-stopped"

  # systemd and a nested Docker daemon need this. Lab only: privileged means root on the host.
  privileged    = true
  cgroupns_mode = "private"
  tmpfs = {
    "/run"      = ""
    "/run/lock" = ""
  }

  volumes {
    volume_name    = docker_volume.server[each.key].name
    container_path = "/var/lib/docker"
  }
  volumes {
    volume_name    = docker_volume.containerd[each.key].name
    container_path = "/var/lib/containerd"
  }
  networks_advanced {
    name         = docker_network.lab.name
    ipv4_address = each.value
  }
}

# --- "ALB" ---
resource "docker_image" "nginx" {
  name         = "nginx:1.30.9-alpine"
  keep_locally = true
}

resource "docker_container" "lb" {
  name    = "taskboard-alb"
  image   = docker_image.nginx.image_id
  restart = "unless-stopped"
  ports {
    internal = 80
    external = var.lb_port
    ip       = "127.0.0.1"
  }
  upload {
    file    = "/etc/nginx/conf.d/default.conf"
    content = templatefile("${path.module}/lb.conf.tftpl", { servers = values(local.servers) })
  }
  networks_advanced {
    name = docker_network.lab.name
  }
  depends_on = [docker_container.server]
}

# Hands the servers and the database password to Ansible. Git-ignored.
resource "local_sensitive_file" "inventory" {
  filename = "${path.module}/../../../ansible/inventory/local.generated.yml"
  content = yamlencode({
    app = {
      hosts = { for name, ip in local.servers : name => {} }
      vars = {
        ansible_connection         = "community.docker.docker"
        app_registry               = "${docker_container.registry.name}:5000"
        app_db_host                = local.db_ip
        app_db_password            = random_password.db.result
        docker_insecure_registries = ["${docker_container.registry.name}:5000"]
      }
    }
  })
}

output "url" {
  value = "http://localhost:${var.lb_port}"
}
