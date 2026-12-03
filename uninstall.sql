-- Destructive: drops the package, configuration and all historical results.
-- Run only as the installation owner in the target container.
whenever oserror exit failure rollback
whenever sqlerror exit sql.sqlcode rollback
declare
    l_count number;
begin
    select count(*) into l_count from user_scheduler_jobs where job_name = 'STATS_CHECK_DAILY';
    if l_count = 1 then
        sys.dbms_scheduler.drop_job('STATS_CHECK_DAILY');
    end if;
end;
/
drop view v_stats_check_report;
drop package pkg_stats_check;
drop view v_stats_check_targets;
drop table stats_check_results purge;
drop table stats_check_runs purge;
drop table stats_check_rules purge;
drop table stats_check_exclusions purge;
drop table stats_check_settings purge;
