
## v3.2.12-1

- UPDATE: Baseimage to Ubuntu Jammy

## v3.2.12-3-noble

- SECURITY: startup guard refuses default/empty credentials (isp_mysql_root_password,
  isp_mysql_ispconfig_password, isp_admin_password; master password in multiserver mode).
- SECURITY: no DB passwords in repo/image: mysql client cnf files are placeholders, rendered
  root-only (0600) at startup; sql_backup.sh and start.sh no longer pass passwords via argv.
- SECURITY: phpMyAdmin blowfish_secret and Roundcube des_key are randomized per boot unless
  provided via environment.
- SECURITY: ISPConfig source pinned to release tag 3.2.12p1 (was floating master); phpMyAdmin
  dbconfig-install no longer uses a hardcoded password.
- SECURITY: removed broken courier-auth fail2ban jail (its filter never existed); clamd
  LocalSocketMode 666 -> 660; SQL backups 0600/0700.
