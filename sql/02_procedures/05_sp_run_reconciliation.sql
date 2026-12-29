-- ============================================================================
-- Procedure: audit.usp_run_reconciliation
-- Purpose:   Reconcile row counts and paid dollar totals across Staging,
--            Clean, Quarantine (dq_error_log), and DW for a given @batch_id,
--            log PASS/FAIL to audit.reconciliation_log, and finalize batch log
-- ============================================================================

USE CotivitiHealthcareDW;
GO

CREATE OR ALTER PROCEDURE audit.usp_run_reconciliation
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Make re-runnable for the same batch_id
        DELETE FROM audit.reconciliation_log
        WHERE batch_id = @batch_id;

        -- --------------------------------------------------------------------
        -- 1. MEMBERS RECONCILIATION
        -- --------------------------------------------------------------------
        DECLARE @mem_stg INT, @mem_clean INT, @mem_rej INT, @mem_dw INT, @mem_var INT;

        SELECT @mem_stg   = COUNT(*) FROM stg.members_raw WHERE batch_id = @batch_id;
        SELECT @mem_clean = COUNT(*) FROM clean.members   WHERE last_batch_id = @batch_id;
        SELECT @mem_rej   = COUNT(DISTINCT stg_row_id)
        FROM audit.dq_error_log
        WHERE batch_id = @batch_id
          AND source_table = 'stg.members_raw'
          AND severity = 'ERROR';
        SELECT @mem_dw    = COUNT(*)
        FROM dw.dim_member AS dm
        INNER JOIN clean.members AS cm ON cm.member_id = dm.member_id
        WHERE cm.last_batch_id = @batch_id;

        SET @mem_var = @mem_stg - (@mem_clean + @mem_rej);

        INSERT INTO audit.reconciliation_log (
            batch_id, dataset_name, stg_row_count, clean_row_count,
            rejected_row_count, dw_row_count, stg_total_paid, clean_total_paid,
            dw_total_paid, row_count_variance, amount_variance, recon_status
        )
        VALUES (
            @batch_id, 'MEMBERS', @mem_stg, @mem_clean,
            @mem_rej, @mem_dw, NULL, NULL,
            NULL, @mem_var, NULL,
            CASE WHEN @mem_var = 0 AND @mem_clean = @mem_dw THEN 'PASS' ELSE 'FAIL' END
        );

        -- --------------------------------------------------------------------
        -- 2. MEDICAL CLAIMS RECONCILIATION (Row Counts + Paid Dollars)
        -- --------------------------------------------------------------------
        DECLARE @med_stg INT, @med_clean INT, @med_rej INT, @med_dw INT, @med_var INT;
        DECLARE @med_stg_paid DECIMAL(18,2), @med_clean_paid DECIMAL(18,2), @med_dw_paid DECIMAL(18,2), @med_amt_var DECIMAL(18,2);

        SELECT @med_stg        = COUNT(*),
               @med_stg_paid   = ISNULL(SUM(TRY_CONVERT(DECIMAL(18,2), TRIM(paid_amount))), 0.00)
        FROM stg.medical_claims_raw WHERE batch_id = @batch_id;

        SELECT @med_clean      = COUNT(*),
               @med_clean_paid = ISNULL(SUM(paid_amount), 0.00)
        FROM clean.medical_claims WHERE batch_id = @batch_id;

        SELECT @med_rej        = COUNT(DISTINCT stg_row_id)
        FROM audit.dq_error_log
        WHERE batch_id = @batch_id
          AND source_table = 'stg.medical_claims_raw'
          AND severity = 'ERROR';

        SELECT @med_dw         = COUNT(*),
               @med_dw_paid    = ISNULL(SUM(paid_amount), 0.00)
        FROM dw.fact_medical_claims WHERE batch_id = @batch_id;

        SET @med_var     = @med_stg - (@med_clean + @med_rej);
        SET @med_amt_var = @med_clean_paid - @med_dw_paid;

        INSERT INTO audit.reconciliation_log (
            batch_id, dataset_name, stg_row_count, clean_row_count,
            rejected_row_count, dw_row_count, stg_total_paid, clean_total_paid,
            dw_total_paid, row_count_variance, amount_variance, recon_status
        )
        VALUES (
            @batch_id, 'MEDICAL_CLAIMS', @med_stg, @med_clean,
            @med_rej, @med_dw, @med_stg_paid, @med_clean_paid,
            @med_dw_paid, @med_var, @med_amt_var,
            CASE
                WHEN @med_var = 0 AND @med_clean = @med_dw AND @med_amt_var = 0.00 THEN 'PASS'
                ELSE 'FAIL'
            END
        );

        -- --------------------------------------------------------------------
        -- 3. PHARMACY CLAIMS RECONCILIATION (Row Counts + Paid Dollars)
        -- --------------------------------------------------------------------
        DECLARE @rx_stg INT, @rx_clean INT, @rx_rej INT, @rx_dw INT, @rx_var INT;
        DECLARE @rx_stg_paid DECIMAL(18,2), @rx_clean_paid DECIMAL(18,2), @rx_dw_paid DECIMAL(18,2), @rx_amt_var DECIMAL(18,2);

        SELECT @rx_stg        = COUNT(*),
               @rx_stg_paid   = ISNULL(SUM(TRY_CONVERT(DECIMAL(18,2), TRIM(paid_amount))), 0.00)
        FROM stg.pharmacy_claims_raw WHERE batch_id = @batch_id;

        SELECT @rx_clean      = COUNT(*),
               @rx_clean_paid = ISNULL(SUM(paid_amount), 0.00)
        FROM clean.pharmacy_claims WHERE batch_id = @batch_id;

        SELECT @rx_rej        = COUNT(DISTINCT stg_row_id)
        FROM audit.dq_error_log
        WHERE batch_id = @batch_id
          AND source_table = 'stg.pharmacy_claims_raw'
          AND severity = 'ERROR';

        SELECT @rx_dw         = COUNT(*),
               @rx_dw_paid    = ISNULL(SUM(paid_amount), 0.00)
        FROM dw.fact_pharmacy_claims WHERE batch_id = @batch_id;

        SET @rx_var     = @rx_stg - (@rx_clean + @rx_rej);
        SET @rx_amt_var = @rx_clean_paid - @rx_dw_paid;

        INSERT INTO audit.reconciliation_log (
            batch_id, dataset_name, stg_row_count, clean_row_count,
            rejected_row_count, dw_row_count, stg_total_paid, clean_total_paid,
            dw_total_paid, row_count_variance, amount_variance, recon_status
        )
        VALUES (
            @batch_id, 'PHARMACY_CLAIMS', @rx_stg, @rx_clean,
            @rx_rej, @rx_dw, @rx_stg_paid, @rx_clean_paid,
            @rx_dw_paid, @rx_var, @rx_amt_var,
            CASE
                WHEN @rx_var = 0 AND @rx_clean = @rx_dw AND @rx_amt_var = 0.00 THEN 'PASS'
                ELSE 'FAIL'
            END
        );

        -- --------------------------------------------------------------------
        -- 4. Finalize audit.etl_batch_log based on overall reconciliation status
        -- --------------------------------------------------------------------
        DECLARE @failed_checks INT;
        SELECT @failed_checks = COUNT(*)
        FROM audit.reconciliation_log
        WHERE batch_id = @batch_id AND recon_status = 'FAIL';

        UPDATE audit.etl_batch_log
        SET
            records_loaded_clean = (@mem_clean + @med_clean + @rx_clean),
            records_rejected     = (@mem_rej   + @med_rej   + @rx_rej),
            end_time             = SYSDATETIME(),
            status               = CASE WHEN @failed_checks = 0 THEN 'SUCCESS' ELSE 'FAILED' END,
            error_message        = CASE WHEN @failed_checks = 0 THEN NULL
                                        ELSE 'Reconciliation failed for one or more datasets' END
        WHERE batch_id = @batch_id;

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO