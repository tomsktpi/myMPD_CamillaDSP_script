#!/usr/bin/env bash
set -euo pipefail

KIOSK_USER="volumio"
KIOSK_URL="http://localhost:8080"
KIOSK_PORT="8080"

if [[ $EUID -ne 0 ]]; then
   echo "Запустите скрипт от имени root (sudo bash $0)"
   exit 1
fi

if ! id "$KIOSK_USER" &>/dev/null; then
    echo "Ошибка: пользователь $KIOSK_USER не найден в системе."
    exit 1
fi

KIOSK_HOME=$(eval echo "~$KIOSK_USER")

echo "=== 1. Установка минимального X-сервера, Openbox и Chromium ==="
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
    xserver-xorg \
    x11-xserver-utils \
    xinit \
    openbox \
    chromium \
    unclutter \
    xdotool

echo "=== 2. Фикс загрузчика Amlogic (автоопределение EDID монитора) ==="
for BOOT_CFG in /boot/uEnv.txt /boot/armbianEnv.txt; do
    if [[ -f "$BOOT_CFG" ]]; then
        cp -n "$BOOT_CFG" "${BOOT_CFG}.bak"
        sed -i -E 's/[[:space:]]*video=HDMI-A-1:[^[:space:]]+//g' "$BOOT_CFG"
        echo "Обновлен $BOOT_CFG (резервная копия: ${BOOT_CFG}.bak)"
    fi
done

echo "=== 3. Привязка Xorg к видеоконтроллеру Amlogic (/dev/dri/card0) ==="
mkdir -p /etc/X11/xorg.conf.d
cat << 'EOF' > /etc/X11/xorg.conf.d/10-amlogic.conf
Section "Device"
    Identifier "Amlogic"
    Driver "modesetting"
    Option "kmsdev" "/dev/dri/card0"
EndSection
EOF

cat << 'EOF' > /etc/X11/Xwrapper.config
allowed_users=anybody
needs_root_rights=yes
EOF

echo "=== 4. Настройка автологина на tty1 для $KIOSK_USER ==="
mkdir -p /etc/systemd/system/getty@tty1.service.d
cat << EOF > /etc/systemd/system/getty@tty1.service.d/override.conf
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin $KIOSK_USER --noclear %I \$TERM
EOF

echo "=== 5. Настройка автозапуска Xorg и Openbox ==="
cat << 'EOF' > "$KIOSK_HOME/.xinitrc"
exec openbox-session
EOF

if ! grep -q "startx -- -nocursor" "$KIOSK_HOME/.profile" 2>/dev/null; then
    cat << 'EOF' >> "$KIOSK_HOME/.profile"

if [ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
  startx -- -nocursor
fi
EOF
fi

mkdir -p "$KIOSK_HOME/.config/openbox"
cat << EOF > "$KIOSK_HOME/.config/openbox/autostart"
# Отключаем гашение экрана и энергосбережение
xset s off
xset s noblank
xset -dpms

# Скрываем курсор мыши при простое
unclutter -idle 0.5 -root &

# Ждем, пока веб-сервер (myMPD) начнет принимать подключения
until bash -c "</dev/tcp/127.0.0.1/${KIOSK_PORT}" 2>/dev/null; do
  sleep 1
done

# Запускаем Chromium в режиме киоска с отключенным проблемным GPU Panfrost
chromium --kiosk --noerrdialogs --disable-infobars --incognito --disable-gpu --no-first-run --check-for-update-interval=31536000 "${KIOSK_URL}" &
EOF

chown -R "${KIOSK_USER}:${KIOSK_USER}" \
    "$KIOSK_HOME/.xinitrc" \
    "$KIOSK_HOME/.profile" \
    "$KIOSK_HOME/.config"

echo "=== 6. Применение конфигурации systemd ==="
systemctl daemon-reload
systemctl enable getty@tty1.service

echo "Готово! Выполните 'reboot' для проверки полного цикла загрузки."
