import csv
import os
import re
import sys
import time
from pathlib import Path

import pandas as pd
import pymssql


SUPPORTED_EXTENSIONS = {".csv", ".xlsx", ".xls"}


def env_bool(name: str, default: bool) -> bool:
    value = os.getenv(name)
    if value is None:
        return default
    return value.strip().lower() in {"1", "true", "yes", "sim", "y"}


def quote_name(name: str) -> str:
    return "[" + name.replace("]", "]]") + "]"


def quote_literal(value: str) -> str:
    return "N'" + value.replace("'", "''") + "'"


def sanitize_identifier(raw: str, fallback: str) -> str:
    normalized = re.sub(r"[^0-9A-Za-z_]+", "_", raw.strip())
    normalized = re.sub(r"_+", "_", normalized).strip("_")
    if not normalized:
        normalized = fallback
    if normalized[0].isdigit():
        normalized = f"_{normalized}"
    return normalized[:120]


def unique_name(base: str, used: set[str]) -> str:
    candidate = base
    index = 2
    while candidate.lower() in used:
        suffix = f"_{index}"
        candidate = f"{base[:120 - len(suffix)]}{suffix}"
        index += 1
    used.add(candidate.lower())
    return candidate


def connect(database: str = "master"):
    return pymssql.connect(
        server=os.getenv("SQLSERVER_HOST", "sqlserver"),
        port=int(os.getenv("SQLSERVER_PORT", "1433")),
        user=os.getenv("SQLSERVER_USERNAME", "sa"),
        password=os.environ["MSSQL_SA_PASSWORD"],
        database=database,
        autocommit=True,
        login_timeout=10,
        timeout=0,
    )


def wait_for_sqlserver() -> None:
    attempts = int(os.getenv("SQLSERVER_IMPORT_CONNECT_RETRIES", "60"))
    for attempt in range(1, attempts + 1):
        try:
            with connect() as conn:
                with conn.cursor() as cursor:
                    cursor.execute("SELECT 1")
            print("SQL Server disponível para importação.")
            return
        except Exception as exc:
            print(f"Aguardando SQL Server ({attempt}/{attempts}): {exc}")
            time.sleep(2)
    raise RuntimeError("SQL Server não ficou disponível dentro do tempo esperado.")


def database_exists(database: str) -> bool:
    with connect() as conn:
        with conn.cursor() as cursor:
            cursor.execute(
                "SELECT COUNT(*) FROM sys.databases WHERE name = %s",
                (database,),
            )
            return cursor.fetchone()[0] == 1


def create_database(database: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9_-]+", database):
        raise ValueError("SQLSERVER_DATABASE deve conter apenas letras, números, _ ou -.")

    print(f"Criando banco {database}...")
    with connect() as conn:
        with conn.cursor() as cursor:
            cursor.execute(f"CREATE DATABASE {quote_name(database)}")


def ensure_metadata_table(cursor) -> None:
    cursor.execute(
        """
IF OBJECT_ID(N'dbo.__tabular_import_metadata', N'U') IS NULL
BEGIN
    CREATE TABLE dbo.__tabular_import_metadata (
        id int NOT NULL CONSTRAINT PK___tabular_import_metadata PRIMARY KEY,
        status nvarchar(30) NOT NULL,
        updated_at datetime2 NOT NULL DEFAULT SYSUTCDATETIME()
    );
END;
"""
    )


def set_import_status(database: str, status: str) -> None:
    with connect(database) as conn:
        with conn.cursor() as cursor:
            ensure_metadata_table(cursor)
            cursor.execute(
                """
MERGE dbo.__tabular_import_metadata AS target
USING (SELECT 1 AS id, %s AS status) AS source
ON target.id = source.id
WHEN MATCHED THEN
    UPDATE SET status = source.status, updated_at = SYSUTCDATETIME()
WHEN NOT MATCHED THEN
    INSERT (id, status) VALUES (source.id, source.status);
""",
                (status,),
            )


def import_status(database: str) -> str | None:
    with connect(database) as conn:
        with conn.cursor() as cursor:
            cursor.execute(
                "SELECT OBJECT_ID(N'dbo.__tabular_import_metadata', N'U')"
            )
            if cursor.fetchone()[0] is None:
                return None
            cursor.execute(
                "SELECT TOP 1 status FROM dbo.__tabular_import_metadata WHERE id = 1"
            )
            row = cursor.fetchone()
            return row[0] if row else None


def collect_sources(import_dir: Path) -> list[Path]:
    if not import_dir.exists():
        return []
    return sorted(
        path
        for path in import_dir.rglob("*")
        if path.is_file()
        and path.suffix.lower() in SUPPORTED_EXTENSIONS
        and ".generated" not in path.parts
    )


def read_csv_columns(path: Path) -> tuple[list[str], str]:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        sample = handle.read(8192)
        handle.seek(0)
        try:
            dialect = csv.Sniffer().sniff(sample, delimiters=",;\t|")
            delimiter = dialect.delimiter
        except csv.Error:
            delimiter = ","
        reader = csv.reader(handle, delimiter=delimiter)
        headers = next(reader, None)
    if not headers:
        raise ValueError(f"CSV sem cabeçalho: {path}")
    return headers, delimiter


def normalized_columns(headers: list[str]) -> list[str]:
    used: set[str] = set()
    columns: list[str] = []
    for index, header in enumerate(headers, start=1):
        base = sanitize_identifier(str(header), f"coluna_{index}")
        columns.append(unique_name(base, used))
    return columns


def create_text_table(cursor, table_name: str, columns: list[str]) -> None:
    column_sql = ",\n        ".join(f"{quote_name(column)} nvarchar(max) NULL" for column in columns)
    cursor.execute(f"DROP TABLE IF EXISTS dbo.{quote_name(table_name)}")
    cursor.execute(
        f"""
CREATE TABLE dbo.{quote_name(table_name)} (
        {column_sql}
)
"""
    )


def bulk_insert_csv(cursor, table_name: str, csv_path: Path, delimiter: str) -> None:
    terminator = os.getenv("SQLSERVER_IMPORT_ROWTERMINATOR", "0x0a")
    cursor.execute(
        f"""
BULK INSERT dbo.{quote_name(table_name)}
FROM {quote_literal(str(csv_path))}
WITH (
    FORMAT = 'CSV',
    FIRSTROW = 2,
    FIELDTERMINATOR = {quote_literal(delimiter)},
    ROWTERMINATOR = {quote_literal(terminator)},
    TABLOCK
)
"""
    )


def insert_dataframe(cursor, table_name: str, frame: pd.DataFrame) -> None:
    frame = frame.where(pd.notna(frame), None)
    rows = [tuple(None if value is None else str(value) for value in row) for row in frame.itertuples(index=False, name=None)]
    if not rows:
        return

    columns = [quote_name(column) for column in frame.columns]
    placeholders = ", ".join(["%s"] * len(columns))
    sql = f"INSERT INTO dbo.{quote_name(table_name)} ({', '.join(columns)}) VALUES ({placeholders})"
    batch_size = int(os.getenv("SQLSERVER_IMPORT_BATCH_SIZE", "1000"))
    for start in range(0, len(rows), batch_size):
        cursor.executemany(sql, rows[start:start + batch_size])


def table_count(cursor, table_name: str) -> int:
    cursor.execute(f"SELECT COUNT(*) FROM dbo.{quote_name(table_name)}")
    return cursor.fetchone()[0]


def import_csv(cursor, source_path: Path, sqlserver_path: Path, table_name: str) -> int:
    headers, delimiter = read_csv_columns(source_path)
    columns = normalized_columns(headers)
    create_text_table(cursor, table_name, columns)
    bulk_insert_csv(cursor, table_name, sqlserver_path, delimiter)
    return table_count(cursor, table_name)


def import_excel(cursor, source_path: Path, table_base: str, used_tables: set[str]) -> list[tuple[str, int]]:
    sheet_mode = os.getenv("SQLSERVER_IMPORT_SHEET_MODE", "first").strip().lower()
    sheet_name = None if sheet_mode == "separate" else 0
    data = pd.read_excel(source_path, sheet_name=sheet_name, dtype=str)
    sheets = data.items() if isinstance(data, dict) else [("", data)]
    imported: list[tuple[str, int]] = []

    for sheet, frame in sheets:
        suffix = sanitize_identifier(str(sheet), "sheet") if sheet else ""
        base = table_base if not suffix else f"{table_base}_{suffix}"
        table_name = unique_name(base, used_tables)
        frame.columns = normalized_columns([str(column) for column in frame.columns])
        create_text_table(cursor, table_name, list(frame.columns))
        insert_dataframe(cursor, table_name, frame)
        imported.append((table_name, table_count(cursor, table_name)))

    return imported


def configure_readonly_user(database: str) -> None:
    username = os.getenv("SQLSERVER_READONLY_USERNAME", "")
    password = os.getenv("SQLSERVER_READONLY_PASSWORD", "")
    if not username or not password:
        return

    print(f"Configurando usuário somente leitura {username}...")
    with connect() as conn:
        with conn.cursor() as cursor:
            safe_password = password.replace("'", "''")
            cursor.execute(
                f"""
IF NOT EXISTS (SELECT 1 FROM sys.sql_logins WHERE name = %s)
BEGIN
    CREATE LOGIN {quote_name(username)} WITH PASSWORD = N'{safe_password}', CHECK_POLICY = OFF;
END;
""",
                (username,),
            )

    with connect(database) as conn:
        with conn.cursor() as cursor:
            cursor.execute(
                f"""
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = %s)
BEGIN
    CREATE USER {quote_name(username)} FOR LOGIN {quote_name(username)};
END;

IF IS_ROLEMEMBER(N'db_datareader', %s) <> 1
BEGIN
    ALTER ROLE db_datareader ADD MEMBER {quote_name(username)};
END;
""",
                (username, username),
            )


def create_backup(database: str) -> None:
    if not env_bool("SQLSERVER_IMPORT_CREATE_BACKUP", True):
        return

    require_backup = env_bool("SQLSERVER_IMPORT_REQUIRE_BACKUP", False)
    backup_path = os.getenv("SQLSERVER_IMPORT_BACKUP_FILE", f"/backup/{database}.bak")
    print(f"Gerando backup nativo em {backup_path}...")
    try:
        with connect() as conn:
            with conn.cursor() as cursor:
                cursor.execute(
                    f"""
BACKUP DATABASE {quote_name(database)}
TO DISK = {quote_literal(backup_path)}
WITH INIT, COMPRESSION, CHECKSUM, STATS = 10
"""
                )
    except pymssql.Error as exc:
        message = f"Não foi possível gerar o backup automático em {backup_path}: {exc}"
        if require_backup:
            raise RuntimeError(message) from exc
        print(f"Aviso: {message}")


def main() -> int:
    database = os.getenv("SQLSERVER_DATABASE", "AdventureWorks2019")
    import_dir = Path(os.getenv("SQLSERVER_IMPORT_DIR", "/import"))
    mode = os.getenv("SQLSERVER_IMPORT_MODE", "if_database_missing").strip().lower()

    wait_for_sqlserver()

    exists = database_exists(database)
    if exists and mode == "if_database_missing":
        status = import_status(database)
        if status != "started":
            print(f"{database} já existe. Importação tabular ignorada.")
            return 0
        print(f"{database} tem importação tabular parcial. Tentando concluir novamente.")
    elif exists:
        raise RuntimeError(f"{database} já existe. Use SQLSERVER_IMPORT_MODE=if_database_missing para manter o banco atual.")

    sources = collect_sources(import_dir)
    if not sources:
        raise RuntimeError(
            f"Nenhum .bak foi restaurado e nenhum arquivo .csv/.xlsx/.xls foi encontrado em {import_dir}."
        )

    if not exists:
        create_database(database)
    set_import_status(database, "started")
    imported: list[tuple[str, Path, int]] = []
    used_tables: set[str] = set()

    with connect(database) as conn:
        with conn.cursor() as cursor:
            for source in sources:
                table_base = sanitize_identifier(source.stem, "tabela")
                print(f"Importando {source}...")
                if source.suffix.lower() == ".csv":
                    table_name = unique_name(table_base, used_tables)
                    sqlserver_path = Path("/import") / source.relative_to(import_dir)
                    rows = import_csv(cursor, source, sqlserver_path, table_name)
                    imported.append((table_name, source, rows))
                else:
                    for table_name, rows in import_excel(cursor, source, table_base, used_tables):
                        imported.append((table_name, source, rows))

    configure_readonly_user(database)
    create_backup(database)
    set_import_status(database, "completed")

    print("Importação concluída:")
    for table_name, source, rows in imported:
        print(f" - dbo.{table_name}: {rows} linhas ({source})")

    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except Exception as exc:
        print(f"Falha na importação tabular: {exc}", file=sys.stderr)
        raise SystemExit(1)
