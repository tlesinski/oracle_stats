-- Optional. As package owner, grant to explicitly selected users or roles.
-- @09_consumer_grants.sql STATS_OPERATORS STATS_REPORTERS
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define on
define sc_operator = &1
define sc_reporter = &2

grant execute on pkg_stats_check to &sc_operator;
grant select on v_stats_check_report to &sc_operator;
grant select on stats_check_runs to &sc_operator;
grant select on v_stats_check_report to &sc_reporter;
grant select on stats_check_runs to &sc_reporter;

undefine sc_operator
undefine sc_reporter
