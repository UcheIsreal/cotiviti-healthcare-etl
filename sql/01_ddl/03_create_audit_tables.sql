-- ============================================================================
-- Script: 03_create_audit_tables.sql
-- Purpose: Create operational batch tracking, data-quality error quarantine,
--          and source-to-target reconciliation tables
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- 1. Tracks every ETL pipeline execution (start, end, status, counts)
IF OBJECT_ID('audit.etl_batch_log', 'U') IS NULL
BEGIN
    CREATE TABLE audit.etl_batch_log (
        batch_id              INT IDENTITY(1,1) PRIMARY KEY,
        pipeline_name         VARCHAR(100) NOT NULL,
        start_time            DATETIME2 NOT NULL DEFAULT SYSDATETIME(),
        end_time              DATETIME2 NULL,
        status                VARCHAR(20) NOT NULL
                              CONSTRAINT CK_etl_batch_status
                              CHECK (status IN ('RUNNING', 'SUCCESS', 'FAILED')),
        records_extracted     INT NOT NULL DEFAULT 0,
        records_loaded_clean  INT NOT NULL DEFAULT 0,
        records_rejected      INT NOT NULL DEFAULT 0,
        error_message         NVARCHAR(MAX) NULL,
        executed_by           VARCHAR(100) NOT NULL DEFAULT SYSTEM_USER
    );
END;
GO

-- 2. Quarantines every row that fails a data-quality or business rule
IF OBJECT_ID('audit.dq_error_log', 'U') IS NULL
BEGIN
    CREATE TABLE audit.dq_error_log (
        error_id           INT IDENTITY(1,1) PRIMARY KEY,
        batch_id           INT NOT NULL
                           CONSTRAINT FK_dq_error_batch
                           FOREIGN KEY REFERENCES audit.etl_batch_log(batch_id),
        source_table       VARCHAR(100) NOT NULL,
        stg_row_id         INT NOT NULL,
        business_key       VARCHAR(100) NULL,
        rule_name          VARCHAR(100) NOT NULL,
        error_description  VARCHAR(500) NOT NULL,
        severity           VARCHAR(20) NOT NULL DEFAULT 'ERROR'
                           CONSTRAINT CK_dq_error_severity
                           CHECK (severity IN ('ERROR', 'WARNING')),
        logged_at          DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO

-- 3. Proves every staged row and dollar matches Clean + Rejected + DW
IF OBJECT_ID('audit.reconciliation_log', 'U') IS NULL
BEGIN
    CREATE TABLE audit.reconciliation_log (
        recon_id            INT IDENTITY(1,1) PRIMARY KEY,
        batch_id            INT NOT NULL
                            CONSTRAINT FK_recon_batch
                            FOREIGN KEY REFERENCES audit.etl_batch_log(batch_id),
        dataset_name        VARCHAR(50) NOT NULL,
        stg_row_count       INT NOT NULL,
        clean_row_count     INT NOT NULL,
        rejected_row_count  INT NOT NULL,
        dw_row_count        INT NOT NULL,
        stg_total_paid      DECIMAL(18,2) NULL,
        clean_total_paid    DECIMAL(18,2) NULL,
        dw_total_paid       DECIMAL(18,2) NULL,
        row_count_variance  INT NOT NULL,
        amount_variance     DECIMAL(18,2) NULL,
        recon_status        VARCHAR(20) NOT NULL
                            CONSTRAINT CK_recon_status
                            CHECK (recon_status IN ('PASS', 'FAIL')),
        checked_at          DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO