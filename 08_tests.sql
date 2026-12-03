
-- Integration tests. Run as package owner in a dedicated test PDB.
-- Requires default configuration, test table quota and edition supporting partitioning.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set serveroutput on
set define off

declare
    c_table constant varchar2(30) := 'Sc Test Fixture';
    c_quoted_table constant varchar2(32) := '"Sc Test Fixture"';
    c_owner constant varchar2(128) := sys_context('USERENV','SESSION_USER');
    l_created boolean := false;
    l_run number;
    l_prev number;
    l_count number;
    l_expected number;
    l_status stats_check_runs.status%type;
    l_before date;
    l_after date;
    l_rows_before number;
    l_rows_after number;
    l_segment_bytes number;

    procedure expect(p_ok in boolean, p_message in varchar2) is
    begin
        if p_ok is null or not p_ok then
            raise_application_error(-20089, p_message);
        end if;
    end expect;

    procedure check_status(p_expected in varchar2 default 'COMPLETE') is
    begin
        l_run := pkg_stats_check.last_run_id;
        select status into l_status from stats_check_runs where run_id = l_run;
        expect(l_status = p_expected, 'Unexpected status ' || l_status || ' for run ' || l_run);
    end check_status;

    procedure expect_result(p_check in varchar2, p_partition in varchar2 default null,
                            p_subpartition in varchar2 default null) is
    begin
        select count(*) into l_count from v_stats_check_report
        where run_id = l_run and check_code = p_check
          and (p_partition is null or partition_name = p_partition)
          and (p_subpartition is null or subpartition_name = p_subpartition);
        expect(l_count > 0, 'Missing ' || p_check || ' in run ' || l_run);
    end expect_result;

    procedure drop_fixture is
    begin
        if l_created then
            execute immediate 'drop table "Sc Test Fixture" purge';
            l_created := false;
        end if;
    end drop_fixture;
begin
    execute immediate q'~
        create table "Sc Test Fixture" (id number not null, bucket number)
        partition by range (id) subpartition by list (bucket) (
            partition p_has values less than (100) (
                subpartition sp_has values (1,2,3,4,5),
                subpartition sp_empty values (default)
            ),
            partition p_empty values less than (maxvalue) (
                subpartition sp_future values (default)
            )
        )
    ~';
    l_created := true;
    execute immediate 'create index sc_test_fixture_ix on "Sc Test Fixture"(id) local';

    pkg_stats_check.check_partitions(c_owner, c_table);
    check_status;
    expect_result('MISSING_STATS', 'P_EMPTY');
    select count(*) into l_count from v_stats_check_report
    where run_id = l_run and severity in ('WARNING','CRITICAL');
    expect(l_count = 0, 'Missing statistics on an empty partition raised an alarm');

    pkg_stats_check.check_subpartitions(c_owner, c_table);
    check_status;
    expect_result('MISSING_STATS', 'P_HAS', 'SP_EMPTY');
    select count(*) into l_count from v_stats_check_report
    where run_id = l_run and check_code = 'MISSING_STATS' and subpartition_name = 'SP_EMPTY'
      and num_rows is null and blocks is null and last_analyzed is null;
    expect(l_count = 1, 'Missing subpartition statistics did not preserve nulls');
    select count(*) into l_count from v_stats_check_report where run_id = l_run and subpartition_name is null;
    expect(l_count = 0, 'Subpartition check included a different level');

    execute immediate 'insert into "Sc Test Fixture" select level, mod(level,5)+1 from dual connect by level <= 50';
    commit;
    sys.dbms_stats.set_table_prefs(c_owner, c_quoted_table, 'INCREMENTAL', 'TRUE');
    sys.dbms_stats.gather_table_stats(c_owner, c_quoted_table, granularity => 'ALL',
        estimate_percent => 100, method_opt => 'FOR ALL COLUMNS SIZE 10', cascade => true);
    sys.dbms_stats.gather_table_stats(c_owner, c_quoted_table, granularity => 'ALL',
        estimate_percent => 100, method_opt => 'FOR ALL COLUMNS SIZE 10', cascade => true);

    select last_analyzed, num_rows into l_before, l_rows_before from user_tables where table_name = c_table;

    pkg_stats_check.check_table(c_owner, c_table);
    check_status;
    expect_result('COLUMN_STATS');
    expect_result('HISTOGRAM');
    expect_result('TABLE_PREFERENCE');
    expect_result('INCREMENTAL_STATE');
    expect_result('STATS_HISTORY');
    select count(*) into l_count
    from v_stats_check_report r
    join sys.dba_tab_statistics s on s.owner = r.owner_name and s.table_name = r.table_name
        and s.object_type = r.object_type and s.partition_name = r.partition_name
        and s.subpartition_name = r.subpartition_name
    where r.run_id = l_run and r.check_code = 'TABLE_STATS_SNAPSHOT'
      and r.subpartition_name = 'SP_HAS' and r.num_rows = 50
      and decode(r.blocks, s.blocks, 1, 0) = 1
      and decode(r.empty_blocks, s.empty_blocks, 1, 0) = 1
      and decode(r.avg_space, s.avg_space, 1, 0) = 1
      and r.last_analyzed = s.last_analyzed;
    expect(l_count = 1, 'Published subpartition snapshot differs from DBA_TAB_STATISTICS');
    pkg_stats_check.check_histograms(c_owner, c_table);
    check_status;
    expect_result('HISTOGRAM');
    select count(*) into l_count from v_stats_check_report
    where run_id = l_run and check_code <> 'HISTOGRAM';
    expect(l_count = 0, 'Histogram check included other column results');
    l_prev := l_run;

    pkg_stats_check.check_indexes(c_owner, c_table);
    check_status;
    expect(l_run <> l_prev, 'Run IDs were reused');
    select count(*) into l_count from v_stats_check_report
    where run_id = l_run and check_code = 'INDEX_STATS_MISSING'
      and index_name = 'SC_TEST_FIXTURE_IX' and partition_name = 'P_HAS';
    expect(l_count = 0, 'Analyzed local index partition reported missing');

    select count(*) into l_expected from sys.dba_ind_statistics
    where table_owner = c_owner and table_name = c_table and stale_stats = 'YES'
      and stattype_locked is null and object_type = 'INDEX' and last_analyzed is not null;
    select count(*) into l_count from v_stats_check_report
    where run_id = l_run and check_code = 'INDEX_STATS_STALE' and object_type = 'INDEX';
    expect(l_count = l_expected, 'Index stale result differs from the Oracle flag');

    select last_analyzed, num_rows into l_after, l_rows_after from user_tables where table_name = c_table;
    expect(l_before = l_after and l_rows_before = l_rows_after and l_rows_after > 0,
           'Published table statistics changed during diagnostics');

    sys.dbms_stats.lock_table_stats(c_owner, c_quoted_table);
    pkg_stats_check.check_locked_stats(c_owner, c_table);
    check_status;
    expect_result('STATS_LOCKED');
    sys.dbms_stats.unlock_table_stats(c_owner, c_quoted_table);

    sys.dbms_stats.delete_table_stats(c_owner, c_quoted_table, partname => 'SP_HAS');
    pkg_stats_check.check_subpartitions(c_owner, c_table);
    check_status;
    select r.segment_bytes, r.segment_count into l_segment_bytes, l_count
    from v_stats_check_report r
    where run_id = l_run and check_code = 'MISSING_STATS' and subpartition_name = 'SP_HAS';
    select bytes into l_expected from sys.dba_segments
    where owner = c_owner and segment_name = c_table and partition_name = 'SP_HAS'
      and segment_type = 'TABLE SUBPARTITION';
    expect(l_segment_bytes = l_expected and l_count = 1, 'Subpartition allocation differs from DBA_SEGMENTS');

    sys.dbms_stats.delete_table_stats(c_owner, c_quoted_table, partname => 'P_HAS');
    pkg_stats_check.check_partitions(c_owner, c_table);
    check_status;
    select r.segment_bytes, r.segment_count into l_segment_bytes, l_count
    from v_stats_check_report r
    where run_id = l_run and check_code = 'MISSING_STATS' and partition_name = 'P_HAS';
    select sum(s.bytes) into l_expected
    from sys.dba_segments s
    join sys.dba_tab_subpartitions p on p.table_owner = s.owner
        and p.table_name = s.segment_name and p.subpartition_name = s.partition_name
    where s.owner = c_owner and s.segment_name = c_table
      and s.segment_type = 'TABLE SUBPARTITION' and p.partition_name = 'P_HAS';
    expect(l_segment_bytes = l_expected and l_count > 0, 'Composite partition allocation differs from its leaves');

    -- Uncommitted caller DML remains invisible to the autonomous check and can be rolled back.
    insert into stats_check_exclusions (owner_name, table_name) values (c_owner, c_table);
    pkg_stats_check.check_partitions(c_owner, c_table);
    check_status;
    rollback;
    select count(*) into l_count from stats_check_exclusions where owner_name = c_owner and table_name = c_table;
    expect(l_count = 0, 'Diagnostic committed caller configuration DML');

    -- Committed exclusion rejects an exact target and leaves an auditable failed run.
    insert into stats_check_exclusions (owner_name, table_name) values (c_owner, c_table);
    commit;
    begin
        pkg_stats_check.check_table(c_owner, c_table);
        raise_application_error(-20089, 'Excluded table was accepted');
    exception
        when others then
            if sqlcode <> -20082 then raise; end if;
    end;
    check_status('FAILED');
    expect_result('CHECK_ERROR');
    delete from stats_check_exclusions where owner_name = c_owner and table_name = c_table;
    commit;

    begin
        pkg_stats_check.check_table(c_owner, null);
        raise_application_error(-20089, 'Null table was accepted');
    exception
        when others then
            if sqlcode <> -20081 then raise; end if;
    end;
    expect(pkg_stats_check.last_run_id is null, 'Invalid input returned an old run ID');

    pkg_stats_check.check_auto_stats;
    check_status;
    expect_result('AUTO_CLIENT');

    drop_fixture;
    dbms_output.put_line('PASS. System statistics require the separate smoke test in README.md.');
exception
    when others then
        rollback;
        if l_created then
            begin
                delete from stats_check_exclusions where owner_name = c_owner and table_name = c_table;
                commit;
                drop_fixture;
            exception
                when others then
                    dbms_output.put_line('Fixture cleanup failed: ' || sqlerrm);
                    rollback;
            end;
        end if;
        raise;
end;
/
set define on
