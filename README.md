# PKG_STATS_CHECK

Diagnose published optimizer statistics in Oracle Database 19c and later. The package reads the data dictionary in the current container and stores results in its own schema. It does not query application tables, flush DML monitoring data, or gather, modify, publish, or lock statistics. `GET_PREFS` and `GET_SYSTEM_STATS` are used for read-only access.

## Installation

1. Have a DBA create a dedicated local schema, such as `STATS_DIAG`, with a tablespace quota. Install in the target PDB or non-CDB.
2. As SYS in that container, run `@01_grants.sql STATS_DIAG`. The definer-rights package requires direct grants on the listed views.
3. Connect as `STATS_DIAG` in a fresh SQL*Plus or SQLcl session and run `@install.sql`. The script validates the package specification, body, and views. Oracle commits DDL as it executes. If installation stops midway, inspect the errors and remove only the objects created by that attempt before retrying.
4. To enable system statistics diagnostics, run `@01_system_stats_grant.sql STATS_DIAG` as SYS after installation. The documented Oracle interface requires the `GATHER_SYSTEM_STATISTICS` role. The script grants the role to the owner and to the package using code-based access control (CBAC). The role also gives the owner capabilities outside the package. With the `SYSTEM_STAT` rule enabled and insufficient privileges, database checks may record `CHECK_ERROR` and finish with status `PARTIAL`. Disable that rule in the configuration if the grant is unsuitable.
5. Optionally use `09_consumer_grants.sql` for operators and report readers. The `EXECUTE` grant allows diagnostics across the container. Report grants expose object names, preferences, and the full run history for this installation. Grant access to trusted roles or users.
6. To schedule checks, grant the owner `CREATE JOB` and run `06_scheduler.sql`. The job is created disabled. Set the desired schedule and start time zone before enabling it. A run with status `PARTIAL` or `FAILED` causes the job to report an error that includes the run ID.

## Usage

```sql
variable sc_run number
begin
    pkg_stats_check.check_table('SH', 'SALES');
    :sc_run := pkg_stats_check.last_run_id;
end;
/
select status, result_count, error_count from stats_check_runs where run_id = :sc_run;
select severity, check_code, object_type, partition_name, subpartition_name,
       index_owner, index_name, column_name, detail, recommendation, suggested_sql
from v_stats_check_report where run_id = :sc_run order by result_id;
```

Pass names exactly as stored in the dictionary and use standard binary comparison. Use uppercase for ordinary identifiers. For quoted identifiers, preserve case and omit the surrounding quotation marks. Static SQL queries receive names as values. `07_examples.sql` uses SQL*Plus text substitution and accepts ordinary identifiers. Use PL/SQL parameters for unusual names.

| Procedures | Scope |
| --- | --- |
| `CHECK_DATABASE`, `CHECK_SCHEMA`, `CHECK_TABLE` | Combined diagnostics. Table checks include column and histogram details. For database and schema checks, enable these details with `p_detail => 'Y'`. Database checks also include AutoTask and system statistics. |
| `CHECK_PARTITIONS`, `CHECK_SUBPARTITIONS` | Statistics and DML activity at the selected level of the table. |
| `CHECK_INDEXES`, `CHECK_LOCKED_STATS` | Index statistics at all levels, or statistics locks on the table and supported indexes. Index partition names can differ from table partition names. |
| `CHECK_COLUMNS`, `CHECK_HISTOGRAMS` | Column statistics availability, number of distinct values, null counts, sample size, histogram type, and bucket count at the table, partition, and subpartition levels. Local details reflect rows available in the dictionary views. |
| `CHECK_PREFERENCES`, `CHECK_INCREMENTAL` | Selected global preferences, explicit table overrides, and effective incremental statistics preferences. Detailed table reports also show evidence of synopses from `DBA_PART_COL_STATISTICS.NOTES`. |
| `CHECK_HISTORY` | Recent recorded statistics changes for the selected scope. Calling it without parameters also includes database-level operations. |
| `CHECK_AUTO_STATS`, `CHECK_SYSTEM_STATS` | AutoTask client status, maintenance windows, and execution history, including high-frequency collection, plus workload and no-workload system statistics. |

Object-specific procedures take the owner and table names. `CHECK_HISTORY` also accepts an owner alone. An explicitly requested object that is excluded or missing produces `ORA-20082` and a failed run record. Invalid argument combinations produce `ORA-20081`.

## Ranking missing statistics by allocated space

For existing installations, grant the package owner direct `SELECT` on
`SYS.DBA_SEGMENTS` and run `@upgrade_segment_reporting.sql` as the owner.
New installations receive the grant and columns through the standard scripts.
Run a new check to capture the segment allocation. Earlier results retain null
segment fields.

```sql
select owner_name, table_name, partition_name, subpartition_name, index_owner,
       index_name, check_code, segment_bytes, segment_mib, segment_count, segment_tablespace
from v_stats_check_report
where run_id = :sc_run
  and check_code in ('MISSING_STATS', 'GLOBAL_STATS_MISSING', 'INDEX_STATS_MISSING')
order by segment_bytes desc nulls last, result_id;
```

Allocation comes from `DBA_SEGMENTS` and is captured during the diagnostic run.
A leaf finding shows its own segment allocation. A table or index finding can
include all its leaf segments, and a composite partition finding includes its
subpartition segments. These totals can overlap within a report. A count of
zero means no matching segment was found. A null count means allocation was
not collected for that finding. The tablespace is shown when all matched
segments share one. The reported bytes measure allocated storage, which may
contain no rows. The mapping covers direct table and index segments and
excludes LOB, cluster, and auxiliary storage. An index-organized table's
top index can be represented by an index finding.

## Recorded table statistics

Table-statistics findings preserve `NUM_ROWS`, `BLOCKS`, `EMPTY_BLOCKS`,
`AVG_SPACE`, and `LAST_ANALYZED` from `DBA_TAB_STATISTICS` at the exact
table, partition, or subpartition level. Explicit checks with
`CHECK_TABLE`, `CHECK_PARTITIONS`, or `CHECK_SUBPARTITIONS` also produce
`TABLE_STATS_SNAPSHOT` entries for published statistics with no stale flag
or lock. Use `CHECK_SCHEMA(p_owner, p_detail => 'Y')` to include these
entries across a schema. Disable the rule to suppress the additional entries.
Default schema checks and database checks omit these entries.

Values represent optimizer statistics at the time of the check. Nulls are
preserved, and an allocated segment can have null statistics. Segment bytes
describe allocated storage. The new fields are populated on new runs after
installation or `@upgrade_segment_reporting.sql`.

## Interpreting results

- `STALE_STATS` and `INDEX_STATS_STALE` reflect Oracle's `YES` flag when an analysis date is available. The missing and stale index checks skip invisible indexes, unsupported index types, and unusable index levels. The age of a statistic alone does not trigger a warning.
- Interpret missing statistics, locks, incremental settings, and AutoTask status in the context of your maintenance policy. A missing analysis date and row estimate produce an `INFO` finding, including for empty partitions. Dictionary metadata cannot reliably confirm the current row count. `GLOBAL_STATS='NO'` can indicate derived statistics and does not by itself trigger `GLOBAL_STATS_MISSING`.
- DML activity is the approximate number of changes since the last statistics collection relative to a positive stored `NUM_ROWS` estimate. The package compares counters at the same object level and skips cases marked as truncated. Oracle's stale flag is independent of this diagnostic threshold. Missing counters leave DML activity unknown.
- The optional `ROW_ESTIMATE_GAP` check is disabled by default. It compares the global estimate with the sum of partition estimates when all partitions have estimates, Oracle marks their statistics as fresh, and the analysis dates fall on the same day as the global statistics. Differences in sampling or collection time can explain a discrepancy.
- A column may legitimately have no histogram. The report reads histogram metadata without accessing endpoint or column values. A synopsis marker in `NOTES` provides positive evidence. Marker coverage depends on the Oracle release and collection method, so the absence of a marker does not trigger an alert.
- A null system statistic may indicate a parameter unavailable in the current mode. An individual maintenance window timeout or a disabled high-frequency AutoTask is not by itself a configuration error.
- `SUGGESTED_SQL` contains statements for DBA review for selected table and partition findings. Before running one manually, check statistics locks, preferences, current data, collection cost, and potential plan impact. Running the suggested statement outside the package can read application data and change statistics.

## Configuration and maintenance

- `STATS_CHECK_SETTINGS` controls the DML and discrepancy thresholds, history window, and limit on recent events per source. `STATS_CHECK_RULES` controls whether a rule is enabled, its severity, and its recommendation. In `STATS_CHECK_EXCLUSIONS`, specify a table name to exclude one table or use null in `TABLE_NAME` to exclude a schema. The diagnostic scope excludes Oracle-maintained schemas, temporary and external tables, internal auxiliary tables, and the package's own tables. Container-wide history can include administrative operations outside that object scope.
- The package uses set-based SQL scoped to the requested owner and table. Cost depends on the number of objects, partitions, and columns in the dictionary. For large deployments, begin with a single schema. Detailed column reports can grow with the number of dictionary entries. Monitor the space used by history and change configuration between runs.
- The package uses an autonomous transaction and commits the report at the end of the run. The caller's changes remain in the caller's transaction. `LAST_RUN_ID` refers to the latest call in the current session. `COMPLETE` indicates that the checks finished. For `PARTIAL` or `FAILED`, review the `CHECK_ERROR` entries. A failed phase rolls back its own results. Validation and run-level failures also raise exceptions. Separate dictionary queries may observe concurrent metadata changes. Ending the session before the commit rolls back the report.
- `OBSERVED_DATE` preserves the dictionary's `DATE` value without assigning a time zone. `OBSERVED_AT` preserves timestamps with a time zone when supplied by the source. The meaning of `METRIC_VALUE` depends on `CHECK_CODE`.
- To enforce retention, periodically delete the oldest completed runs by `STARTED_AT` from `STATS_CHECK_RUNS`. Use small transactions for a large history. The foreign key cascades deletes to the associated results. `uninstall.sql` removes the history, tables, views, package, and its scheduler job. If the owner schema will remain, the DBA can revoke direct grants that are no longer needed.

## Testing and limitations

Run `@08_tests.sql` in a dedicated test PDB with the default package configuration and partitioning available. It creates a fixture table, a local index, and test statistics. It checks empty partitions, subpartitions, histograms, preferences, incremental settings, history, locks, scope, exclusions, transaction isolation, and AutoTask. Test runs remain in the report history.

After granting the optional system statistics role, run `exec pkg_stats_check.check_system_stats` and verify that the run is `COMPLETE` with nine `SYSTEM_STAT` rows. Then run `CHECK_SCHEMA` on a test schema and compare the results with the Oracle views. Feature and data availability may vary by environment or edition. Plan-level impact, pending statistics, synopsis completeness, fixed-object statistics, and AWR or ASH data are outside the diagnostic scope.

The package and report views compiled successfully on Oracle Database 26ai Free in `FREEPDB1`. Schema, AutoTask, system statistics, partition, and subpartition checks completed successfully. The integration suite passed in the same PDB from an administrative session targeting the installation schema. Execution on Oracle 19c has not been verified.

## Oracle documentation

- [DBMS_STATS in Oracle 19c](https://docs.oracle.com/en/database/oracle/oracle-database/19/arpls/DBMS_STATS.html)
- [Table, partition, and subpartition statistics](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/ALL_TAB_STATISTICS.html)
- [Index statistics](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/ALL_IND_STATISTICS.html)
- [Partition column statistics and synopsis metadata](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/ALL_PART_COL_STATISTICS.html)
- [Automatic statistics collection history](https://docs.oracle.com/en/database/oracle/oracle-database/19/refrn/DBA_AUTO_STAT_EXECUTIONS.html)
- [Code-based access control for PL/SQL packages](https://docs.oracle.com/en/database/oracle/oracle-database/19/dbseg/using-code-based-access-control-definers-rights-and-invokers-rights.html)
