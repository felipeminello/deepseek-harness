# --- Conta e região -----------------------------------------------------------

variable "aws_region" {
  description = "Região AWS. us-east-1/us-east-2/us-west-2 são as mais baratas; sa-east-1 custa ~50% a mais."
  type        = string
  default     = "us-east-1"
}

variable "aws_profile" {
  description = "Perfil do AWS CLI a usar (null = cadeia padrão de credenciais: AWS_PROFILE, variáveis de ambiente, SSO...)."
  type        = string
  default     = null
}

variable "project_name" {
  description = "Prefixo dos nomes dos recursos (IAM, SG, VPC...) e nome da instância no tailnet."
  type        = string
  default     = "deepseek-harness"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,31}$", var.project_name))
    error_message = "Use de 3 a 32 caracteres: letras minúsculas, números e hífen, começando por letra."
  }
}

variable "tags" {
  description = "Tags extras aplicadas a todos os recursos."
  type        = map(string)
  default     = {}
}

# --- Rede ---------------------------------------------------------------------

variable "vpc_cidr" {
  description = "CIDR da VPC dedicada. A única sub-rede pública usa o bloco inteiro."
  type        = string
  default     = "10.42.0.0/24"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0)) && tonumber(split("/", var.vpc_cidr)[1]) >= 16 && tonumber(split("/", var.vpc_cidr)[1]) <= 28
    error_message = "Informe um CIDR IPv4 válido entre /16 e /28."
  }
}

# --- Instância ----------------------------------------------------------------

variable "instance_type" {
  description = "Tipo da instância. Graviton (t4g) é o melhor custo; a arquitetura da AMI (arm64/amd64) é escolhida automaticamente."
  type        = string
  default     = "t4g.small"
}

variable "cpu_credits" {
  description = "Modo de créditos de CPU das instâncias burstable (T*): 'unlimited' não limita a CPU em picos (cobra o excedente), 'standard' nunca cobra excedente mas limita a CPU à linha de base quando os créditos acabam."
  type        = string
  default     = "unlimited"

  validation {
    condition     = contains(["standard", "unlimited"], var.cpu_credits)
    error_message = "Use 'standard' ou 'unlimited'."
  }
}

variable "ubuntu_release" {
  description = "Versão LTS do Ubuntu Server (AMI oficial da Canonical)."
  type        = string
  default     = "26.04"

  validation {
    condition     = contains(["24.04", "26.04"], var.ubuntu_release)
    error_message = "Versões suportadas: 24.04 ou 26.04."
  }
}

variable "root_volume_size_gb" {
  description = "Tamanho do disco raiz gp3 em GB. É cobrado mesmo com a instância parada."
  type        = number
  default     = 20

  validation {
    condition     = var.root_volume_size_gb >= 10 && var.root_volume_size_gb <= 500
    error_message = "Use entre 10 e 500 GB."
  }
}

variable "swap_size_gb" {
  description = "Tamanho do arquivo de swap em GB (0 desativa). Evita falta de memória em npm/pnpm install."
  type        = number
  default     = 2

  validation {
    condition     = var.swap_size_gb >= 0 && var.swap_size_gb <= 16 && floor(var.swap_size_gb) == var.swap_size_gb
    error_message = "Use um número inteiro entre 0 e 16."
  }
}

# --- DeepSeek Harness ---------------------------------------------------------

variable "node_major_version" {
  description = "Versão major do Node.js. O DeepSeek Harness exige ^24.22.3 ou >=26.13.1; o padrão é a LTS ativa."
  type        = number
  default     = 26

  validation {
    condition     = var.node_major_version == 24 || var.node_major_version >= 26
    error_message = "O DeepSeek Harness exige Node.js 24 ou 26+."
  }
}

variable "dsh_version" {
  description = "Versão (ou dist-tag) do pacote npm @deepseek-ai/dsh instalada no primeiro boot: 'latest', 'next' ou uma versão exata."
  type        = string
  default     = "latest"

  validation {
    condition     = can(regex("^[0-9A-Za-z][0-9A-Za-z.+-]*$", var.dsh_version))
    error_message = "Use uma dist-tag ou versão semver (ex.: latest, next, 0.3.0-rc.4)."
  }
}

variable "dsh_port" {
  description = "Porta do dsh web na instância (escuta só em 127.0.0.1; o acesso é pelo túnel SSM ou pelo tailscale serve)."
  type        = number
  default     = 3080

  validation {
    condition     = var.dsh_port >= 1024 && var.dsh_port <= 65535
    error_message = "Use uma porta entre 1024 e 65535."
  }
}

# --- Controle de custo --------------------------------------------------------

variable "idle_shutdown_minutes" {
  description = "Desliga a instância depois de N minutos sem nenhuma sessão SSM (túnel ou shell) nem conexão à Web UI pelo Tailscale. 0 desativa."
  type        = number
  default     = 60

  validation {
    condition     = var.idle_shutdown_minutes == 0 || (var.idle_shutdown_minutes >= 10 && var.idle_shutdown_minutes <= 1440)
    error_message = "Use 0 (desativado) ou um valor entre 10 e 1440 minutos."
  }
}

variable "daily_stop_schedule" {
  description = "Expressão do EventBridge Scheduler que para a instância todo dia, como rede de segurança. null desativa."
  type        = string
  default     = "cron(0 2 * * ? *)"
  nullable    = true

  validation {
    condition     = var.daily_stop_schedule == null || can(regex("^(cron|rate)\\(.+\\)$", var.daily_stop_schedule))
    error_message = "Use uma expressão cron(...) ou rate(...) do EventBridge Scheduler, ou null."
  }
}

variable "daily_stop_timezone" {
  description = "Fuso horário (IANA) da daily_stop_schedule."
  type        = string
  default     = "America/Sao_Paulo"
}
