# VPC dedicada e mínima: uma sub-rede pública, sem NAT Gateway (que custaria
# ~US$ 32/mês). A instância recebe um IPv4 público temporário, cobrado só
# enquanto está ligada; não há Elastic IP (que seria cobrado mesmo parada).

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = local.name }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = { Name = local.name }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.vpc_cidr
  availability_zone       = local.availability_zone
  map_public_ip_on_launch = true

  tags = { Name = "${local.name}-public" }

  lifecycle {
    precondition {
      condition     = local.availability_zone != null
      error_message = "Nenhuma AZ de ${var.aws_region} oferece ${var.instance_type}. Escolha outro instance_type ou outra região."
    }
  }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  tags = { Name = "${local.name}-public" }
}

resource "aws_route" "internet" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

# Remove todas as regras do security group padrão da VPC (ninguém o usa).
resource "aws_default_security_group" "this" {
  vpc_id = aws_vpc.this.id

  tags = { Name = "${local.name}-default-unused" }
}

# Nenhuma porta de entrada: o acesso (shell e Web UI) é feito pelo SSM Session
# Manager, que só usa conexões de saída do agente SSM.
resource "aws_security_group" "instance" {
  name        = "${local.name}-instance"
  description = "DeepSeek Harness - no inbound, access via SSM Session Manager only"
  vpc_id      = aws_vpc.this.id

  tags = { Name = "${local.name}-instance" }
}

resource "aws_vpc_security_group_egress_rule" "all" {
  security_group_id = aws_security_group.instance.id
  description       = "Outbound to the internet (DeepSeek API, npm, GitHub, SSM)"
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
