
create or replace view v_stats_check_report as
select r.run_id, r.started_at, r.finished_at, r.status as run_status,
       r.check_scope, r.container_name, r.requested_by,
       d.result_id, d.severity, d.check_code, d.object_type,
       d.owner_name, d.table_name, d.partition_name, d.subpartition_name,
       d.index_owner, d.index_name, d.column_name, d.observed_date, d.observed_at,
       d.metric_value, d.detail, d.recommendation,
       case
           when d.check_code in ('MISSING_STATS', 'GLOBAL_STATS_MISSING', 'STALE_STATS')
            and d.object_type in ('TABLE', 'PARTITION')
            and d.detail like '%; lock=' then
               'begin dbms_stats.gather_table_stats(ownname => ' || chr(39) ||
               replace(chr(34) || d.owner_name || chr(34), chr(39), chr(39) || chr(39)) || chr(39) ||
               ', tabname => ' || chr(39) ||
               replace(chr(34) || d.table_name || chr(34), chr(39), chr(39) || chr(39)) || chr(39) ||
               case when d.object_type = 'PARTITION' then
                   ', partname => ' || chr(39) ||
                   replace(chr(34) || d.partition_name || chr(34), chr(39), chr(39) || chr(39)) || chr(39) ||
                   ', granularity => ' || chr(39) || 'PARTITION' || chr(39)
               else ', granularity => ' || chr(39) || 'GLOBAL' || chr(39) end ||
               '); end;'
       end as suggested_sql,
       d.segment_bytes, round(d.segment_bytes / 1048576, 2) as segment_mib,
       d.segment_count, d.segment_tablespace,
       d.num_rows, d.blocks, d.empty_blocks, d.avg_space, d.last_analyzed
from stats_check_runs r
join stats_check_results d on d.run_id = r.run_id
with read only;
