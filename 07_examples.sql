-- Run as package owner in SQL*Plus / SQLcl. Supply exact dictionary names.
-- @07_examples.sql SH SALES
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define on
define sc_target_owner = &1
define sc_target_table = &2

variable sc_run number
begin
    pkg_stats_check.check_table('&sc_target_owner', '&sc_target_table');
    :sc_run := pkg_stats_check.last_run_id;
end;
/
select run_id, status, result_count, error_count from stats_check_runs where run_id = :sc_run;

select severity, check_code, object_type, table_name, partition_name, subpartition_name,
       index_name, column_name, segment_bytes, segment_mib, segment_count,
       segment_tablespace, num_rows, blocks, empty_blocks, avg_space, last_analyzed,
       metric_value, detail, recommendation, suggested_sql
from v_stats_check_report
where run_id = :sc_run
order by case severity when 'ERROR' then 1 when 'CRITICAL' then 2 when 'WARNING' then 3 else 4 end,
         segment_bytes desc nulls last, result_id;

undefine sc_target_owner
undefine sc_target_table

-- The remaining examples are opt-in:
-- exec pkg_stats_check.check_schema('SH');
-- exec pkg_stats_check.check_schema('SH', p_detail => 'Y');
-- exec pkg_stats_check.check_database;
-- exec pkg_stats_check.check_partitions('SH', 'SALES');
-- exec pkg_stats_check.check_subpartitions('SH', 'SALES');
-- exec pkg_stats_check.check_indexes('SH', 'SALES');
-- exec pkg_stats_check.check_columns('SH', 'SALES');
-- exec pkg_stats_check.check_histograms('SH', 'SALES');
-- exec pkg_stats_check.check_preferences('SH', 'SALES');
-- exec pkg_stats_check.check_incremental('SH', 'SALES');
-- exec pkg_stats_check.check_history('SH', 'SALES');
-- exec pkg_stats_check.check_locked_stats('SH', 'SALES');
-- exec pkg_stats_check.check_auto_stats;
-- exec pkg_stats_check.check_system_stats;

-- Example configuration, as owner:
-- insert into stats_check_exclusions values ('STAGING', null, 'Ephemeral objects');
-- update stats_check_rules set enabled = 'N' where check_code = 'DML_ACTIVITY';
-- update stats_check_settings set history_days = 7, event_limit = 50 where settings_id = 1;
-- commit;
