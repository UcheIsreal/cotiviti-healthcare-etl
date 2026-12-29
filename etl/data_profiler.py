import csv
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path
from config import RAW_DATA_DIR, setup_logger

logger = setup_logger("data_profiler")


def _xml_text(parent: ET.Element, path: str) -> str:
    """Safely extract stripped text from a nested XML tag."""
    node = parent.find(path)
    return node.text.strip() if (node is not None and node.text is not None) else ""


def read_csv_rows(file_path: Path) -> list[dict]:
    """Read a CSV file into a list of dictionaries (BOM-safe for Windows)."""
    with open(file_path, mode="r", encoding="utf-8-sig", newline="") as f:
        return list(csv.DictReader(f))


def read_medical_claims_xml(file_path: Path) -> list[dict]:
    """Parse nested medical_claims.xml into flat dictionaries matching stg.medical_claims_raw."""
    tree = ET.parse(file_path)
    root = tree.getroot()
    rows = []

    for claim in root.findall("Claim"):
        rows.append(
            {
                "claim_id": _xml_text(claim, "ClaimID"),
                "member_id": _xml_text(claim, "MemberID"),
                "provider_id": _xml_text(claim, "Provider/ProviderID"),
                "provider_name": _xml_text(claim, "Provider/ProviderName"),
                "provider_specialty": _xml_text(claim, "Provider/Specialty"),
                "claim_type": _xml_text(claim, "ClaimType"),
                "service_date": _xml_text(claim, "ServiceDate"),
                "admission_date": _xml_text(claim, "AdmissionDate"),
                "discharge_date": _xml_text(claim, "DischargeDate"),
                "diagnosis_code": _xml_text(claim, "Clinical/DiagnosisCode"),
                "procedure_code": _xml_text(claim, "Clinical/ProcedureCode"),
                "billed_amount": _xml_text(claim, "Financials/BilledAmount"),
                "allowed_amount": _xml_text(claim, "Financials/AllowedAmount"),
                "paid_amount": _xml_text(claim, "Financials/PaidAmount"),
                "claim_status": _xml_text(claim, "Financials/ClaimStatus"),
            }
        )
    return rows


def profile_dataset(
    dataset_name: str,
    rows: list[dict],
    key_column: str,
    numeric_columns: list[str] | None = None,
) -> dict:
    """Profile row counts, duplicates, blanks, and numeric anomalies before DB load."""
    total_rows = len(rows)
    logger.info(f"--- Profiling {dataset_name} ({total_rows} rows) ---")

    if total_rows == 0:
        logger.warning(f"{dataset_name}: File is empty!")
        return {"dataset": dataset_name, "total_rows": 0}

    # 1. Duplicate business key check
    keys = [(r.get(key_column) or "").strip() for r in rows]
    key_counts = Counter(keys)
    duplicates = {k: c for k, c in key_counts.items() if k and c > 1}
    if duplicates:
        logger.warning(
            f"{dataset_name}: Duplicate {key_column} values found -> {duplicates}"
        )
    else:
        logger.info(f"{dataset_name}: No duplicate {key_column} values.")

    # 2. Blank / missing value check per column
    blank_counts = {}
    for col in rows[0].keys():
        blanks = sum(1 for r in rows if (r.get(col) or "").strip() == "")
        if blanks > 0:
            blank_counts[col] = blanks
    if blank_counts:
        logger.info(f"{dataset_name}: Columns with blank values -> {blank_counts}")

    # 3. Numeric column anomaly check (non-numeric or negative values)
    numeric_issues = {}
    for col in numeric_columns or []:
        non_numeric = 0
        negative = 0
        for r in rows:
            val = (r.get(col) or "").strip()
            if val == "":
                continue
            try:
                num = float(val)
                if num < 0:
                    negative += 1
            except ValueError:
                non_numeric += 1
        if non_numeric > 0 or negative > 0:
            numeric_issues[col] = {
                "non_numeric": non_numeric,
                "negative": negative,
            }
    if numeric_issues:
        logger.warning(f"{dataset_name}: Numeric anomalies -> {numeric_issues}")

    return {
        "dataset": dataset_name,
        "total_rows": total_rows,
        "duplicates": duplicates,
        "blank_counts": blank_counts,
        "numeric_issues": numeric_issues,
    }


def profile_all_raw_files() -> list[dict]:
    """Profile all 3 raw healthcare feeds in data/raw/."""
    results = []

    members_file = RAW_DATA_DIR / "members.csv"
    if members_file.exists():
        results.append(
            profile_dataset(
                "MEMBERS", read_csv_rows(members_file), key_column="member_id"
            )
        )

    med_file = RAW_DATA_DIR / "medical_claims.xml"
    if med_file.exists():
        results.append(
            profile_dataset(
                "MEDICAL_CLAIMS",
                read_medical_claims_xml(med_file),
                key_column="claim_id",
                numeric_columns=["billed_amount", "allowed_amount", "paid_amount"],
            )
        )

    rx_file = RAW_DATA_DIR / "pharmacy_claims.csv"
    if rx_file.exists():
        results.append(
            profile_dataset(
                "PHARMACY_CLAIMS",
                read_csv_rows(rx_file),
                key_column="rx_claim_id",
                numeric_columns=[
                    "days_supply",
                    "quantity_dispensed",
                    "ingredient_cost",
                    "copay_amount",
                    "paid_amount",
                ],
            )
        )

    return results


if __name__ == "__main__":
    profile_all_raw_files()