import logging
from datetime import datetime
from pathlib import Path
import pyodbc

# Project paths (resolved dynamically from this file's location)
BASE_DIR = Path(__file__).resolve().parent.parent
RAW_DATA_DIR = BASE_DIR / "data" / "raw"
ARCHIVE_DATA_DIR = BASE_DIR / "data" / "archive"
LOGS_DIR = BASE_DIR / "logs"

# SQL Server connection settings
DB_CONFIG = {
    "driver": "ODBC Driver 18 for SQL Server",
    "server": r"localhost\SQLEXPRESS",
    "database": "CotivitiHealthcareDW",
}


def get_db_connection(autocommit: bool = False) -> pyodbc.Connection:
    """Create and return an authenticated connection to SQL Server."""
    conn_str = (
        f"DRIVER={{{DB_CONFIG['driver']}}};"
        f"SERVER={DB_CONFIG['server']};"
        f"DATABASE={DB_CONFIG['database']};"
        "Trusted_Connection=yes;"
        "Encrypt=yes;"
        "TrustServerCertificate=yes;"
    )
    return pyodbc.connect(conn_str, autocommit=autocommit)


def setup_logger(name: str = "cotiviti_etl") -> logging.Logger:
    """Configure a logger that writes to both console and a daily file in logs/."""
    LOGS_DIR.mkdir(parents=True, exist_ok=True)
    logger = logging.getLogger(name)
    logger.setLevel(logging.INFO)

    if not logger.handlers:
        log_file = LOGS_DIR / f"etl_{datetime.now().strftime('%Y%m%d')}.log"
        formatter = logging.Formatter(
            "%(asctime)s | %(levelname)-8s | %(name)s | %(message)s",
            datefmt="%Y-%m-%d %H:%M:%S",
        )

        file_handler = logging.FileHandler(log_file, encoding="utf-8")
        file_handler.setFormatter(formatter)

        console_handler = logging.StreamHandler()
        console_handler.setFormatter(formatter)

        logger.addHandler(file_handler)
        logger.addHandler(console_handler)

    return logger


if __name__ == "__main__":
    # Quick connection smoke test
    logger = setup_logger("config_test")
    conn = get_db_connection()
    try:
        cursor = conn.cursor()
        cursor.execute(
            "SELECT DB_NAME(), SYSTEM_USER, COUNT(*) FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = 'BASE TABLE'"
        )
        db_name, user, table_count = cursor.fetchone()
        logger.info(
            f"Connected successfully! DB={db_name} | User={user} | Tables={table_count}"
        )
    finally:
        conn.close()