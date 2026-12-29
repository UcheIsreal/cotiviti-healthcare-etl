from config import RAW_DATA_DIR, get_db_connection, setup_logger
from data_profiler import read_csv_rows, read_medical_claims_xml

logger = setup_logger("extract_load_staging")


def _empty_to_none(val: str | None) -> str | None:
    """Convert empty strings to SQL NULL while preserving raw whitespace for SQL cleansing."""
    return None if val is None or val == "" else val


def start_batch(conn, pipeline_name: str = "cotiviti_healthcare_etl") -> int:
    """Register a new RUNNING batch in audit.etl_batch_log and return its batch_id."""
    cursor = conn.cursor()
    cursor.execute(
        """
        INSERT INTO audit.etl_batch_log (pipeline_name, status)
        OUTPUT INSERTED.batch_id
        VALUES (?, 'RUNNING');
        """,
        (pipeline_name,),
    )
    batch_id = int(cursor.fetchone()[0])
    conn.commit()  # Commit immediately so batch_id survives even if staging rolls back
    logger.info(f"Started ETL Batch ID: {batch_id}")
    return batch_id


def load_members_staging(conn, batch_id: int) -> int:
    file_path = RAW_DATA_DIR / "members.csv"
    rows = read_csv_rows(file_path)
    if not rows:
        return 0

    sql = """
        INSERT INTO stg.members_raw (
            batch_id, source_file, member_id, first_name, last_name,
            dob, gender, ssn, email, state_code, plan_type,
            effective_date, termination_date
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    """
    params = [
        (
            batch_id,
            file_path.name,
            _empty_to_none(r.get("member_id")),
            _empty_to_none(r.get("first_name")),
            _empty_to_none(r.get("last_name")),
            _empty_to_none(r.get("dob")),
            _empty_to_none(r.get("gender")),
            _empty_to_none(r.get("ssn")),
            _empty_to_none(r.get("email")),
            _empty_to_none(r.get("state_code")),
            _empty_to_none(r.get("plan_type")),
            _empty_to_none(r.get("effective_date")),
            _empty_to_none(r.get("termination_date")),
        )
        for r in rows
    ]

    bulk_cursor = conn.cursor()
    bulk_cursor.fast_executemany = True
    bulk_cursor.executemany(sql, params)
    logger.info(f"Loaded {len(params)} rows into stg.members_raw")
    return len(params)


def load_medical_claims_staging(conn, batch_id: int) -> int:
    file_path = RAW_DATA_DIR / "medical_claims.xml"
    rows = read_medical_claims_xml(file_path)
    if not rows:
        return 0

    sql = """
        INSERT INTO stg.medical_claims_raw (
            batch_id, source_file, claim_id, member_id, provider_id,
            provider_name, provider_specialty, claim_type, service_date,
            admission_date, discharge_date, diagnosis_code, procedure_code,
            billed_amount, allowed_amount, paid_amount, claim_status
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    """
    params = [
        (
            batch_id,
            file_path.name,
            _empty_to_none(r.get("claim_id")),
            _empty_to_none(r.get("member_id")),
            _empty_to_none(r.get("provider_id")),
            _empty_to_none(r.get("provider_name")),
            _empty_to_none(r.get("provider_specialty")),
            _empty_to_none(r.get("claim_type")),
            _empty_to_none(r.get("service_date")),
            _empty_to_none(r.get("admission_date")),
            _empty_to_none(r.get("discharge_date")),
            _empty_to_none(r.get("diagnosis_code")),
            _empty_to_none(r.get("procedure_code")),
            _empty_to_none(r.get("billed_amount")),
            _empty_to_none(r.get("allowed_amount")),
            _empty_to_none(r.get("paid_amount")),
            _empty_to_none(r.get("claim_status")),
        )
        for r in rows
    ]

    bulk_cursor = conn.cursor()
    bulk_cursor.fast_executemany = True
    bulk_cursor.executemany(sql, params)
    logger.info(f"Loaded {len(params)} rows into stg.medical_claims_raw")
    return len(params)


def load_pharmacy_claims_staging(conn, batch_id: int) -> int:
    file_path = RAW_DATA_DIR / "pharmacy_claims.csv"
    rows = read_csv_rows(file_path)
    if not rows:
        return 0

    sql = """
        INSERT INTO stg.pharmacy_claims_raw (
            batch_id, source_file, rx_claim_id, member_id, prescriber_id,
            pharmacy_id, ndc_code, drug_name, fill_date, days_supply,
            quantity_dispensed, ingredient_cost, copay_amount,
            paid_amount, claim_status
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
    """
    params = [
        (
            batch_id,
            file_path.name,
            _empty_to_none(r.get("rx_claim_id")),
            _empty_to_none(r.get("member_id")),
            _empty_to_none(r.get("prescriber_id")),
            _empty_to_none(r.get("pharmacy_id")),
            _empty_to_none(r.get("ndc_code")),
            _empty_to_none(r.get("drug_name")),
            _empty_to_none(r.get("fill_date")),
            _empty_to_none(r.get("days_supply")),
            _empty_to_none(r.get("quantity_dispensed")),
            _empty_to_none(r.get("ingredient_cost")),
            _empty_to_none(r.get("copay_amount")),
            _empty_to_none(r.get("paid_amount")),
            _empty_to_none(r.get("claim_status")),
        )
        for r in rows
    ]

    bulk_cursor = conn.cursor()
    bulk_cursor.fast_executemany = True
    bulk_cursor.executemany(sql, params)
    logger.info(f"Loaded {len(params)} rows into stg.pharmacy_claims_raw")
    return len(params)


def run_staging_load(pipeline_name: str = "cotiviti_healthcare_etl") -> int:
    """Load all 3 raw feeds into staging inside one atomic transaction."""
    conn = get_db_connection(autocommit=False)
    batch_id = start_batch(conn, pipeline_name)

    try:
        m_cnt = load_members_staging(conn, batch_id)
        med_cnt = load_medical_claims_staging(conn, batch_id)
        rx_cnt = load_pharmacy_claims_staging(conn, batch_id)
        total = m_cnt + med_cnt + rx_cnt

        cursor = conn.cursor()
        cursor.execute(
            """
            UPDATE audit.etl_batch_log
            SET records_extracted = ?
            WHERE batch_id = ?;
            """,
            (total, batch_id),
        )
        conn.commit()
        logger.info(f"Staging load complete for Batch {batch_id}. Total rows: {total}")
        return batch_id

    except Exception as exc:
        conn.rollback()
        cursor = conn.cursor()
        cursor.execute(
            """
            UPDATE audit.etl_batch_log
            SET status = 'FAILED', end_time = SYSDATETIME(), error_message = ?
            WHERE batch_id = ?;
            """,
            (str(exc), batch_id),
        )
        conn.commit()
        logger.exception(f"Staging load FAILED for Batch {batch_id}: {exc}")
        raise
    finally:
        conn.close()


if __name__ == "__main__":
    run_staging_load()