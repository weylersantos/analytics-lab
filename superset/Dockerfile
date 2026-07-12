FROM apache/superset:latest

USER root

RUN apt-get update && \
    apt-get install -y \
    gcc \
    g++ \
    unixodbc \
    unixodbc-dev \
    curl \
    gnupg2 \
    ca-certificates && \
    rm -rf /var/lib/apt/lists/*

RUN curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | \
    gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg && \
    echo "deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/debian/12/prod bookworm main" \
    > /etc/apt/sources.list.d/mssql-release.list && \
    apt-get update && \
    ACCEPT_EULA=Y apt-get install -y msodbcsql18 && \
    rm -rf /var/lib/apt/lists/*

COPY requirements-local.txt /tmp/

RUN uv pip install --no-cache-dir -r /tmp/requirements-local.txt && \
    /app/.venv/bin/python -c "import psycopg2, pyodbc, pymssql; print('drivers ok:', pyodbc.version)"

RUN mkdir -p /app/pythonpath

COPY docker-entrypoint.sh /app/docker-entrypoint.sh
COPY superset_config.py /app/pythonpath/superset_config.py

RUN chmod +x /app/docker-entrypoint.sh

USER superset

ENTRYPOINT ["/app/docker-entrypoint.sh"]
