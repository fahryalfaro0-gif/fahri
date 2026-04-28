#!/bin/bash
# Auto Installer Pterodactyl Panel v1.0
# OS: Ubuntu 22.04 Fresh
# Github: taruh file ini di repo kamu

echo "========================================="
echo " PTERODACTYL PANEL AUTO INSTALLER"
echo "========================================="

# Input user
read -p "Domain Panel [panel.domain.com]: " FQDN
read -p "Email Admin: " EMAIL
read -s -p "Password Database MySQL: " DBPASS
echo ""
read -s -p "Password Admin Panel: " ADMINPASS
echo ""

# Update sistem
apt update && apt upgrade -y
apt install -y software-properties-common curl apt-transport-https ca-certificates gnupg lsb-release

# Install PHP 8.2
add-apt-repository ppa:ondrej/php -y
apt update
apt install -y php8.2 php8.2-{cli,gd,mysql,mbstring,bcmath,xml,fpm,curl,zip,common,tokenizer} \
mariadb-server nginx tar unzip git redis-server composer certbot python3-certbot-nginx

# Setup MariaDB
systemctl start mariadb
systemctl enable mariadb
mysql -u root <<MYSQL_SCRIPT
CREATE USER 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '${DBPASS}';
CREATE DATABASE panel;
GRANT ALL PRIVILEGES ON panel.* TO 'pterodactyl'@'127.0.0.1' WITH GRANT OPTION;
FLUSH PRIVILEGES;
MYSQL_SCRIPT

# Download Panel
mkdir -p /var/www/pterodactyl
cd /var/www/pterodactyl
curl -Lo panel.tar.gz https://github.com/pterodactyl/panel/releases/latest/download/panel.tar.gz
tar -xzvf panel.tar.gz
chmod -R 755 storage/* bootstrap/cache/

# Install Composer deps
cp.env.example.env
composer install --no-dev --optimize-autoloader --no-interaction
php artisan key:generate --force

# Setup environment
php artisan p:environment:setup \
--author="${EMAIL}" \
--url="https://${FQDN}" \
--timezone="Asia/Jakarta" \
--cache="redis" \
--session="redis" \
--queue="redis" \
--redis-host="127.0.0.1" \
--redis-port="6379"

php artisan p:environment:database \
--host="127.0.0.1" \
--port="3306" \
--database="panel" \
--username="pterodactyl" \
--password="${DBPASS}"

# Migrate + buat admin
php artisan migrate --seed --force
php artisan p:user:make --email="${EMAIL}" --username="admin" --name-first="Admin" --name-last="Panel" --password="${ADMINPASS}" --admin=1

# Permission
chown -R www-data:www-data /var/www/pterodactyl/*

# Nginx config
rm /etc/nginx/sites-enabled/default
cat > /etc/nginx/sites-available/pterodactyl.conf <<EOF
server {
    listen 80;
    server_name ${FQDN};
    root /var/www/pterodactyl/public;
    index index.php;
    client_max_body_size 100m;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location ~ \.php$ {
        fastcgi_split_path_info ^(.+\.php)(/.+)$;
        fastcgi_pass unix:/run/php/php8.2-fpm.sock;
        fastcgi_index index.php;
        include fastcgi_params;
        fastcgi_param PHP_VALUE "upload_max_filesize = 100M \n post_max_size=100M";
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
    }

    location ~ /\.ht {
        deny all;
    }
}
EOF

ln -s /etc/nginx/sites-available/pterodactyl.conf /etc/nginx/sites-enabled/pterodactyl.conf
nginx -t && systemctl restart nginx php8.2-fpm

# SSL Let's Encrypt
certbot --nginx -d ${FQDN} --non-interactive --agree-tos -m ${EMAIL} --redirect

# Cronjob
(crontab -l 2>/dev/null; echo "* * * * * php /var/www/pterodactyl/artisan schedule:run >> /dev/null 2>&1") | crontab -

# Queue Worker
cat > /etc/systemd/system/pteroq.service <<EOF
[Unit]
Description=Pterodactyl Queue Worker
After=redis-server.service

[Service]
User=www-data
Group=www-data
Restart=always
ExecStart=/usr/bin/php /var/www/pterodactyl/artisan queue:work --queue=high,standard,low --sleep=3 --tries=3
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now
