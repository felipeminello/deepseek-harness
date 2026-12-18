resource "aws_instance" "this" {
  ami                         = data.aws_ssm_parameter.ubuntu_ami.insecure_value
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public.id
  vpc_security_group_ids      = [aws_security_group.instance.id]
  iam_instance_profile        = aws_iam_instance_profile.instance.name
  associate_public_ip_address = true

  # "shutdown" dentro do SO para a instância (não a termina). O desligamento
  # por ociosidade depende disso.
  instance_initiated_shutdown_behavior = "stop"

  user_data = templatefile("${path.module}/templates/user-data.sh.tftpl", {
    node_major_version    = var.node_major_version
    dsh_version           = var.dsh_version
    dsh_port              = var.dsh_port
    swap_size_gb          = var.swap_size_gb
    idle_shutdown_minutes = var.idle_shutdown_minutes
    tailscale_hostname    = local.name
    # Serviços e scripts auxiliares; o mesmo arquivo é reaplicado numa instância
    # existente por ./scripts/dsh.sh reconfigure.
    instance_config = file("${path.module}/templates/instance-config.sh")
  })

  dynamic "credit_specification" {
    for_each = data.aws_ec2_instance_type.this.burstable_performance_supported ? [1] : []

    content {
      cpu_credits = var.cpu_credits
    }
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
    instance_metadata_tags      = "disabled"
  }

  root_block_device {
    volume_type           = "gp3"
    volume_size           = var.root_volume_size_gb
    encrypted             = true
    delete_on_termination = true

    tags = { Name = "${local.name}-root" }
  }

  tags = { Name = local.name }

  lifecycle {
    # Sem isto, cada nova AMI da Canonical recriaria a instância e apagaria o
    # disco. O user_data só roda no primeiro boot, então mudá-lo não tem efeito
    # numa instância existente. Para reconstruir do zero:
    #   terraform apply -replace=aws_instance.this
    ignore_changes = [ami, user_data]
  }
}
