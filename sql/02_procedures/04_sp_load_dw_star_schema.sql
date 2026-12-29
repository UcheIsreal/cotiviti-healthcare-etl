-- ============================================================================
-- Procedure: dw.usp_load_dw_star_schema
-- Purpose:   Load Dimensions (dim_date, dim_member, dim_provider) first,
--            then Facts (fact_medical_claims, fact_pharmacy_claims) using
--            surrogate keys and idempotent MERGE logic
-- ============================================================================

USE CotivitiHealthcareDW;
GO

CREATE OR ALTER PROCEDURE dw.usp_load_dw_star_schema
    @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- 1. Load missing dates into dw.dim_date (must load Dimensions before Facts)
        WITH all_dates AS (
            SELECT service_date AS full_date
            FROM clean.medical_claims
            WHERE batch_id = @batch_id
            UNION
            SELECT fill_date AS full_date
            FROM clean.pharmacy_claims
            WHERE batch_id = @batch_id
        )
        INSERT INTO dw.dim_date (
            date_key, full_date, calendar_year, calendar_quarter,
            calendar_month, month_name, day_of_month, day_of_week, is_weekend
        )
        SELECT
            CAST(CONVERT(CHAR(8), d.full_date, 112) AS INT) AS date_key,
            d.full_date,
            YEAR(d.full_date)                               AS calendar_year,
            DATEPART(QUARTER, d.full_date)                  AS calendar_quarter,
            MONTH(d.full_date)                              AS calendar_month,
            DATENAME(MONTH, d.full_date)                    AS month_name,
            DAY(d.full_date)                                AS day_of_month,
            DATEPART(WEEKDAY, d.full_date)                  AS day_of_week,
            CASE
                WHEN DATENAME(WEEKDAY, d.full_date) IN ('Saturday', 'Sunday') THEN 1
                ELSE 0
            END                                             AS is_weekend
        FROM all_dates AS d
        WHERE NOT EXISTS (
            SELECT 1 FROM dw.dim_date AS dd WHERE dd.full_date = d.full_date
        );

        -- 2. Upsert dw.dim_member (HIPAA Safe Harbor: age_band & birth_year only—no PHI)
        MERGE dw.dim_member AS tgt
        USING (
            SELECT
                member_id,
                birth_year,
                CASE
                    WHEN DATEDIFF(YEAR, dob, CAST(SYSDATETIME() AS DATE)) < 18            THEN '0-17'
                    WHEN DATEDIFF(YEAR, dob, CAST(SYSDATETIME() AS DATE)) BETWEEN 18 AND 34 THEN '18-34'
                    WHEN DATEDIFF(YEAR, dob, CAST(SYSDATETIME() AS DATE)) BETWEEN 35 AND 49 THEN '35-49'
                    WHEN DATEDIFF(YEAR, dob, CAST(SYSDATETIME() AS DATE)) BETWEEN 50 AND 64 THEN '50-64'
                    ELSE '65+'
                END AS age_band,
                gender,
                state_code,
                plan_type,
                effective_date,
                termination_date,
                is_active
            FROM clean.members
            WHERE last_batch_id = @batch_id
        ) AS src
        ON tgt.member_id = src.member_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.birth_year       = src.birth_year,
                tgt.age_band         = src.age_band,
                tgt.gender           = src.gender,
                tgt.state_code       = src.state_code,
                tgt.plan_type        = src.plan_type,
                tgt.effective_date   = src.effective_date,
                tgt.termination_date = src.termination_date,
                tgt.is_active        = src.is_active,
                tgt.updated_at       = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                member_id, birth_year, age_band, gender, state_code,
                plan_type, effective_date, termination_date, is_active
            )
            VALUES (
                src.member_id, src.birth_year, src.age_band, src.gender, src.state_code,
                src.plan_type, src.effective_date, src.termination_date, src.is_active
            );

        -- 3. Upsert dw.dim_provider (deduplicated per provider_id using ROW_NUMBER)
        WITH provider_dedup AS (
            SELECT
                provider_id,
                provider_name,
                provider_specialty,
                ROW_NUMBER() OVER (
                    PARTITION BY provider_id
                    ORDER BY loaded_at DESC, claim_id DESC
                ) AS rn
            FROM clean.medical_claims
            WHERE batch_id = @batch_id
        )
        MERGE dw.dim_provider AS tgt
        USING (
            SELECT provider_id, provider_name, provider_specialty
            FROM provider_dedup
            WHERE rn = 1
        ) AS src
        ON tgt.provider_id = src.provider_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.provider_name      = src.provider_name,
                tgt.provider_specialty = src.provider_specialty,
                tgt.updated_at         = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (provider_id, provider_name, provider_specialty)
            VALUES (src.provider_id, src.provider_name, src.provider_specialty);

        -- 4. Upsert dw.fact_medical_claims (resolve surrogate keys & compute healthcare KPIs)
        MERGE dw.fact_medical_claims AS tgt
        USING (
            SELECT
                mc.claim_id,
                dm.member_sk,
                dp.provider_sk,
                dd.date_key AS service_date_key,
                mc.claim_type,
                mc.diagnosis_code,
                mc.procedure_code,
                CASE
                    WHEN mc.admission_date IS NOT NULL AND mc.discharge_date IS NOT NULL
                    THEN DATEDIFF(DAY, mc.admission_date, mc.discharge_date)
                    ELSE NULL
                END AS length_of_stay_days,
                mc.billed_amount,
                mc.allowed_amount,
                mc.paid_amount,
                CASE
                    WHEN mc.allowed_amount >= mc.paid_amount
                    THEN mc.allowed_amount - mc.paid_amount
                    ELSE 0.00
                END AS member_responsibility,
                mc.claim_status,
                mc.batch_id
            FROM clean.medical_claims AS mc
            INNER JOIN dw.dim_member   AS dm ON dm.member_id   = mc.member_id
            INNER JOIN dw.dim_provider AS dp ON dp.provider_id = mc.provider_id
            INNER JOIN dw.dim_date     AS dd ON dd.full_date   = mc.service_date
            WHERE mc.batch_id = @batch_id
        ) AS src
        ON tgt.claim_id = src.claim_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.member_sk             = src.member_sk,
                tgt.provider_sk           = src.provider_sk,
                tgt.service_date_key      = src.service_date_key,
                tgt.claim_type            = src.claim_type,
                tgt.diagnosis_code        = src.diagnosis_code,
                tgt.procedure_code        = src.procedure_code,
                tgt.length_of_stay_days   = src.length_of_stay_days,
                tgt.billed_amount         = src.billed_amount,
                tgt.allowed_amount        = src.allowed_amount,
                tgt.paid_amount           = src.paid_amount,
                tgt.member_responsibility = src.member_responsibility,
                tgt.claim_status          = src.claim_status,
                tgt.batch_id              = src.batch_id,
                tgt.loaded_at             = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                claim_id, member_sk, provider_sk, service_date_key, claim_type,
                diagnosis_code, procedure_code, length_of_stay_days,
                billed_amount, allowed_amount, paid_amount, member_responsibility,
                claim_status, batch_id
            )
            VALUES (
                src.claim_id, src.member_sk, src.provider_sk, src.service_date_key, src.claim_type,
                src.diagnosis_code, src.procedure_code, src.length_of_stay_days,
                src.billed_amount, src.allowed_amount, src.paid_amount, src.member_responsibility,
                src.claim_status, src.batch_id
            );

        -- 5. Upsert dw.fact_pharmacy_claims
        MERGE dw.fact_pharmacy_claims AS tgt
        USING (
            SELECT
                rx.rx_claim_id,
                dm.member_sk,
                dd.date_key AS fill_date_key,
                rx.prescriber_id,
                rx.pharmacy_id,
                rx.ndc_code,
                rx.drug_name,
                rx.days_supply,
                rx.quantity_dispensed,
                rx.ingredient_cost,
                rx.copay_amount,
                rx.paid_amount,
                rx.claim_status,
                rx.batch_id
            FROM clean.pharmacy_claims AS rx
            INNER JOIN dw.dim_member AS dm ON dm.member_id = rx.member_id
            INNER JOIN dw.dim_date   AS dd ON dd.full_date = rx.fill_date
            WHERE rx.batch_id = @batch_id
        ) AS src
        ON tgt.rx_claim_id = src.rx_claim_id
        WHEN MATCHED THEN
            UPDATE SET
                tgt.member_sk          = src.member_sk,
                tgt.fill_date_key      = src.fill_date_key,
                tgt.prescriber_id      = src.prescriber_id,
                tgt.pharmacy_id        = src.pharmacy_id,
                tgt.ndc_code           = src.ndc_code,
                tgt.drug_name          = src.drug_name,
                tgt.days_supply        = src.days_supply,
                tgt.quantity_dispensed = src.quantity_dispensed,
                tgt.ingredient_cost    = src.ingredient_cost,
                tgt.copay_amount       = src.copay_amount,
                tgt.paid_amount        = src.paid_amount,
                tgt.claim_status       = src.claim_status,
                tgt.batch_id           = src.batch_id,
                tgt.loaded_at          = SYSDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (
                rx_claim_id, member_sk, fill_date_key, prescriber_id, pharmacy_id,
                ndc_code, drug_name, days_supply, quantity_dispensed,
                ingredient_cost, copay_amount, paid_amount, claim_status, batch_id
            )
            VALUES (
                src.rx_claim_id, src.member_sk, src.fill_date_key, src.prescriber_id, src.pharmacy_id,
                src.ndc_code, src.drug_name, src.days_supply, src.quantity_dispensed,
                src.ingredient_cost, src.copay_amount, src.paid_amount, src.claim_status, src.batch_id
            );

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO