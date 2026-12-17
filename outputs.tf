output "instance_id" {
  description = "ID da instância EC2."
  value       = aws_instance.this.id
}

output "region" {
  description = "Região da instância."
  value       = var.aws_region
}

output "aws_profile" {
  description = "Perfil do AWS CLI usado (vazio = cadeia padrão). Lido por scripts/dsh.sh."
  value       = var.aws_profile == null ? "" : var.aws_profile
}

output "availability_zone" {
  description = "AZ onde a instância foi criada."
  value       = aws_instance.this.availability_zone
}

output "instance_type" {
  description = "Tipo da instância."
  value       = aws_instance.this.instance_type
}

output "ami_id" {
  description = "AMI do Ubuntu em uso pela instância."
  value       = aws_instance.this.ami
}

output "dsh_port" {
  description = "Porta do dsh web na instância."
  value       = var.dsh_port
}

output "next_steps" {
  description = "Como usar a instância."
  value       = <<-EOT
    O primeiro boot instala Node.js ${var.node_major_version}, pnpm e @deepseek-ai/dsh@${var.dsh_version} (~5 min).

      ./scripts/dsh.sh web    # liga se preciso, abre túnel e navegador (deixe o terminal aberto)
      ./scripts/dsh.sh stop   # desliga quando terminar
      ./scripts/dsh.sh help   # outros comandos (status, shell, logs, boot-log, update...)

    Desligamento automático: ${var.idle_shutdown_minutes > 0 ? "${var.idle_shutdown_minutes} min sem sessão SSM" : "desativado"}; parada diária: ${var.daily_stop_schedule != null ? "${var.daily_stop_schedule} (${var.daily_stop_timezone})" : "desativada"}.
  EOT
}
