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

SQLSERVER_DATABASE="${SQLSERVER_DATABASE:-AdventureWorks2019}"
SQLSERVER_BACKUP_FILE="${SQLSERVER_BACKUP_FILE:-}"
HAS_BACKUP_FILE="false"

if [[ ! "$SQLSERVER_DATABASE" =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "SQLSERVER_DATABASE deve conter apenas letras, números, _ ou -."
    kill "$SQLSERVER_PID"
    exit 1
fi

if [ -z "$SQLSERVER_BACKUP_FILE" ]; then
    mapfile -t BACKUP_FILES < <(find /backup -maxdepth 1 -type f -iname '*.bak' | sort)

    if [ "${#BACKUP_FILES[@]}" -eq 1 ]; then
        SQLSERVER_BACKUP_FILE="${BACKUP_FILES[0]}"
        HAS_BACKUP_FILE="true"
    elif [ "${#BACKUP_FILES[@]}" -eq 0 ]; then
        echo "Nenhum arquivo .bak encontrado em /backup. O serviço tabular-importer poderá criar ${SQLSERVER_DATABASE} a partir de /import."
    else
        echo "Mais de um arquivo .bak encontrado em /backup. Defina SQLSERVER_BACKUP_FILE no .env."
        printf ' - %s\n' "${BACKUP_FILES[@]}"
        kill "$SQLSERVER_PID"
        exit 1
    fi
elif [[ "$SQLSERVER_BACKUP_FILE" != /* ]]; then
    SQLSERVER_BACKUP_FILE="/backup/$SQLSERVER_BACKUP_FILE"
    HAS_BACKUP_FILE="true"
else
    HAS_BACKUP_FILE="true"
fi

if [ "$HAS_BACKUP_FILE" = "true" ] && [[ "$SQLSERVER_BACKUP_FILE" == *"'"* ]]; then
    echo "SQLSERVER_BACKUP_FILE não pode conter aspas simples."
    kill "$SQLSERVER_PID"
    exit 1
fi

if [ "$HAS_BACKUP_FILE" = "true" ] && [ ! -f "$SQLSERVER_BACKUP_FILE" ]; then
    echo "Arquivo de backup não encontrado: $SQLSERVER_BACKUP_FILE"
    kill "$SQLSERVER_PID"
    exit 1
fi

echo "Banco alvo: ${SQLSERVER_DATABASE}"
if [ "$HAS_BACKUP_FILE" = "true" ]; then
    echo "Backup: ${SQLSERVER_BACKUP_FILE}"
else
    echo "Backup: nenhum .bak definido ou detectado."
fi

DATABASE_EXISTS=$(
    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -h -1 -W \
        -v database_name="$SQLSERVER_DATABASE" \
        -Q "SET NOCOUNT ON; SELECT COUNT(*) FROM sys.databases WHERE name = N'\$(database_name)'"
)

if [ "${DATABASE_EXISTS}" = "0" ] && [ "$HAS_BACKUP_FILE" = "true" ]; then
    echo "Restaurando ${SQLSERVER_DATABASE}..."

    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -v database_name="$SQLSERVER_DATABASE" backup_file="$SQLSERVER_BACKUP_FILE" \
        -Q "
DECLARE @database_name sysname = N'\$(database_name)';
DECLARE @backup_file nvarchar(4000) = N'\$(backup_file)';
DECLARE @moves nvarchar(max);
DECLARE @sql nvarchar(max);

DECLARE @filelist TABLE (
    LogicalName nvarchar(128),
    PhysicalName nvarchar(260),
    [Type] char(1),
    FileGroupName nvarchar(128) NULL,
    Size numeric(20,0),
    MaxSize numeric(20,0),
    FileId bigint,
    CreateLSN numeric(25,0),
    DropLSN numeric(25,0) NULL,
    UniqueId uniqueidentifier,
    ReadOnlyLSN numeric(25,0) NULL,
    ReadWriteLSN numeric(25,0) NULL,
    BackupSizeInBytes bigint,
    SourceBlockSize int,
    FileGroupId int,
    LogGroupGUID uniqueidentifier NULL,
    DifferentialBaseLSN numeric(25,0) NULL,
    DifferentialBaseGUID uniqueidentifier NULL,
    IsReadOnly bit,
    IsPresent bit,
    TDEThumbprint varbinary(32) NULL,
    SnapshotUrl nvarchar(360) NULL
);

DECLARE @filelist_sql nvarchar(max) = N'RESTORE FILELISTONLY FROM DISK = N''' + REPLACE(@backup_file, N'''', N'''''') + N'''';
INSERT INTO @filelist EXEC (@filelist_sql);

IF NOT EXISTS (SELECT 1 FROM @filelist WHERE [Type] = 'D')
    OR NOT EXISTS (SELECT 1 FROM @filelist WHERE [Type] = 'L')
BEGIN
    THROW 50000, 'Nao foi possivel identificar arquivos de dados e log no backup.', 1;
END;

WITH numbered_files AS (
    SELECT
        LogicalName,
        [Type],
        FileId,
        ROW_NUMBER() OVER (PARTITION BY [Type] ORDER BY FileId) AS type_position
    FROM @filelist
    WHERE [Type] IN ('D', 'L')
),
target_files AS (
    SELECT
        LogicalName,
        FileId,
        CASE
            WHEN [Type] = 'D' AND type_position = 1 THEN N'/var/opt/mssql/data/' + @database_name + N'.mdf'
            WHEN [Type] = 'D' THEN N'/var/opt/mssql/data/' + @database_name + N'_' + CONVERT(nvarchar(20), FileId) + N'.ndf'
            WHEN [Type] = 'L' AND type_position = 1 THEN N'/var/opt/mssql/data/' + @database_name + N'_log.ldf'
            ELSE N'/var/opt/mssql/data/' + @database_name + N'_log_' + CONVERT(nvarchar(20), FileId) + N'.ldf'
        END AS TargetFile
    FROM numbered_files
)
SELECT @moves = STRING_AGG(
    N'MOVE N''' + REPLACE(LogicalName, N'''', N'''''') + N''' TO N''' + REPLACE(TargetFile, N'''', N'''''') + N'''',
    N',
'
) WITHIN GROUP (ORDER BY FileId)
FROM target_files;

SET @sql = N'RESTORE DATABASE ' + QUOTENAME(@database_name) + N'
FROM DISK = N''' + REPLACE(@backup_file, N'''', N'''''') + N'''
WITH
' + @moves + N',
RECOVERY;';

EXEC (@sql);
"

    echo "Banco restaurado."
    DATABASE_EXISTS="1"
elif [ "${DATABASE_EXISTS}" = "0" ]; then
    echo "${SQLSERVER_DATABASE} ainda não existe. Aguardando criação pelo tabular-importer, se houver arquivos em /import."
else
    echo "${SQLSERVER_DATABASE} já existe."
fi

if [ "${DATABASE_EXISTS}" = "1" ] && [ -n "${SQLSERVER_READONLY_USERNAME:-}" ] && [ -n "${SQLSERVER_READONLY_PASSWORD:-}" ]; then
    echo "Configurando usuário somente leitura ${SQLSERVER_READONLY_USERNAME}..."

    /opt/mssql-tools18/bin/sqlcmd \
        -S localhost \
        -U sa \
        -P "$MSSQL_SA_PASSWORD" \
        -C \
        -d "$SQLSERVER_DATABASE" \
        -v readonly_username="$SQLSERVER_READONLY_USERNAME" readonly_password="$SQLSERVER_READONLY_PASSWORD" \
        -Q "
IF NOT EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = N'\$(readonly_username)')
BEGIN
    DECLARE @create_login nvarchar(max) = N'CREATE LOGIN [' + REPLACE(N'\$(readonly_username)', N']', N']]') + N'] WITH PASSWORD = N''' + REPLACE(N'\$(readonly_password)', N'''', N'''''') + N''', CHECK_POLICY = OFF;';
    EXEC (@create_login);
END;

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
elif [ "${DATABASE_EXISTS}" = "0" ]; then
    echo "Usuário somente leitura será configurado pelo tabular-importer após a criação do banco."
fi

wait "$SQLSERVER_PID"
