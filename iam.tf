# --- Role da instância --------------------------------------------------------
# Só as permissões que o Session Manager precisa (shell e túnel de porta), em vez
# da AmazonSSMManagedInstanceCore, que também libera ssm:GetParameter em toda a
# conta. O agente do dsh executa comandos gerados por LLM, então a instância
# não deve conseguir ler nada da conta.

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "instance" {
  name               = "${local.name}-instance"
  description        = "DeepSeek Harness EC2 - Session Manager only"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

data "aws_iam_policy_document" "session_manager" {
  statement {
    sid = "SessionManagerOnly"
    actions = [
      "ssm:UpdateInstanceInformation",
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "session_manager" {
  name   = "session-manager-only"
  role   = aws_iam_role.instance.name
  policy = data.aws_iam_policy_document.session_manager.json
}

resource "aws_iam_instance_profile" "instance" {
  name = "${local.name}-instance"
  role = aws_iam_role.instance.name
}

# --- Role do EventBridge Scheduler (parada diária) ----------------------------

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  count = var.daily_stop_schedule != null ? 1 : 0

  name               = "${local.name}-scheduler"
  description        = "Allows EventBridge Scheduler to stop the DeepSeek Harness instance"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "scheduler_stop" {
  statement {
    actions   = ["ec2:StopInstances"]
    resources = [aws_instance.this.arn]
  }
}

resource "aws_iam_role_policy" "scheduler_stop" {
  count = var.daily_stop_schedule != null ? 1 : 0

  name   = "stop-instance"
  role   = aws_iam_role.scheduler[0].name
  policy = data.aws_iam_policy_document.scheduler_stop.json
}
