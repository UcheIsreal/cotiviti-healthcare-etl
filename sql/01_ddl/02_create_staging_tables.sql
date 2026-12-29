-- ============================================================================
-- Script: 02_create_staging_tables.sql
-- Purpose: Create raw staging (landing) tables for Members, Medical Claims,
--          and Pharmacy Claims feeds
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- 1. Staging table for Member Eligibility (source: members.csv)
IF OBJECT_ID('stg.members_raw', 'U') IS NULL
BEGIN
    CREATE TABLE stg.members_raw (
        stg_row_id        INT IDENTITY(1,1) PRIMARY KEY,
        batch_id          INT NOT NULL,
        source_file       VARCHAR(255) NOT NULL,
        load_timestamp    DATETIME2 NOT NULL DEFAULT SYSDATETIME(),
        -- Raw source columns (kept as VARCHAR so dirty data never breaks ingestion)
        member_id         VARCHAR(50) NULL,
        first_name        VARCHAR(100) NULL,   -- PHI
        last_name         VARCHAR(100) NULL,   -- PHI
        dob               VARCHAR(50) NULL,    -- PHI
        gender            VARCHAR(100) NULL,
        ssn               VARCHAR(50) NULL,    -- PHI
        email             VARCHAR(150) NULL,   -- PHI
        state_code        VARCHAR(20) NULL,
        plan_type         VARCHAR(50) NULL,    -- e.g., Medicare, Medicaid, Commercial
        effective_date    VARCHAR(50) NULL,
        termination_date  VARCHAR(50) NULL
    );
END;
GO

-- 2. Staging table for Medical Claims (source: medical_claims.xml)
IF OBJECT_ID('stg.medical_claims_raw', 'U') IS NULL
BEGIN
    CREATE TABLE stg.medical_claims_raw (
        stg_row_id          INT IDENTITY(1,1) PRIMARY KEY,
        batch_id            INT NOT NULL,
        source_file         VARCHAR(255) NOT NULL,
        load_timestamp      DATETIME2 NOT NULL DEFAULT SYSDATETIME(),
        -- Raw source columns
        claim_id            VARCHAR(50) NULL,
        member_id           VARCHAR(50) NULL,
        provider_id         VARCHAR(50) NULL,
        provider_name       VARCHAR(150) NULL,
        provider_specialty  VARCHAR(100) NULL,
        claim_type          VARCHAR(50) NULL,  -- Inpatient, Outpatient, Professional
        service_date        VARCHAR(50) NULL,
        admission_date      VARCHAR(50) NULL,
        discharge_date      VARCHAR(50) NULL,
        diagnosis_code      VARCHAR(20) NULL,  -- ICD-10
        procedure_code      VARCHAR(20) NULL,  -- CPT
        billed_amount       VARCHAR(50) NULL,
        allowed_amount      VARCHAR(50) NULL,
        paid_amount         VARCHAR(50) NULL,
        claim_status        VARCHAR(50) NULL
    );
END;
GO

-- 3. Staging table for Pharmacy Claims (source: pharmacy_claims.csv)
IF OBJECT_ID('stg.pharmacy_claims_raw', 'U') IS NULL
BEGIN
    CREATE TABLE stg.pharmacy_claims_raw (
        stg_row_id          INT IDENTITY(1,1) PRIMARY KEY,
        batch_id            INT NOT NULL,
        source_file         VARCHAR(255) NOT NULL,
        load_timestamp      DATETIME2 NOT NULL DEFAULT SYSDATETIME(),
        -- Raw source columns
        rx_claim_id         VARCHAR(50) NULL,
        member_id           VARCHAR(50) NULL,
        prescriber_id       VARCHAR(50) NULL,
        pharmacy_id         VARCHAR(50) NULL,
        ndc_code            VARCHAR(30) NULL,  -- National Drug Code
        drug_name           VARCHAR(150) NULL,
        fill_date           VARCHAR(50) NULL,
        days_supply         VARCHAR(20) NULL,
        quantity_dispensed  VARCHAR(20) NULL,
        ingredient_cost     VARCHAR(50) NULL,
        copay_amount        VARCHAR(50) NULL,
        paid_amount         VARCHAR(50) NULL,
        claim_status        VARCHAR(50) NULL
    );
END;
GO