-- Optional. As SYS after install.sql, in the same container:
-- @01_system_stats_grant.sql STATS_DIAG
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define on
define sc_owner = &1

grant gather_system_statistics to &sc_owner;
grant gather_system_statistics to package &sc_owner..pkg_stats_check;

undefine sc_owner
