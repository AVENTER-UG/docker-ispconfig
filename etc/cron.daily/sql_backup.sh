#!/bin/bash
# SECURITY: credentials come from /root/.my.cnf (written by start.sh, mode 600)
# instead of a hardcoded password on the command line (argv is world-readable
# through /proc/<pid>/cmdline).
if [ $SQL_BACKUP = 1 ]
then
BACKUP=/var/backup/sql
NOW="$(date +"%d-%m-%Y_%H%M")"
OLD="$(date +"%d-%m-%Y" -d '-7 day')"
# create directory
mkdir -p "$BACKUP/sql/$NOW/"
chmod 700 "$BACKUP/sql" "$BACKUP/sql/$NOW"
# all databases
mysqldump --defaults-file=/root/.my.cnf --all-databases --single-transaction > "$BACKUP/sql/$NOW/all_databases.sql"
chmod 600 "$BACKUP/sql/$NOW/all_databases.sql"
# backup each base of the database
DBS="$(mysql --defaults-file=/root/.my.cnf -Bse 'show databases')"
for db in $DBS
do
	mysqldump --defaults-file=/root/.my.cnf $db --single-transaction > "$BACKUP/sql/$NOW/$db.sql"
	chmod 600 "$BACKUP/sql/$NOW/$db.sql"
done
# delete old sql
rm -r $BACKUP/sql/$OLD*
fi
