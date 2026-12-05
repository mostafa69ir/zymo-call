#!/bin/bash
# Mirror of call.zymoweb.com on the Hetzner server (web.zymoweb.com), for
# networks in Iran that block the Cloudflare address. Run as root on the
# server that already has nginx (port 443 sorter) from the TURN/VPN setup.
D=web.zymoweb.com
certbot certonly --standalone -d $D -m info@zymoweb.com --agree-tos -n --deploy-hook "systemctl reload nginx" \
  || { echo "CERT FAILED - check the DNS record for $D (A 2.31.244.252, DNS only)"; exit 1; }
cat > /etc/nginx/conf.d/web-mirror.conf <<'NG'
server {
    listen 127.0.0.1:8444 ssl;
    server_name web.zymoweb.com;
    ssl_certificate     /etc/letsencrypt/live/web.zymoweb.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/web.zymoweb.com/privkey.pem;
    client_max_body_size 15m;
    proxy_ssl_server_name on;
    proxy_http_version 1.1;
    proxy_read_timeout 1h;
    proxy_send_timeout 1h;
    location /downloads/ {
        proxy_pass https://zymoweb.com/downloads/;
        proxy_ssl_name zymoweb.com;
        proxy_set_header Host zymoweb.com;
    }
    location / {
        proxy_pass https://call.zymoweb.com;
        proxy_ssl_name call.zymoweb.com;
        proxy_set_header Host call.zymoweb.com;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_buffering off;
    }
}
NG
grep -q "$D" /etc/nginx/stream.d/443.conf || sed -i "/turn.zymoweb.com/a\    $D  127.0.0.1:8444;" /etc/nginx/stream.d/443.conf
nginx -t && systemctl reload nginx && sleep 2
echo -n "Mirror home: "; curl -s -o /dev/null -w "%{http_code}\n" --resolve $D:443:2.31.244.252 https://$D/
echo -n "Mirror API:  "; curl -s --resolve $D:443:2.31.244.252 https://$D/api/webrtc/ice-servers | grep -o '"ok":true' || echo FAILED
echo DONE
