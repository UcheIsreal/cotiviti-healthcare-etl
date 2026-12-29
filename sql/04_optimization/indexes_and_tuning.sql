-- ============================================================================
-- Script:  indexes_and_tuning.sql
-- Purpose: Create production nonclustered & covering indexes across Staging,
--          Audit, Clean, and DW tables, then compare Non-SARGable vs SARGable
--          query execution plans
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- ============================================================================
-- 1. OPERATIONAL INDEXES (Speed up batch-filtered ETL & Reconciliation procs)
-- ============================================================================
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_stg_members_batch' AND object_id = OBJECT_ID('stg.members_raw'))
    CREATE NONCLUSTERED INDEX IX_stg_members_batch
    ON stg.members_raw (batch_id);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_stg_med_claims_batch' AND object_id = OBJECT_ID('stg.medical_claims_raw'))
    CREATE NONCLUSTERED INDEX IX_stg_med_claims_batch
    ON stg.medical_claims_raw (batch_id);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_stg_rx_claims_batch' AND object_id = OBJECT_ID('stg.pharmacy_claims_raw'))
    CREATE NONCLUSTERED INDEX IX_stg_rx_claims_batch
    ON stg.pharmacy_claims_raw (batch_id);

-- Covering index for NOT EXISTS quarantine checks & DISTINCT stg_row_id reconciliation
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_audit_dq_batch_source' AND object_id = OBJECT_ID('audit.dq_error_log'))
    CREATE NONCLUSTERED INDEX IX_audit_dq_batch_source
    ON audit.dq_error_log (batch_id, source_table, severity)
    INCLUDE (stg_row_id);

-- ============================================================================
-- 2. ANALYTICS & CLEAN COVERING INDEXES (Eliminate full table scans & key lookups)
-- ============================================================================
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_clean_med_service_date' AND object_id = OBJECT_ID('clean.medical_claims'))
    CREATE NONCLUSTERED INDEX IX_clean_med_service_date
    ON clean.medical_claims (service_date, claim_status)
    INCLUDE (member_id, provider_id, paid_amount);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_fact_med_member_status' AND object_id = OBJECT_ID('dw.fact_medical_claims'))
    CREATE NONCLUSTERED INDEX IX_fact_med_member_status
    ON dw.fact_medical_claims (claim_status, member_sk)
    INCLUDE (provider_sk, service_date_key, procedure_code, diagnosis_code, paid_amount);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_fact_med_service_date' AND object_id = OBJECT_ID('dw.fact_medical_claims'))
    CREATE NONCLUSTERED INDEX IX_fact_med_service_date
    ON dw.fact_medical_claims (service_date_key, claim_type)
    INCLUDE (member_sk, provider_sk, paid_amount, length_of_stay_days);

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = 'IX_fact_rx_member_status' AND object_id = OBJECT_ID('dw.fact_pharmacy_claims'))
    CREATE NONCLUSTERED INDEX IX_fact_rx_member_status
    ON dw.fact_pharmacy_claims (claim_status, member_sk)
    INCLUDE (fill_date_key, ndc_code, paid_amount);
GO

-- ============================================================================
-- 3. QUERY TUNING DEMO: NON-SARGABLE (SLOW SCAN) VS SARGABLE (FAST INDEX SEEK)
--    Press Ctrl+M in SSMS ("Include Actual Execution Plan") before running!
-- ============================================================================
SET STATISTICS IO ON;
SET STATISTICS TIME ON;

-- BAD (Non-SARGable): Wrapping service_date in YEAR()/MONTH() blocks Index Seek
SELECT member_id, provider_id, service_date, paid_amount
FROM clean.medical_claims
WHERE YEAR(service_date) = 2025
  AND MONTH(service_date) = 3
  AND claim_status = 'PAID';

-- GOOD (SARGable): Range predicate enables Index Seek on IX_clean_med_service_date
SELECT member_id, provider_id, service_date, paid_amount
FROM clean.medical_claims
WHERE service_date >= '2025-03-01'
  AND service_date <  '2025-04-01'
  AND claim_status = 'PAID';

SET STATISTICS IO OFF;
SET STATISTICS TIME OFF;
GO