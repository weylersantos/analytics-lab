# Analytics Lab

Este repositório é um ambiente local de estudos para analytics, BI e integração entre banco de dados relacional e ferramenta de visualização. A ideia é ter uma stack reproduzível com Docker Compose, usando SQL Server com a base de exemplo AdventureWorks2019 e Apache Superset como camada de exploração, criação de datasets, gráficos e dashboards.

Apesar de ser um laboratório de estudo, a estrutura foi montada com componentes reais de uma arquitetura de dados: banco transacional/restaurado a partir de backup, aplicação de BI, banco de metadados da aplicação, cache e exposição opcional via ngrok.

## Objetivo

O projeto serve para praticar:

- Subida de ambientes analíticos com Docker Compose.
- Restauração automática de uma base SQL Server a partir de arquivo `.bak`.
- Importação automática de arquivos `.csv`, `.xlsx` e `.xls` quando não houver `.bak`.
- Uso do Apache Superset para consultar, modelar e visualizar dados.
- Configuração de drivers SQL Server dentro de uma imagem customizada do Superset.
- Persistência de dados com volumes Docker.
- Uso de PostgreSQL como banco interno de metadados do Superset.
- Uso de Redis como cache do Superset.
- Exposição opcional do Superset via ngrok para testes externos.
- Exposição opcional do SQL Server via túnel TCP do ngrok.

## Visão Geral da Arquitetura

A stack é composta por seis serviços principais:

| Serviço | Container | Função |
| --- | --- | --- |
| `sqlserver` | `sqlserver` | Executa SQL Server 2022 Developer e restaura automaticamente a base definida em `SQLSERVER_DATABASE`. |
| `tabular-importer` | `tabular-importer` | Cria a base a partir de arquivos tabulares em `import/` quando não houver `.bak` restaurado. |
| `postgres` | `superset-postgres` | Armazena metadados internos do Superset, como usuários, permissões, datasets, dashboards e configurações. |
| `redis` | `superset-redis` | Atua como cache para o Superset. |
| `superset` | `superset` | Interface web de BI e exploração analítica. |
| `ngrok` | `ngrok` | Serviço opcional para expor o Superset por túnel HTTP/HTTPS e, quando habilitado, o SQL Server por túnel TCP. |

Todos os serviços usam a rede Docker `analytics-network`, permitindo comunicação por nome de serviço. Por exemplo, o Superset consegue acessar o SQL Server usando o host `sqlserver`, e o PostgreSQL usando o host `postgres`.

## Estrutura do Projeto

```text
.
├── backup/
│   ├── AdventureWorks2019.zip  # versionado; descompacte antes de subir a stack
│   └── AdventureWorks2019.bak  # gerado localmente ao descompactar o .zip
├── import/
│   └── .gitkeep                # coloque aqui arquivos .csv/.xlsx/.xls para importação automática
├── ngrok/
│   ├── ngrok.yaml
│   └── ngrok-with-sqlserver.yaml
├── sqlserver/
│   ├── Dockerfile
│   └── entrypoint.sh
├── superset/
│   ├── Dockerfile
│   ├── docker-entrypoint.sh
│   ├── requirements-local.txt
│   └── superset_config.py
├── tabular-importer/
│   ├── Dockerfile
│   ├── import_tabular.py
│   └── requirements.txt
├── .env.example
├── .gitignore
├── docker-compose.yaml
└── README.MD
```

### `backup/*.bak`

Arquivo de backup usado para restaurar a base de estudos no SQL Server. A pasta `backup` é montada dentro do container em `/backup`, e o script de inicialização usa esse caminho para executar o `RESTORE DATABASE`.

O nome final do banco restaurado é definido no `.env` pela variável:

```env
SQLSERVER_DATABASE=AdventureWorks2019
```

Se existir apenas um arquivo `.bak` dentro de `backup/`, o script detecta esse arquivo automaticamente. Se houver mais de um `.bak`, defina também:

```env
SQLSERVER_BACKUP_FILE=AdventureWorks2019.bak
```

O arquivo `.bak` não acompanha o repositório diretamente porque ultrapassa o limite prático de tamanho para versionamento no GitHub. Por isso, ele está listado no `.gitignore`.

Para contornar esse limite, o repositório disponibiliza o arquivo compactado:

```text
backup/AdventureWorks2019.zip
```

Antes de subir os containers, descompacte o `.zip` dentro da própria pasta `backup` para gerar:

```text
backup/AdventureWorks2019.bak
```

Com `unzip`, por exemplo:

```bash
unzip backup/AdventureWorks2019.zip -d backup
```

Se não houver `.bak`, a stack usa o serviço `tabular-importer` como fallback e tenta criar a base a partir dos arquivos em `import/`.

### `import/*.csv`, `import/*.xlsx` e `import/*.xls`

Pasta usada para importação tabular automática quando não há `.bak` em `backup/`.

Regras principais:

- Cada arquivo vira uma ou mais tabelas em `dbo`.
- Arquivos `.csv` são carregados com `BULK INSERT`, priorizando performance.
- Arquivos Excel são lidos pelo importador Python e inseridos em lotes.
- Por padrão, Excel importa apenas a primeira aba. Use `SQLSERVER_IMPORT_SHEET_MODE=separate` para criar uma tabela por aba.
- A importação só roda quando a base definida em `SQLSERVER_DATABASE` ainda não existe.
- Ao final, `SQLSERVER_IMPORT_CREATE_BACKUP=true` tenta gerar `backup/<SQLSERVER_DATABASE>.bak` para acelerar próximas recriações do volume.
- Por padrão, falha na geração desse `.bak` não derruba a stack. Use `SQLSERVER_IMPORT_REQUIRE_BACKUP=true` se quiser tornar o backup obrigatório.

Os nomes das tabelas são derivados dos nomes dos arquivos, com limpeza para identificadores válidos no SQL Server. As colunas são criadas como `nvarchar(max)` para favorecer tolerância na carga inicial de dados heterogêneos.

### `sqlserver/Dockerfile`

Cria uma imagem customizada a partir de:

```dockerfile
mcr.microsoft.com/mssql/server:2022-latest
```

O Dockerfile copia o script `entrypoint.sh`, dá permissão de execução e configura esse script como ponto de entrada do container.

### `sqlserver/entrypoint.sh`

Script responsável por inicializar o SQL Server e restaurar o banco de estudos.

Fluxo executado:

1. Inicia o processo do SQL Server em background com `/opt/mssql/bin/sqlservr`.
2. Aguarda o servidor aceitar conexões usando `sqlcmd`.
3. Lê `SQLSERVER_DATABASE` e `SQLSERVER_BACKUP_FILE` a partir do `.env`.
4. Se `SQLSERVER_BACKUP_FILE` estiver vazio, tenta detectar automaticamente um único arquivo `.bak` em `/backup`.
5. Consulta `sys.databases` para verificar se a base configurada já existe.
6. Se a base ainda não existir e houver `.bak`, identifica os nomes lógicos do backup com `RESTORE FILELISTONLY` e executa o `RESTORE DATABASE`.
7. Move os arquivos restaurados para:
   - `/var/opt/mssql/data/<SQLSERVER_DATABASE>.mdf`
   - `/var/opt/mssql/data/<SQLSERVER_DATABASE>_log.ldf`
8. Se não houver `.bak`, mantém o SQL Server ativo para o `tabular-importer` criar a base a partir de `import/`.
9. Mantém o processo principal do SQL Server ativo.

Esse comportamento evita restaurar o banco toda vez que o container sobe. A restauração acontece apenas quando a base ainda não existe no volume persistente.

### `tabular-importer/Dockerfile`

Cria uma imagem Python pequena para importar dados tabulares no SQL Server. Ela instala:

- `pandas`
- `openpyxl`
- `xlrd`
- `pymssql`

O serviço espera o SQL Server ficar saudável, verifica se `SQLSERVER_DATABASE` já existe e, se não existir, procura arquivos em `import/`. Depois da carga, ele configura o usuário somente leitura e pode gerar um `.bak` nativo em `backup/`.

### `superset/Dockerfile`

Cria uma imagem customizada a partir de:

```dockerfile
apache/superset:latest
```

A imagem instala dependências necessárias para conexão com SQL Server:

- `gcc`
- `g++`
- `unixodbc`
- `unixodbc-dev`
- `curl`
- `gnupg2`
- `ca-certificates`
- `msodbcsql18`

Também instala os pacotes Python listados em `requirements-local.txt`:

- `pymssql`
- `pyodbc`
- `psycopg2-binary`

Esses pacotes permitem que o Superset se conecte ao PostgreSQL interno e também ao SQL Server usado como fonte de dados analítica.

### `superset/docker-entrypoint.sh`

Script executado quando o container do Superset inicia.

Fluxo executado:

1. Executa `superset db upgrade` para aplicar migrações no banco de metadados.
2. Cria o usuário administrador usando as variáveis de ambiente.
3. Executa `superset init` para inicializar roles, permissões e configurações internas.
4. Inicia o Superset com Gunicorn na porta `8088`.

O comando de criação do admin usa `|| true`, então o container não falha se o usuário já existir. Isso é útil porque o serviço pode ser reiniciado várias vezes usando o mesmo volume de metadados.

### `superset/superset_config.py`

Arquivo de configuração do Superset.

Ele define:

- `SECRET_KEY`, lida da variável `SUPERSET_SECRET_KEY`.
- `SQLALCHEMY_DATABASE_URI`, apontando para o PostgreSQL interno.
- Configuração de cache usando Redis.

O Superset usa o PostgreSQL para guardar seus próprios metadados. Isso é diferente da base restaurada no SQL Server, que é a fonte de dados de estudo para análise.

### `ngrok/ngrok.yaml` e `ngrok/ngrok-with-sqlserver.yaml`

Configuração do ngrok.

Por padrão, o Compose usa `ngrok/ngrok.yaml`, que define apenas o túnel HTTP do Superset. Isso evita a exigência de endpoint TCP em contas ngrok que não estão liberadas para esse recurso.

| Arquivo | Túnel | Protocolo | Destino interno |
| --- | --- | --- | --- |
| `ngrok/ngrok.yaml` | `superset` | HTTP | `superset:8088` |
| `ngrok/ngrok-with-sqlserver.yaml` | `superset` | HTTP | `superset:8088` |
| `ngrok/ngrok-with-sqlserver.yaml` | `sqlserver` | TCP | `sqlserver:1433` |

Para habilitar também o SQL Server via TCP, defina:

```env
NGROK_CONFIG=./ngrok/ngrok-with-sqlserver.yaml
```

Para ignorar o TCP e expor apenas o Superset, mantenha:

```env
NGROK_CONFIG=./ngrok/ngrok.yaml
```

O túnel do Superset aponta para:

```text
superset:8088
```

O túnel TCP do SQL Server aponta para:

```text
sqlserver:1433
```

Como o ngrok roda dentro da mesma rede Docker, ele acessa os serviços pelos nomes definidos no Compose, não por `localhost`.

A interface local de inspeção do ngrok fica disponível em `http://localhost:4040` quando o profile `expose` está ativo.

## Variáveis de Ambiente

As variáveis esperadas estão documentadas em `.env.example`. Para executar o projeto, crie um arquivo `.env` a partir dele:

```bash
cp .env.example .env
```

Depois ajuste os valores conforme necessário.

### SQL Server

```env
MSSQL_SA_PASSWORD=YourStrong@Passw0rd
SQLSERVER_DATABASE=AdventureWorks2019
SQLSERVER_BACKUP_FILE=
SQLSERVER_READONLY_USERNAME=lab_reader
SQLSERVER_READONLY_PASSWORD=troque-esta-senha
SQLSERVER_IMPORT_MODE=if_database_missing
SQLSERVER_IMPORT_CREATE_BACKUP=true
SQLSERVER_IMPORT_REQUIRE_BACKUP=false
SQLSERVER_IMPORT_SHEET_MODE=first
```

Senha do usuário `sa` do SQL Server. A imagem oficial exige uma senha forte. Use letras maiúsculas, minúsculas, números e caracteres especiais.

`SQLSERVER_DATABASE` define o nome que o banco terá depois do restore, independentemente do nome original dentro do `.bak`.

`SQLSERVER_BACKUP_FILE` define qual arquivo da pasta `backup/` será usado. Deixe vazio quando houver apenas um `.bak` na pasta; nesse caso, o script detecta automaticamente. Preencha quando houver mais de um backup, por exemplo `SQLSERVER_BACKUP_FILE=MeuArquivo.bak`.

As variáveis `SQLSERVER_READONLY_USERNAME` e `SQLSERVER_READONLY_PASSWORD` criam automaticamente um usuário somente leitura na base configurada em `SQLSERVER_DATABASE`. Esse usuário é mais adequado para compartilhar acesso externo do que o usuário administrativo `sa`.

`SQLSERVER_IMPORT_MODE=if_database_missing` faz o `tabular-importer` importar arquivos somente quando a base ainda não existe. Esse é o modo recomendado para preservar volumes e evitar recargas acidentais.

`SQLSERVER_IMPORT_CREATE_BACKUP=true` gera um `.bak` nativo depois da importação tabular. Isso torna uma futura recriação do volume mais rápida, porque o SQL Server poderá restaurar o backup em vez de reprocessar CSV/Excel.

`SQLSERVER_IMPORT_REQUIRE_BACKUP=false` faz a stack continuar mesmo se o SQL Server não conseguir escrever o `.bak` no mount `backup/`. Em Linux, isso pode acontecer por permissão do diretório local. Use `true` apenas quando você quiser que esse backup seja obrigatório.

`SQLSERVER_IMPORT_SHEET_MODE=first` importa apenas a primeira aba de arquivos Excel. Use `separate` para criar uma tabela por aba.

### PostgreSQL

```env
POSTGRES_DB=superset
POSTGRES_USER=superset
POSTGRES_PASSWORD=superset
```

Essas variáveis configuram o PostgreSQL usado internamente pelo Superset. Esse banco não é o banco de análise; ele armazena os metadados da aplicação.

### Superset

```env
SUPERSET_PORT=8088
SUPERSET_SECRET_KEY=sua-chave-secreta
SUPERSET_ADMIN_USERNAME=admin
SUPERSET_ADMIN_FIRSTNAME=Admin
SUPERSET_ADMIN_LASTNAME=User
SUPERSET_ADMIN_EMAIL=admin@local
SUPERSET_ADMIN_PASSWORD=admin
```

Essas variáveis controlam a porta local do Superset, a chave secreta usada pela aplicação e os dados do usuário administrador inicial.

Para estudo local, os valores simples funcionam. Para qualquer ambiente compartilhado ou exposto via internet, troque `SUPERSET_SECRET_KEY` e `SUPERSET_ADMIN_PASSWORD` por valores fortes.

### ngrok

```env
NGROK_AUTHTOKEN=xxxxxxxxxxxxxxxx
NGROK_CONFIG=./ngrok/ngrok.yaml
```

`NGROK_AUTHTOKEN` é o token usado pelo ngrok. Ele só é necessário se você quiser subir o serviço com o profile `expose`.

`NGROK_CONFIG` funciona como flag de exposição:

- `./ngrok/ngrok.yaml`: expõe apenas o Superset via HTTP/HTTPS.
- `./ngrok/ngrok-with-sqlserver.yaml`: expõe o Superset via HTTP/HTTPS e o SQL Server via TCP.

## Como Executar

### 1. Preparar o `.env`

```bash
cp .env.example .env
```

Edite o `.env` se quiser alterar senhas, porta do Superset, token do ngrok ou o nome do banco restaurado em `SQLSERVER_DATABASE`.

### 2. Confirmar o backup ou preparar arquivos tabulares

O caminho mais rápido é colocar um arquivo `.bak` dentro da pasta `backup/`. Se houver apenas um `.bak`, você pode deixar `SQLSERVER_BACKUP_FILE` vazio no `.env`.

O arquivo pronto `AdventureWorks2019.bak` não é versionado diretamente por causa do limite de tamanho do GitHub. Para o cenário padrão, o repositório fornece o arquivo compactado:

```text
backup/AdventureWorks2019.zip
```

Antes de subir os containers, descompacte-o:

```bash
unzip backup/AdventureWorks2019.zip -d backup
```

Ao final, confirme se existe pelo menos um `.bak` na pasta:

```text
backup/*.bak
```

Se você não tiver `.bak`, coloque arquivos tabulares na pasta `import/`:

```text
import/clientes.csv
import/vendas.xlsx
```

Nesse caso, o `tabular-importer` cria o banco definido em `SQLSERVER_DATABASE`, importa cada arquivo como tabela e, por padrão, gera `backup/<SQLSERVER_DATABASE>.bak` ao final.

### 3. Subir os serviços principais

```bash
docker compose up -d --build
```

Esse comando constrói as imagens customizadas e inicia:

- SQL Server
- Importador tabular
- PostgreSQL
- Redis
- Superset

### 4. Acompanhar os logs

Para acompanhar todos os serviços:

```bash
docker compose logs -f
```

Para acompanhar apenas o SQL Server:

```bash
docker compose logs -f sqlserver
```

Para acompanhar apenas o Superset:

```bash
docker compose logs -f superset
```

### 5. Acessar o Superset

Abra no navegador:

```text
http://localhost:8088
```

Se `SUPERSET_PORT` tiver sido alterada no `.env`, use a porta configurada.

O login padrão vem das variáveis:

```env
SUPERSET_ADMIN_USERNAME=admin
SUPERSET_ADMIN_PASSWORD=admin
```

## Conectando o Superset ao SQL Server

Depois de acessar o Superset, adicione uma conexão com banco SQL Server.

Dentro da rede Docker, use:

- Host: `sqlserver`
- Porta: `1433`
- Banco: valor de `SQLSERVER_DATABASE`
- Usuário: `sa`
- Senha: valor de `MSSQL_SA_PASSWORD`

Uma URI possível usando `pymssql`:

```text
mssql+pymssql://sa:SUA_SENHA@sqlserver:1433/NOME_DO_BANCO
```

Uma URI possível usando `pyodbc` e ODBC Driver 18:

```text
mssql+pyodbc://sa:SUA_SENHA@sqlserver:1433/NOME_DO_BANCO?driver=ODBC+Driver+18+for+SQL+Server&TrustServerCertificate=yes
```

Use `TrustServerCertificate=yes` porque esse ambiente é local e usa a configuração padrão do SQL Server em container. Em ambientes reais, o ideal é configurar certificados corretamente.

## Referência Rápida de Conexões

Use estes valores conforme o local de onde a conexão está sendo feita.

### Superset para SQL Server

Use dentro do Superset, em **Settings > Database Connections > + Database**.

Como o Superset roda dentro da rede Docker, o host do SQL Server é o nome do serviço:

```text
sqlserver
```

URI recomendada usando `pymssql`:

```text
mssql+pymssql://sa:SUA_SENHA@sqlserver:1433/NOME_DO_BANCO
```

Se a senha tiver caracteres especiais, codifique esses caracteres na URI. Por exemplo, `@` vira `%40`.

Exemplo com a senha padrão do `.env`, `YourStrong@Passw0rd`:

```text
mssql+pymssql://sa:YourStrong%40Passw0rd@sqlserver:1433/AdventureWorks2019
```

URI usando `pyodbc`:

```text
mssql+pyodbc://sa:SUA_SENHA@sqlserver:1433/NOME_DO_BANCO?driver=ODBC+Driver+18+for+SQL+Server&TrustServerCertificate=yes
```

### DBeaver local para SQL Server

Use quando o DBeaver estiver rodando na sua própria máquina.

```text
Host: localhost
Porta: 1433
Database: valor de SQLSERVER_DATABASE
Username: lab_reader
Password: valor de SQLSERVER_READONLY_PASSWORD
```

URL JDBC local:

```text
jdbc:sqlserver://localhost:1433;databaseName=NOME_DO_BANCO;trustServerCertificate=true
```

## Acessando o SQL Server pelo DBeaver

Como a porta `1433` está publicada no host, ferramentas instaladas na sua máquina, como DBeaver, Power BI ou scripts locais, podem acessar o SQL Server usando `localhost`.

Configuração no DBeaver:

| Campo | Valor |
| --- | --- |
| Driver | SQL Server |
| Host | `localhost` |
| Porta | `1433` |
| Database | valor de `SQLSERVER_DATABASE` |
| Username | valor de `SQLSERVER_READONLY_USERNAME` ou `sa` |
| Password | senha correspondente no `.env` |

Para uso normal de consulta, prefira o usuário somente leitura:

```text
lab_reader
```

Se o DBeaver mostrar erro de certificado, adicione esta propriedade na conexão:

```text
trustServerCertificate=true
```

Ou use uma URL JDBC parecida com:

```text
jdbc:sqlserver://localhost:1433;databaseName=NOME_DO_BANCO;trustServerCertificate=true
```

## Portas

| Porta local | Serviço | Uso |
| --- | --- | --- |
| `1433` | SQL Server | Conexão externa com a base configurada em `SQLSERVER_DATABASE`. |
| `8088` | Superset | Interface web do Superset. |
| `4040` | ngrok | Interface local de inspeção do ngrok, quando o profile `expose` estiver ativo. |

O PostgreSQL e o Redis não são publicados no host. Eles ficam disponíveis apenas dentro da rede Docker, pois servem como infraestrutura interna do Superset.

## Volumes

O Compose declara três volumes nomeados:

| Volume | Usado por | Conteúdo |
| --- | --- | --- |
| `sqlserver-data` | SQL Server | Arquivos de dados do SQL Server, incluindo a base restaurada. |
| `postgres-data` | PostgreSQL | Metadados do Superset. |
| `superset-home` | Superset | Dados locais do Superset em `/app/superset_home`. |

Esses volumes mantêm os dados mesmo após `docker compose down`. Por isso, se você subir o ambiente novamente, o SQL Server não precisa restaurar o AdventureWorks toda vez.

## Healthchecks e Ordem de Inicialização

O serviço `sqlserver` possui healthcheck que executa:

```text
SELECT 1
```

via `sqlcmd`. O Superset depende do SQL Server estar saudável antes de iniciar.

O Superset também possui healthcheck em:

```text
http://localhost:8088/login
```

O ngrok, quando usado, só inicia depois que o Superset está saudável.

## Expondo com ngrok

O serviço ngrok está configurado com profile `expose`, então ele não sobe no comando padrão.

Para subir a stack com ngrok:

```bash
docker compose --profile expose up -d --build
```

Depois, consulte os logs:

```bash
docker compose logs -f ngrok
```

Também é possível acessar a interface local do ngrok:

```text
http://localhost:4040
```

Por padrão, o ngrok vai expor:

- Um endereço HTTP/HTTPS para o Superset.

Nos logs ou na interface `http://localhost:4040`, o túnel do Superset aparece com uma URL pública parecida com:

```text
https://exemplo.ngrok-free.dev
```

### Expondo o SQL Server via TCP

O túnel TCP do SQL Server fica desativado por padrão para evitar erro em contas ngrok sem endpoints TCP liberados.

Para habilitar TCP, altere no `.env`:

```env
NGROK_CONFIG=./ngrok/ngrok-with-sqlserver.yaml
```

Depois recrie o ngrok:

```bash
docker compose --profile expose up -d --force-recreate ngrok
```

O túnel do SQL Server aparece com um endereço TCP parecido com:

```text
tcp://0.tcp.ngrok.io:12345
```

Túneis TCP no ngrok podem exigir verificação da conta. Em contas gratuitas, se aparecer `ERR_NGROK_8013`, volte para `NGROK_CONFIG=./ngrok/ngrok.yaml` para desconsiderar TCP ou verifique a conta ngrok para liberar endpoints TCP.

Use o host e a porta gerados pelo ngrok no cliente SQL Server:

```text
Host: 0.tcp.ngrok.io
Porta: 12345
Usuario: lab_reader
Senha: valor de SQLSERVER_READONLY_PASSWORD
Database: valor de SQLSERVER_DATABASE
```

Para JDBC:

```text
jdbc:sqlserver://0.tcp.ngrok.io:12345;databaseName=NOME_DO_BANCO;encrypt=true;trustServerCertificate=true
```

Dentro da rede Docker, o SQL Server continua acessível pelo host `sqlserver` e porta `1433`. Na máquina local, ele continua acessível por `localhost:1433`.

Use essa exposição apenas para testes. Se o Superset ou o SQL Server estiverem acessíveis publicamente, configure senhas fortes, prefira o usuário somente leitura `lab_reader` e mantenha o túnel ativo apenas pelo tempo necessário.

## Comandos Úteis

Ver status dos containers:

```bash
docker compose ps
```

Parar os serviços sem apagar volumes:

```bash
docker compose down
```

Parar os serviços e apagar volumes:

```bash
docker compose down -v
```

Se o profile `expose` tiver sido usado para subir o ngrok, inclua o mesmo profile ao parar ou resetar a stack:

```bash
docker compose --profile expose down
docker compose --profile expose down -v
```

Isso garante que o container do ngrok também seja removido antes da rede Docker ser recriada.

Recriar as imagens:

```bash
docker compose build --no-cache
```

Entrar no container do SQL Server:

```bash
docker compose exec sqlserver bash
```

Entrar no container do Superset:

```bash
docker compose exec superset bash
```

Testar conexão com SQL Server por dentro do container:

```bash
docker compose exec sqlserver bash -lc '/opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -Q "SELECT name FROM sys.databases"'
```

## Resetando o Laboratório

Se quiser recomeçar do zero, removendo bancos, metadados e estado salvo:

```bash
docker compose down -v
docker compose up -d --build
```

Isso remove os volumes Docker e força:

- nova inicialização do PostgreSQL;
- nova inicialização do Superset;
- nova restauração da base definida em `SQLSERVER_DATABASE`;
- recriação do usuário administrador do Superset.

## Troubleshooting

### O SQL Server não fica saudável

Verifique os logs:

```bash
docker compose logs -f sqlserver
```

Possíveis causas:

- `MSSQL_SA_PASSWORD` fraca ou ausente.
- Mais de um `.bak` em `backup/` sem `SQLSERVER_BACKUP_FILE` definido no `.env`.
- Falha no restore por arquivo corrompido ou incompatível.
- Pouca memória disponível para o container do SQL Server.

### O tabular-importer falha

Verifique os logs:

```bash
docker compose logs -f tabular-importer
```

Possíveis causas:

- Não há `.bak` em `backup/` e também não há arquivos `.csv`, `.xlsx` ou `.xls` em `import/`.
- O arquivo CSV não tem cabeçalho.
- O delimitador do CSV é incomum e não foi detectado automaticamente.
- O SQL Server não conseguiu gravar o backup gerado em `backup/`.
- O banco definido em `SQLSERVER_DATABASE` já existe e o modo de importação não permite recriação.

### O Superset não inicia

Verifique os logs:

```bash
docker compose logs -f superset
```

Possíveis causas:

- `SUPERSET_SECRET_KEY` ausente.
- PostgreSQL ainda não inicializou corretamente.
- Erro de conexão com Redis.
- Erro durante instalação ou carregamento de drivers.

### O Superset abre, mas não conecta no SQL Server

Confira:

- Se o host usado na conexão é `sqlserver`, não `localhost`.
- Se a porta é `1433`.
- Se a senha é a mesma de `MSSQL_SA_PASSWORD`.
- Se a base configurada em `SQLSERVER_DATABASE` aparece em `sys.databases`.
- Se a URI usa `TrustServerCertificate=yes` quando estiver usando ODBC Driver 18.

### O ngrok não sobe

Confira:

- Se `NGROK_AUTHTOKEN` foi definido no `.env`.
- Se o comando foi executado com `--profile expose`.
- Se o Superset está saudável.
- Se `NGROK_CONFIG` aponta para um arquivo existente.
- Se `NGROK_CONFIG=./ngrok/ngrok-with-sqlserver.yaml`, confira se a conta ngrok permite endpoints TCP.
- Se aparecer `ERR_NGROK_8013`, volte para `NGROK_CONFIG=./ngrok/ngrok.yaml` para expor apenas o Superset ou verifique a conta ngrok em `https://dashboard.ngrok.com/settings#id-verification`.

Se aparecer um erro parecido com `failed to set up container networking: network ... not found`, remova o container antigo do ngrok e suba novamente:

```bash
docker compose rm -f ngrok
docker compose --profile expose up -d ngrok
```

Esse erro pode acontecer quando o ngrok foi criado com o profile `expose`, mas a stack foi parada depois com `docker compose down -v` sem o mesmo profile. Nesse caso, a rede antiga é removida e o container do ngrok pode ficar referenciando um ID de rede que não existe mais.

## Observações de Segurança

Este ambiente foi pensado para estudo local. Ainda assim, alguns cuidados são importantes:

- Não versionar o arquivo `.env`.
- Trocar senhas padrão antes de expor qualquer serviço.
- Não usar `admin/admin` em ambiente compartilhado.
- Não compartilhar o usuário `sa` para acesso externo.
- Usar o usuário somente leitura `SQLSERVER_READONLY_USERNAME` para DBeaver, Power BI e consultas externas.
- Não publicar a porta `1433` em redes inseguras sem firewall, VPN ou túnel controlado.
- Usar ngrok apenas quando necessário e por tempo limitado, especialmente com o túnel TCP do SQL Server ativo.
- Tratar o arquivo `.bak` como dado sensível caso ele contenha informações reais.

## Resumo do Fluxo

1. O Docker Compose cria uma rede isolada chamada `analytics-network`.
2. O SQL Server sobe e aguarda estar pronto para aceitar conexões.
3. O script do SQL Server verifica se o banco definido em `SQLSERVER_DATABASE` existe.
4. Se não existir, restaura o banco usando o `.bak` definido em `SQLSERVER_BACKUP_FILE` ou o único `.bak` encontrado em `backup/`.
5. Se não houver `.bak` e o banco ainda não existir, o `tabular-importer` cria a base a partir dos arquivos em `import/`.
6. Ao final da importação tabular, o importador pode gerar um `.bak` nativo em `backup/`.
7. O PostgreSQL sobe para armazenar metadados do Superset.
8. O Redis sobe para cache.
9. O Superset aguarda o `tabular-importer` concluir com sucesso, aplica migrações, cria o admin, inicializa permissões e inicia a interface web.
10. Opcionalmente, o ngrok cria um túnel HTTP/HTTPS para o Superset.
11. Se `NGROK_CONFIG` apontar para `ngrok-with-sqlserver.yaml`, o ngrok também tenta criar um túnel TCP para o SQL Server.

Com isso, o ambiente fica pronto para estudo de SQL, modelagem analítica, exploração de dados e criação de dashboards com Apache Superset.
