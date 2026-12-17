# DeepSeek Harness na AWS (POC)

Terraform que provisiona uma instância EC2 **sob demanda** para rodar o [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh web`) com o menor custo possível: ela fica parada a maior parte do tempo e você a liga só quando vai usar.

## Arquitetura

```
Seu computador                                  AWS (VPC dedicada, sem portas de entrada)
┌──────────────────────┐   túnel SSM    ┌──────────────────────────────────────────────┐
│ navegador            │ ─────────────► │ EC2 Ubuntu 26.04 arm64 (t4g.small)           │
│ http://127.0.0.1:3080│ (Session Mgr)  │  └─ dsh web em 127.0.0.1:3080 (usuário dsh) ─┼─► API DeepSeek
└──────────────────────┘                └──────────────────────────────────────────────┘
```

- **Rede**: VPC `/24` com uma sub-rede pública e Internet Gateway. Sem NAT Gateway e sem Elastic IP.
- **Instância**: Ubuntu 26.04 LTS (AMI oficial da Canonical), Graviton `t4g.small` (2 vCPU, 2 GB), disco gp3 de 20 GB criptografado e 2 GB de swap.
- **Acesso**: nenhuma porta aberta. Shell e Web UI passam pelo **SSM Session Manager** (o túnel encaminha a porta 3080 para o seu `127.0.0.1`, que é como o dsh espera ser acessado).
- **Bootstrap** (primeiro boot, ~5 min): Node.js 26 LTS (binário oficial com checksum), pnpm, `@deepseek-ai/dsh`, bubblewrap (sandbox) e o serviço systemd `dsh-web`.
- **Controle de custo**: desliga sozinha depois de 60 min sem sessão SSM, e para todo dia às 02:00 (America/Sao_Paulo) como rede de segurança.

## Custos

Preços de referência para us-east-1. Confira os valores atuais na [AWS Pricing Calculator](https://calculator.aws/).

| Item | Preço aproximado | Quando é cobrado |
|---|---|---|
| EC2 `t4g.small` (2 vCPU, 2 GB) | US$ 0,0168/h | só ligada |
| IPv4 público | US$ 0,005/h | só ligada |
| EBS gp3 20 GB | US$ 1,60/mês | **sempre**, inclusive parada |
| VPC, Internet Gateway, SG, IAM | grátis | — |
| EventBridge Scheduler (1 execução/dia) | dentro do free tier | — |
| Transferência de saída | 100 GB/mês grátis | — |

**Exemplo:** 40 h de uso por mês ≈ US$ 0,87 (instância + IP) + US$ 1,60 (disco) ≈ **US$ 2,47/mês**. Parada o mês inteiro: ≈ US$ 1,60. O consumo da API DeepSeek é cobrado à parte, pela DeepSeek.

Escolhas feitas por custo:

- **EC2 em vez de Lightsail**: o Lightsail cobra o plano mesmo com a instância parada.
- **Graviton (arm64)**: ~10–20% mais barato que o x86 equivalente (t3a/t3), e o dsh publica binários nativos para linux-arm64.
- **Sem Elastic IP**: o IP público temporário só é cobrado com a instância ligada; um Elastic IP seria cobrado também parada.
- **Sem NAT Gateway**: custaria ~US$ 32/mês fixos.
- **Sem Spot**: neste padrão de uso a economia seria de centavos por mês, com o risco de interrupção no meio de uma sessão e de faltar capacidade ao religar.
- **`cpu_credits = "unlimited"`**: picos de CPU (npm install, builds) não ficam limitados. O excedente custa no máximo ~US$ 0,06/h com a CPU em 100%. Use `"standard"` se preferir nunca pagar excedente.

## Pré-requisitos

- Terraform >= 1.17
- AWS CLI v2 com credenciais (perfil, SSO ou variáveis de ambiente)
- [Session Manager plugin](https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html) (`brew install --cask session-manager-plugin` no macOS). Confira com `session-manager-plugin --version`: em Mac Apple Silicon sem Rosetta, uma instalação antiga da versão Intel dá `bad CPU type in executable` e o AWS CLI falha sem mostrar erro. Nesse caso, remova-a antes de instalar: `sudo rm -rf /usr/local/sessionmanagerplugin /usr/local/bin/session-manager-plugin`.
- Uma chave da [API DeepSeek](https://platform.deepseek.com/), informada depois na própria Web UI

Prefira uma conta AWS separada da de produção: o dsh executa comandos gerados por LLM.

## Subir a infraestrutura

```sh
cp terraform.tfvars.example terraform.tfvars   # opcional: ajuste região, perfil, tipo...
terraform init
terraform plan
terraform apply
```

A instância já sobe ligada e roda o bootstrap (~5 min). Acompanhe com `./scripts/dsh.sh boot-log`; ele termina com `Bootstrap do DeepSeek Harness concluído.`

## Usar

```sh
./scripts/dsh.sh web    # abre a Web UI; deixe este terminal aberto enquanto usa
./scripts/dsh.sh stop   # ao terminar
```

O `web` faz tudo em sequência:
1. liga a instância, se estiver parada;
2. espera o `dsh web` subir;
3. pega a URL de login (com token);
4. abre o túnel SSM e a URL no navegador.

O terminal fica preso no túnel: é normal. Ctrl+C fecha o túnel, e a Web UI deixa de responder (`ERR_CONNECTION_REFUSED`).

Na primeira vez, já na Web UI:
1. Em **Settings → Models**, informe a chave da API DeepSeek.
2. Em **Choose workspace**, adicione `/home/dsh/workspace`.

Se esquecer o `stop`, o desligamento automático (abaixo) para a instância depois que o túnel for fechado.

### Comandos do `scripts/dsh.sh`

| Comando | O que faz |
|---|---|
| `web` | Fluxo completo: liga, espera o dsh, abre túnel e navegador |
| `start` / `stop` | Só liga (e espera o SSM) / desliga a instância |
| `status` | Estado, tipo, AZ e horário em que foi ligada |
| `tunnel` | Só o túnel `127.0.0.1:3080` → Web UI. Use `DSH_LOCAL_PORT=8080` para outra porta local |
| `url` | Só a URL de login do `dsh web` (com token) |
| `shell` | Shell na instância (`ssm-user`, com sudo) |
| `logs` / `boot-log` | Logs do serviço `dsh-web` / do bootstrap |
| `update [versão]` | Atualiza o `@deepseek-ai/dsh` (padrão `latest`) e reinicia o serviço |

O script lê `instance_id`, `region` e `aws_profile` dos outputs do Terraform. A variável `AWS_PROFILE`, se definida, tem precedência.

## Desligamento automático

- **Por ociosidade** (`idle_shutdown_minutes`, padrão 60): um timer na instância a desliga quando não há nenhuma sessão SSM aberta (túnel ou shell) por N minutos. **Mantenha o túnel aberto enquanto o agente estiver trabalhando**, mesmo que você não esteja olhando. Para desativar até o próximo boot: `sudo systemctl stop dsh-idle-shutdown.timer` (via `./scripts/dsh.sh shell`).
- **Parada diária** (`daily_stop_schedule`, padrão `cron(0 2 * * ? *)` em `America/Sao_Paulo`): o EventBridge Scheduler chama `ec2:StopInstances`. Cobre os casos em que o túnel ficou aberto ou a instância travou.

Use `0` e `null`, respectivamente, para desativar.

## Segurança

O próprio projeto avisa ([SAFETY.md](https://github.com/deepseek-ai/deepseek-harness/blob/master/SAFETY.md)) que é experimental e executa código gerado pelo modelo. Por isso:

- A instância fica numa VPC própria e o security group não tem nenhuma regra de entrada.
- A role da instância tem só as permissões do Session Manager (nem a `AmazonSSMManagedInstanceCore`, que liberaria `ssm:GetParameter` em toda a conta).
- O IMDS exige IMDSv2, e uma regra de iptables impede o usuário `dsh` de acessá-lo, então o agente não consegue pegar as credenciais da instância.
- O `dsh` roda como um usuário sem sudo, e a Web UI escuta só em `127.0.0.1`.
- O disco é criptografado (chave gerenciada pela AWS).

A chave da API DeepSeek fica gravada no disco da instância, na home do usuário `dsh`. Não coloque outras credenciais sensíveis lá.

## Mudanças comuns

- **Outro tipo de instância** na mesma arquitetura (ex.: `t4g.small` → `t4g.medium`, se faltar memória): altere `instance_type` e rode `terraform apply`. A troca exige parar a instância, e o Terraform faz isso sozinho.
- **Trocar de arquitetura** (ex.: `t4g` → `t3a`) ou **reinstalar do zero**: `terraform apply -replace=aws_instance.this`. **Apaga o disco.**
- **Novas AMIs** do Ubuntu não recriam a instância (`ignore_changes = [ami, user_data]`). As atualizações de segurança chegam pelo `unattended-upgrades` do próprio Ubuntu.

## Destruir

```sh
terraform destroy
```

Remove tudo, inclusive o disco com os workspaces.

## Estrutura

| Arquivo | Conteúdo |
|---|---|
| `versions.tf` / `providers.tf` | Versões (Terraform >= 1.17, AWS provider ~> 6.75) e default tags |
| `variables.tf` | Variáveis, com validações |
| `main.tf` | Data sources (AMI via SSM da Canonical, arquitetura, AZ) e locals |
| `network.tf` | VPC, sub-rede, IGW, rotas e security groups |
| `iam.tf` | Role da instância (só Session Manager) e role do Scheduler |
| `ec2.tf` | Instância EC2 |
| `schedule.tf` | Parada diária (EventBridge Scheduler) |
| `outputs.tf` | Outputs usados pelo `scripts/dsh.sh` |
| `templates/user-data.sh.tftpl` | Bootstrap da instância |
| `scripts/dsh.sh` | Operação do dia a dia |

O state fica local (`terraform.tfstate`, ignorado pelo git). Em `versions.tf` há um exemplo comentado de backend S3 com lock nativo, caso queira compartilhá-lo.
