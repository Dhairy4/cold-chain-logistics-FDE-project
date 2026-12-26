-- ====================================================================
-- FDE ENTERPRISE SECURITY & SEMANTIC LAYER SCRIPT
-- Purpose: Protect the legacy DB from LLM hallucinations and mutations
-- Run AFTER scripts/ingest_legacy_data.py (the view needs the raw table).
-- Idempotent: safe to re-run. The agent password is supplied by sqlcmd:
--   sqlcmd -S localhost,1433 -U sa -P '<admin-password>' \
--          -v AgentPassword='<agent-password-from-.env>' \
--          -i scripts/setup_security_view.sql
-- (There is no host sqlcmd on this machine; run it inside the container:
--  docker cp scripts/setup_security_view.sql legacy-mssql:/tmp/setup.sql
--  docker exec legacy-mssql /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa \
--      -P '<admin-password>' -C -v AgentPassword='<agent-password>' -i /tmp/setup.sql)
-- ====================================================================

-- 1. Create a dedicated schema for our clean AI views (idempotent)
IF NOT EXISTS (SELECT 1 FROM sys.schemas WHERE name = 'FDE_VIEWS')
    EXEC('CREATE SCHEMA FDE_VIEWS');
GO

-- 2. Create the Semantic View (Translating legacy junk to clean English)
CREATE OR ALTER VIEW FDE_VIEWS.VW_ACTIVE_FLEET AS
SELECT
    TS_UTC AS [Timestamp],
    V_LAT AS [Latitude],
    V_LON AS [Longitude],
    CAST(IOT_TEMP_VAL_C AS FLOAT) AS [Current_Temperature_C],
    CGO_COND_CD AS [Cargo_Condition_Code],
    RISK_CLS_TXT AS [Risk_Classification],
    DELAY_PROB_DEC AS [Delay_Probability],
    PRT_CNG_LVL AS [Port_Congestion_Level],
    RT_RSK_IDX AS [Route_Risk_Index]
FROM dbo.TBL_SC_FLEET_HIST_RAW;
GO

-- 3. Audit log table written by the Streamlit UI (as the agent login)
IF OBJECT_ID('FDE_VIEWS.AgentAuditLog', 'U') IS NULL
BEGIN
    CREATE TABLE FDE_VIEWS.AgentAuditLog (
        LogID       INT IDENTITY(1,1) PRIMARY KEY,
        Timestamp   DATETIME DEFAULT (GETDATE()),
        SessionID   VARCHAR(50),
        NodeExecuted VARCHAR(50),
        ToolName    VARCHAR(100),
        Content     NVARCHAR(MAX)
    );
END
GO

-- 4. Create the strict Read-Only Login/User for the AI Agent (idempotent).
--    Re-running also syncs the login password to $(AgentPassword) (.env).
--    CHECK_POLICY=OFF: the .env passwords are long passphrases that do not
--    meet SQL Server's Windows complexity policy (3 of 4 character sets).
IF NOT EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = 'USR_FDE_RO')
    CREATE LOGIN USR_FDE_RO WITH PASSWORD = '$(AgentPassword)', CHECK_POLICY = OFF;
ELSE
    ALTER LOGIN USR_FDE_RO WITH PASSWORD = '$(AgentPassword)', CHECK_POLICY = OFF;
GO

IF USER_ID('USR_FDE_RO') IS NULL
    CREATE USER USR_FDE_RO FOR LOGIN USR_FDE_RO;
GO

-- 5. Grant access ONLY to the semantic view + audit-log inserts,
--    explicitly denying everything else
GRANT SELECT ON FDE_VIEWS.VW_ACTIVE_FLEET TO USR_FDE_RO;
GRANT INSERT ON FDE_VIEWS.AgentAuditLog TO USR_FDE_RO;
REVOKE SELECT ON dbo.TBL_SC_FLEET_HIST_RAW FROM USR_FDE_RO;
DENY SELECT ON dbo.TBL_SC_FLEET_HIST_RAW TO USR_FDE_RO;
DENY INSERT, UPDATE, DELETE, ALTER ON SCHEMA::dbo TO USR_FDE_RO;
GO
