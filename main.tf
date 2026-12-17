data "aws_partition" "current" {}

data "aws_caller_identity" "current" {}

# Arquitetura do tipo de instância escolhido (arm64 para Graviton, x86_64 para os demais).
data "aws_ec2_instance_type" "this" {
  instance_type = var.instance_type
}

# AZs que não exigem opt-in e que oferecem o tipo de instância escolhido.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

data "aws_ec2_instance_type_offerings" "this" {
  location_type = "availability-zone"

  filter {
    name   = "instance-type"
    values = [var.instance_type]
  }
}

# AMI oficial mais recente do Ubuntu Server, publicada pela Canonical no SSM.
data "aws_ssm_parameter" "ubuntu_ami" {
  name = "/aws/service/canonical/ubuntu/server/${var.ubuntu_release}/stable/current/${local.ubuntu_arch}/hvm/ebs-gp3/ami-id"
}

locals {
  name = var.project_name

  ubuntu_arch = contains(data.aws_ec2_instance_type.this.supported_architectures, "arm64") ? "arm64" : "amd64"

  candidate_azs = sort(tolist(setintersection(
    data.aws_availability_zones.available.names,
    data.aws_ec2_instance_type_offerings.this.locations,
  )))
  availability_zone = try(local.candidate_azs[0], null)
}
