FROM ghcr.io/dimitri/pgloader:latest

RUN apt-get update \
 && apt-get install -y --no-install-recommends postgresql-client python3 ca-certificates curl gnupg \
 && curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor -o /usr/share/keyrings/microsoft.gpg \
 && echo "deb [arch=amd64 signed-by=/usr/share/keyrings/microsoft.gpg] https://packages.microsoft.com/debian/12/prod bookworm main" > /etc/apt/sources.list.d/mssql.list \
 && apt-get update \
 && ACCEPT_EULA=Y apt-get install -y --no-install-recommends mssql-tools18 unixodbc \
 && rm -rf /var/lib/apt/lists/*

ENV PATH=/opt/mssql-tools18/bin:$PATH

WORKDIR /work
