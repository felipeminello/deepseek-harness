#!/usr/bin/env bash
# Operação do dia a dia da instância do DeepSeek Harness (uso sob demanda).
#
# Requer: AWS CLI v2, Session Manager plugin e Terraform (para ler os outputs).
# Variáveis opcionais:
#   AWS_PROFILE      perfil do AWS CLI (padrão: o output aws_profile)
#   DSH_LOCAL_PORT   porta local do túnel (padrão: a mesma porta da instância)
set -euo pipefail

usage() {
  cat <<'EOF'
Uso: scripts/dsh.sh <comando>

  web              abre a Web UI: liga a instância se preciso, espera o dsh,
                   abre o túnel e o navegador (deixe o terminal aberto)
  stop             desliga a instância (o disco EBS continua sendo cobrado)

  tailscale        conecta a instância ao seu tailnet e publica a Web UI em
                   https://<nome>.<tailnet>.ts.net (uma vez; mostra a URL de login)
  tailscale-url    URL de login pelo tailnet, com QR code, para entrar num aparelho novo
  reconfigure      reaplica templates/instance-config.sh (serviços, scripts e
                   Tailscale) na instância, sem reinstalar nada nem reiniciar o dsh

  start            só liga a instância e espera o SSM ficar online
  status           estado atual da instância
  tunnel           só o túnel http://127.0.0.1:<porta> -> Web UI
  url              só mostra a URL de login (com token) do dsh web
  shell            abre um shell na instância (usuário ssm-user, com sudo)
  logs             últimas linhas do serviço dsh-web
  boot-log         saída do bootstrap (cloud-init)
  update [versão]  atualiza o @deepseek-ai/dsh (padrão: latest) e reinicia
EOF
}

cmd="${1:-}"
case "$cmd" in
  "" | -h | --help | help) usage; exit 0 ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tf_output() { terraform -chdir="$ROOT_DIR" output -raw "$1"; }

INSTANCE_ID="$(tf_output instance_id)"
REGION="$(tf_output region)"
REMOTE_PORT="$(tf_output dsh_port)"
LOCAL_PORT="${DSH_LOCAL_PORT:-$REMOTE_PORT}"
if [ -z "${AWS_PROFILE:-}" ]; then
  profile="$(tf_output aws_profile)"
  if [ -n "$profile" ]; then export AWS_PROFILE="$profile"; fi
fi

aws_() { aws --region "$REGION" "$@"; }

# Sem o plugin (ou com um binário de outra arquitetura), o AWS CLI não abre
# túnel nem sessão e às vezes sai sem mostrar erro.
require_plugin() {
  if ! session-manager-plugin --version >/dev/null 2>&1; then
    cat >&2 <<'EOF'
O Session Manager plugin não está instalado ou não executa neste computador.

No macOS:
  sudo rm -rf /usr/local/sessionmanagerplugin /usr/local/bin/session-manager-plugin
  brew install --cask session-manager-plugin
  session-manager-plugin --version

(A primeira linha remove uma versão antiga, por exemplo a Intel num Mac Apple Silicon.)
EOF
    exit 1
  fi
}

state() {
  aws_ ec2 describe-instances --instance-ids "$INSTANCE_ID" \
    --query 'Reservations[0].Instances[0].State.Name' --output text
}

require_running() {
  local s
  s="$(state)"
  if [ "$s" != "running" ]; then
    echo "A instância está '$s'. Rode '$0 web' ou '$0 start' antes." >&2
    exit 1
  fi
}

wait_ssm() {
  printf 'Aguardando o agente SSM'
  for _ in $(seq 1 60); do
    if [ "$(aws_ ssm describe-instance-information \
      --filters "Key=InstanceIds,Values=$INSTANCE_ID" \
      --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null)" = "Online" ]; then
      echo ' online.'
      return 0
    fi
    printf '.'
    sleep 5
  done
  echo
  echo "O agente SSM não ficou online em 5 min. Confira a instância no console do EC2." >&2
  return 1
}

start_instance() {
  if [ "$(state)" = "stopping" ]; then
    echo "A instância está desligando; aguardando para religar..."
    aws_ ec2 wait instance-stopped --instance-ids "$INSTANCE_ID"
  fi
  echo "Ligando $INSTANCE_ID ($REGION)..."
  aws_ ec2 start-instances --instance-ids "$INSTANCE_ID" >/dev/null
  aws_ ec2 wait instance-running --instance-ids "$INSTANCE_ID"
  wait_ssm
}

# Executa um comando na instância pelo Session Manager (sem SSH, sem porta aberta).
remote() {
  aws_ ssm start-session --target "$INSTANCE_ID" \
    --document-name AWS-StartInteractiveCommand \
    --parameters "$(printf '{"command":["%s"]}' "$1")"
}

# Envia templates/instance-config.sh para a instância e o executa como
# dsh-configure. O Session Manager não copia arquivos: o script vai comprimido,
# em base64 e em partes pequenas, como argumento de comandos remotos. Os
# arquivos temporários ficam em /root, fora do alcance do usuário dsh.
# Nenhum comando passa dados pela entrada padrão do sudo: o sudo-rs do Ubuntu
# 26.04, dentro do terminal da sessão SSM, fica esperando o fim dela. O -n faz o
# sudo falhar em vez de pedir senha, porque a saída vai para /dev/null.
reconfigure() {
  local idle ts_name payload i size=1000
  if ! idle="$(tf_output idle_shutdown_minutes 2>/dev/null)" ||
    ! ts_name="$(tf_output tailscale_hostname 2>/dev/null)"; then
    echo "Faltam outputs do Terraform. Rode 'terraform apply' (só atualiza os outputs) e tente de novo." >&2
    exit 1
  fi
  payload="$(gzip -9 -c "$ROOT_DIR/templates/instance-config.sh" | base64 | tr -d '\n')"

  printf 'Enviando templates/instance-config.sh em %d partes' $(((${#payload} + size - 1) / size))
  remote "sudo -n install -m 600 /dev/null /root/dsh-configure.b64" >/dev/null
  # Fatias da string, sem ler a entrada padrão: o start-session a consumiria.
  for ((i = 0; i < ${#payload}; i += size)); do
    remote "sudo -n sh -c 'echo ${payload:i:size} >> /root/dsh-configure.b64'" >/dev/null
    printf '.'
  done
  echo

  # O gzip confere a integridade: se faltar ou sobrar algo, nada é executado.
  remote "sudo -n sh -c 'base64 -d /root/dsh-configure.b64 | gunzip > /root/dsh-configure.new && rm -f /root/dsh-configure.b64 && install -m 755 /root/dsh-configure.new /usr/local/sbin/dsh-configure && rm -f /root/dsh-configure.new && /usr/local/sbin/dsh-configure $REMOTE_PORT $idle $ts_name'"
}

port_forward() {
  aws_ ssm start-session --target "$INSTANCE_ID" \
    --document-name AWS-StartPortForwardingSession \
    --parameters "{\"portNumber\":[\"$REMOTE_PORT\"],\"localPortNumber\":[\"$LOCAL_PORT\"]}"
}

port_in_use() { (exec 3<>"/dev/tcp/127.0.0.1/$1") 2>/dev/null; }

# URL de login mais recente impressa pelo dsh web (vazia se ainda não subiu).
login_url() {
  remote "sudo /usr/local/bin/dsh-url" 2>/dev/null |
    perl -pe 's/\e\[[0-9;]*[A-Za-z]//g; s/\r//g' |
    grep -Eo 'https?://[^[:space:]]+' | tail -n 1 |
    sed -E "s#(127\.0\.0\.1|localhost):$REMOTE_PORT#\1:$LOCAL_PORT#"
}

wait_login_url() {
  local url
  printf 'Aguardando o dsh web (no primeiro boot a instalação leva ~5 min)' >&2
  for _ in $(seq 1 60); do
    url="$(login_url || true)"
    if [ -n "$url" ]; then
      echo ' pronto.' >&2
      echo "$url"
      return 0
    fi
    printf '.' >&2
    sleep 10
  done
  echo >&2
  echo "O dsh web não mostrou a URL de login em ~10 min. Veja '$0 boot-log' e '$0 logs'." >&2
  return 1
}

open_when_ready() {
  for _ in $(seq 1 30); do
    if port_in_use "$LOCAL_PORT"; then
      if command -v open >/dev/null; then
        open "$1"
      elif command -v xdg-open >/dev/null; then
        xdg-open "$1" >/dev/null 2>&1
      fi
      return 0
    fi
    sleep 1
  done
}

require_free_port() {
  if port_in_use "$LOCAL_PORT"; then
    echo "A porta local $LOCAL_PORT já está em uso (outro túnel aberto?). Feche-o ou use DSH_LOCAL_PORT=<porta>." >&2
    exit 1
  fi
}

case "$cmd" in
  web)
    require_plugin
    require_free_port
    if [ "$(state)" != "running" ]; then start_instance; fi
    url="$(wait_login_url)"
    echo
    echo "Web UI: $url"
    echo "Abrindo o túnel e o navegador. Deixe este terminal aberto enquanto usa; Ctrl+C encerra."
    open_when_ready "$url" &
    trap 'kill $! 2>/dev/null || true' EXIT
    port_forward
    ;;
  start)
    start_instance
    echo "Pronto. Rode '$0 web' para abrir a Web UI."
    ;;
  stop)
    echo "Desligando $INSTANCE_ID..."
    aws_ ec2 stop-instances --instance-ids "$INSTANCE_ID" >/dev/null
    aws_ ec2 wait instance-stopped --instance-ids "$INSTANCE_ID"
    echo "Instância parada. Só o disco EBS continua sendo cobrado."
    ;;
  status)
    aws_ ec2 describe-instances --instance-ids "$INSTANCE_ID" --output table \
      --query 'Reservations[0].Instances[0].{Estado:State.Name,Tipo:InstanceType,AZ:Placement.AvailabilityZone,LigadaEm:LaunchTime}'
    ;;
  tunnel)
    require_plugin
    require_free_port
    require_running
    echo "Túnel http://127.0.0.1:$LOCAL_PORT -> $INSTANCE_ID:$REMOTE_PORT (Ctrl+C encerra)."
    port_forward
    ;;
  url)
    require_plugin
    require_running
    url="$(login_url || true)"
    if [ -n "$url" ]; then
      echo "$url"
    else
      echo "O dsh web ainda não mostrou a URL de login. Se a instância acabou de ser criada, o bootstrap leva ~5 min: veja '$0 boot-log'." >&2
      exit 1
    fi
    ;;
  shell)
    require_plugin
    require_running
    aws_ ssm start-session --target "$INSTANCE_ID"
    ;;
  tailscale)
    require_plugin
    require_running
    echo "Conectando a instância ao Tailscale. Na primeira vez, abra o link de login que aparecer."
    remote "sudo /usr/local/sbin/dsh-tailscale-up"
    ;;
  tailscale-url)
    require_plugin
    require_running
    remote "sudo /usr/local/bin/dsh-tailnet-url"
    ;;
  reconfigure)
    require_plugin
    require_running
    reconfigure
    ;;
  logs)
    require_plugin
    require_running
    remote "sudo journalctl -u dsh-web -b -n 100 --no-pager"
    ;;
  boot-log)
    require_plugin
    require_running
    remote "sudo tail -n 100 /var/log/cloud-init-output.log"
    ;;
  update)
    require_plugin
    require_running
    version="${2:-latest}"
    if ! [[ "$version" =~ ^[0-9A-Za-z][0-9A-Za-z.+-]*$ ]]; then
      echo "Versão inválida: $version" >&2
      exit 1
    fi
    remote "sudo /usr/local/bin/dsh-update $version"
    ;;
  *)
    usage >&2
    exit 1
    ;;
esac
