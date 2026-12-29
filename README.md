# Healthcare Claims ETL, Data Quality & Analytics Pipeline

An end-to-end **Healthcare Medical & Pharmacy Claims ETL Pipeline** built with **Python (`pyodbc`, XML/CSV)** and **Microsoft SQL Server (T-SQL / SSMS)**. Designed for healthcare payment integrity, HIPAA/PHI compliance, automated reconciliation, and SQL performance optimization.

---

## Architecture Overview

```text
[Raw Feeds: CSV & Nested XML]
        │
        ▼  (etl/data_profiler.py)
[Pre-Ingestion Data Profiling]  ──► Daily Logs (logs/)
        │
        ▼  (etl/extract_load_staging.py — Atomic Transaction)
[SQL Server: stg.* (Loose VARCHAR Landing + Lineage Metadata)]
        │
        ▼  (sql/02_procedures/01..03 — Stored Procedures)
[SQL Server: clean.* (Deduplicated, Validated, HIPAA SHA-256 / Masked)]
        │                      └──► Bad Rows Quarantined ──► [audit.dq_error_log]
        ▼  (sql/02_procedures/04 — Idempotent MERGE)
[SQL Server: dw.* Star Schema (HIPAA Safe Harbor De-Identified)]
        │   • dim_date, dim_member, dim_provider
        │   • fact_medical_claims, fact_pharmacy_claims
        ▼  (sql/02_procedures/05 — Row & Dollar Controls)
[audit.reconciliation_log & audit.etl_batch_log]
        │
        ▼  (PASS only)
[Archive Processed Feeds (data/archive/batch_<id>_<timestamp>/)]
```

---

## Key Engineering Highlights

* **Multi-Format Ingestion:** Parses flat **CSV** feeds (Members, Pharmacy Claims) and nested **XML** feeds (Medical Claims) using Python standard libraries (`csv`, `xml.etree.ElementTree`) and bulk-loads via `pyodbc` (`fast_executemany = True`).
* **HIPAA / PHI Protection:** Raw names and SSNs are SHA-256 hashed (`HASHBYTES('SHA2_256', ...)`) and masked (`***-**-XXXX`) in `clean.members`. Direct PHI is stripped entirely from `dw.dim_member` (exposing only `birth_year` and `age_band` per HIPAA Safe Harbor).
* **Data Quality Quarantine:** Deduplicates records via `ROW_NUMBER()` and enforces clinical/financial rules (referential integrity, valid ICD-10/CPT/NDC codes, `paid_amount <= billed_amount`, valid `days_supply`). Failing records are quarantined in `audit.dq_error_log` with `stg_row_id` lineage for root-cause reporting.
* **Automated Reconciliation:** Every batch mathematically reconciles `staged = clean + quarantined` rows and verifies `\$0.00` variance in paid dollars between `clean.*` and `dw.*`.
* **Idempotent `MERGE` Loads:** Stored procedures safely upsert dimensions and facts so re-running batches never duplicates records.
* **Healthcare Analytics (`sql/03_analytics/`):** CTEs, Window Functions (`LAG()`, `RANK()`, `SUM() OVER`, `COUNT() OVER`), and Subqueries detecting **suspected duplicate/split billing**, **30-day hospital readmissions**, **high-cost claimants (Medical + Rx Total Cost of Care)**, and **above-average cost providers**.
* **Query Optimization (`sql/04_optimization/`):** Nonclustered **covering indexes (`INCLUDE`)** across staging, audit, clean, and DW tables, plus a side-by-side **Non-SARGable (Index Scan)** vs. **SARGable (Index Seek)** tuning demonstration in SSMS.
* **Operational Readiness (`docs/`):** Complete Source-to-Target [Data Mapping](docs/data_mapping.md) and [Production SOP / Runbook](docs/production_sop.md).

---

## Project Structure

```text
cotiviti-healthcare-etl/
├── etl/
│   ├── config.py                     # SQL Server connection & daily logger setup
│   ├── data_profiler.py              # Pre-load profiling for CSV & XML feeds
│   ├── extract_load_staging.py       # Atomic bulk loader into stg.* tables
│   └── run_pipeline.py               # End-to-end orchestrator + post-PASS archiving
├── sql/
│   ├── 01_ddl/                       # Database, schemas (stg, clean, dw, audit), 14 tables
│   ├── 02_procedures/                # 5 T-SQL Stored Procedures (Clean, DW, Reconciliation)
│   ├── 03_analytics/                 # Payment integrity & clinical analytics SQL
│   └── 04_optimization/              # Covering indexes & SARGable tuning script
├── docs/
│   ├── data_mapping.md               # Source-to-Target mapping & HIPAA disposition rules
│   └── production_sop.md             # Monitoring queries, RCA procedures & release checklist
├── requirements.txt
└── .gitignore
```

---

## Quick Start

1. **Prerequisites:** Microsoft SQL Server Express (`localhost\SQLEXPRESS`), SSMS, ODBC Driver 18 for SQL Server, Python 3.10+.
2. **Deploy Database Objects (in SSMS, in order):**
   * Run `sql/01_ddl/01` through `05`
   * Run `sql/02_procedures/01` through `05`
   * Run `sql/04_optimization/indexes_and_tuning.sql`
3. **Install Python Dependencies:**
   ```powershell
   python -m venv .venv
   .\.venv\Scripts\Activate.ps1
   pip install -r requirements.txt
   ```
4. **Run the Pipeline:** Place `members.csv`, `medical_claims.xml`, and `pharmacy_claims.csv` in `data/raw/` and execute:
   ```powershell
   python etl/run_pipeline.py
   ```