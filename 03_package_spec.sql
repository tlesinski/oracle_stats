create or replace package pkg_stats_check authid definer as
    procedure check_database(p_detail in varchar2 default 'N');
    procedure check_schema(p_owner in varchar2, p_detail in varchar2 default 'N');
    procedure check_table(p_owner in varchar2, p_table in varchar2);
    procedure check_partitions(p_owner in varchar2, p_table in varchar2);
    procedure check_subpartitions(p_owner in varchar2, p_table in varchar2);
    procedure check_indexes(p_owner in varchar2, p_table in varchar2);
    procedure check_columns(p_owner in varchar2, p_table in varchar2);
    procedure check_histograms(p_owner in varchar2, p_table in varchar2);
    procedure check_preferences(p_owner in varchar2, p_table in varchar2);
    procedure check_incremental(p_owner in varchar2, p_table in varchar2);
    procedure check_locked_stats(p_owner in varchar2, p_table in varchar2);
    procedure check_history(p_owner in varchar2 default null, p_table in varchar2 default null);
    procedure check_auto_stats;
    procedure check_system_stats;
    function last_run_id return number;
end pkg_stats_check;
/
show errors package pkg_stats_check
