import shutil
import sys
from datetime import datetime
from config import ARCHIVE_DATA_DIR, RAW_DATA_DIR, get_db_connection, setup_logger
from data_profiler import profile_all_raw_files
from extract_load_staging import run_staging_load

logger = setup_logger("run_pipeline")

REQUIRED_FILES = [
    "members.csv",
    "medical_claims.xml",
    "pharmacy_claims.csv",
]

STORED_PROCEDURES = [
    "clean.usp_load_clean_members",
    "clean.usp_load_clean_medical_claims",
    "clean.usp_load_clean_pharmacy_claims",
    "dw.usp_load_dw_star_schema",
    "audit.usp_run_reconciliation",
]


def verify_raw_files_present() -> list:
    """Confirm all expected vendor files exist in data/raw/ before starting a batch."""
    missing = [f for f in REQUIRED_FILES if not (RAW_DATA_DIR / f).exists()]
    if missing:
        logger.warning(f"Missing expected raw file(s) in {RAW_DATA_DIR}: {missing}")
        return []
    return [RAW_DATA_DIR / f for f in REQUIRED_FILES]


def run_sql_transformations(batch_id: int) -> bool:
    """Execute all 5 SQL Server stored procedures in strict dependency order."""
    # autocommit=True avoids nested transaction conflicts with procedures that manage their own BEGIN/COMMIT
    conn = get_db_connection(autocommit=True)
    cursor = conn.cursor()

    try:
        for proc_name in STORED_PROCEDURES:
            logger.info(f"Executing {proc_name} for Batch {batch_id}...")
            cursor.execute(f"EXEC {proc_name} @batch_id = ?;", (batch_id,))
            logger.info(f"Completed {proc_name}")

        # Inspect reconciliation results written by audit.usp_run_reconciliation
        cursor.execute(
            """
            SELECT dataset_name, stg_row_count, clean_row_count, rejected_row_count,
                   dw_row_count, row_count_variance, amount_variance, recon_status
            FROM audit.reconciliation_log
            WHERE batch_id = ?
            ORDER BY recon_id;
            """,
            (batch_id,),
        )
        recon_rows = cursor.fetchall()
        all_passed = True

        logger.info(f"=== Reconciliation Summary (Batch {batch_id}) ===")
        for row in recon_rows:
            dataset, stg_c, clean_c, rej_c, dw_c, row_var, amt_var, status = row
            logger.info(
                f"{dataset:<16} | stg={stg_c} clean={clean_c} rej={rej_c} "
                f"dw={dw_c} row_var={row_var} amt_var={amt_var} | {status}"
            )
            if status != "PASS":
                all_passed = False

        return all_passed

    except Exception as exc:
        logger.exception(f"SQL pipeline failed for Batch {batch_id}: {exc}")
        cursor.execute(
            """
            UPDATE audit.etl_batch_log
            SET status = 'FAILED', end_time = SYSDATETIME(), error_message = ?
            WHERE batch_id = ?;
            """,
            (str(exc), batch_id),
        )
        raise
    finally:
        conn.close()


def archive_raw_files(files: list, batch_id: int) -> None:
    """Move processed raw files into data/archive/batch_<id>_<timestamp>/ to prevent re-ingestion."""
    timestamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    batch_archive_dir = ARCHIVE_DATA_DIR / f"batch_{batch_id}_{timestamp}"
    batch_archive_dir.mkdir(parents=True, exist_ok=True)

    for file_path in files:
        dest = batch_archive_dir / file_path.name
        shutil.move(str(file_path), str(dest))
        logger.info(f"Archived {file_path.name} -> {dest}")


def main() -> None:
    logger.info("================ STARTING COTIVITI HEALTHCARE ETL PIPELINE ================")

    raw_files = verify_raw_files_present()
    if not raw_files:
        logger.info("Exiting cleanly: place all 3 vendor feeds in data/raw/ to run a new batch.")
        sys.exit(0)

    # 1. Profile raw vendor feeds
    profile_all_raw_files()

    # 2. Extract & Load into SQL Server Staging
    batch_id = run_staging_load("cotiviti_healthcare_etl")

    # 3. Run SQL Stored Procedures (Clean -> HIPAA Mask -> Star Schema -> Reconcile)
    recon_passed = run_sql_transformations(batch_id)

    # 4. Archive raw files ONLY if every reconciliation check passed
    if recon_passed:
        archive_raw_files(raw_files, batch_id)
        logger.info(f"================ PIPELINE SUCCEEDED (BATCH {batch_id}) ================")
    else:
        logger.error(
            f"Reconciliation FAILED for Batch {batch_id}. Raw files left in data/raw/ for investigation."
        )
        sys.exit(1)


if __name__ == "__main__":
    main()