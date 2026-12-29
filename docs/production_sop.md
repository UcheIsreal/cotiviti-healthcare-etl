# Standard Operating Procedure (SOP): Cotiviti Healthcare Claims ETL Pipeline
**Pipeline Name:** `cotiviti_healthcare_etl`  
**Owner:** Data Engineering / Data & Analytics  
**Target Database:** `localhost\SQLEXPRESS` → `CotivitiHealthcareDW`

---

## 1. Normal Daily Execution

1. Confirm all 3 incoming vendor files are present in `data/raw/`:
   - `members.csv`
   - `medical_claims.xml`
   - `pharmacy_claims.csv`
2. Activate the virtual environment and run the master orchestrator:
   ```powershell
   .\.venv\Scripts\Activate.ps1
   python etl/run_pipeline.py
   ```
3. Confirm:
   - Terminal & `logs/etl_YYYYMMDD.log` show `PIPELINE SUCCEEDED (BATCH <id>)`.
   - Raw files moved automatically to `data/archive/batch_<id>_<timestamp>/`.

---

## 2. Production Monitoring Queries (Run in SSMS)

### Check Latest Batch Status
```sql
SELECT TOP 10
    batch_id, pipeline_name, status,
    records_extracted, records_loaded_clean, records_rejected,
    start_time, end_time, error_message
FROM audit.etl_batch_log
ORDER BY batch_id DESC;
```

### Check Reconciliation Control Totals
```sql
SELECT *
FROM audit.reconciliation_log
WHERE batch_id = (SELECT MAX(batch_id) FROM audit.etl_batch_log)
ORDER BY recon_id;
```

### Check Data Quality Rejection Summary by Rule
```sql
SELECT source_table, rule_name, COUNT(*) AS violation_count
FROM audit.dq_error_log
WHERE batch_id = (SELECT MAX(batch_id) FROM audit.etl_batch_log)
GROUP BY source_table, rule_name
ORDER BY violation_count DESC;
```

---

## 3. Incident Troubleshooting & Root Cause Analysis (RCA)

### Scenario A: Batch Marked `FAILED` During Staging Ingestion
1. Inspect `error_message` in `audit.etl_batch_log` and full stack trace in `logs/etl_YYYYMMDD.log`.
2. Common causes: malformed XML tags, missing file, database connectivity drop.
3. Because staging runs inside an atomic transaction, no partial rows remain. Raw files remain untouched in `data/raw/`.
4. Fix the root cause (or request a corrected file from the vendor) and re-run `python etl/run_pipeline.py`.

### Scenario B: Reconciliation Status = `FAIL`
1. Query `audit.reconciliation_log` to identify whether the mismatch is `row_count_variance` or `amount_variance`.
2. Verify all 5 stored procedures completed in dependency order (`members` → `medical` → `pharmacy` → `dw` → `reconciliation`).
3. Raw files are intentionally **not archived** when reconciliation fails. Fix the transformation bug, redeploy the stored procedure, and re-run only the SQL steps for that `@batch_id`:
   ```sql
   DECLARE @bid INT = <failed_batch_id>;
   EXEC clean.usp_load_clean_members         @batch_id = @bid;
   EXEC clean.usp_load_clean_medical_claims  @batch_id = @bid;
   EXEC clean.usp_load_clean_pharmacy_claims @batch_id = @bid;
   EXEC dw.usp_load_dw_star_schema           @batch_id = @bid;
   EXEC audit.usp_run_reconciliation         @batch_id = @bid;
   ```

### Scenario C: Spike in Quarantined / Rejected Records (Vendor Issue)
1. Join `audit.dq_error_log` back to the exact staging table using `stg_row_id` to inspect raw vendor values:
   ```sql
   SELECT e.business_key, e.rule_name, e.error_description,
          s.member_id, s.service_date, s.billed_amount, s.paid_amount
   FROM audit.dq_error_log AS e
   INNER JOIN stg.medical_claims_raw AS s
       ON s.stg_row_id = e.stg_row_id
   WHERE e.batch_id = <batch_id>
     AND e.source_table = 'stg.medical_claims_raw';
   ```
2. Export the findings to a Jira ticket and send to the upstream payer/vendor.
3. Once a corrected delta feed arrives, place it in `data/raw/` and run `python etl/run_pipeline.py`—all `clean.*` and `dw.*` loads use idempotent `MERGE` upserts, so previously loaded valid claims will not duplicate.

---

## 4. Release & Deployment Checklist (Jira / Bitbucket Workflow)

1. Create a feature branch linked to the Jira ticket (e.g., `feature/DATA-104-claims-validation`).
2. Deploy scripts in strict order across Dev → QA → Prod:
   - `sql/01_ddl/01` through `05` (idempotent table/schema DDLs)
   - `sql/02_procedures/01` through `05` (`CREATE OR ALTER PROCEDURE`)
   - `sql/04_optimization/indexes_and_tuning.sql` (idempotent indexes)
3. Run end-to-end test batch (`python etl/run_pipeline.py`) and attach `audit.reconciliation_log` (`PASS`) screenshot to the Jira ticket before Production sign-off.