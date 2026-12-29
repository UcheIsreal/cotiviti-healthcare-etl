-- ============================================================================
-- Procedure: clean.usp_load_clean_members
-- Purpose:   Validate, deduplicate, apply HIPAA/PHI hashing & masking,
--            quarantine bad records, and upsert valid members to clean.members
-- ============================================================================

USE CotivitiHealthcareDW;
GO

CREATE OR ALTER PROCEDURE clean.usp_load_clean_members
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
          AND source_table = 'stg.members_raw';

        -- 1. Standardize raw fields and assign duplicate row numbers using a Window Function
        IF OBJECT_ID('tempdb..#staged_members') IS NOT NULL
            DROP TABLE #staged_members;

        SELECT
            stg_row_id,
            NULLIF(TRIM(member_id), '')                                      AS member_id,
            CONCAT(TRIM(ISNULL(first_name, '')), ' ', TRIM(ISNULL(last_name, ''))) AS full_name,
            TRY_CONVERT(DATE, TRIM(dob), 23)                                 AS dob_parsed,
            dob                                                              AS dob_raw,
            UPPER(TRIM(gender))                                              AS gender_clean,
            REPLACE(REPLACE(TRIM(ssn), '-', ''), ' ', '')                    AS ssn_digits,
            CASE
                WHEN CHARINDEX('@', TRIM(email)) > 0
                THEN LOWER(SUBSTRING(TRIM(email), CHARINDEX('@', TRIM(email)) + 1, 100))
                ELSE NULL
            END                                                              AS email_domain,
            UPPER(TRIM(state_code))                                          AS state_clean,
            NULLIF(TRIM(plan_type), '')                                      AS plan_clean,
            TRY_CONVERT(DATE, TRIM(effective_date), 23)                      AS eff_date_parsed,
            TRY_CONVERT(DATE, TRIM(termination_date), 23)                    AS term_date_parsed,
            NULLIF(TRIM(termination_date), '')                               AS term_date_raw,
            ROW_NUMBER() OVER (
                PARTITION BY NULLIF(TRIM(member_id), '')
                ORDER BY stg_row_id
            )                                                                AS rn
        INTO #staged_members
        FROM stg.members_raw
        WHERE batch_id = @batch_id;

        -- 2. Quarantine every record that violates data-quality rules
        INSERT INTO audit.dq_error_log
            (batch_id, source_table, stg_row_id, business_key, rule_name, error_description, severity)
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'MISSING_MEMBER_ID', 'member_id is null or blank', 'ERROR'
        FROM #staged_members
        WHERE member_id IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'DUPLICATE_MEMBER_ID', 'Duplicate member_id found within batch', 'ERROR'
        FROM #staged_members
        WHERE member_id IS NOT NULL AND rn > 1

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_DOB', CONCAT('Unparseable or future DOB: ', ISNULL(dob_raw, 'NULL')), 'ERROR'
        FROM #staged_members
        WHERE dob_parsed IS NULL OR dob_parsed > CAST(SYSDATETIME() AS DATE)

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_SSN', 'SSN must contain exactly 9 numeric digits', 'ERROR'
        FROM #staged_members
        WHERE ssn_digits IS NULL OR LEN(ssn_digits) <> 9 OR ssn_digits LIKE '%[^0-9]%'

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_GENDER', CONCAT('Gender must be M, F, or U. Found: ', ISNULL(gender_clean, 'NULL')), 'ERROR'
        FROM #staged_members
        WHERE gender_clean IS NULL OR gender_clean NOT IN ('M', 'F', 'U')

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'MISSING_PLAN_TYPE', 'plan_type is null or blank', 'ERROR'
        FROM #staged_members
        WHERE plan_clean IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_STATE_CODE', 'state_code must be a 2-letter code', 'ERROR'
        FROM #staged_members
        WHERE state_clean IS NULL OR LEN(state_clean) <> 2

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_EFFECTIVE_DATE', 'effective_date is missing or invalid', 'ERROR'
        FROM #staged_members
        WHERE eff_date_parsed IS NULL

        UNION ALL
        SELECT @batch_id, 'stg.members_raw', stg_row_id, member_id,
               'INVALID_TERMINATION_DATE', 'termination_date is invalid', 'ERROR'
        FROM #staged_members
        WHERE term_date_raw IS NOT NULL AND term_date_parsed IS NULL;

        -- 3. Upsert ONLY valid rows into clean.members with HIPAA/PHI hashing & masking
        MERGE clean.members AS tgt
        USING (
            SELECT
                s.member_id,
                HASHBYTES('SHA2_256', CAST(UPPER(TRIM(s.full_name)) AS VARCHAR(250))) AS full_name_hash,
                HASHBYTES('SHA2_256', CAST(s.ssn_digits AS VARCHAR(20)))              AS ssn_hash,
                CONCAT('***-**-', RIGHT(s.ssn_digits, 4))                             AS ssn_masked,
                s.email_domain,
                s.dob_parsed                                                          AS dob,
                YEAR(s.dob_parsed)                                                    AS birth_year,
                s.gender_clean                                                        AS gender,
                s.state_clean                                                         AS state_code,
                s.plan_clean                                                          AS plan_type,
                s.eff_date_parsed                                                     AS effective_date,
                s.term_date_parsed                                                    AS termination_date,
                CASE
                    WHEN s.term_date_parsed IS NULL
                      OR s.term_date_parsed >= CAST(SYSDATETIME() AS DATE) THEN 1
                    ELSE 0
                END                                                                   AS is_active
            FROM #staged_members AS s
            WHERE NOT EXISTS (
                SELECT 1
                FROM audit.dq_error_log AS e
                WHERE e.batch_id = @batch_id
                  AND e.source_table = 'stg.members_raw'
                  AND e.stg_row_id = s.stg_row_id
                  AND e.severity = 'ERROR'
            )
        ) AS src
        ON tgt.member_id = src.member_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.full_name_hash   = src.full_name_hash,
                tgt.ssn_hash         = src.ssn_hash,
                tgt.ssn_masked       = src.ssn_masked,
                tgt.email_domain     = src.email_domain,
                tgt.dob              = src.dob,
                tgt.birth_year       = src.birth_year,
                tgt.gender           = src.gender,
                tgt.state_code       = src.state_code,
                tgt.plan_type        = src.plan_type,
                tgt.effective_date   = src.effective_date,
                tgt.termination_date = src.termination_date,
                tgt.is_active        = src.is_active,
                tgt.last_batch_id    = @batch_id,
                tgt.updated_at       = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                member_id, full_name_hash, ssn_hash, ssn_masked, email_domain,
                dob, birth_year, gender, state_code, plan_type,
                effective_date, termination_date, is_active, last_batch_id
            )
            VALUES (
                src.member_id, src.full_name_hash, src.ssn_hash, src.ssn_masked, src.email_domain,
                src.dob, src.birth_year, src.gender, src.state_code, src.plan_type,
                src.effective_date, src.termination_date, src.is_active, @batch_id
            );

        DROP TABLE #staged_members;
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO