#!/usr/bin/env bash
set -e

if [ "$EUID" -ne 0 ]; then
  echo "Запустите скрипт от имени root: sudo ./install.sh"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE}")" && pwd)"
CONFIG_ARCHIVE="$SCRIPT_DIR/configs.tar.gz"
KIOSK_USER="volumio"

if [ ! -f "$CONFIG_ARCHIVE" ]; then
  echo "Ошибка: не найден файл $CONFIG_ARCHIVE рядом со скриптом!"
  exit 1
fi

echo "=== 1. Настройка модуля ALSA Loopback ==="
echo "snd-aloop" > /etc/modules-load.d/snd-aloop.conf
modprobe snd-aloop

echo "=== 2. Установка базовых пакетов и репозитория myMPD ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y python3 python3-venv python3-pip unzip wget curl gnupg \
  cifs-utils python3-mutagen mpd mpc

curl -fsSL https://download.opensuse.org/repositories/home:/jcorporation/Debian_13/Release.key \
  | gpg --dearmor --yes -o /usr/share/keyrings/jcorporation.gpg
echo "deb [signed-by=/usr/share/keyrings/jcorporation.gpg] https://download.opensuse.org/repositories/home:/jcorporation/Debian_13/ /" \
  > /etc/apt/sources.list.d/mympd.list

apt-get update
apt-get install -y mympd

echo "=== 3. Установка актуального yt-dlp ==="
apt-get remove -y yt-dlp youtube-dl 2>/dev/null || true
curl -L https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp -o /usr/local/bin/yt-dlp
chmod +x /usr/local/bin/yt-dlp
ln -sf /usr/local/bin/yt-dlp /usr/local/bin/youtube-dl

echo "=== 4. Установка CamillaDSP v3.0.1 ==="
ARCH=$(uname -m)
case "$ARCH" in
  x86_64|amd64)
    CDSP_ARCH="amd64"
    ;;
  aarch64|arm64)
    CDSP_ARCH="aarch64"
    ;;
  armv7l|armv7)
    CDSP_ARCH="armv7"
    ;;
  armv6l|armv6)
    CDSP_ARCH="armv6"
    ;;
  *)
    echo "Ошибка: неподдерживаемая архитектура процессора ($ARCH)"
    exit 1
    ;;
esac

mkdir -p /opt/camilladsp/config /opt/camilladsp/coeffs
cd /opt/camilladsp
wget -q "https://github.com/HEnquist/camilladsp/releases/download/v3.0.1/camilladsp-linux-${CDSP_ARCH}.tar.gz"
tar -xzf "camilladsp-linux-${CDSP_ARCH}.tar.gz"
rm -f "camilladsp-linux-${CDSP_ARCH}.tar.gz"
chmod +x /opt/camilladsp/camilladsp

echo "=== 5. Установка CamillaGUI v3.0.1 ==="
mkdir -p /opt/camillagui
cd /opt/camillagui
wget -q https://github.com/HEnquist/camillagui-backend/releases/download/v3.0.1/camillagui.zip
unzip -oq camillagui.zip
rm -f camillagui.zip
python3 -m venv venv
./venv/bin/pip install --upgrade pip
./venv/bin/pip install aiohttp jsonschema setuptools https://github.com/HEnquist/pycamilladsp/archive/refs/tags/v3.0.0.zip https://github.com/HEnquist/pycamilladsp-plot/archive/refs/tags/v3.0.1.zip

echo "=== 6. Создание Systemd сервисов CamillaDSP и CamillaGUI ==="
cat > /etc/systemd/system/camilladsp.service << 'EOF'
[Unit]
Description=CamillaDSP
After=sound.target

[Service]
Type=simple
ExecStart=/opt/camilladsp/camilladsp -w -p 1234 -s /opt/camilladsp/statefile.yml -o /opt/camilladsp/camilladsp.log
Restart=always
RestartSec=3
User=root
LimitRTPRIO=95
LimitMEMLOCK=infinity

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/camillagui.service << 'EOF'
[Unit]
Description=CamillaGUI
After=camilladsp.service
Wants=camilladsp.service

[Service]
Type=simple
WorkingDirectory=/opt/camillagui
ExecStart=/opt/camillagui/venv/bin/python main.py
Restart=always
RestartSec=3
User=root

[Install]
WantedBy=multi-user.target
EOF

echo "=== 7. Распаковка пользовательских конфигов и скриптов ==="
systemctl stop mpd.socket mpd.service mympd 2>/dev/null || true
tar -xzvf "$CONFIG_ARCHIVE" -C /

echo "=== 8. Настройка прав доступа ==="
systemd-sysusers 2>/dev/null || true
id -u mympd &>/dev/null || useradd -r -U -s /bin/false -d /var/lib/mympd mympd

mkdir -p /var/lib/mpd/music /var/lib/mpd/playlists /var/lib/mympd

usermod -aG audio mympd
chown -R mpd:audio /var/lib/mpd
chmod -R a+rX /var/lib/mpd/music
chown -R mympd:mympd /var/lib/mympd
mkdir -p /var/lib/mympd/config
echo "false" > /var/lib/mympd/config/ssl
echo "8080" > /var/lib/mympd/config/http_port
echo "0.0.0.0" > /var/lib/mympd/config/http_host


if [ -f /var/lib/mympd/config/custom_css ]; then
  chown nobody:nogroup /var/lib/mympd/config/custom_css
  chmod 600 /var/lib/mympd/config/custom_css
fi

echo "=== Готово! Статус служб: ==="
systemctl is-active camilladsp camillagui mpd mympd

IP_ADDR=$(ip -4 -o addr show scope global | awk '{print $4}' | cut -d/ -f1 | head -n 1)
IP_ADDR=${IP_ADDR:-"localhost"}

echo " http://${IP_ADDR}:8080 - myMPD | http://${IP_ADDR}:5005 - CamillaUI"

