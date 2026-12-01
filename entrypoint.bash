#!/bin/bash
set -e
set -o pipefail
umask 0077
cd /root

# update system
apt update
apt upgrade -y
apt install -y xvfb python3-venv libasound2t64 openssh-server \
    p7zip-full rsync ripgrep git curl tmux vim less procps rclone

# create users
useradd -m -s /bin/bash user
runuser -l user -c 'mkdir -p /home/user/.local/bin'
passwd -l root
echo "user:$(openssl rand -base64 48)" | chpasswd

# setup xray
useradd --system --create-home --home-dir /opt/xray --shell /usr/sbin/nologin xray
curl -fLO https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-64.zip
7z x Xray-linux-64.zip -o/opt/xray
XRAY_PATH="$(openssl rand -hex 16)"
WEB_UUID="$(/opt/xray/xray uuid)"
eval "$(/opt/xray/xray x25519 | awk -F': *' '
  /^PrivateKey:/ {print "XRAY_KEY=\"" $2 "\""}
  /^Password \(PublicKey\):/ {print "XRAY_PAS=\"" $2 "\""}
')"
cat << __EOF__ > /opt/xray/config.json
{
    // "log": {"loglevel": "info"},
    "inbounds": [
        {
            "listen": "0.0.0.0",
            "port": 8443,
            "protocol": "vless",
            "settings": {
                "clients": [{"id": "${WEB_UUID}", "email": "web"}],
                "decryption": "none"
            },
            "streamSettings": {
                "network": "xhttp",
                "xhttpSettings": {"path": "${XRAY_PATH}"},
                "security": "reality",
                "realitySettings": {
                    "target": "music.apple.com:443",
                    "serverNames": ["music.apple.com"],
                    "privateKey": "${XRAY_KEY}",
                    "shortIds": ["0d000721"]
                }
            }
        }
    ],
    "outbounds": [
        {
            "tag": "block",
            "protocol": "blackhole",
            "settings": {}
        },
        {
            "tag": "ssh",
            "protocol": "freedom",
            "settings": {
                "redirect": "127.0.0.1:0",
                "finalRules": [{
                    "action": "allow",
                    "network": "tcp",
                    "ip": ["127.0.0.1/32"],
                    "port": "8022"
                }]
            }
        },
        {
            "tag": "web",
            "protocol": "freedom",
            "settings": {
                "redirect": "127.0.0.1:0",
                "finalRules": [{
                    "action": "allow",
                    "network": "tcp",
                    "ip": ["127.0.0.1/32"],
                    "port": "8080"
                }]
            }
        }
    ],
    "routing": {
        "domainStrategy": "AsIs",
        "rules": [
            {
                "type": "field",
                "user": ["web"],
                "domain": ["full:web.invalid"],
                "port": "8080",
                "network": "tcp",
                "outboundTag": "web"
            },
            {
                "type": "field",
                "user": ["web"],
                "domain": ["full:ssh.invalid"],
                "port": "8022",
                "network": "tcp",
                "outboundTag": "ssh"
            },
            {
                "ip": [
                    "geoip:private",
                    "169.254.0.0/16",
                    "fe80::/10"
                ],
                "outboundTag": "block",
                "ruleTag": "block_other_private_targets"
            }
        ]
    }
}
__EOF__
chown -R root:xray /opt/xray
chmod -R 0440 /opt/xray
chmod 0550 /opt/xray
chmod 0550 /opt/xray/xray

# Setup SSH
mkdir -p /run/sshd
chmod 0755 /run/sshd
cat << __EOF__ > /etc/ssh/sshd_config
ListenAddress 127.0.0.1:8022
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
Subsystem sftp /usr/lib/openssh/sftp-server
__EOF__

# Setup Aionui-web
curl -OL 'https://static.aionui.com/releases/2.2.2/AionUi-2.2.2-linux-amd64.deb'
apt install -y ./AionUi-2.2.2-linux-amd64.deb
CORE_PATH='/opt/AionUi/resources/bundled-aioncore/linux-x64/aioncore'
mv "$CORE_PATH" "${CORE_PATH}.real"
cat << __EOF__ > "$CORE_PATH"
#!/usr/bin/env bash
NEW_ARGS=()
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --identity-mode)
      shift
      [[ \$# -gt 0 ]] && shift
      ;;
    --identity-mode=*)
      shift
      ;;
    *)
      NEW_ARGS+=("\$1")
      shift
      ;;
  esac
done
exec "${CORE_PATH}.real" "\${NEW_ARGS[@]}" --local --identity-mode webui
__EOF__
chmod 0755 "$CORE_PATH"
runuser -l user -c 'setsid xvfb-run -a --server-args="-screen 0 1280x800x24" AionUi --webui \
   --port 8080 --no-sandbox --disable-gpu --disable-dev-shm-usage < /dev/null > /dev/null 2>&1 &'
sleep 6
curl -s http://127.0.0.1:8080/api/auth/status && echo ""
pkill -9 -f "/opt/AionUi|aioncore" 2>/dev/null || true
cd /tmp
runuser -l user -c 'python3 -m venv /tmp/venv'
runuser -l user -c '/tmp/venv/bin/python -m pip install bcrypt'
runuser -l user -c '/tmp/venv/bin/python -' << '__EOF__'
import os, time, sqlite3, bcrypt
pw_hash = bcrypt.hashpw(b"123456", bcrypt.gensalt(rounds=12)).decode("utf-8")
db_path = os.path.expanduser("~/.config/AionUi/aionui/aionui-backend.db")
con = sqlite3.connect(db_path)
con.execute(
    "UPDATE users SET password_hash = ?, updated_at = ? WHERE id = 'system_default_user'",
    (pw_hash, int(time.time() * 1000))
)
con.commit()
con.close()
__EOF__
rm -rf /tmp/venv

# Hint
cat << __EOF__
[INFO] Beg Clash Config
  - name: web
    type: vless
    server: 
    port: 
    uuid: ${WEB_UUID}
    encryption: none
    network: xhttp
    tls: true
    flow: ""
    servername: music.apple.com
    client-fingerprint: chrome
    xhttp-opts:
      host: music.apple.com
      path: /${XRAY_PATH}
    reality-opts:
      public-key: ${XRAY_PAS}
      short-id: 0d000721
      support-x25519mlkem768: true
[INFO] End Clash Config
Visit: http://web.invalid:8080
Account: admin 123456
__EOF__

# Finalize
apt autoclean -y
apt autoremove -y
rm -rf /root/*
rm -rf /root/.*
/sbin/sshd -f /etc/ssh/sshd_config
cd /home/user
runuser -l user -c 'setsid xvfb-run -a --server-args="-screen 0 1280x800x24" AionUi --webui \
    --port 8080 --no-sandbox --disable-gpu --disable-dev-shm-usage < /dev/null > /tmp/aionui.log 2>&1 &'
cd /opt/xray
exec setpriv --reuid=xray --regid=xray --init-groups --reset-env -- /opt/xray/xray run -c /opt/xray/config.json
