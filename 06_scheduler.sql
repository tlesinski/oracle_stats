-- Optional, run as package owner after receiving CREATE JOB.
-- Job is created disabled. Adjust start_date and repeat_interval before enabling.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
begin
    sys.dbms_scheduler.create_job(
        job_name => 'STATS_CHECK_DAILY',
        job_type => 'PLSQL_BLOCK',
        job_action => q'~
            declare
                l_id number;
                l_status stats_check_runs.status%type;
            begin
                pkg_stats_check.check_database;
                l_id := pkg_stats_check.last_run_id;
                select status into l_status from stats_check_runs where run_id = l_id;
                if l_status <> 'COMPLETE' then
                    raise_application_error(-20084, 'Diagnostic run ' || l_id || ' ended ' || l_status);
                end if;
            end;
        ~',
        start_date => current_timestamp,
        repeat_interval => 'FREQ=DAILY;BYHOUR=6;BYMINUTE=0;BYSECOND=0',
        enabled => false,
        auto_drop => false,
        comments => 'Read-only optimizer statistics diagnostics with persistent report');
end;
/
-- exec sys.dbms_scheduler.enable('STATS_CHECK_DAILY');
