-- As SYS in the target PDB (or non-CDB): @01_grants.sql STATS_DIAG
-- The destination must be an existing dedicated schema with a tablespace quota.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define on
define sc_owner = &1

grant create session, create table, create view, create procedure to &sc_owner;
grant select on sys.dba_segments to &sc_owner;
grant select on sys.dba_tables to &sc_owner;
grant select on sys.dba_users to &sc_owner;
grant select on sys.dba_external_tables to &sc_owner;
grant select on sys.dba_tab_statistics to &sc_owner;
grant select on sys.dba_tab_modifications to &sc_owner;
grant select on sys.dba_ind_statistics to &sc_owner;
grant select on sys.dba_indexes to &sc_owner;
grant select on sys.dba_ind_partitions to &sc_owner;
grant select on sys.dba_ind_subpartitions to &sc_owner;
grant select on sys.dba_tab_columns to &sc_owner;
grant select on sys.dba_part_col_statistics to &sc_owner;
grant select on sys.dba_subpart_col_statistics to &sc_owner;
grant select on sys.dba_tab_subpartitions to &sc_owner;
grant select on sys.dba_tab_stat_prefs to &sc_owner;
grant select on sys.dba_tab_stats_history to &sc_owner;
grant select on sys.dba_optstat_operations to &sc_owner;
grant select on sys.dba_autotask_client to &sc_owner;
grant select on sys.dba_autotask_window_clients to &sc_owner;
grant select on sys.dba_auto_stat_executions to &sc_owner;
grant execute on sys.dbms_stats to &sc_owner;

-- Optional for 06_scheduler.sql:
-- grant create job to STATS_DIAG;

undefine sc_owner
