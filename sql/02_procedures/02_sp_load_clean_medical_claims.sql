-- ============================================================================
-- Procedure: clean.usp_load_clean_medical_claims
-- Purpose:   Validate, deduplicate, check member referential integrity and
--            healthcare financial rules, quarantine bad claims, and upsert
--            valid claims into clean.medical_claims
-- ============================================================================

USE CotivitiHealthcareDW;
GO

CREATE OR ALTER PROCEDURE clean.usp_load_clean_medical_claims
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
          AND source_table = 'stg.medical_claims_raw';

        -- 1. Standardize raw fields, safely parse dates/amounts, and detect duplicates
        IF OBJECT_ID('tempdb..#staged_med_claims') IS NOT NULL
            DROP TABLE #staged_med_claims;

        SELECT
            stg_row_id,
            NULLIF(TRIM(claim_id), '')                              AS claim_id,
            NULLIF(TRIM(member_id), '')                             AS member_id,
            NULLIF(TRIM(provider_id), '')                           AS provider_id,
            NULLIF(TRIM(provider_name), '')                         AS provider_name,
            NULLIF(TRIM(provider_specialty), '')                    AS provider_specialty,
            UPPER(NULLIF(TRIM(claim_type), ''))                     AS claim_type,
            TRY_CONVERT(DATE, TRIM(service_date), 23)               AS service_date_parsed,
            service_date                                            AS service_date_raw,
            TRY_CONVERT(DATE, TRIM(admission_date), 23)             AS admission_date_parsed,
            NULLIF(TRIM(admission_date), '')                        AS admission_date_raw,
            TRY_CONVERT(DATE, TRIM(discharge_date), 23)             AS discharge_date_parsed,
            NULLIF(TRIM(discharge_date), '')                        AS discharge_date_raw,
            UPPER(NULLIF(TRIM(diagnosis_code), ''))                 AS diagnosis_code,
            UPPER(NULLIF(TRIM(procedure_code), ''))                 AS procedure_code,
            TRY_CONVERT(DECIMAL(12,2), TRIM(billed_amount))         AS billed_amt,
            billed_amount                                           AS billed_raw,
            TRY_CONVERT(DECIMAL(12,2), TRIM(allowed_amount))        AS allowed_amt,
            TRY_CONVERT(DECIMAL(12,2), TRIM(paid_amount))           AS paid_amt,
            paid_amount                                             AS paid_raw,
            UPPER(NULLIF(TRIM(claim_status), ''))                   AS claim_status,
            ROW_NUMBER() OVER (
                PARTITION BY NULLIF(TRIM(claim_id), '')
                ORDER BY stg_row_id
            )                                                       AS rn
        INTO #staged_med_claims
        FROM stg.medical_claims_raw
        WHERE batch_id = @batch_id;

        -- 2. Quarantine every claim failing structural, clinical, or financial rules
        INSERT INTO audit.dq_error_log
            (batch_id, source_table, stg_row_id, business_key, rule_name, error_description, severity)
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'MISSING_CLAIM_ID', 'claim_id is null or blank', 'ERROR'
        FROM #staged_med_claims
        WHERE claim_id IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'DUPLICATE_CLAIM_ID', 'Duplicate claim_id found within batch', 'ERROR'
        FROM #staged_med_claims
        WHERE claim_id IS NOT NULL AND rn > 1

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', s.stg_row_id, s.claim_id,
               'ORPHAN_MEMBER_ID', CONCAT('member_id not found in clean.members: ', ISNULL(s.member_id, 'NULL')), 'ERROR'
        FROM #staged_med_claims AS s
        WHERE s.member_id IS NULL
           OR NOT EXISTS (SELECT 1 FROM clean.members AS m WHERE m.member_id = s.member_id)

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'MISSING_PROVIDER_INFO', 'provider_id, provider_name, or specialty is missing', 'ERROR'
        FROM #staged_med_claims
        WHERE provider_id IS NULL OR provider_name IS NULL OR provider_specialty IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_CLAIM_TYPE', CONCAT('Unexpected claim_type: ', ISNULL(claim_type, 'NULL')), 'ERROR'
        FROM #staged_med_claims
        WHERE claim_type IS NULL OR claim_type NOT IN ('INPATIENT', 'OUTPATIENT', 'PROFESSIONAL')

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_SERVICE_DATE', CONCAT('Invalid service_date: ', ISNULL(service_date_raw, 'NULL')), 'ERROR'
        FROM #staged_med_claims
        WHERE service_date_parsed IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_ADMIT_DISCHARGE_DATES', 'Invalid admission/discharge date or discharge precedes admission', 'ERROR'
        FROM #staged_med_claims
        WHERE (admission_date_raw IS NOT NULL AND admission_date_parsed IS NULL)
           OR (discharge_date_raw IS NOT NULL AND discharge_date_parsed IS NULL)
           OR (admission_date_parsed IS NOT NULL AND discharge_date_parsed IS NOT NULL
               AND discharge_date_parsed < admission_date_parsed)

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'MISSING_CLINICAL_CODES', 'diagnosis_code (ICD-10) or procedure_code (CPT) is missing', 'ERROR'
        FROM #staged_med_claims
        WHERE diagnosis_code IS NULL OR procedure_code IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_BILLED_AMOUNT', CONCAT('billed_amount must be numeric and > 0. Found: ', ISNULL(billed_raw, 'NULL')), 'ERROR'
        FROM #staged_med_claims
        WHERE billed_amt IS NULL OR billed_amt <= 0

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_ALLOWED_OR_PAID_AMOUNT', 'allowed_amount and paid_amount must be numeric and >= 0', 'ERROR'
        FROM #staged_med_claims
        WHERE allowed_amt IS NULL OR allowed_amt < 0 OR paid_amt IS NULL OR paid_amt < 0

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'PAID_EXCEEDS_BILLED', CONCAT('paid_amount (', paid_raw, ') exceeds billed_amount (', billed_raw, ')'), 'ERROR'
        FROM #staged_med_claims
        WHERE billed_amt IS NOT NULL AND billed_amt > 0
          AND paid_amt IS NOT NULL AND paid_amt > billed_amt

        UNION ALL
        SELECT @batch_id, 'stg.medical_claims_raw', stg_row_id, claim_id,
               'INVALID_CLAIM_STATUS', CONCAT('Unexpected claim_status: ', ISNULL(claim_status, 'NULL')), 'ERROR'
        FROM #staged_med_claims
        WHERE claim_status IS NULL OR claim_status NOT IN ('PAID', 'DENIED', 'PENDING');

        -- 3. Upsert ONLY valid claims into clean.medical_claims
        MERGE clean.medical_claims AS tgt
        USING (
            SELECT
                s.claim_id,
                s.member_id,
                s.provider_id,
                s.provider_name,
                s.provider_specialty,
                s.claim_type,
                s.service_date_parsed   AS service_date,
                s.admission_date_parsed AS admission_date,
                s.discharge_date_parsed AS discharge_date,
                s.diagnosis_code,
                s.procedure_code,
                s.billed_amt            AS billed_amount,
                s.allowed_amt           AS allowed_amount,
                s.paid_amt              AS paid_amount,
                s.claim_status
            FROM #staged_med_claims AS s
            WHERE NOT EXISTS (
                SELECT 1
                FROM audit.dq_error_log AS e
                WHERE e.batch_id = @batch_id
                  AND e.source_table = 'stg.medical_claims_raw'
                  AND e.stg_row_id = s.stg_row_id
                  AND e.severity = 'ERROR'
            )
        ) AS src
        ON tgt.claim_id = src.claim_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.member_id          = src.member_id,
                tgt.provider_id        = src.provider_id,
                tgt.provider_name      = src.provider_name,
                tgt.provider_specialty = src.provider_specialty,
                tgt.claim_type         = src.claim_type,
                tgt.service_date       = src.service_date,
                tgt.admission_date     = src.admission_date,
                tgt.discharge_date     = src.discharge_date,
                tgt.diagnosis_code     = src.diagnosis_code,
                tgt.procedure_code     = src.procedure_code,
                tgt.billed_amount      = src.billed_amount,
                tgt.allowed_amount     = src.allowed_amount,
                tgt.paid_amount        = src.paid_amount,
                tgt.claim_status       = src.claim_status,
                tgt.batch_id           = @batch_id,
                tgt.loaded_at          = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                claim_id, member_id, provider_id, provider_name, provider_specialty,
                claim_type, service_date, admission_date, discharge_date,
                diagnosis_code, procedure_code, billed_amount, allowed_amount,
                paid_amount, claim_status, batch_id
            )
            VALUES (
                src.claim_id, src.member_id, src.provider_id, src.provider_name, src.provider_specialty,
                src.claim_type, src.service_date, src.admission_date, src.discharge_date,
                src.diagnosis_code, src.procedure_code, src.billed_amount, src.allowed_amount,
                src.paid_amount, src.claim_status, @batch_id
            );

        DROP TABLE #staged_med_claims;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO