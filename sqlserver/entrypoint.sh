#!/bin/bash
set -euo pipefail

/opt/mssql/bin/sqlservr &
SQLSERVER_PID=$!

echo "Aguardando SQL Server iniciar..."

until /opt/mssql-tools18/bin/sqlcmd \
    -S localhost \
    -U sa \
    -P "$MSSQL_SA_PASSWORD" \
    -C \
    -Q "SELECT 1" &>/dev/null
do
    sleep 2
done

echo "SQL Server iniciado."

DATABASE_EXISTS=$(
    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -h -1 -W \
        -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name = 'AdventureWorks2019'"
)

if [ "${DATABASE_EXISTS}" = "0" ]; then
    echo "Restaurando AdventureWorks2019..."

    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -Q "
RESTORE DATABASE AdventureWorks2019
FROM DISK='/backup/AdventureWorks2019.bak'
WITH
MOVE 'AdventureWorks2019' TO '/var/opt/mssql/data/AdventureWorks2019.mdf',
MOVE 'AdventureWorks2019_log' TO '/var/opt/mssql/data/AdventureWorks2019_log.ldf',
RECOVERY;
"

    echo "Banco restaurado."
else
    echo "AdventureWorks2019 já existe."
fi

if [ -n "${SQLSERVER_READONLY_USERNAME:-}" ] && [ -n "${SQLSERVER_READONLY_PASSWORD:-}" ]; then
    echo "Configurando usuário somente leitura ${SQLSERVER_READONLY_USERNAME}..."

    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -v readonly_username="$SQLSERVER_READONLY_USERNAME" readonly_password="$SQLSERVER_READONLY_PASSWORD" \
        -Q "
IF NOT EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = N'\$(readonly_username)')
BEGIN
    DECLARE @create_login nvarchar(max) = N'CREATE LOGIN [' + REPLACE(N'\$(readonly_username)', N']', N']]') + N'] WITH PASSWORD = N''' + REPLACE(N'\$(readonly_password)', N'''', N'''''') + N''', CHECK_POLICY = OFF;';
    EXEC (@create_login);
END;

USE AdventureWorks2019;

IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'\$(readonly_username)')
BEGIN
    DECLARE @create_user nvarchar(max) = N'CREATE USER [' + REPLACE(N'\$(readonly_username)', N']', N']]') + N'] FOR LOGIN [' + REPLACE(N'\$(readonly_username)', N']', N']]') + N'];';
    EXEC (@create_user);
END;

IF IS_ROLEMEMBER(N'db_datareader', N'\$(readonly_username)') <> 1
BEGIN
    DECLARE @add_role nvarchar(max) = N'ALTER ROLE db_datareader ADD MEMBER [' + REPLACE(N'\$(readonly_username)', N']', N']]') + N'];';
    EXEC (@add_role);
END;
"

    echo "Usuário somente leitura configurado."
fi

wait "$SQLSERVER_PID"
