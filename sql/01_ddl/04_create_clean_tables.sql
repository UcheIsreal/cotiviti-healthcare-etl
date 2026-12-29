-- ============================================================================
-- Script: 04_create_clean_tables.sql
-- Purpose: Create validated, strictly typed, HIPAA/PHI-protected Clean tables
-- ============================================================================

USE CotivitiHealthcareDW;
GO

-- 1. Clean Members (HIPAA/PHI protected: raw SSN, full name, and email removed)
IF OBJECT_ID('clean.members', 'U') IS NULL
BEGIN
    CREATE TABLE clean.members (
        member_id         VARCHAR(20) PRIMARY KEY,
        full_name_hash    VARBINARY(32) NOT NULL,   -- SHA-256 hash of member name
        ssn_hash          VARBINARY(32) NOT NULL,   -- SHA-256 hash for deterministic matching
        ssn_masked        VARCHAR(11) NOT NULL,     -- e.g., ***-**-1234
        email_domain      VARCHAR(100) NULL,        -- Non-PHI domain only
        dob               DATE NOT NULL,
        birth_year        SMALLINT NOT NULL,
        gender            CHAR(1) NOT NULL
                          CONSTRAINT CK_clean_member_gender
                          CHECK (gender IN ('M', 'F', 'U')),
        state_code        CHAR(2) NOT NULL,
        plan_type         VARCHAR(30) NOT NULL,
        effective_date    DATE NOT NULL,
        termination_date  DATE NULL,
        is_active         BIT NOT NULL,
        last_batch_id     INT NOT NULL
                          CONSTRAINT FK_clean_members_batch
                          FOREIGN KEY REFERENCES audit.etl_batch_log(batch_id),
        updated_at        DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO

-- 2. Clean Medical Claims
IF OBJECT_ID('clean.medical_claims', 'U') IS NULL
BEGIN
    CREATE TABLE clean.medical_claims (
        claim_id            VARCHAR(30) PRIMARY KEY,
        member_id           VARCHAR(20) NOT NULL
                            CONSTRAINT FK_clean_med_member
                            FOREIGN KEY REFERENCES clean.members(member_id),
        provider_id         VARCHAR(20) NOT NULL,
        provider_name       VARCHAR(150) NOT NULL,
        provider_specialty  VARCHAR(100) NOT NULL,
        claim_type          VARCHAR(30) NOT NULL
                            CONSTRAINT CK_clean_med_claim_type
                            CHECK (claim_type IN ('INPATIENT', 'OUTPATIENT', 'PROFESSIONAL')),
        service_date        DATE NOT NULL,
        admission_date      DATE NULL,
        discharge_date      DATE NULL,
        diagnosis_code      VARCHAR(15) NOT NULL,
        procedure_code      VARCHAR(15) NOT NULL,
        billed_amount       DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_med_billed CHECK (billed_amount > 0),
        allowed_amount      DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_med_allowed CHECK (allowed_amount >= 0),
        paid_amount         DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_med_paid CHECK (paid_amount >= 0),
        claim_status        VARCHAR(20) NOT NULL
                            CONSTRAINT CK_clean_med_status
                            CHECK (claim_status IN ('PAID', 'DENIED', 'PENDING')),
        batch_id            INT NOT NULL
                            CONSTRAINT FK_clean_med_batch
                            FOREIGN KEY REFERENCES audit.etl_batch_log(batch_id),
        loaded_at           DATETIME2 NOT NULL DEFAULT SYSDATETIME(),
        CONSTRAINT CK_clean_med_paid_vs_billed CHECK (paid_amount <= billed_amount)
    );
END;
GO

-- 3. Clean Pharmacy Claims
IF OBJECT_ID('clean.pharmacy_claims', 'U') IS NULL
BEGIN
    CREATE TABLE clean.pharmacy_claims (
        rx_claim_id         VARCHAR(30) PRIMARY KEY,
        member_id           VARCHAR(20) NOT NULL
                            CONSTRAINT FK_clean_rx_member
                            FOREIGN KEY REFERENCES clean.members(member_id),
        prescriber_id       VARCHAR(20) NOT NULL,
        pharmacy_id         VARCHAR(20) NOT NULL,
        ndc_code            VARCHAR(20) NOT NULL,
        drug_name           VARCHAR(150) NOT NULL,
        fill_date           DATE NOT NULL,
        days_supply         INT NOT NULL
                            CONSTRAINT CK_clean_rx_days
                            CHECK (days_supply > 0 AND days_supply <= 365),
        quantity_dispensed  DECIMAL(10,2) NOT NULL
                            CONSTRAINT CK_clean_rx_qty CHECK (quantity_dispensed > 0),
        ingredient_cost     DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_rx_cost CHECK (ingredient_cost >= 0),
        copay_amount        DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_rx_copay CHECK (copay_amount >= 0),
        paid_amount         DECIMAL(12,2) NOT NULL
                            CONSTRAINT CK_clean_rx_paid CHECK (paid_amount >= 0),
        claim_status        VARCHAR(20) NOT NULL
                            CONSTRAINT CK_clean_rx_status
                            CHECK (claim_status IN ('PAID', 'DENIED', 'PENDING')),
        batch_id            INT NOT NULL
                            CONSTRAINT FK_clean_rx_batch
                            FOREIGN KEY REFERENCES audit.etl_batch_log(batch_id),
        loaded_at           DATETIME2 NOT NULL DEFAULT SYSDATETIME()
    );
END;
GO