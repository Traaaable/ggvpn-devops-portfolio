terraform {
  required_version = ">= 1.7, < 2.0"
  backend "local" {}
  required_providers {
    openstack = {
      source  = "terraform-provider-openstack/openstack"
      version = "= 3.6.0"
    }
  }
}

provider "openstack" {}

variable "image_id" {
  type        = string
  description = "Ubuntu 24.04 with cloud-init and Docker, or apt access"
}

variable "flavor_id" {
  type = string
}

variable "network_id" {
  type = string
}

variable "key_pair" {
  type        = string
  description = "Existing public key pair name"
}

variable "operator_cidr" {
  type        = string
  description = "Single operator IPv4 address in CIDR notation"
  validation {
    condition     = can(cidrnetmask(var.operator_cidr)) && endswith(var.operator_cidr, "/32")
    error_message = "Use one IPv4 /32 address."
  }
}

variable "environment" {
  type = string
  validation {
    condition     = contains(["dev", "stage"], var.environment)
    error_message = "Use dev or stage."
  }
}

locals {
  name  = "ggvpn-lab-${var.environment}"
  chart = yamldecode(file("${path.module}/../../charts/ggvpn-web/values.yaml"))
  page  = try(yamldecode(file("${path.module}/../../values-${var.environment}.yaml")).pageContent, "")
  image = "${local.chart.image.repository}:${local.chart.image.tag}@${local.chart.image.digest}"
}

resource "openstack_networking_secgroup_v2" "web" {
  name = local.name
  lifecycle {
    precondition {
      condition     = local.page != ""
      error_message = "Selected values file must set pageContent."
    }
  }
}

resource "openstack_networking_secgroup_rule_v2" "operator" {
  security_group_id = openstack_networking_secgroup_v2.web.id
  direction         = "ingress"
  ethertype         = "IPv4"
  protocol          = "tcp"
  port_range_min    = 22
  port_range_max    = 22
  remote_ip_prefix  = var.operator_cidr
}

resource "openstack_compute_instance_v2" "web" {
  name            = local.name
  image_id        = var.image_id
  flavor_id       = var.flavor_id
  key_pair        = var.key_pair
  security_groups = [openstack_networking_secgroup_v2.web.name]
  network {
    uuid = var.network_id
  }
  user_data = "#cloud-config\n${yamlencode({
    packages = ["docker.io"]
    write_files = [
      { path = "/opt/lab/index.html", content = local.page, permissions = "0644" },
      { path = "/opt/lab/nginx.conf", content = file("${path.module}/../../charts/ggvpn-web/files/nginx.conf"), permissions = "0644" }
    ]
    runcmd = [
      ["systemctl", "enable", "--now", "docker"],
      ["docker", "run", "-d", "--restart=unless-stopped", "--name=lab", "--user=101:101",
        "--cap-drop=ALL", "--security-opt=no-new-privileges", "--read-only", "--tmpfs=/tmp:mode=1777",
        "-p", "127.0.0.1:18080:8080", "-v", "/opt/lab/index.html:/usr/share/nginx/html/index.html:ro",
        "-v", "/opt/lab/nginx.conf:/etc/nginx/nginx.conf:ro", "--entrypoint=nginx", local.image, "-g", "daemon off;"
      ]
    ]
  })}"
}

output "private_ip" {
  value = openstack_compute_instance_v2.web.network[0].fixed_ip_v4
}
