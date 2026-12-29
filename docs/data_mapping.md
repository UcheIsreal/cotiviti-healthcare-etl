# Source-to-Target Data Mapping Specification
**Pipeline:** `cotiviti_healthcare_etl`  
**Database:** `CotivitiHealthcareDW` (Microsoft SQL Server)  
**Compliance Standard:** HIPAA Safe Harbor De-Identification (Analytics Layer)

---

## 1. Member Eligibility (`members.csv` → `stg.members_raw` → `clean.members` → `dw.dim_member`)

| Source Column (`members.csv`) | Staging (`stg.members_raw`) | Clean (`clean.members`) | DW (`dw.dim_member`) | Transformation / HIPAA Rule |
|---|---|---|---|---|
| `member_id` | `member_id` | `member_id` (PK) | `member_id` (NK) + `member_sk` (PK) | Trim blanks; deduplicate via `ROW_NUMBER()` |
| `first_name`, `last_name` | `first_name`, `last_name` | `full_name_hash` (`VARBINARY(32)`) | *Excluded (PHI)* | Concatenate, uppercase, SHA-256 hash (`HASHBYTES`) |
| `ssn` | `ssn` | `ssn_hash` + `ssn_masked` | *Excluded (PHI)* | Strip dashes, validate 9 digits; SHA-256 hash + `***-**-XXXX` |
| `email` | `email` | `email_domain` | *Excluded (PHI)* | Retain domain after `@` only; drop personal identifier |
| `dob` | `dob` | `dob`, `birth_year` | `birth_year`, `age_band` | Parse ISO date (`TRY_CONVERT` style 23); derive `age_band` (`0-17`, `18-34`, `35-49`, `50-64`, `65+`); drop exact `dob` in `dw` |
| `gender` | `gender` | `gender` | `gender` | Trim & uppercase; must be `M`, `F`, or `U` |
| `state_code` | `state_code` | `state_code` | `state_code` | Trim & uppercase; must be 2 letters |
| `plan_type` | `plan_type` | `plan_type` | `plan_type` | Trim; required (`NOT NULL`) |
| `effective_date` | `effective_date` | `effective_date` | `effective_date` | Parse ISO date (`YYYY-MM-DD`); required |
| `termination_date` | `termination_date` | `termination_date`, `is_active` | `termination_date`, `is_active` | Nullable ISO date; `is_active = 1` if null or `>= today` |

---

## 2. Medical Claims (`medical_claims.xml` → `stg.medical_claims_raw` → `clean.medical_claims` → `dw.fact_medical_claims` & `dw.dim_provider`)

| XML Path (`<Claim>`) | Staging (`stg.medical_claims_raw`) | Clean (`clean.medical_claims`) | DW Target | Transformation / Business Rule |
|---|---|---|---|---|
| `ClaimID` | `claim_id` | `claim_id` (PK) | `fact_medical_claims.claim_id` | Trim; deduplicate via `ROW_NUMBER()` |
| `MemberID` | `member_id` | `member_id` (FK) | `fact_medical_claims.member_sk` | Must exist in `clean.members`; resolve `dw.dim_member.member_sk` |
| `Provider/ProviderID` | `provider_id` | `provider_id` | `dim_provider.provider_id` → `provider_sk` | Deduplicate into `dw.dim_provider`; resolve surrogate key |
| `Provider/ProviderName` | `provider_name` | `provider_name` | `dim_provider.provider_name` | Trim; required |
| `Provider/Specialty` | `provider_specialty` | `provider_specialty` | `dim_provider.provider_specialty` | Trim; required |
| `ClaimType` | `claim_type` | `claim_type` | `fact_medical_claims.claim_type` | Uppercase; must be `INPATIENT`, `OUTPATIENT`, or `PROFESSIONAL` |
| `ServiceDate` | `service_date` | `service_date` | `fact_medical_claims.service_date_key` | Parse ISO date; map to `dw.dim_date.date_key` (`YYYYMMDD`) |
| `AdmissionDate`, `DischargeDate` | `admission_date`, `discharge_date` | `admission_date`, `discharge_date` | `fact_medical_claims.length_of_stay_days` | Validate `discharge >= admission`; derive `DATEDIFF(DAY, admit, discharge)` |
| `Clinical/DiagnosisCode` | `diagnosis_code` | `diagnosis_code` | `fact_medical_claims.diagnosis_code` | Uppercase ICD-10 code; required |
| `Clinical/ProcedureCode` | `procedure_code` | `procedure_code` | `fact_medical_claims.procedure_code` | Uppercase CPT code; required |
| `Financials/BilledAmount` | `billed_amount` | `billed_amount` | `fact_medical_claims.billed_amount` | `DECIMAL(12,2)`; must be `> 0` |
| `Financials/AllowedAmount` | `allowed_amount` | `allowed_amount` | `fact_medical_claims.allowed_amount` | `DECIMAL(12,2)`; must be `>= 0` |
| `Financials/PaidAmount` | `paid_amount` | `paid_amount` | `fact_medical_claims.paid_amount` + `member_responsibility` | `DECIMAL(12,2)`; must be `>= 0` and `<= billed_amount`; derive `member_responsibility = allowed - paid` |
| `Financials/ClaimStatus` | `claim_status` | `claim_status` | `fact_medical_claims.claim_status` | Uppercase; must be `PAID`, `DENIED`, or `PENDING` |

---

## 3. Pharmacy Claims (`pharmacy_claims.csv` → `stg.pharmacy_claims_raw` → `clean.pharmacy_claims` → `dw.fact_pharmacy_claims`)

| Source Column (`pharmacy_claims.csv`) | Staging (`stg.pharmacy_claims_raw`) | Clean (`clean.pharmacy_claims`) | DW (`dw.fact_pharmacy_claims`) | Transformation / Business Rule |
|---|---|---|---|---|
| `rx_claim_id` | `rx_claim_id` | `rx_claim_id` (PK) | `rx_claim_id` | Trim; deduplicate via `ROW_NUMBER()` |
| `member_id` | `member_id` | `member_id` (FK) | `member_sk` | Must exist in `clean.members`; resolve `dw.dim_member.member_sk` |
| `prescriber_id`, `pharmacy_id` | `prescriber_id`, `pharmacy_id` | `prescriber_id`, `pharmacy_id` | `prescriber_id`, `pharmacy_id` | Trim; required |
| `ndc_code`, `drug_name` | `ndc_code`, `drug_name` | `ndc_code`, `drug_name` | `ndc_code`, `drug_name` | Trim; required (11-digit NDC format) |
| `fill_date` | `fill_date` | `fill_date` | `fill_date_key` | Parse ISO date; map to `dw.dim_date.date_key` (`YYYYMMDD`) |
| `days_supply` | `days_supply` | `days_supply` | `days_supply` | Integer; must be between `1` and `365` |
| `quantity_dispensed` | `quantity_dispensed` | `quantity_dispensed` | `quantity_dispensed` | `DECIMAL(10,2)`; must be `> 0` |
| `ingredient_cost`, `copay_amount`, `paid_amount` | `ingredient_cost`, `copay_amount`, `paid_amount` | `ingredient_cost`, `copay_amount`, `paid_amount` | `ingredient_cost`, `copay_amount`, `paid_amount` | `DECIMAL(12,2)`; must be numeric and `>= 0` |
| `claim_status` | `claim_status` | `claim_status` | `claim_status` | Uppercase; must be `PAID`, `DENIED`, or `PENDING` |

---

## 4. Quarantine & Reconciliation Control Rules

* Any row violating a validation rule above is **quarantined** in `audit.dq_error_log` with `batch_id`, `source_table`, `stg_row_id`, `business_key`, `rule_name`, and `error_description`.
* Every batch must satisfy two reconciliation controls in `audit.reconciliation_log`:
  1. **Row Control:** `stg_row_count = clean_row_count + COUNT(DISTINCT quarantined stg_row_id)` and `clean_row_count = dw_row_count`.
  2. **Financial Control:** `SUM(clean.paid_amount) = SUM(dw.paid_amount)` (`amount_variance = 0.00`).