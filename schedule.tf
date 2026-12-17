# Rede de segurança de custo: para a instância todo dia no horário configurado,
# mesmo que ela tenha ficado ligada (aba do navegador aberta com o túnel ativo,
# processo travado etc.). Parar uma instância já parada não tem efeito.

resource "aws_scheduler_schedule" "daily_stop" {
  count = var.daily_stop_schedule != null ? 1 : 0

  name                         = "${local.name}-daily-stop"
  description                  = "Stops the DeepSeek Harness instance every day"
  schedule_expression          = var.daily_stop_schedule
  schedule_expression_timezone = var.daily_stop_timezone

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:${data.aws_partition.current.partition}:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.scheduler[0].arn
    input    = jsonencode({ InstanceIds = [aws_instance.this.id] })

    retry_policy {
      maximum_retry_attempts = 3
    }
  }
}
