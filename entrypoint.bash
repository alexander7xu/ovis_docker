#!/bin/bash
set -e
set -o pipefail
umask 0077
cd /root

# update system
apt update
apt upgrade -y
apt install p7zip-full rsync ripgrep git curl tmux vim less procps openssh-server rclone -y

# create users
useradd -m -s /bin/bash user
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
useradd --system --no-create-home --shell /usr/sbin/nologin sshd
cat << __EOF__ > /etc/ssh/sshd_config
ListenAddress 127.0.0.1:8022
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
Subsystem sftp /usr/lib/openssh/sftp-server
__EOF__

# Setup Aionui-web
runuser -u user -- mkdir -p /home/user/.local/share /home/user/.local/bin
curl -fL 'https://github.com/iOfficeAI/AionUi/releases/download/v2.1.47-final/aionui-web-2.1.47-linux-x86_64.tar.gz' |
    runuser -u user -- tar -xzf - -C /home/user/.local/share/
runuser -u user -- ln -s /home/user/.local/share/aionui-web/aionui-web /home/user/.local/bin/aionui-web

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
__EOF__

# Finalize
apt autoclean -y
apt autoremove -y
rm -rf /root/*
rm -rf /root/.*
cd /tmp
setpriv --reuid=sshd --regid=sshd --init-groups --reset-env -- sshd -f /etc/ssh/sshd_config
cd /opt/xray
setpriv --reuid=xray --regid=xray --init-groups --reset-env -- /opt/xray/xray run -c /opt/xray/config.json &
cd /home/user
exec setpriv --reuid=user --regid=user --init-groups --reset-env -- /bin/bash -lc \
    'exec aionui-web start --remote --port 8080'
