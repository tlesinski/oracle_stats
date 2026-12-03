-- Run from a fresh SQL*Plus / SQLcl session as the package owner.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
set define off

declare
    l_count number;
begin
    if sys_context('USERENV','CON_NAME') = 'CDB$ROOT' or
       sys_context('USERENV','CON_NAME') = 'PDB$SEED' then
        raise_application_error(-20085, 'Install in the target PDB or non-CDB.');
    end if;
    if sys.dbms_db_version.version < 19 then
        raise_application_error(-20085, 'Oracle Database 19c or later is required.');
    end if;
    select count(*) into l_count from user_objects
    where object_name in ('STATS_CHECK_SETTINGS','STATS_CHECK_EXCLUSIONS','STATS_CHECK_RULES',
                          'STATS_CHECK_RUNS','STATS_CHECK_RESULTS','V_STATS_CHECK_TARGETS',
                          'V_STATS_CHECK_REPORT','PKG_STATS_CHECK','SC_RESULTS_RUN_IX','SC_RUNS_STARTED_IX');
    if l_count > 0 then
        raise_application_error(-20085, 'Install requires a clean schema namespace for package objects.');
    end if;
end;
/
@@02_tables.sql
@@03_package_spec.sql
@@04_package_body.sql
@@05_views.sql

declare
    l_count number;
begin
    select count(*) into l_count from user_objects
    where object_name in ('V_STATS_CHECK_TARGETS','V_STATS_CHECK_REPORT','PKG_STATS_CHECK')
      and object_type in ('VIEW','PACKAGE','PACKAGE BODY') and status = 'VALID';
    if l_count <> 4 then
        raise_application_error(-20085, 'Invalid or missing installation objects. Review compiler errors.');
    end if;
end;
/
prompt PKG_STATS_CHECK installation complete.
set define on
