#!/bin/bash
# Serviços e scripts auxiliares da instância do DeepSeek Harness: dsh web,
# bloqueios de rede do usuário dsh, desligamento por ociosidade e Tailscale.
#
# O user-data grava este arquivo em /usr/local/sbin/dsh-configure e o executa no
# primeiro boot. Como o user-data não roda de novo, uma versão nova é aplicada
# numa instância existente com ./scripts/dsh.sh reconfigure.
#
# Pode ser executado de novo: sobrescreve os arquivos e recarrega o systemd, sem
# reiniciar o dsh web (a unit nova dele vale a partir do próximo restart).
#
# Uso: dsh-configure <porta do dsh web> <minutos de ociosidade, 0 desativa> <nome no tailnet>
set -euo pipefail

if [ "$#" -ne 3 ] || ! [[ "$1" =~ ^[0-9]+$ && "$2" =~ ^[0-9]+$ && "$3" =~ ^[a-z][a-z0-9-]{0,62}$ ]]; then
  echo "Uso: $0 <porta> <minutos de ociosidade> <nome no tailnet>" >&2
  exit 2
fi

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
APT="apt-get -o DPkg::Lock::Timeout=600 -y -q"

# --- Parâmetros lidos pelas units e scripts abaixo ----------------------------
install -d -m 755 /etc/dsh
cat > /etc/dsh/instance.env <<EOF
# Gerado por dsh-configure; não edite (reaplique com ./scripts/dsh.sh reconfigure).
HARNESS_PORT=$1
HARNESS_IDLE_MINUTES=$2
HARNESS_TS_HOSTNAME=$3
EOF
chmod 644 /etc/dsh/instance.env
# /etc/dsh/web.env (opções extras do dsh web) é gravado por dsh-tailscale-up e
# não é tocado aqui.

# --- Bloqueios de rede do usuário dsh -----------------------------------------
# Comandos gerados pelo agente não devem conseguir pegar as credenciais da
# instância (IMDS) nem abrir conexão com os seus aparelhos no tailnet.
cat > /usr/local/sbin/dsh-net-block <<'EOF'
#!/bin/sh
# Impede o usuário dsh de acessar o IMDS e os endereços do Tailscale. O agente
# SSM e o tailscaled rodam como root e não são afetados. Pode ser executado de novo.
set -e
block() {
  "$1" -C OUTPUT -d "$2" -m owner --uid-owner dsh -j REJECT 2>/dev/null ||
    "$1" -I OUTPUT -d "$2" -m owner --uid-owner dsh -j REJECT
}
block iptables 169.254.169.254       # IMDS
block iptables 100.64.0.0/10         # endereços IPv4 do Tailscale
block ip6tables fd7a:115c:a1e0::/48  # endereços IPv6 do Tailscale
EOF
chmod 755 /usr/local/sbin/dsh-net-block

# O nome da unit vem da versão que só bloqueava o IMDS; foi mantido porque o
# dsh-web.service depende dele.
cat > /etc/systemd/system/dsh-imds-block.service <<'EOF'
[Unit]
Description=Block IMDS and tailnet access for the dsh user
Before=dsh-web.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/dsh-net-block

[Install]
WantedBy=multi-user.target
EOF

# --- Serviço do dsh web (somente loopback) ------------------------------------
# O acesso chega pelo túnel SSM ou pelo tailscale serve, os dois em 127.0.0.1.
cat > /etc/systemd/system/dsh-web.service <<'EOF'
[Unit]
Description=DeepSeek Harness Web UI (loopback only)
Wants=network-online.target
After=network-online.target dsh-imds-block.service
Requires=dsh-imds-block.service

[Service]
User=dsh
Group=dsh
WorkingDirectory=/home/dsh/workspace
Environment=HOME=/home/dsh
EnvironmentFile=/etc/dsh/instance.env
# HARNESS_WEB_ARGS: opções extras, como o --trusted-host do endereço no tailnet
# (gravado por dsh-tailscale-up). Sem o arquivo, a Web UI só aceita 127.0.0.1.
EnvironmentFile=-/etc/dsh/web.env
ExecStart=/usr/local/bin/dsh --profile web --no-open --host 127.0.0.1 --port ${HARNESS_PORT} $HARNESS_WEB_ARGS
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

# --- Scripts auxiliares -------------------------------------------------------
# URL de login (com o token do processo) impressa pelo dsh web no boot atual.
cat > /usr/local/bin/dsh-url <<'EOF'
#!/bin/sh
journalctl -u dsh-web -b --no-pager -o cat | grep -E 'https?://' | tail -n 3
EOF
chmod 755 /usr/local/bin/dsh-url

# A mesma URL, com o endereço do tailnet no lugar de 127.0.0.1, e um QR code
# para abrir no celular. $1 opcional: só considera o journal a partir desse
# horário (formato do journalctl --since).
cat > /usr/local/bin/dsh-tailnet-url <<'EOF'
#!/bin/sh
set -e
. /etc/dsh/instance.env
host="$(tailscale status --json 2>/dev/null | jq -r '.Self.DNSName // empty' | sed 's/\.$//')"
if [ -z "$host" ]; then
  echo "A instância não está conectada ao Tailscale. Rode ./scripts/dsh.sh tailscale." >&2
  exit 1
fi
if [ -n "${1:-}" ]; then set -- --since "$1"; else set --; fi
url="$(journalctl -u dsh-web -b "$@" --no-pager -o cat |
  sed 's/\x1b\[[0-9;]*[A-Za-z]//g' |
  grep -Eo "https?://(127\.0\.0\.1|localhost):$HARNESS_PORT/[^[:space:]]*token=[^[:space:]]+" |
  tail -n 1 |
  sed -E "s#^https?://(127\.0\.0\.1|localhost):$HARNESS_PORT#https://$host#")"
if [ -z "$url" ]; then
  echo "O dsh web ainda não mostrou a URL de login." >&2
  exit 1
fi
echo "$url"
if command -v qrencode >/dev/null; then qrencode -t ANSIUTF8 "$url"; fi
EOF
chmod 755 /usr/local/bin/dsh-tailnet-url

# Atualiza o @deepseek-ai/dsh (versão opcional; padrão: latest) e reinicia.
cat > /usr/local/bin/dsh-update <<'EOF'
#!/bin/sh
set -e
VERSION="$1"
[ -n "$VERSION" ] || VERSION=latest
npm install -g --no-fund --no-audit "@deepseek-ai/dsh@$VERSION"
systemctl restart dsh-web
echo "dsh atualizado para $VERSION. Rode 'dsh-url' para pegar a nova URL de login."
EOF
chmod 755 /usr/local/bin/dsh-update

# Conecta a instância ao tailnet e publica a Web UI nele (./scripts/dsh.sh tailscale).
cat > /usr/local/sbin/dsh-tailscale-up <<'EOF'
#!/bin/sh
# Na primeira vez, o tailscale up mostra um link de login: abra-o com a conta
# dona do tailnet. Antes disso, a política do tailnet precisa definir a tag:dsh
# (tailscale/policy.hujson no repositório).
set -e
. /etc/dsh/instance.env

# --reset: aplica exatamente estas opções, mesmo que outras tenham sido usadas antes.
# --accept-dns=false: a instância não precisa do DNS do tailnet (MagicDNS).
tailscale up --reset --hostname="$HARNESS_TS_HOSTNAME" --advertise-tags=tag:dsh --accept-dns=false
if ! tailscale set --auto-update; then
  echo "Aviso: não foi possível ativar a atualização automática do Tailscale." >&2
fi

# HTTPS com o certificado do próprio Tailscale. Se o HTTPS ainda não estiver
# ativado no tailnet, o comando mostra o link para ativá-lo e espera.
tailscale serve --bg --https=443 "http://127.0.0.1:$HARNESS_PORT"

host="$(tailscale status --json | jq -r '.Self.DNSName // empty' | sed 's/\.$//')"
if [ -z "$host" ]; then
  echo "Não foi possível ler o nome da instância no tailnet (tailscale status)." >&2
  exit 1
fi

# O dsh web só aceita o endereço do tailnet com --trusted-host. Mudar a opção
# exige reiniciá-lo, o que interrompe o que o agente estiver fazendo.
web_args="HARNESS_WEB_ARGS=--trusted-host $host"
if [ "$(cat /etc/dsh/web.env 2>/dev/null)" != "$web_args" ]; then
  echo "$web_args" > /etc/dsh/web.env
  since="$(date '+%Y-%m-%d %H:%M:%S')"
  echo "Reiniciando o dsh web para aceitar https://$host ..."
  systemctl restart dsh-web
else
  since=""
fi

for _ in $(seq 1 30); do
  if url="$(/usr/local/bin/dsh-tailnet-url "$since" 2>/dev/null)"; then
    echo
    echo "Web UI no tailnet: https://$host/"
    echo "Para entrar num aparelho novo, abra a URL abaixo nele (ou leia o QR code com a câmera):"
    echo
    echo "$url"
    exit 0
  fi
  sleep 2
done
echo "O dsh web não mostrou a URL de login em 60 s. Veja ./scripts/dsh.sh logs." >&2
exit 1
EOF
chmod 755 /usr/local/sbin/dsh-tailscale-up

# --- Desligamento por ociosidade ----------------------------------------------
# Sem sessão SSM (túnel ou shell) e sem conexão à Web UI pelo Tailscale por N
# minutos => poweroff, que para a instância (instance_initiated_shutdown_behavior = stop).
cat > /usr/local/sbin/dsh-idle-shutdown <<'EOF'
#!/bin/sh
. /etc/dsh/instance.env
STAMP=/run/dsh-idle-last-active
now=$(date +%s)

in_use() {
  pgrep -f ssm-session-worker >/dev/null && return 0
  # Conexões do tailscale serve até o dsh web, como o WebSocket de uma aba aberta.
  ss -Htnp state established "( dport = :$HARNESS_PORT )" 2>/dev/null | grep -q '"tailscaled"'
}

if in_use || [ ! -f "$STAMP" ]; then
  echo "$now" > "$STAMP"
  exit 0
fi
idle=$(( (now - $(cat "$STAMP")) / 60 ))
if [ "$idle" -ge "$HARNESS_IDLE_MINUTES" ]; then
  logger -t dsh-idle "No SSM session or Web UI connection for $idle min; powering off."
  systemctl poweroff
fi
EOF
chmod 755 /usr/local/sbin/dsh-idle-shutdown

cat > /etc/systemd/system/dsh-idle-shutdown.service <<'EOF'
[Unit]
Description=Power off when there is no SSM session or Web UI connection

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/dsh-idle-shutdown
EOF

cat > /etc/systemd/system/dsh-idle-shutdown.timer <<'EOF'
[Unit]
Description=Check every minute whether the instance is idle

[Timer]
OnBootSec=1min
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
EOF

# --- Ativação -----------------------------------------------------------------
systemctl daemon-reload
# Aplica já as regras de rede novas, sem reiniciar o dsh web (que depende da unit).
/usr/local/sbin/dsh-net-block
systemctl enable --now dsh-imds-block.service dsh-web.service
if [ "$2" -gt 0 ]; then
  systemctl enable --now dsh-idle-shutdown.timer
else
  systemctl disable --now dsh-idle-shutdown.timer
fi

# --- Tailscale ----------------------------------------------------------------
# Só instala (repositório oficial). O login no tailnet é interativo e feito
# depois, uma vez: ./scripts/dsh.sh tailscale. Fica por último para que uma
# falha aqui não impeça o acesso pelo túnel SSM.
pkgs=()
dpkg -s qrencode >/dev/null 2>&1 || pkgs+=(qrencode)
if ! dpkg -s tailscale >/dev/null 2>&1; then
  codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
  curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$codename.noarmor.gpg" \
    -o /usr/share/keyrings/tailscale-archive-keyring.gpg
  curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$codename.tailscale-keyring.list" \
    -o /etc/apt/sources.list.d/tailscale.list
  pkgs+=(tailscale)
fi
if [ "${#pkgs[@]}" -gt 0 ]; then
  $APT update
  $APT install "${pkgs[@]}"
fi

echo "Configuração da instância aplicada (porta $1, ociosidade $2 min, tailnet: $3)."
