mock_provider "openstack" {}

variables {
  environment   = "dev"
  image_id      = "00000000-0000-4000-8000-000000000001"
  flavor_id     = "1"
  network_id    = "00000000-0000-4000-8000-000000000002"
  key_pair      = "lab"
  operator_cidr = "192.0.2.1/32"
}

run "reject_public_ssh" {
  command = plan
  variables {
    operator_cidr = "0.0.0.0/0"
  }
  expect_failures = [var.operator_cidr]
}

run "stage_bootstrap" {
  command = plan
  variables {
    environment = "stage"
  }
  assert {
    condition     = strcontains(openstack_compute_instance_v2.web.user_data, "lab — stage") && strcontains(openstack_compute_instance_v2.web.user_data, "127.0.0.1:18080:8080")
    error_message = "Bootstrap must use the stage page and loopback HTTP."
  }
}
