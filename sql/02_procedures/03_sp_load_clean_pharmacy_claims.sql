-- ============================================================================
-- Procedure: clean.usp_load_clean_pharmacy_claims
-- Purpose:   Validate, deduplicate, check member referential integrity and
--            pharmacy rules (NDC, days supply, amounts), quarantine bad rows,
--            and upsert valid Rx claims into clean.pharmacy_claims
-- ============================================================================

USE CotivitiHealthcareDW;
GO

CREATE OR ALTER PROCEDURE clean.usp_load_clean_pharmacy_claims
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Make procedure re-runnable for the same batch_id
        DELETE FROM audit.dq_error_log
        WHERE batch_id = @batch_id
          AND source_table = 'stg.pharmacy_claims_raw';

        -- 1. Standardize raw fields, safely parse numbers/dates, and detect duplicates
        IF OBJECT_ID('tempdb..#staged_rx_claims') IS NOT NULL
            DROP TABLE #staged_rx_claims;

        SELECT
            stg_row_id,
            NULLIF(TRIM(rx_claim_id), '')                           AS rx_claim_id,
            NULLIF(TRIM(member_id), '')                             AS member_id,
            NULLIF(TRIM(prescriber_id), '')                         AS prescriber_id,
            NULLIF(TRIM(pharmacy_id), '')                           AS pharmacy_id,
            NULLIF(TRIM(ndc_code), '')                              AS ndc_code,
            NULLIF(TRIM(drug_name), '')                             AS drug_name,
            TRY_CONVERT(DATE, TRIM(fill_date), 23)                  AS fill_date_parsed,
            fill_date                                               AS fill_date_raw,
            TRY_CONVERT(INT, TRIM(days_supply))                     AS days_supply_parsed,
            days_supply                                             AS days_supply_raw,
            TRY_CONVERT(DECIMAL(10,2), TRIM(quantity_dispensed))    AS qty_parsed,
            TRY_CONVERT(DECIMAL(12,2), TRIM(ingredient_cost))       AS ingredient_cost_parsed,
            TRY_CONVERT(DECIMAL(12,2), TRIM(copay_amount))          AS copay_parsed,
            TRY_CONVERT(DECIMAL(12,2), TRIM(paid_amount))           AS paid_parsed,
            paid_amount                                             AS paid_raw,
            UPPER(NULLIF(TRIM(claim_status), ''))                   AS claim_status,
            ROW_NUMBER() OVER (
                PARTITION BY NULLIF(TRIM(rx_claim_id), '')
                ORDER BY stg_row_id
            )                                                       AS rn
        INTO #staged_rx_claims
        FROM stg.pharmacy_claims_raw
        WHERE batch_id = @batch_id;

        -- 2. Quarantine every Rx claim violating pharmacy data-quality rules
        INSERT INTO audit.dq_error_log
            (batch_id, source_table, stg_row_id, business_key, rule_name, error_description, severity)
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'MISSING_RX_CLAIM_ID', 'rx_claim_id is null or blank', 'ERROR'
        FROM #staged_rx_claims
        WHERE rx_claim_id IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'DUPLICATE_RX_CLAIM_ID', 'Duplicate rx_claim_id found within batch', 'ERROR'
        FROM #staged_rx_claims
        WHERE rx_claim_id IS NOT NULL AND rn > 1

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', s.stg_row_id, s.rx_claim_id,
               'ORPHAN_MEMBER_ID', CONCAT('member_id not found in clean.members: ', ISNULL(s.member_id, 'NULL')), 'ERROR'
        FROM #staged_rx_claims AS s
        WHERE s.member_id IS NULL
           OR NOT EXISTS (SELECT 1 FROM clean.members AS m WHERE m.member_id = s.member_id)

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'MISSING_PROVIDER_OR_PHARMACY', 'prescriber_id or pharmacy_id is missing', 'ERROR'
        FROM #staged_rx_claims
        WHERE prescriber_id IS NULL OR pharmacy_id IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'MISSING_DRUG_INFO', 'ndc_code or drug_name is missing', 'ERROR'
        FROM #staged_rx_claims
        WHERE ndc_code IS NULL OR drug_name IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'INVALID_FILL_DATE', CONCAT('Invalid fill_date: ', ISNULL(fill_date_raw, 'NULL')), 'ERROR'
        FROM #staged_rx_claims
        WHERE fill_date_parsed IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'INVALID_DAYS_SUPPLY', CONCAT('days_supply must be 1..365. Found: ', ISNULL(days_supply_raw, 'NULL')), 'ERROR'
        FROM #staged_rx_claims
        WHERE days_supply_parsed IS NULL OR days_supply_parsed <= 0 OR days_supply_parsed > 365

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'INVALID_QUANTITY', 'quantity_dispensed must be numeric and > 0', 'ERROR'
        FROM #staged_rx_claims
        WHERE qty_parsed IS NULL OR qty_parsed <= 0

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'INVALID_PHARMACY_AMOUNTS', CONCAT('Non-numeric or negative cost/copay/paid amount. Paid raw: ', ISNULL(paid_raw, 'NULL')), 'ERROR'
        FROM #staged_rx_claims
        WHERE ingredient_cost_parsed IS NULL OR ingredient_cost_parsed < 0
           OR copay_parsed IS NULL OR copay_parsed < 0
           OR paid_parsed IS NULL OR paid_parsed < 0

        UNION ALL
        SELECT @batch_id, 'stg.pharmacy_claims_raw', stg_row_id, rx_claim_id,
               'INVALID_CLAIM_STATUS', CONCAT('Unexpected claim_status: ', ISNULL(claim_status, 'NULL')), 'ERROR'
        FROM #staged_rx_claims
        WHERE claim_status IS NULL OR claim_status NOT IN ('PAID', 'DENIED', 'PENDING');

        -- 3. Upsert ONLY valid pharmacy claims into clean.pharmacy_claims
        MERGE clean.pharmacy_claims AS tgt
        USING (
            SELECT
                s.rx_claim_id,
                s.member_id,
                s.prescriber_id,
                s.pharmacy_id,
                s.ndc_code,
                s.drug_name,
                s.fill_date_parsed       AS fill_date,
                s.days_supply_parsed     AS days_supply,
                s.qty_parsed             AS quantity_dispensed,
                s.ingredient_cost_parsed AS ingredient_cost,
                s.copay_parsed           AS copay_amount,
                s.paid_parsed            AS paid_amount,
                s.claim_status
            FROM #staged_rx_claims AS s
            WHERE NOT EXISTS (
                SELECT 1
                FROM audit.dq_error_log AS e
                WHERE e.batch_id = @batch_id
                  AND e.source_table = 'stg.pharmacy_claims_raw'
                  AND e.stg_row_id = s.stg_row_id
                  AND e.severity = 'ERROR'
            )
        ) AS src
        ON tgt.rx_claim_id = src.rx_claim_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.member_id          = src.member_id,
                tgt.prescriber_id      = src.prescriber_id,
                tgt.pharmacy_id        = src.pharmacy_id,
                tgt.ndc_code           = src.ndc_code,
                tgt.drug_name          = src.drug_name,
                tgt.fill_date          = src.fill_date,
                tgt.days_supply        = src.days_supply,
                tgt.quantity_dispensed = src.quantity_dispensed,
                tgt.ingredient_cost    = src.ingredient_cost,
                tgt.copay_amount       = src.copay_amount,
                tgt.paid_amount        = src.paid_amount,
                tgt.claim_status       = src.claim_status,
                tgt.batch_id           = @batch_id,
                tgt.loaded_at          = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                rx_claim_id, member_id, prescriber_id, pharmacy_id, ndc_code,
                drug_name, fill_date, days_supply, quantity_dispensed,
                ingredient_cost, copay_amount, paid_amount, claim_status, batch_id
            )
            VALUES (
                src.rx_claim_id, src.member_id, src.prescriber_id, src.pharmacy_id, src.ndc_code,
                src.drug_name, src.fill_date, src.days_supply, src.quantity_dispensed,
                src.ingredient_cost, src.copay_amount, src.paid_amount, src.claim_status, @batch_id
            );

        DROP TABLE #staged_rx_claims;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO