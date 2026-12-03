
create or replace package body pkg_stats_check as
    g_last_run_id number;

    function last_run_id return number is
    begin
        return g_last_run_id;
    end last_run_id;

    procedure run_check(p_scope in varchar2, p_owner in varchar2 default null,
                        p_table in varchar2 default null, p_detail in varchar2 default 'N') is
        pragma autonomous_transaction;
        l_scope constant varchar2(24) := p_scope;
        l_owner varchar2(128);
        l_table varchar2(128);
        l_run number;
        l_settings stats_check_settings%rowtype;
        l_since timestamp with time zone;
        l_event_limit pls_integer;
        l_found number;
        l_count number;
        l_errors pls_integer := 0;
        l_completed pls_integer := 0;
        l_error varchar2(4000);

        function rule_enabled(p_code in varchar2) return boolean is
            l_enabled number;
        begin
            select count(*) into l_enabled from stats_check_rules
            where check_code = p_code and enabled = 'Y';
            return l_enabled = 1;
        end rule_enabled;

        procedure emit(p_code in varchar2, p_type in varchar2, p_detail in varchar2,
                       p_metric in number default null) is
        begin
            insert into stats_check_results (
                run_id, check_code, severity, recommendation, object_type, detail, metric_value)
            select l_run, check_code, severity, recommendation, p_type, p_detail, p_metric
            from stats_check_rules where check_code = p_code and enabled = 'Y';
        end emit;

        procedure record_error(p_phase in varchar2, p_error in varchar2) is
        begin
            insert into stats_check_results (
                run_id, check_code, severity, object_type, owner_name, table_name, detail, recommendation)
            values (
                l_run, 'CHECK_ERROR', 'ERROR', p_phase, l_owner, l_table, p_error,
                'Review the Oracle error, dictionary privileges and release compatibility.');
            l_errors := l_errors + 1;
        end record_error;

        procedure finish_run(p_status in varchar2) is
        begin
            select count(*) into l_count from stats_check_results where run_id = l_run;
            update stats_check_runs set status = p_status, finished_at = systimestamp,
                result_count = l_count, error_count = l_errors where run_id = l_run;
            commit;
        end finish_run;

        procedure check_phase(p_phase in varchar2) is
            l_phase constant varchar2(24) := p_phase;
            l_incremental varchar2(4000);
            l_inc_level varchar2(4000);
            l_inc_stale varchar2(4000);
            l_system_status varchar2(4000);
            l_start date;
            l_stop date;
            l_value number;
            l_phase_error varchar2(4000);
        begin
            savepoint sc_phase;
            case l_phase
            when 'TABLE_STATS' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, observed_date, metric_value, detail,
                    num_rows, blocks, empty_blocks, avg_space, last_analyzed)
                select l_run, r.check_code, r.severity, r.recommendation, s.object_type,
                       t.owner, t.table_name, s.partition_name, s.subpartition_name,
                       s.last_analyzed, s.num_rows,
                       'Rows=' || s.num_rows || '; stale=' || s.stale_stats ||
                       '; global_stats=' || s.global_stats || '; lock=' || s.stattype_locked,
                       s.num_rows, s.blocks, s.empty_blocks, s.avg_space, s.last_analyzed
                from v_stats_check_targets t
                join sys.dba_tab_statistics s on s.owner = t.owner and s.table_name = t.table_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and nvl(s.scope, 'SHARED') = 'SHARED'
                  and (l_scope not in ('PARTITIONS','SUBPARTITIONS')
                       or s.object_type = case l_scope when 'PARTITIONS' then 'PARTITION' else 'SUBPARTITION' end)
                  and (
                      (l_scope <> 'LOCKED_STATS' and s.last_analyzed is null and s.num_rows is null
                       and r.check_code = case when t.partitioned = 'YES' and s.object_type = 'TABLE'
                                               then 'GLOBAL_STATS_MISSING' else 'MISSING_STATS' end)
                      or (l_scope <> 'LOCKED_STATS' and s.last_analyzed is not null and s.stale_stats = 'YES'
                          and r.check_code = case when s.stattype_locked is null then 'STALE_STATS'
                                                 else 'LOCKED_STALE_STATS' end)
                      or (r.check_code = 'STATS_LOCKED' and s.stattype_locked is not null)
                      or (r.check_code = 'TABLE_STATS_SNAPSHOT'
                          and (l_scope in ('TABLE','PARTITIONS','SUBPARTITIONS')
                               or (l_scope = 'SCHEMA' and p_detail = 'Y'))
                          and (s.last_analyzed is not null or s.num_rows is not null)
                          and nvl(s.stale_stats, 'UNKNOWN') <> 'YES'
                          and s.stattype_locked is null)
                  );
            when 'SEGMENTS' then
                merge into stats_check_results d
                using (
                    with findings as (
                        select result_id, object_type, owner_name, table_name,
                               index_owner, index_name, partition_name, subpartition_name
                        from stats_check_results
                        where run_id = l_run
                          and check_code in ('MISSING_STATS','GLOBAL_STATS_MISSING','INDEX_STATS_MISSING')
                    ), allocation as (
                        select f.result_id, sum(s.bytes) segment_bytes, count(*) segment_count,
                               case when count(distinct s.tablespace_name) = 1
                                    then min(s.tablespace_name) end segment_tablespace
                        from findings f
                        join sys.dba_segments s
                          on s.owner = coalesce(f.index_owner, f.owner_name)
                         and s.segment_name = coalesce(f.index_name, f.table_name)
                        where (f.object_type = 'TABLE' and
                               s.segment_type in ('TABLE', 'TABLE PARTITION', 'TABLE SUBPARTITION'))
                           or (f.object_type = 'INDEX' and
                               s.segment_type in ('INDEX', 'INDEX PARTITION', 'INDEX SUBPARTITION'))
                           or (f.object_type = 'PARTITION' and
                               ((s.segment_type = 'TABLE PARTITION' and s.partition_name = f.partition_name)
                                or (s.segment_type = 'TABLE SUBPARTITION' and exists (
                                    select 1 from sys.dba_tab_subpartitions p
                                    where p.table_owner = f.owner_name and p.table_name = f.table_name
                                      and p.partition_name = f.partition_name
                                      and p.subpartition_name = s.partition_name
                                ))))
                           or (f.object_type = 'INDEX_PARTITION' and
                               ((s.segment_type = 'INDEX PARTITION' and s.partition_name = f.partition_name)
                                or (s.segment_type = 'INDEX SUBPARTITION' and exists (
                                    select 1 from sys.dba_ind_subpartitions p
                                    where p.index_owner = f.index_owner and p.index_name = f.index_name
                                      and p.partition_name = f.partition_name
                                      and p.subpartition_name = s.partition_name
                                ))))
                           or (f.object_type = 'SUBPARTITION' and s.segment_type = 'TABLE SUBPARTITION'
                               and s.partition_name = f.subpartition_name)
                           or (f.object_type = 'INDEX_SUBPARTITION' and s.segment_type = 'INDEX SUBPARTITION'
                               and s.partition_name = f.subpartition_name)
                        group by f.result_id
                    )
                    select f.result_id, a.segment_bytes, nvl(a.segment_count, 0) segment_count,
                           a.segment_tablespace
                    from findings f left join allocation a on a.result_id = f.result_id
                ) a
                on (d.result_id = a.result_id)
                when matched then update set d.segment_bytes = a.segment_bytes,
                    d.segment_count = a.segment_count, d.segment_tablespace = a.segment_tablespace;
            when 'DML' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, s.object_type,
                       t.owner, t.table_name, s.partition_name, s.subpartition_name,
                       m.timestamp,
                       round(100 * (nvl(m.inserts,0) + nvl(m.updates,0) + nvl(m.deletes,0))
                             / nullif(s.num_rows,0), 2),
                       'Approximate monitored DML; inserts=' || m.inserts ||
                       '; updates=' || m.updates || '; deletes=' || m.deletes ||
                       '; stored rows=' || s.num_rows
                from v_stats_check_targets t
                join sys.dba_tab_statistics s on s.owner = t.owner and s.table_name = t.table_name
                join sys.dba_tab_modifications m on m.table_owner = s.owner and m.table_name = s.table_name
                    and decode(m.partition_name, s.partition_name, 1, 0) = 1
                    and decode(m.subpartition_name, s.subpartition_name, 1, 0) = 1
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and r.check_code = 'DML_ACTIVITY'
                  and (l_scope not in ('PARTITIONS','SUBPARTITIONS')
                       or s.object_type = case l_scope when 'PARTITIONS' then 'PARTITION' else 'SUBPARTITION' end)
                  and s.num_rows > 0 and nvl(m.truncated, 'NO') = 'NO'
                  and m.timestamp >= s.last_analyzed
                  and 100 * (nvl(m.inserts,0) + nvl(m.updates,0) + nvl(m.deletes,0))
                      >= l_settings.dml_pct * s.num_rows;
            when 'ROW_GAP' then
                if rule_enabled('ROW_ESTIMATE_GAP') then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'TABLE',
                       t.owner, t.table_name, g.last_analyzed,
                       round(100 * abs(sum(p.num_rows) - g.num_rows) / nullif(g.num_rows, 0), 2),
                       'Global estimate=' || g.num_rows || '; sum of partition estimates=' || sum(p.num_rows)
                from v_stats_check_targets t
                join sys.dba_tab_statistics g on g.owner = t.owner and g.table_name = t.table_name
                    and g.object_type = 'TABLE'
                join sys.dba_tab_statistics p on p.owner = t.owner and p.table_name = t.table_name
                    and p.object_type = 'PARTITION'
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and r.check_code = 'ROW_ESTIMATE_GAP'
                  and g.num_rows > 0 and g.stale_stats = 'NO' and g.user_stats = 'NO'
                group by t.owner, t.table_name, g.last_analyzed, g.num_rows,
                         r.check_code, r.severity, r.recommendation
                having count(*) = count(case when p.num_rows is not null and p.stale_stats = 'NO'
                                      and p.user_stats = 'NO'
                                      and trunc(p.last_analyzed) = trunc(g.last_analyzed) then 1 end)
                   and 100 * abs(sum(p.num_rows) - g.num_rows) >= l_settings.row_gap_pct * g.num_rows;
            end if;
            when 'INDEXES' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, index_owner, index_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation,
                       case when s.object_type = 'INDEX' then 'INDEX' else 'INDEX_' || s.object_type end,
                       t.owner, t.table_name, s.partition_name, s.subpartition_name,
                       s.owner, s.index_name, s.last_analyzed, s.num_rows,
                       i.index_type || '; status=' || case s.object_type
                           when 'INDEX' then i.status when 'PARTITION' then ip.status else isp.status end ||
                       '; visibility=' || i.visibility || '; stale=' || s.stale_stats ||
                       '; lock=' || s.stattype_locked || '; distinct keys=' || s.distinct_keys
                from v_stats_check_targets t
                join sys.dba_ind_statistics s on s.table_owner = t.owner and s.table_name = t.table_name
                join sys.dba_indexes i on i.owner = s.owner and i.index_name = s.index_name
                left join sys.dba_ind_partitions ip on s.object_type = 'PARTITION'
                    and ip.index_owner = s.owner and ip.index_name = s.index_name
                    and ip.partition_name = s.partition_name
                left join sys.dba_ind_subpartitions isp on s.object_type = 'SUBPARTITION'
                    and isp.index_owner = s.owner and isp.index_name = s.index_name
                    and isp.subpartition_name = s.subpartition_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and i.index_type in ('NORMAL','NORMAL/REV','BITMAP','FUNCTION-BASED NORMAL',
                                       'FUNCTION-BASED NORMAL/REV','FUNCTION-BASED BITMAP','IOT - TOP')
                  and nvl(s.scope, 'SHARED') = 'SHARED'
                  and (
                      (r.check_code = 'INDEX_STATS_LOCKED' and s.stattype_locked is not null)
                      or (l_scope <> 'LOCKED_STATS' and (case s.object_type
                              when 'INDEX' then i.status when 'PARTITION' then ip.status else isp.status
                           end) in ('VALID','USABLE','N/A')
                          and i.visibility = 'VISIBLE'
                          and ((r.check_code = 'INDEX_STATS_MISSING' and s.last_analyzed is null
                                and s.num_rows is null)
                               or (r.check_code = 'INDEX_STATS_STALE' and s.stattype_locked is null
                                   and s.last_analyzed is not null and s.stale_stats = 'YES')))
                  );
            when 'COLUMNS' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, column_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'TABLE',
                       t.owner, t.table_name, null, null, s.column_name,
                       s.last_analyzed,
                       case when r.check_code = 'HISTOGRAM' then s.num_buckets else s.num_distinct end,
                       case when r.check_code = 'HISTOGRAM' then
                           s.histogram || '; buckets=' || s.num_buckets
                       else 'NDV=' || s.num_distinct || '; nulls=' || s.num_nulls ||
                            '; sample=' || s.sample_size
                       end
                from v_stats_check_targets t
                join sys.dba_tab_columns s on s.owner = t.owner and s.table_name = t.table_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and (
                      (l_scope <> 'COLUMNS' and r.check_code = 'HISTOGRAM'
                       and s.histogram <> 'NONE')
                      or (l_scope <> 'HISTOGRAMS' and r.check_code =
                          case when s.last_analyzed is null and s.num_distinct is null
                               then 'COLUMN_STATS_MISSING' else 'COLUMN_STATS' end)
                  );
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, column_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'PARTITION',
                       t.owner, t.table_name, s.partition_name, null, s.column_name,
                       s.last_analyzed,
                       case when r.check_code = 'HISTOGRAM' then s.num_buckets else s.num_distinct end,
                       case when r.check_code = 'HISTOGRAM' then
                           s.histogram || '; buckets=' || s.num_buckets || '; notes=' || s.notes
                       else 'NDV=' || s.num_distinct || '; nulls=' || s.num_nulls ||
                            '; sample=' || s.sample_size || '; notes=' || s.notes
                       end
                from v_stats_check_targets t
                join sys.dba_part_col_statistics s on s.owner = t.owner and s.table_name = t.table_name
                join sys.dba_tab_columns c on c.owner = s.owner
                    and c.table_name = s.table_name and c.column_name = s.column_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and (
                      (l_scope <> 'COLUMNS' and r.check_code = 'HISTOGRAM'
                       and s.histogram <> 'NONE' and nvl(s.notes, '-') not like '%HIST_FOR_INCREM_STATS%')
                      or (l_scope <> 'HISTOGRAMS' and r.check_code =
                          case when s.last_analyzed is null and s.num_distinct is null
                               then 'COLUMN_STATS_MISSING' else 'COLUMN_STATS' end)
                  );
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, subpartition_name, column_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'SUBPARTITION',
                       t.owner, t.table_name, p.partition_name, s.subpartition_name, s.column_name,
                       s.last_analyzed,
                       case when r.check_code = 'HISTOGRAM' then s.num_buckets else s.num_distinct end,
                       case when r.check_code = 'HISTOGRAM' then
                           s.histogram || '; buckets=' || s.num_buckets || '; notes=' || s.notes
                       else 'NDV=' || s.num_distinct || '; nulls=' || s.num_nulls ||
                            '; sample=' || s.sample_size || '; notes=' || s.notes
                       end
                from v_stats_check_targets t
                join sys.dba_subpart_col_statistics s on s.owner = t.owner and s.table_name = t.table_name
                join sys.dba_tab_columns c on c.owner = s.owner
                    and c.table_name = s.table_name and c.column_name = s.column_name
                join sys.dba_tab_subpartitions p on p.table_owner = s.owner
                    and p.table_name = s.table_name and p.subpartition_name = s.subpartition_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and (
                      (l_scope <> 'COLUMNS' and r.check_code = 'HISTOGRAM'
                       and s.histogram <> 'NONE' and nvl(s.notes, '-') not like '%HIST_FOR_INCREM_STATS%')
                      or (l_scope <> 'HISTOGRAMS' and r.check_code =
                          case when s.last_analyzed is null and s.num_distinct is null
                               then 'COLUMN_STATS_MISSING' else 'COLUMN_STATS' end)
                  );
            when 'PREFERENCES' then
                if rule_enabled('GLOBAL_PREFERENCE') then
                    for p in (select column_value as name from table(sys.odcivarchar2list(
                        'ESTIMATE_PERCENT','METHOD_OPT','STALE_PERCENT','GRANULARITY','CASCADE',
                        'DEGREE','NO_INVALIDATE','PUBLISH','INCREMENTAL','INCREMENTAL_LEVEL',
                        'INCREMENTAL_STALENESS','APPROXIMATE_NDV_ALGORITHM',
                        'PREFERENCE_OVERRIDES_PARAMETER','AUTO_STAT_EXTENSIONS','CONCURRENT')))
                    loop
                        emit('GLOBAL_PREFERENCE', 'PREFERENCE',
                             p.name || '=' || sys.dbms_stats.get_prefs(p.name));
                    end loop;
                end if;

                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'PREFERENCE',
                       t.owner, t.table_name, p.preference_name || '=' || substr(p.preference_value, 1, 950)
                from v_stats_check_targets t
                join sys.dba_tab_stat_prefs p on p.owner = t.owner and p.table_name = t.table_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                  and r.check_code = 'TABLE_PREFERENCE';
            when 'INCREMENTAL' then
                if rule_enabled('INCREMENTAL_STATE') then
                    l_incremental := sys.dbms_stats.get_prefs('INCREMENTAL');
                    l_inc_level := sys.dbms_stats.get_prefs('INCREMENTAL_LEVEL');
                    l_inc_stale := sys.dbms_stats.get_prefs('INCREMENTAL_STALENESS');
                    insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'TABLE',
                       t.owner, t.table_name,
                           'INCREMENTAL=' || nvl(p.inc, l_incremental) ||
                           '; INCREMENTAL_LEVEL=' || nvl(p.inc_level, l_inc_level) ||
                           '; INCREMENTAL_STALENESS=' || nvl(p.inc_stale, l_inc_stale)
                from v_stats_check_targets t
                    left join (
                        select owner, table_name,
                               max(case when preference_name = 'INCREMENTAL' then preference_value end) inc,
                               max(case when preference_name = 'INCREMENTAL_LEVEL' then preference_value end) inc_level,
                               max(case when preference_name = 'INCREMENTAL_STALENESS' then preference_value end) inc_stale
                        from sys.dba_tab_stat_prefs
                        where preference_name in ('INCREMENTAL','INCREMENTAL_LEVEL','INCREMENTAL_STALENESS')
                          and (l_owner is null or owner = l_owner)
                          and (l_table is null or table_name = l_table)
                        group by owner, table_name
                    ) p on p.owner = t.owner and p.table_name = t.table_name
                join stats_check_rules r on r.enabled = 'Y'
                where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table)
                      and r.check_code = 'INCREMENTAL_STATE'
                      and (t.partitioned = 'YES' or nvl(p.inc, l_incremental) = 'TRUE'
                           or nvl(p.inc_level, l_inc_level) = 'TABLE');
                end if;
            when 'INCREMENTAL_SYNOPSIS' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, partition_name, observed_date, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'PARTITION',
                       t.owner, t.table_name, c.partition_name, max(c.last_analyzed), count(*),
                       'Column rows with synopsis markers in DBA_PART_COL_STATISTICS.NOTES'
                from v_stats_check_targets t
                join sys.dba_part_col_statistics c on c.owner = t.owner and c.table_name = t.table_name
                join stats_check_rules r on r.check_code = 'INCREMENTAL_SYNOPSIS' and r.enabled = 'Y'
                where t.owner = l_owner and t.table_name = l_table
                  and (c.notes like '%HYPERLOGLOG%' or c.notes like '%ADAPTIVE_SAMPLING%'
                       or c.notes like '%INCREMENTAL%')
                group by r.check_code, r.severity, r.recommendation, t.owner, t.table_name, c.partition_name;
            when 'HISTORY' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    owner_name, table_name, observed_at, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'TABLE',
                       h.owner, h.table_name, h.stats_update_time, 'Recorded table statistics update'
                from (select h.owner, h.table_name, h.stats_update_time
                  from v_stats_check_targets t
                  join sys.dba_tab_stats_history h on h.owner = t.owner and h.table_name = t.table_name
                  where (l_owner is null or t.owner = l_owner)
                  and (l_table is null or t.table_name = l_table) and h.stats_update_time >= l_since
                  order by h.stats_update_time desc, h.owner, h.table_name
                  fetch first l_event_limit rows only) h
                join stats_check_rules r on r.enabled = 'Y'
                where r.check_code = 'STATS_HISTORY';
            when 'OPERATIONS' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    observed_at, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'DATABASE',
                       o.start_time, o.id,
                       substr(o.operation || '; target=' || o.target || '; status=' || o.status, 1, 500)
                from (select id, operation, target, status, start_time
                  from sys.dba_optstat_operations where start_time >= l_since
                  order by start_time desc, id desc fetch first l_event_limit rows only) o
                join stats_check_rules r on r.enabled = 'Y'
                where r.check_code = 'STATS_OPERATION';
            when 'AUTO_CLIENT' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'AUTOTASK',
                       null, client_name || '=' || status
                from sys.dba_autotask_client
                join stats_check_rules r on r.enabled = 'Y'
                where r.check_code = 'AUTO_CLIENT'
                  and client_name = 'auto optimizer stats collection';

                if rule_enabled('AUTO_CLIENT') then
                    emit('AUTO_CLIENT', 'AUTOTASK', 'AUTO_TASK_STATUS=' ||
                         sys.dbms_stats.get_prefs('AUTO_TASK_STATUS') || '; AUTO_TASK_INTERVAL=' ||
                         sys.dbms_stats.get_prefs('AUTO_TASK_INTERVAL'));
                end if;
            when 'AUTO_WINDOW' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type, observed_at, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'AUTOTASK', w.window_next_time,
                       w.window_name || '; active=' || w.window_active ||
                       '; autotask=' || w.autotask_status || '; optimizer_stats=' || w.optimizer_stats
                from sys.dba_autotask_window_clients w
                join stats_check_rules r on r.check_code = 'AUTO_WINDOW' and r.enabled = 'Y';
            when 'AUTO_EXECUTION' then
                insert into stats_check_results (
                    run_id, check_code, severity, recommendation, object_type,
                    observed_at, metric_value, detail)
                select l_run, r.check_code, r.severity, r.recommendation, 'AUTOTASK',
                       a.start_time, a.failed,
                       a.origin || '; opid=' || a.opid || '; status=' || a.status ||
                       '; completed=' || a.completed || '; timed out=' || a.timed_out
                from (select origin, opid, status, start_time, failed, completed, timed_out
                  from sys.dba_auto_stat_executions where start_time >= l_since
                  order by start_time desc, opid desc fetch first l_event_limit rows only) a
                join stats_check_rules r on r.enabled = 'Y'
                where r.check_code = 'AUTO_EXECUTION';
            when 'SYSTEM_STATS' then
                if rule_enabled('SYSTEM_STAT') then
                    for p in (select column_value as name from table(sys.odcivarchar2list(
                        'CPUSPEEDNW','IOSEEKTIM','IOTFRSPEED','CPUSPEED','SREADTIM',
                        'MREADTIM','MBRC','MAXTHR','SLAVETHR')))
                    loop
                        sys.dbms_stats.get_system_stats(l_system_status, l_start, l_stop,
                                                       p.name, l_value);
                        emit('SYSTEM_STAT', 'SYSTEM',
                             p.name || '; status=' || l_system_status ||
                             '; start=' || to_char(l_start, 'YYYY-MM-DD HH24:MI:SS') ||
                             '; stop=' || to_char(l_stop, 'YYYY-MM-DD HH24:MI:SS'),
                             l_value);
                    end loop;
                end if;
            end case;
            l_completed := l_completed + 1;
        exception
            when others then
                l_phase_error := substr(sqlerrm || chr(10) || sys.dbms_utility.format_error_backtrace, 1, 950);
                rollback to sc_phase;
                record_error(p_phase, l_phase_error);
        end check_phase;

    begin
        g_last_run_id := null;
        if lengthb(p_owner) > 128 or lengthb(p_table) > 128
           or p_detail is null or p_detail not in ('Y','N')
           or (p_table is not null and p_owner is null)
           or (l_scope not in ('DATABASE','HISTORY','AUTO_STATS','SYSTEM_STATS') and p_owner is null)
           or (l_scope not in ('DATABASE','SCHEMA','HISTORY','AUTO_STATS','SYSTEM_STATS') and p_table is null)
        then
            raise_application_error(-20081, 'Invalid scope arguments. Use exact dictionary names and detail Y or N.');
        end if;

        l_owner := p_owner;
        l_table := p_table;
        insert into stats_check_runs (
            check_scope, requested_owner, requested_table, detail_mode,
            container_name, requested_by, started_at, status
        ) values (
            l_scope, l_owner, l_table, p_detail, sys_context('USERENV','CON_NAME'),
            sys_context('USERENV','SESSION_USER'), systimestamp, 'RUNNING'
        ) returning run_id into l_run;
        g_last_run_id := l_run;

        if l_owner is not null then
            if l_table is null then
                select count(*) into l_found from sys.dba_users u
                where u.username = l_owner and u.oracle_maintained = 'N'
                  and not exists (select 1 from stats_check_exclusions x
                                  where x.owner_name = u.username and x.table_name is null);
            else
                select count(*) into l_found from v_stats_check_targets
                where owner = l_owner and table_name = l_table;
            end if;
            if l_found = 0 then
                raise_application_error(-20082, 'Target does not exist or is outside the configured scope.');
            end if;
        end if;

        select * into l_settings from stats_check_settings where settings_id = 1;
        l_since := systimestamp - numtodsinterval(l_settings.history_days, 'DAY');
        l_event_limit := l_settings.event_limit;

        if l_scope in ('DATABASE','SCHEMA','TABLE','PARTITIONS','SUBPARTITIONS','LOCKED_STATS') then
            check_phase('TABLE_STATS');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE','PARTITIONS','SUBPARTITIONS') and rule_enabled('DML_ACTIVITY') then
            check_phase('DML');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE') and rule_enabled('ROW_ESTIMATE_GAP') then
            check_phase('ROW_GAP');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE','INDEXES','LOCKED_STATS') then
            check_phase('INDEXES');
        end if;
        if l_scope in ('COLUMNS','HISTOGRAMS')
           or (l_scope in ('DATABASE','SCHEMA','TABLE') and p_detail = 'Y') then
            check_phase('COLUMNS');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE','PREFERENCES') then
            check_phase('PREFERENCES');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE','INCREMENTAL') then
            check_phase('INCREMENTAL');
        end if;
        if l_scope in ('TABLE','INCREMENTAL') and rule_enabled('INCREMENTAL_SYNOPSIS') then
            check_phase('INCREMENTAL_SYNOPSIS');
        end if;
        if l_scope in ('DATABASE','SCHEMA','TABLE','HISTORY') and rule_enabled('STATS_HISTORY') then
            check_phase('HISTORY');
        end if;
        if (l_scope = 'DATABASE' or (l_scope = 'HISTORY' and l_owner is null))
           and rule_enabled('STATS_OPERATION') then
            check_phase('OPERATIONS');
        end if;
        if l_scope in ('DATABASE','AUTO_STATS') then
            check_phase('AUTO_CLIENT');
            check_phase('AUTO_WINDOW');
            check_phase('AUTO_EXECUTION');
        end if;
        if l_scope in ('DATABASE','SYSTEM_STATS') and rule_enabled('SYSTEM_STAT') then
            check_phase('SYSTEM_STATS');
        end if;

        if l_scope in ('DATABASE','SCHEMA','TABLE','PARTITIONS','SUBPARTITIONS','INDEXES') then
            select count(*) into l_found from stats_check_results
            where run_id = l_run and rownum = 1
              and check_code in ('MISSING_STATS','GLOBAL_STATS_MISSING','INDEX_STATS_MISSING');
            if l_found > 0 then
                check_phase('SEGMENTS');
            end if;
        end if;

        finish_run(case when l_errors = 0 then 'COMPLETE'
                        when l_completed = 0 then 'FAILED' else 'PARTIAL' end);
    exception
        when others then
            if l_run is not null then
                l_error := substr(sqlerrm || chr(10) || sys.dbms_utility.format_error_backtrace, 1, 950);
                begin
                    record_error('RUN', l_error);
                    finish_run('FAILED');
                exception
                    when others then
                        rollback;
                        g_last_run_id := null;
                        raise;
                end;
            else
                rollback;
            end if;
            raise;
    end run_check;

    procedure check_database(p_detail in varchar2 default 'N') is
    begin
        run_check('DATABASE', p_detail => p_detail);
    end check_database;

    procedure check_schema(p_owner in varchar2, p_detail in varchar2 default 'N') is
    begin
        run_check('SCHEMA', p_owner, p_detail => p_detail);
    end check_schema;

    procedure check_table(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('TABLE', p_owner, p_table, 'Y');
    end check_table;

    procedure check_partitions(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('PARTITIONS', p_owner, p_table);
    end check_partitions;

    procedure check_subpartitions(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('SUBPARTITIONS', p_owner, p_table);
    end check_subpartitions;

    procedure check_indexes(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('INDEXES', p_owner, p_table);
    end check_indexes;

    procedure check_columns(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('COLUMNS', p_owner, p_table);
    end check_columns;

    procedure check_histograms(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('HISTOGRAMS', p_owner, p_table);
    end check_histograms;

    procedure check_preferences(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('PREFERENCES', p_owner, p_table);
    end check_preferences;

    procedure check_incremental(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('INCREMENTAL', p_owner, p_table);
    end check_incremental;

    procedure check_locked_stats(p_owner in varchar2, p_table in varchar2) is
    begin
        run_check('LOCKED_STATS', p_owner, p_table);
    end check_locked_stats;

    procedure check_history(p_owner in varchar2 default null, p_table in varchar2 default null) is
    begin
        run_check('HISTORY', p_owner, p_table);
    end check_history;

    procedure check_auto_stats is
    begin
        run_check('AUTO_STATS');
    end check_auto_stats;

    procedure check_system_stats is
    begin
        run_check('SYSTEM_STATS');
    end check_system_stats;
end pkg_stats_check;
/
show errors package body pkg_stats_check
