#!/bin/bash

# SECURITY: refuse to start with the default credentials baked into the image.
# Operators must provide real secrets (docker -e, compose secrets, ...).
# Leaving the image defaults in place would expose the database and the
# ISPConfig admin login to anyone who can read the container environment.
_secrets_missing=0
for _var in isp_mysql_root_password isp_mysql_ispconfig_password isp_admin_password; do
  _val="${!_var}"
  if [ -z "$_val" ] || [ "$_val" = "default" ]; then
    echo "SECURITY: environment variable $_var is empty or 'default'." >&2
    _secrets_missing=1
  fi
done
if [ "$isp_enable_multiserver" = "y" ]; then
  if [ -z "$isp_mysql_master_root_password" ] || [ "$isp_mysql_master_root_password" = "default" ]; then
    echo "SECURITY: environment variable isp_mysql_master_root_password is empty or 'default'." >&2
    _secrets_missing=1
  fi
fi
if [ "$_secrets_missing" = "1" ]; then
  echo "SECURITY: refusing to start with default/empty credentials; set real values for the isp_*_password variables." >&2
  exit 1
fi

# Optional runtime-only Fail2ban ignore-list additions (for example from Compose).
# The image itself contains no environment-specific IP addresses.
if [ -n "${FAIL2BAN_IGNOREIP_EXTRA:-}" ]; then
  for _fail2ban_ip in $FAIL2BAN_IGNOREIP_EXTRA; do
    if [[ ! "$_fail2ban_ip" =~ ^[0-9A-Fa-f:./]+$ ]]; then
      echo "SECURITY: invalid FAIL2BAN_IGNOREIP_EXTRA entry." >&2
      exit 1
    fi
    if ! grep -F "$_fail2ban_ip" /etc/fail2ban/jail.local >/dev/null 2>&1; then
      sed -i "/^ignoreip[[:space:]]*=/ s|$| $_fail2ban_ip|" /etc/fail2ban/jail.local
    fi
  done
  unset _fail2ban_ip
fi

# SECURITY: keep the MySQL root password out of argv and shell traces;
# .my.cnf files below are re-rendered root-only at startup.
export MYSQL_PWD="$isp_mysql_root_password"

echo $(grep $(hostname) /etc/hosts | cut -f1) localhost >> /etc/hosts

# Remove regex escapes before hostname is rendered into ISPConfig and Postfix config.
isp_hostname=${isp_hostname//\\/}
export isp_hostname

envsubst < /root/autoinstall.ini > /tmp/ispconfig3_install/install/autoinstall.ini
chmod 600 /tmp/ispconfig3_install/install/autoinstall.ini

printf '%s\n' "$isp_hostname" > /etc/mailname

cd /tmp/ispconfig3_install/install/

if [ -f /usr/local/ispconfig/interface/lib/config.inc.php ]; 
then
  # Fixed: Table already exists
  rm /tmp/ispconfig3_install/install/sql/incremental/upd_dev_collection.sql
	/wait-for-it.sh $isp_mysql_hostname:$isp_mysql_port -- php -q update.php --autoinstall=/tmp/ispconfig3_install/install/autoinstall.ini
else
	/wait-for-it.sh $isp_mysql_hostname:$isp_mysql_port -- php -q install.php --autoinstall=/tmp/ispconfig3_install/install/autoinstall.ini
fi

# Postfix requires a literal hostname; ISPConfig's {myhostname} token is regex-escaped.
postconf -c /etc/postfix -e "myhostname = ${isp_hostname}"
configured_myhostname=$(postconf -c /etc/postfix -h myhostname)
if [ "$configured_myhostname" != "$isp_hostname" ]; then
  echo "Postfix main.cf myhostname mismatch: expected '$isp_hostname', got '$configured_myhostname'" >&2
  exit 1
fi

# Amavis listens for SMTP on 10024; use its SMTP master service, not LMTP.
postconf -c /etc/postfix -e "content_filter = amavis:[127.0.0.1]:10024"
configured_content_filter=$(postconf -c /etc/postfix -h content_filter)
if [ "$configured_content_filter" != "amavis:[127.0.0.1]:10024" ]; then
  echo "Postfix main.cf content_filter mismatch: got '$configured_content_filter'" >&2
  exit 1
fi

# Fix from amavis ownerchip that prevents amavis to start
chown -R amavis: /var/lib/amavis/

# Create dedicated Amavis override file for ISPConfig
# This creates /etc/amavis/conf.d/99-ispconfig-local which loads after 50-user
cat > /etc/amavis/conf.d/99-ispconfig-local << 'EOF'
$max_servers = 1;
$max_requests = 20;
$inet_socket_bind = '127.0.0.1';
EOF

#sed -i "s/^hosts .*$/hosts = $isp_mysql_hostname/g" /etc/postfix/mysql-virtual_outgoing_bcc.cf
sed -i "s/, check_policy_service unix:private\/quota-status$//g" /etc/postfix/main.cf


#echo "UPDATE mysql.user SET Host = '%' WHERE User like 'ispc%';" | mysql -u root -h$isp_mysql_hostname -p$isp_mysql_root_password
#echo "UPDATE mysql.db SET Host = '%' WHERE User like 'ispc%';" | mysql -u root -h$isp_mysql_hostname -p$isp_mysql_root_password
#echo "FLUSH PRIVILEGES;" | mysql -u root -h$isp_mysql_hostname -p$isp_mysql_root_password

# Bugfix ISPconfig mysql error
# SECURITY: pass the DB password via MYSQL_PWD (exported at the top of this
# script), never as a command-line argument (argv is world-readable through
# /proc/<pid>/cmdline).
echo "ALTER TABLE dbispconfig.sys_user MODIFY passwort VARCHAR(140);"  | mysql -u root -h$isp_mysql_hostname -P$isp_mysql_port
echo "FLUSH PRIVILEGES;" | mysql -u root -h$isp_mysql_hostname -P$isp_mysql_port

# SECURITY: root MySQL client credentials for cron jobs (sql_backup.sh).
# Written root-only; the mysql client picks it up automatically.
cat > /root/.my.cnf <<EOF
[client]
user = root
password = "$isp_mysql_root_password"
host = $isp_mysql_hostname
port = $isp_mysql_port
EOF
chmod 600 /root/.my.cnf

# Bugfix ISPconfig missing markerline
envsubst < /root/authmysqlrc.ini > /etc/courier/authmysqlrc
chmod 600 /etc/courier/authmysqlrc

# SECURITY: re-render the MySQL client configs from the real password so no
# credential lives in the image; the mysql client reads them automatically.
sed -i "s|^password = .*|password = \"$isp_mysql_root_password\"|" /etc/mysql/ubuntu.cnf /etc/mysql/debian.cnf
chmod 600 /etc/mysql/ubuntu.cnf /etc/mysql/debian.cnf

# configure phpmyadmin
# SECURITY: random cookie-auth secret per boot unless the operator provides one
if [ -z "$isp_phpmyadmin_blowfish_secret" ]; then
  export isp_phpmyadmin_blowfish_secret="$(openssl rand -hex 16)"
fi
envsubst < /root/phpmyadmin.ini > /etc/phpmyadmin/config.inc.php
chmod 600 /etc/phpmyadmin/config.inc.php

# SECURITY: random Roundcube session key (24 chars) per boot unless provided.
if [ -z "$isp_roundcube_des_key" ]; then
  isp_roundcube_des_key="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
  export isp_roundcube_des_key
fi
if [ -f /etc/roundcube/config.inc.php ] && grep -q '\$isp_roundcube_des_key' /etc/roundcube/config.inc.php; then
  envsubst < /etc/roundcube/config.inc.php > /tmp/roundcube-config.inc.php
  install -m 640 -o www-data -g www-data /tmp/roundcube-config.inc.php /etc/roundcube/config.inc.php
  rm -f /tmp/roundcube-config.inc.php
fi

# Courier's shared index is a regular file, not a directory.
mkdir -p /etc/courier/shared
if [ -d /etc/courier/shared/index ]; then
  rmdir /etc/courier/shared/index || {
    echo "Courier shared index path is a non-empty directory; refusing to remove it" >&2
    exit 1
  }
fi
if [ ! -e /etc/courier/shared/index ]; then
  install -m 0644 /dev/null /etc/courier/shared/index
fi
find /etc/courier/shared -type d -exec chmod 0755 {} +
find /etc/courier/shared -type f -exec chmod 0644 {} +

rm -rf /var/run/saslauthd
ln -sfn /var/spool/postfix/var/run/saslauthd /var/run/saslauthd

screenfetch

/etc/init.d/clamav-daemon start

if [ "$isp_enable_mail" == "y" ];
then
  /etc/init.d/courier-authdaemon start
fi

if [ "$isp_enable_dns" == "y" ];
then
  /etc/init.d/named start
fi

if [ "$isp_enable_nginx" == "y" ];
then
  /etc/init.d/php8.3-fpm start
fi

if [ "$isp_enable_apache" == "y" ];
then
  /etc/init.d/php8.3-fpm start
fi

if [ "$isp_enable_jailkit" == "y" ];
then
  /etc/init.d/sshd start
fi

/etc/init.d/cron restart

unset isp_mysql_root_password
unset isp_mysql_ispconfig_password
unset isp_mysql_master_root_password
unset isp_admin_password
unset isp_mysql_database
unset MYSQL_PWD

# fix rncd erro
chown root:bind /etc/bind/rndc.key
# fix index permission error
chown courier: /etc/courier/shared/index

if [ -f "/var/backup/1st-backup-complete.log" ]; 
then 
    echo "1st Backup file exists. Nothing to do here" 
else 
    /do-1st-backup.sh &
fi

# Postgrey is started by its Supervisor program; do not launch it twice.
/usr/bin/supervisord -c /etc/supervisor/supervisord.conf
