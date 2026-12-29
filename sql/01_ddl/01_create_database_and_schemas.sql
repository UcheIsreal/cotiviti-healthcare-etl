-- ============================================================================
-- Script: 01_create_database_and_schemas.sql
-- Purpose: Create the healthcare data warehouse database and layered schemas
-- ============================================================================

-- 1. Create the database only if it doesn't already exist (safe to re-run)
IF DB_ID('CotivitiHealthcareDW') IS NULL
BEGIN
    CREATE DATABASE CotivitiHealthcareDW;
END;
GO

-- 2. Switch context into our new database
USE CotivitiHealthcareDW;
GO

-- 3. Create our 4 pipeline layer schemas
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'stg')
    EXEC('CREATE SCHEMA stg');
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'clean')
    EXEC('CREATE SCHEMA clean');
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'dw')
    EXEC('CREATE SCHEMA dw');
GO

IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'audit')
    EXEC('CREATE SCHEMA audit');
GO