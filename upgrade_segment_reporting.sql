-- As SYS in the target PDB, first grant SELECT ON SYS.DBA_SEGMENTS to the package owner.
-- Then run this script in SQL*Plus / SQLcl as the package owner.
-- Adds segment allocation and table statistics fields to an existing installation.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define off

declare
    procedure add_column_if_missing(p_name varchar2, p_type varchar2) is
        l_count number;
    begin
        select count(*) into l_count from user_tab_columns
        where table_name = 'STATS_CHECK_RESULTS' and column_name = p_name;
        if l_count = 0 then
            execute immediate 'alter table stats_check_results add (' || p_name || ' ' || p_type || ')';
        end if;
    end;
begin
    add_column_if_missing('SEGMENT_BYTES', 'number');
    add_column_if_missing('SEGMENT_COUNT', 'number');
    add_column_if_missing('SEGMENT_TABLESPACE', 'varchar2(128 byte)');
    add_column_if_missing('NUM_ROWS', 'number');
    add_column_if_missing('BLOCKS', 'number');
    add_column_if_missing('EMPTY_BLOCKS', 'number');
    add_column_if_missing('AVG_SPACE', 'number');
    add_column_if_missing('LAST_ANALYZED', 'date');
end;
/
insert into stats_check_rules (check_code, enabled, severity)
select 'TABLE_STATS_SNAPSHOT', 'Y', 'INFO' from dual
where not exists (select 1 from stats_check_rules where check_code = 'TABLE_STATS_SNAPSHOT');
commit;

@@04_package_body.sql
@@05_views.sql

declare
    l_count number;
begin
    select count(*) into l_count from user_objects
    where status = 'VALID'
      and ((object_name = 'PKG_STATS_CHECK' and object_type = 'PACKAGE BODY')
        or (object_name = 'V_STATS_CHECK_REPORT' and object_type = 'VIEW'));
    if l_count <> 2 then
        raise_application_error(-20085, 'Segment reporting upgrade did not compile. Review compiler errors.');
    end if;
end;
/
set define on
