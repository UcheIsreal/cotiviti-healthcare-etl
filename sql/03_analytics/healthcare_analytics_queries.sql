-- ============================================================================
-- Script:  healthcare_analytics_queries.sql
-- Purpose: Production-style Healthcare Analytics & Payment Integrity queries
--          using CTEs, Window Functions, Subqueries, and Star Schema Joins
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- ============================================================================
-- QUERY 1: Payment Integrity — Suspected Duplicate / Split-Billing Detection
-- Technique: CTE + Window Function (COUNT() OVER PARTITION BY)
-- ============================================================================
WITH duplicate_candidates AS (
    SELECT
        f.claim_id,
        m.member_id,
        m.plan_type,
        p.provider_name,
        d.full_date AS service_date,
        f.procedure_code,
        f.diagnosis_code,
        f.paid_amount,
        COUNT(*) OVER (
            PARTITION BY f.member_sk, f.provider_sk, f.service_date_key, f.procedure_code, f.paid_amount
        ) AS matching_claim_count
    FROM dw.fact_medical_claims AS f
    INNER JOIN dw.dim_member   AS m ON m.member_sk   = f.member_sk
    INNER JOIN dw.dim_provider AS p ON p.provider_sk = f.provider_sk
    INNER JOIN dw.dim_date     AS d ON d.date_key    = f.service_date_key
    WHERE f.claim_status = 'PAID'
)
SELECT
    claim_id,
    member_id,
    provider_name,
    service_date,
    procedure_code,
    paid_amount,
    matching_claim_count
FROM duplicate_candidates
WHERE matching_claim_count > 1
ORDER BY member_id, service_date, claim_id;


-- ============================================================================
-- QUERY 2: Clinical Analytics — 30-Day Inpatient Hospital Readmissions
-- Technique: CTE + LAG() Window Function
-- ============================================================================
WITH inpatient_stays AS (
    SELECT
        m.member_id,
        m.plan_type,
        m.age_band,
        f.claim_id,
        p.provider_name,
        f.diagnosis_code,
        d.full_date                                                    AS admission_date,
        f.length_of_stay_days,
        DATEADD(DAY, ISNULL(f.length_of_stay_days, 0), d.full_date)    AS discharge_date,
        f.paid_amount
    FROM dw.fact_medical_claims AS f
    INNER JOIN dw.dim_member   AS m ON m.member_sk   = f.member_sk
    INNER JOIN dw.dim_provider AS p ON p.provider_sk = f.provider_sk
    INNER JOIN dw.dim_date     AS d ON d.date_key    = f.service_date_key
    WHERE f.claim_type = 'INPATIENT'
      AND f.claim_status = 'PAID'
),
with_prior_stay AS (
    SELECT
        *,
        LAG(discharge_date) OVER (
            PARTITION BY member_id
            ORDER BY admission_date, claim_id
        ) AS prev_discharge_date
    FROM inpatient_stays
)
SELECT
    member_id,
    plan_type,
    claim_id,
    provider_name,
    diagnosis_code,
    prev_discharge_date,
    admission_date,
    DATEDIFF(DAY, prev_discharge_date, admission_date) AS days_since_last_discharge,
    CASE
        WHEN prev_discharge_date IS NOT NULL
         AND DATEDIFF(DAY, prev_discharge_date, admission_date) <= 30 THEN 'YES'
        ELSE 'NO'
    END AS is_30_day_readmission,
    paid_amount
FROM with_prior_stay
ORDER BY member_id, admission_date;


-- ============================================================================
-- QUERY 3: Total Cost of Care (Medical + Pharmacy) & High-Cost Member Ranking
-- Technique: Multiple CTEs + RANK() + Running Total & % of Plan Spend Windows
-- ============================================================================
WITH med_spend AS (
    SELECT
        member_sk,
        COUNT(*)         AS med_claim_cnt,
        SUM(paid_amount) AS med_paid
    FROM dw.fact_medical_claims
    WHERE claim_status = 'PAID'
    GROUP BY member_sk
),
rx_spend AS (
    SELECT
        member_sk,
        COUNT(*)         AS rx_claim_cnt,
        SUM(paid_amount) AS rx_paid
    FROM dw.fact_pharmacy_claims
    WHERE claim_status = 'PAID'
    GROUP BY member_sk
),
combined AS (
    SELECT
        m.member_id,
        m.plan_type,
        m.age_band,
        m.state_code,
        ISNULL(ms.med_claim_cnt, 0)                         AS med_claims,
        ISNULL(ms.med_paid, 0.00)                           AS med_paid,
        ISNULL(rs.rx_claim_cnt, 0)                          AS rx_claims,
        ISNULL(rs.rx_paid, 0.00)                            AS rx_paid,
        ISNULL(ms.med_paid, 0.00) + ISNULL(rs.rx_paid, 0.00) AS total_paid
    FROM dw.dim_member AS m
    LEFT JOIN med_spend AS ms ON ms.member_sk = m.member_sk
    LEFT JOIN rx_spend  AS rs ON rs.member_sk = m.member_sk
)
SELECT
    RANK() OVER (ORDER BY total_paid DESC) AS cost_rank,
    member_id,
    plan_type,
    age_band,
    state_code,
    med_claims,
    med_paid,
    rx_claims,
    rx_paid,
    total_paid,
    SUM(total_paid) OVER (
        ORDER BY total_paid DESC
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ) AS running_total_paid,
    CAST(
        100.0 * total_paid / NULLIF(SUM(total_paid) OVER (), 0)
        AS DECIMAL(5,2)
    ) AS pct_of_plan_spend
FROM combined
ORDER BY cost_rank, member_id;


-- ============================================================================
-- QUERY 4: High-Cost Providers Exceeding Overall Plan Average Paid Claim
-- Technique: Subquery + GROUP BY + HAVING
-- ============================================================================
SELECT
    p.provider_id,
    p.provider_name,
    p.provider_specialty,
    COUNT(*)                                AS paid_claim_count,
    SUM(f.paid_amount)                      AS total_paid,
    CAST(AVG(f.paid_amount) AS DECIMAL(12,2)) AS avg_paid_per_claim,
    (
        SELECT CAST(AVG(paid_amount) AS DECIMAL(12,2))
        FROM dw.fact_medical_claims
        WHERE claim_status = 'PAID'
    )                                       AS overall_plan_avg_paid
FROM dw.fact_medical_claims AS f
INNER JOIN dw.dim_provider AS p ON p.provider_sk = f.provider_sk
WHERE f.claim_status = 'PAID'
GROUP BY p.provider_id, p.provider_name, p.provider_specialty
HAVING AVG(f.paid_amount) > (
    SELECT AVG(paid_amount)
    FROM dw.fact_medical_claims
    WHERE claim_status = 'PAID'
)
ORDER BY avg_paid_per_claim DESC;