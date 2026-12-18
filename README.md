# DeepSeek Harness na AWS (POC)

Terraform que provisiona uma instância EC2 **sob demanda** para rodar o [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) (`dsh web`) com o menor custo possível: ela fica parada a maior parte do tempo e você a liga só quando vai usar.

## Arquitetura

```
Seu computador                                  AWS (VPC dedicada, sem portas de entrada)
┌──────────────────────┐   túnel SSM    ┌──────────────────────────────────────────────┐
│ navegador            │ ─────────────► │ EC2 Ubuntu 26.04 arm64 (t4g.small)           │
│ http://127.0.0.1:3080│ (Session Mgr)  │  ├─ dsh web em 127.0.0.1:3080 (usuário dsh) ─┼─► API DeepSeek
└──────────────────────┘                │  └─ tailscale serve :443 → 127.0.0.1:3080    │
Celular, tablet ou outro computador     │        ▲                                     │
┌──────────────────────┐  rede privada  │        │                                     │
│ navegador + Tailscale│ ───────────────┼────────┘                                     │
│ https://<nome>.<tailnet>.ts.net       └──────────────────────────────────────────────┘
└──────────────────────┘   (Tailscale)
```

- **Rede**: VPC `/24` com uma sub-rede pública e Internet Gateway. Sem NAT Gateway e sem Elastic IP.
- **Instância**: Ubuntu 26.04 LTS (AMI oficial da Canonical), Graviton `t4g.small` (2 vCPU, 2 GB), disco gp3 de 20 GB criptografado e 2 GB de swap.
- **Acesso**: nenhuma porta aberta. Shell e Web UI passam pelo **SSM Session Manager** (o túnel encaminha a porta 3080 para o seu `127.0.0.1`). Para usar do celular, a Web UI também é publicada na sua rede privada do **Tailscale**, com HTTPS, só para os seus aparelhos (veja [Pelo celular](#pelo-celular-tailscale)). O Tailscale também só faz conexões de saída.
- **Bootstrap** (primeiro boot, ~5 min): Node.js 26 LTS (binário oficial com checksum), pnpm, `@deepseek-ai/dsh`, bubblewrap (sandbox), Tailscale (só instalado; o login é feito depois) e o serviço systemd `dsh-web`.
- **Controle de custo**: desliga sozinha depois de 60 min sem sessão SSM nem conexão à Web UI, e para todo dia às 02:00 (America/Sao_Paulo) como rede de segurança.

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
| Tailscale (plano pessoal) | grátis | — |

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
- Para usar do celular: uma conta no [Tailscale](https://tailscale.com/) e o app dele no celular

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

### Pelo celular (Tailscale)

O Tailscale cria uma rede privada entre os seus aparelhos e a instância. Com o app dele ligado, o navegador do celular abre a Web UI em `https://deepseek-harness.<seu-tailnet>.ts.net`, com HTTPS, sem túnel e sem terminal. Ninguém fora do seu tailnet alcança esse endereço.

**Configuração (uma vez):**

1. Crie a conta no [Tailscale](https://login.tailscale.com/) e instale o app no celular (e no Mac, se quiser usar por lá também). Entre com a mesma conta em todos.
2. No painel do Tailscale, em **Access controls**, cole o conteúdo de [`tailscale/policy.hujson`](tailscale/policy.hujson). Ela define a `tag:dsh` e impede que a instância acesse os seus aparelhos.
3. Em **DNS**, confirme que o MagicDNS está ligado e ative **HTTPS Certificates**. Se esquecer, o passo 5 mostra o link para ativar.
4. **Só numa instância criada antes desta versão** (as novas já vêm com o Tailscale instalado):
   ```sh
   terraform apply                  # só acrescenta outputs; a instância não muda
   ./scripts/dsh.sh start           # se estiver parada
   ./scripts/dsh.sh reconfigure     # instala o Tailscale e aplica a configuração nova, sem reiniciar o dsh
   ```
5. Conecte a instância ao tailnet:
   ```sh
   ./scripts/dsh.sh tailscale
   ```
   Abra o link de login que aparecer, com a sua conta. No fim, o comando reinicia o dsh web (interrompe o que o agente estiver fazendo) e mostra a URL de login com um QR code.
6. No celular, com o Tailscale ligado, leia o QR code com a câmera. Pronto: o login fica guardado por 30 dias, mesmo depois de desligar e religar a instância. No Safari, **Compartilhar → Adicionar à Tela de Início** dá um ícone de app.

Para entrar num aparelho novo depois, use `./scripts/dsh.sh tailscale-url`.

**No dia a dia:** a instância precisa estar ligada. O Tailscale não a liga, então use `./scripts/dsh.sh start` no computador ou o app do console da AWS. Depois é só abrir o endereço (ou o ícone) no celular, com o Tailscale ligado.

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
| `tailscale` | Conecta a instância ao seu tailnet e publica a Web UI nele (uma vez; reinicia o dsh) |
| `tailscale-url` | URL de login pelo tailnet, com QR code, para entrar num aparelho novo |
| `reconfigure` | Reaplica `templates/instance-config.sh` na instância (serviços, scripts, Tailscale) sem reinstalar nada |

O script lê `instance_id`, `region` e `aws_profile` dos outputs do Terraform. A variável `AWS_PROFILE`, se definida, tem precedência.

## Desligamento automático

- **Por ociosidade** (`idle_shutdown_minutes`, padrão 60): um timer na instância a desliga quando, por N minutos, não há nenhuma sessão SSM aberta (túnel ou shell) nem nenhuma conexão à Web UI pelo Tailscale. **Mantenha o túnel ou uma aba da Web UI aberta enquanto o agente estiver trabalhando**, mesmo que você não esteja olhando. No celular, bloquear a tela ou trocar de app costuma fechar a conexão depois de algum tempo: a contagem começa aí, mesmo que o agente ainda esteja trabalhando. Para desativar até o próximo boot: `sudo systemctl stop dsh-idle-shutdown.timer` (via `./scripts/dsh.sh shell`).
- **Parada diária** (`daily_stop_schedule`, padrão `cron(0 2 * * ? *)` em `America/Sao_Paulo`): o EventBridge Scheduler chama `ec2:StopInstances`. Cobre os casos em que o túnel ficou aberto ou a instância travou.

Use `0` e `null`, respectivamente, para desativar.

## Segurança

O próprio projeto avisa ([SAFETY.md](https://github.com/deepseek-ai/deepseek-harness/blob/master/SAFETY.md)) que é experimental e executa código gerado pelo modelo. Por isso:

- A instância fica numa VPC própria e o security group não tem nenhuma regra de entrada.
- A role da instância tem só as permissões do Session Manager (nem a `AmazonSSMManagedInstanceCore`, que liberaria `ssm:GetParameter` em toda a conta).
- O IMDS exige IMDSv2, e uma regra de iptables impede o usuário `dsh` de acessá-lo, então o agente não consegue pegar as credenciais da instância.
- O `dsh` roda como um usuário sem sudo, e a Web UI escuta só em `127.0.0.1`. O `tailscale serve` a publica só no seu tailnet (nunca na internet: o Funnel não é usado), e o `dsh` só aceita esse endereço porque recebe `--trusted-host`. Quem acessa ainda precisa da URL com token ou do cookie de login.
- A instância entra no tailnet com a `tag:dsh`. A política em `tailscale/policy.hujson` não deixa nenhuma conexão partir dela, e uma regra de iptables impede o usuário `dsh` de acessar os endereços do Tailscale. O agente ainda consegue ver os nomes dos seus aparelhos (`tailscale status`), mas não abrir conexão com eles.
- O disco é criptografado (chave gerenciada pela AWS).

A chave da API DeepSeek fica gravada no disco da instância, na home do usuário `dsh`. Não coloque outras credenciais sensíveis lá.

## Mudanças comuns

- **Outro tipo de instância** na mesma arquitetura (ex.: `t4g.small` → `t4g.medium`, se faltar memória): altere `instance_type` e rode `terraform apply`. A troca exige parar a instância, e o Terraform faz isso sozinho.
- **Trocar de arquitetura** (ex.: `t4g` → `t3a`) ou **reinstalar do zero**: `terraform apply -replace=aws_instance.this`. **Apaga o disco.**
- **Novas AMIs** do Ubuntu não recriam a instância (`ignore_changes = [ami, user_data]`). As atualizações de segurança chegam pelo `unattended-upgrades` do próprio Ubuntu, e o Tailscale se atualiza sozinho (`tailscale set --auto-update`).
- **Mudanças nos serviços** (units, scripts auxiliares, desligamento por ociosidade): ficam em `templates/instance-config.sh`. Como o user-data só roda no primeiro boot, aplique-as numa instância existente com `./scripts/dsh.sh reconfigure`. A porta e os minutos de ociosidade vêm dos outputs do Terraform: depois de mudar `dsh_port` ou `idle_shutdown_minutes`, rode `terraform apply` e então `reconfigure`. Uma porta nova só vale depois de reiniciar o dsh web, e aí é preciso rodar `./scripts/dsh.sh tailscale` de novo.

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
| `templates/user-data.sh.tftpl` | Bootstrap da instância (sistema, Node.js, dsh) |
| `templates/instance-config.sh` | Serviços e scripts da instância (dsh web, bloqueios de rede, ociosidade, Tailscale); reaplicável com `reconfigure` |
| `tailscale/policy.hujson` | Política de acesso do tailnet, para colar no painel do Tailscale |
| `scripts/dsh.sh` | Operação do dia a dia |

O state fica local (`terraform.tfstate`, ignorado pelo git). Em `versions.tf` há um exemplo comentado de backend S3 com lock nativo, caso queira compartilhá-lo.
