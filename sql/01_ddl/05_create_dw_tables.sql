-- ============================================================================
-- Script: 05_create_dw_tables.sql
-- Purpose: Create Analytics Data Warehouse Star Schema (Dimensions & Facts)
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- 1. Date Dimension (standard YYYYMMDD integer key for fast time-series joins)
IF OBJECT_ID('dw.dim_date', 'U') IS NULL
BEGIN
    CREATE TABLE dw.dim_date (
        date_key          INT PRIMARY KEY,          -- e.g., 20250115
        full_date         DATE NOT NULL UNIQUE,
        calendar_year     SMALLINT NOT NULL,
        calendar_quarter  TINYINT NOT NULL,
        calendar_month    TINYINT NOT NULL,
        month_name        VARCHAR(20) NOT NULL,
        day_of_month      TINYINT NOT NULL,
        day_of_week       TINYINT NOT NULL,
        is_weekend        BIT NOT NULL
    );
END;
GO

-- 2. Member Dimension (HIPAA Safe Harbor de-identified: no SSN, DOB, name, or email)
IF OBJECT_ID('dw.dim_member', 'U') IS NULL
BEGIN
    CREATE TABLE dw.dim_member (
        member_sk         INT IDENTITY(1,1) PRIMARY KEY,
        member_id         VARCHAR(20) NOT NULL UNIQUE,
        birth_year        SMALLINT NOT NULL,
        age_band          VARCHAR(20) NOT NULL,     -- e.g., 18-34, 35-49, 50-64, 65+
        gender            CHAR(1) NOT NULL,
        state_code        CHAR(2) NOT NULL,
        plan_type         VARCHAR(30) NOT NULL,
        effective_date    DATE NOT NULL,
        termination_date  DATE NULL,
        is_active         BIT NOT NULL,
        updated_at        DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO

-- 3. Provider Dimension
IF OBJECT_ID('dw.dim_provider', 'U') IS NULL
BEGIN
    CREATE TABLE dw.dim_provider (
        provider_sk         INT IDENTITY(1,1) PRIMARY KEY,
        provider_id         VARCHAR(20) NOT NULL UNIQUE,
        provider_name       VARCHAR(150) NOT NULL,
        provider_specialty  VARCHAR(100) NOT NULL,
        updated_at          DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO

-- 4. Fact Table: Medical Claims
IF OBJECT_ID('dw.fact_medical_claims', 'U') IS NULL
BEGIN
    CREATE TABLE dw.fact_medical_claims (
        med_claim_sk           BIGINT IDENTITY(1,1) PRIMARY KEY,
        claim_id               VARCHAR(30) NOT NULL UNIQUE,
        member_sk              INT NOT NULL
                               CONSTRAINT FK_fact_med_member
                               FOREIGN KEY REFERENCES dw.dim_member(member_sk),
        provider_sk            INT NOT NULL
                               CONSTRAINT FK_fact_med_provider
                               FOREIGN KEY REFERENCES dw.dim_provider(provider_sk),
        service_date_key       INT NOT NULL
                               CONSTRAINT FK_fact_med_date
                               FOREIGN KEY REFERENCES dw.dim_date(date_key),
        claim_type             VARCHAR(30) NOT NULL,
        diagnosis_code         VARCHAR(15) NOT NULL,
        procedure_code         VARCHAR(15) NOT NULL,
        length_of_stay_days    INT NULL,            -- Derived for Inpatient stays
        billed_amount          DECIMAL(12,2) NOT NULL,
        allowed_amount         DECIMAL(12,2) NOT NULL,
        paid_amount            DECIMAL(12,2) NOT NULL,
        member_responsibility  DECIMAL(12,2) NOT NULL, -- Derived: allowed - paid
        claim_status           VARCHAR(20) NOT NULL,
        batch_id               INT NOT NULL,
        loaded_at              DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO

-- 5. Fact Table: Pharmacy Claims
IF OBJECT_ID('dw.fact_pharmacy_claims', 'U') IS NULL
BEGIN
    CREATE TABLE dw.fact_pharmacy_claims (
        rx_claim_sk         BIGINT IDENTITY(1,1) PRIMARY KEY,
        rx_claim_id         VARCHAR(30) NOT NULL UNIQUE,
        member_sk           INT NOT NULL
                            CONSTRAINT FK_fact_rx_member
                            FOREIGN KEY REFERENCES dw.dim_member(member_sk),
        fill_date_key       INT NOT NULL
                            CONSTRAINT FK_fact_rx_date
                            FOREIGN KEY REFERENCES dw.dim_date(date_key),
        prescriber_id       VARCHAR(20) NOT NULL,
        pharmacy_id         VARCHAR(20) NOT NULL,
        ndc_code            VARCHAR(20) NOT NULL,
        drug_name           VARCHAR(150) NOT NULL,
        days_supply         INT NOT NULL,
        quantity_dispensed  DECIMAL(10,2) NOT NULL,
        ingredient_cost     DECIMAL(12,2) NOT NULL,
        copay_amount        DECIMAL(12,2) NOT NULL,
        paid_amount         DECIMAL(12,2) NOT NULL,
        claim_status        VARCHAR(20) NOT NULL,
        batch_id            INT NOT NULL,
        loaded_at           DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO