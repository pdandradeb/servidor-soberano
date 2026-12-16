#!/usr/bin/env bash
# ==============================================================================
# servidor-soberano - scripts/bootstrap.sh
# Script Mestre All-in-One de Instalação e Provisionamento do Servidor Soberano
# Instala todos os softwares essenciais de uma só vez (Debian / Raspberry Pi OS)
#
# Uso:
#   curl -fsSL https://raw.githubusercontent.com/pdandradeb/servidor-soberano/main/scripts/bootstrap.sh | bash
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info()  { echo -e "${BLUE}[INFO]${NC} $1"; }
log_ok()    { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn()  { echo -e "${YELLOW}[AVISO]${NC} $1"; }
log_err()   { echo -e "${RED}[ERRO]${NC} $1" >&2; }

echo -e "${GREEN}
  ======================================================
     🏡 SERVIDOR SOBERANO — INSTALAÇÃO MASTER ALL-IN-ONE
  ======================================================
${NC}"

# 1. Verificar privilégios sudo
if [ "$EUID" -ne 0 ] && ! command -v sudo &>/dev/null; then
  log_err "Este script requer privilégios de administrador (sudo)."
  exit 1
fi
SUDO=""
if [ "$EUID" -ne 0 ]; then
  SUDO="sudo"
fi

# Usuário que vai operar o servidor (mesmo se o script for chamado com sudo)
CURRENT_USER="${SUDO_USER:-$(id -un)}"

# 2. Atualização de Pacotes do Sistema Operacional
log_info "1/7. Atualizando listas de pacotes do sistema (apt update)..."
$SUDO apt-get update -y
$SUDO apt-get full-upgrade -y

# 3. Instalação do Pacote Base de Ferramentas CLI
log_info "2/7. Instalando pacote mestre de utilitários e ferramentas CLI..."
PACKAGES=(
  curl
  wget
  git
  htop
  tmux
  ufw
  rsync
  jq
  build-essential
  ca-certificates
  gnupg
  lsb-release
  poppler-utils
)

$SUDO apt-get install -y "${PACKAGES[@]}"
log_ok "Pacote base de ferramentas instalado com sucesso!"

# 4. Swap de 16GB, somente em NVMe (Proteção contra OOM)
# Em microSD o swapfile desgastaria o cartão; ali fica só o swap padrão do sistema.
log_info "3/7. Configurando Swapfile de 16 GB no NVMe..."
ROOT_DEVICE="$(findmnt -no SOURCE / || true)"
if grep -q '^/swapfile' /etc/fstab 2>/dev/null; then
  log_ok "Swapfile já configurado no sistema."
elif [[ "$ROOT_DEVICE" != /dev/nvme* ]]; then
  log_warn "Sistema fora do NVMe (${ROOT_DEVICE:-desconhecido}): swapfile de 16 GB não será criado."
else
  # Bookworm e anteriores usam dphys-swapfile. No Trixie, o rpi-swap (zram) continua
  # ativo com prioridade 100 e este arquivo serve de reserva, com prioridade 10.
  if command -v dphys-swapfile &>/dev/null; then
    $SUDO dphys-swapfile swapoff || true
    $SUDO systemctl disable dphys-swapfile || true
  fi
  if ! $SUDO swapon --show=NAME --noheadings | grep -qx '/swapfile16'; then
    $SUDO fallocate -l 16G /swapfile16 || $SUDO dd if=/dev/zero of=/swapfile16 bs=1M count=16384 status=progress
    $SUDO chmod 600 /swapfile16
    $SUDO mkswap /swapfile16
    $SUDO swapon -p 10 /swapfile16
  fi
  echo '/swapfile16 none swap sw,pri=10 0 0' | $SUDO tee -a /etc/fstab
  log_ok "Swapfile de 16GB ativado e persistido no fstab!"
fi

# 4.1 Modo headless: sem área de trabalho, sobra mais RAM para os serviços
# Vale a partir do próximo boot. Reverter: sudo systemctl set-default graphical.target
DESKTOP_MSG=""
if [ "${MANTER_DESKTOP:-0}" = "1" ]; then
  log_info "MANTER_DESKTOP=1: modo de inicialização não será alterado."
elif [ "$(systemctl get-default)" = "graphical.target" ]; then
  $SUDO systemctl set-default multi-user.target
  log_ok "Área de trabalho desativada a partir do próximo boot."
  DESKTOP_MSG="
🖥️  A área de trabalho será desativada quando você reiniciar (sudo reboot).
   Para reativá-la: sudo systemctl set-default graphical.target && sudo reboot
"
else
  log_ok "Sistema já inicia sem área de trabalho."
fi

# 5. Tailscale (VPN Mesh Privada)
log_info "4/7. Instalando Tailscale (VPN Mesh segura)..."
if ! command -v tailscale &>/dev/null; then
  curl -fsSL https://tailscale.com/install.sh | sh
  log_ok "Tailscale instalado! Inicie com: sudo tailscale up --advertise-exit-node"
else
  log_ok "Tailscale já instalado."
fi

# 6. Docker & Docker Compose Plugin Oficial
log_info "5/7. Instalando Docker Engine & Docker Compose..."
if ! command -v docker &>/dev/null; then
  curl -fsSL https://get.docker.com | sh
  # Adicionar usuário ao grupo docker
  if [ "$CURRENT_USER" != "root" ]; then
    $SUDO usermod -aG docker "$CURRENT_USER" || true
    log_ok "Usuário $CURRENT_USER adicionado ao grupo docker."
  fi
  log_ok "Docker instalado com sucesso!"
else
  log_ok "Docker já instalado."
fi

# 7. Node.js 24 LTS & OpenClaw (O Assistente de IA no Início!)
log_info "6/7. Instalando Node.js 24 LTS e OpenClaw (Seu Agente de IA)..."
if ! command -v node &>/dev/null || [ "$(node -v | cut -d'.' -f1)" != "v24" ]; then
  curl -fsSL https://deb.nodesource.com/setup_24.x | $SUDO -E bash -
  $SUDO apt-get install -y nodejs
  log_ok "Node.js $(node -v) e npm $(npm -v) instalados!"
fi

if ! command -v openclaw &>/dev/null; then
  log_info "Instalando OpenClaw via instalador oficial (prefixo de usuário sem sudo)..."
  curl -fsSL https://openclaw.ai/install.sh | bash -s -- --no-onboard
  log_ok "OpenClaw instalado com sucesso!"
else
  log_ok "OpenClaw já instalado ($(openclaw --version 2>/dev/null || echo 'ativo'))."
fi

# 7.1 Templates do Copiloto Soberano, antes do onboarding
# Depois do onboarding nada é copiado: recolocar o BOOTSTRAP.md reiniciaria o assistente.
TEMPLATES_URL="https://raw.githubusercontent.com/pdandradeb/servidor-soberano/main/templates/openclaw"
OPENCLAW_DIR="$(getent passwd "$CURRENT_USER" | cut -d: -f6)/.openclaw"
WORKSPACE_DIR="${OPENCLAW_DIR}/workspace"

install_templates() {
  local script_path="${BASH_SOURCE[0]:-}" local_dir="" tmp name
  if [ -f "$script_path" ]; then
    local_dir="$(dirname "$script_path")/../templates/openclaw"
  fi
  mkdir -p "$WORKSPACE_DIR" || return 1
  for name in AGENTS.md BOOTSTRAP.md SOUL.md; do
    [ ! -e "${WORKSPACE_DIR}/${name}" ] || continue
    tmp="$(mktemp)" || return 1
    if [ -n "$local_dir" ] && [ -f "${local_dir}/${name}" ]; then
      cp "${local_dir}/${name}" "$tmp" || return 1
    else
      # Via "curl | bash" não existe cópia local do repositório.
      curl -fsSL "${TEMPLATES_URL}/${name}" -o "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    install -m 644 "$tmp" "${WORKSPACE_DIR}/${name}" || return 1
    rm -f "$tmp"
  done
  if [ "$EUID" -eq 0 ]; then
    chown -R "${CURRENT_USER}:" "$OPENCLAW_DIR" || return 1
  fi
}

if [ -f "${OPENCLAW_DIR}/openclaw.json" ]; then
  log_ok "OpenClaw já configurado; templates mantidos como estão."
elif install_templates; then
  log_ok "Templates do Copiloto Soberano prontos em ${WORKSPACE_DIR}."
else
  log_warn "Não foi possível instalar os templates em ${WORKSPACE_DIR}."
fi

# 8. Python uv & Typst (Opcionais de Alta Performance)
log_info "7/7. Instalando ferramentas complementares (uv e typst)..."
if ! command -v uv &>/dev/null; then
  curl -LsSf https://astral.sh/uv/install.sh | sh || true
fi

echo -e "${GREEN}
  ======================================================
     ✨ BOOTSTRAP MASTER CONCLUÍDO COM SUCESSO!
  ======================================================
${NC}
Todos os softwares fundamentais estão instalados:
  ✔ Pacotes base (git, tmux, htop, rsync, ufw, poppler)
  ✔ Swap de 16 GB (somente se o sistema estiver no NVMe)
  ✔ Tailscale (acesso remoto seguro de qualquer lugar)
  ✔ Docker & Docker Compose
  ✔ Node.js 24 LTS
  ✔ OpenClaw (Seu assistente de IA)

${DESKTOP_MSG}
👉 PRÓXIMO PASSO IMEDIATO:
   Execute o onboarding do OpenClaw para conectar seu WhatsApp e IA:
   $ openclaw onboard

Ele será seu copiloto para configurar o Pi-hole, montar o disco do Nextcloud e gerenciar o servidor!
"
