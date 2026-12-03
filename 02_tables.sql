
create table stats_check_settings (
    settings_id number primary key check (settings_id = 1),
    history_days number(4) not null check (history_days between 1 and 3650),
    event_limit number(5) not null check (event_limit between 1 and 10000),
    dml_pct number not null check (dml_pct > 0),
    row_gap_pct number not null check (row_gap_pct > 0)
);

insert into stats_check_settings values (1, 14, 100, 25, 30);

create table stats_check_exclusions (
    owner_name varchar2(128 byte) not null,
    table_name varchar2(128 byte),
    reason varchar2(1000 char),
    constraint sc_exclusion_uq unique (owner_name, table_name)
);

create table stats_check_rules (
    check_code varchar2(40 byte) primary key,
    enabled char(1) default 'Y' not null check (enabled in ('Y','N')),
    severity varchar2(8 byte) not null check (severity in ('INFO','WARNING','CRITICAL')),
    recommendation varchar2(1000 char)
);

insert into stats_check_rules values ('TABLE_STATS_SNAPSHOT', 'Y', 'INFO', null);
insert into stats_check_rules values ('MISSING_STATS', 'Y', 'INFO', 'Verify the object has data and needs published optimizer statistics.');
insert into stats_check_rules values ('GLOBAL_STATS_MISSING', 'Y', 'INFO', 'Verify table-level statistics and the intended granularity before gathering.');
insert into stats_check_rules values ('STALE_STATS', 'Y', 'WARNING', 'Review the collection policy and verify the stale flag after the next maintenance window.');
insert into stats_check_rules values ('STATS_LOCKED', 'Y', 'INFO', 'Confirm the lock matches the maintenance policy.');
insert into stats_check_rules values ('LOCKED_STALE_STATS', 'Y', 'INFO', 'Confirm that preserving locked statistics despite changes is intentional.');
insert into stats_check_rules values ('DML_ACTIVITY', 'Y', 'INFO', 'Review DML volume relative to the stored row estimate.');
insert into stats_check_rules values ('ROW_ESTIMATE_GAP', 'N', 'INFO', 'Compare collection dates, granularity and sampling before interpreting the estimates.');
insert into stats_check_rules values ('INDEX_STATS_MISSING', 'Y', 'INFO', 'Check index type, usability and whether it has entries.');
insert into stats_check_rules values ('INDEX_STATS_STALE', 'Y', 'WARNING', 'Review the Oracle stale flag, index usability and collection policy.');
insert into stats_check_rules values ('INDEX_STATS_LOCKED', 'Y', 'INFO', 'Confirm the index statistics lock is intentional.');
insert into stats_check_rules values ('COLUMN_STATS_MISSING', 'Y', 'INFO', 'Check the datatype, collection policy and whether the object has data.');
insert into stats_check_rules values ('COLUMN_STATS', 'Y', 'INFO', null);
insert into stats_check_rules values ('HISTOGRAM', 'Y', 'INFO', 'Review histogram relevance against workload and plans.');
insert into stats_check_rules values ('TABLE_PREFERENCE', 'Y', 'INFO', null);
insert into stats_check_rules values ('GLOBAL_PREFERENCE', 'Y', 'INFO', null);
insert into stats_check_rules values ('INCREMENTAL_STATE', 'Y', 'INFO', 'Review maintenance policy and synopsis coverage if required.');
insert into stats_check_rules values ('INCREMENTAL_SYNOPSIS', 'Y', 'INFO', null);
insert into stats_check_rules values ('AUTO_WINDOW', 'Y', 'INFO', null);
insert into stats_check_rules values ('STATS_HISTORY', 'Y', 'INFO', null);
insert into stats_check_rules values ('STATS_OPERATION', 'Y', 'INFO', null);
insert into stats_check_rules values ('AUTO_CLIENT', 'Y', 'INFO', null);
insert into stats_check_rules values ('AUTO_EXECUTION', 'Y', 'INFO', null);
insert into stats_check_rules values ('SYSTEM_STAT', 'Y', 'INFO', null);

create table stats_check_runs (
    run_id number generated always as identity primary key,
    check_scope varchar2(24 byte) not null,
    requested_owner varchar2(128 byte),
    requested_table varchar2(128 byte),
    detail_mode char(1),
    container_name varchar2(128 byte),
    requested_by varchar2(128 byte) not null,
    started_at timestamp with time zone not null,
    finished_at timestamp with time zone,
    status varchar2(10 byte) not null check (status in ('RUNNING','COMPLETE','PARTIAL','FAILED')),
    result_count number default 0 not null,
    error_count number default 0 not null
);

create table stats_check_results (
    result_id number generated always as identity primary key,
    run_id number not null references stats_check_runs(run_id) on delete cascade,
    check_code varchar2(40 byte) not null,
    severity varchar2(8 byte) not null check (severity in ('INFO','WARNING','CRITICAL','ERROR')),
    object_type varchar2(24 byte) not null,
    owner_name varchar2(128 byte),
    table_name varchar2(128 byte),
    partition_name varchar2(128 byte),
    subpartition_name varchar2(128 byte),
    index_owner varchar2(128 byte),
    index_name varchar2(128 byte),
    column_name varchar2(128 byte),
    observed_date date,
    observed_at timestamp with time zone,
    metric_value number,
    detail varchar2(4000 byte),
    recommendation varchar2(1000 char),
    segment_bytes number,
    segment_count number,
    segment_tablespace varchar2(128 byte),
    num_rows number,
    blocks number,
    empty_blocks number,
    avg_space number,
    last_analyzed date
);

create index sc_results_run_ix on stats_check_results(run_id, severity, result_id);
create index sc_runs_started_ix on stats_check_runs(started_at);
commit;

create or replace view v_stats_check_targets as
select t.owner, t.table_name, t.partitioned
from sys.dba_tables t
join sys.dba_users u on u.username = t.owner and u.oracle_maintained = 'N'
where t.temporary = 'N'
  and t.nested = 'NO'
  and t.secondary = 'N'
  and (t.iot_type is null or t.iot_type = 'IOT')
  and nvl(t.dropped, 'NO') = 'NO'
  and not exists (
      select 1 from sys.dba_external_tables x
      where x.owner = t.owner and x.table_name = t.table_name
  )
  and not exists (
      select 1 from stats_check_exclusions x
      where x.owner_name = t.owner
        and (x.table_name is null or x.table_name = t.table_name)
  )
  and (t.owner <> sys_context('USERENV', 'CURRENT_USER')
       or t.table_name not in ('STATS_CHECK_SETTINGS', 'STATS_CHECK_EXCLUSIONS',
                               'STATS_CHECK_RULES', 'STATS_CHECK_RUNS', 'STATS_CHECK_RESULTS'));
