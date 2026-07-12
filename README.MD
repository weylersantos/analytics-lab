# Analytics Lab

Este repositório é um ambiente local de estudos para analytics, BI e integração entre banco de dados relacional e ferramenta de visualização. A ideia é ter uma stack reproduzível com Docker Compose, usando SQL Server com a base de exemplo AdventureWorks2019 e Apache Superset como camada de exploração, criação de datasets, gráficos e dashboards.

Apesar de ser um laboratório de estudo, a estrutura foi montada com componentes reais de uma arquitetura de dados: banco transacional/restaurado a partir de backup, aplicação de BI, banco de metadados da aplicação, cache e exposição opcional via ngrok.

## Objetivo

O projeto serve para praticar:

- Subida de ambientes analíticos com Docker Compose.
- Restauração automática de uma base SQL Server a partir de arquivo `.bak`.
- Uso do Apache Superset para consultar, modelar e visualizar dados.
- Configuração de drivers SQL Server dentro de uma imagem customizada do Superset.
- Persistência de dados com volumes Docker.
- Uso de PostgreSQL como banco interno de metadados do Superset.
- Uso de Redis como cache do Superset.
- Exposição opcional do Superset via ngrok para testes externos.
- Exposição opcional do SQL Server via túnel TCP do ngrok.

## Visão Geral da Arquitetura

A stack é composta por cinco serviços principais:

| Serviço | Container | Função |
| --- | --- | --- |
| `sqlserver` | `sqlserver` | Executa SQL Server 2022 Developer e restaura a base `AdventureWorks2019` automaticamente. |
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
├── .env.example
├── .gitignore
├── docker-compose.yaml
└── README.MD
```

### `backup/AdventureWorks2019.bak`

Arquivo de backup usado para restaurar a base `AdventureWorks2019` no SQL Server. Esse arquivo é montado dentro do container em `/backup`, e o script de inicialização do SQL Server usa esse caminho para executar o `RESTORE DATABASE`.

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
3. Consulta `sys.databases` para verificar se a base `AdventureWorks2019` já existe.
4. Se a base ainda não existir, executa o `RESTORE DATABASE` a partir de `/backup/AdventureWorks2019.bak`.
5. Move os arquivos restaurados para:
   - `/var/opt/mssql/data/AdventureWorks2019.mdf`
   - `/var/opt/mssql/data/AdventureWorks2019_log.ldf`
6. Mantém o processo principal do SQL Server ativo.

Esse comportamento evita restaurar o banco toda vez que o container sobe. A restauração acontece apenas quando a base ainda não existe no volume persistente.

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

O Superset usa o PostgreSQL para guardar seus próprios metadados. Isso é diferente da base `AdventureWorks2019`, que é a fonte de dados de estudo para análise.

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
SQLSERVER_READONLY_USERNAME=lab_reader
SQLSERVER_READONLY_PASSWORD=troque-esta-senha
```

Senha do usuário `sa` do SQL Server. A imagem oficial exige uma senha forte. Use letras maiúsculas, minúsculas, números e caracteres especiais.

As variáveis `SQLSERVER_READONLY_USERNAME` e `SQLSERVER_READONLY_PASSWORD` criam automaticamente um usuário somente leitura na base `AdventureWorks2019`. Esse usuário é mais adequado para compartilhar acesso externo do que o usuário administrativo `sa`.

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

Edite o `.env` se quiser alterar senhas, porta do Superset ou token do ngrok.

### 2. Confirmar o backup

O arquivo pronto `AdventureWorks2019.bak` não é versionado diretamente por causa do limite de tamanho do GitHub. O repositório fornece o arquivo compactado:

```text
backup/AdventureWorks2019.zip
```

Antes de subir os containers, descompacte-o:

```bash
unzip backup/AdventureWorks2019.zip -d backup
```

Ao final, confirme se este arquivo existe:

```text
backup/AdventureWorks2019.bak
```

Sem esse arquivo, o SQL Server sobe, mas a restauração da base `AdventureWorks2019` falha.

### 3. Subir os serviços principais

```bash
docker compose up -d --build
```

Esse comando constrói as imagens customizadas e inicia:

- SQL Server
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
- Banco: `AdventureWorks2019`
- Usuário: `sa`
- Senha: valor de `MSSQL_SA_PASSWORD`

Uma URI possível usando `pymssql`:

```text
mssql+pymssql://sa:SUA_SENHA@sqlserver:1433/AdventureWorks2019
```

Uma URI possível usando `pyodbc` e ODBC Driver 18:

```text
mssql+pyodbc://sa:SUA_SENHA@sqlserver:1433/AdventureWorks2019?driver=ODBC+Driver+18+for+SQL+Server&TrustServerCertificate=yes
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
mssql+pymssql://sa:SUA_SENHA@sqlserver:1433/AdventureWorks2019
```

Se a senha tiver caracteres especiais, codifique esses caracteres na URI. Por exemplo, `@` vira `%40`.

Exemplo com a senha padrão do `.env`, `YourStrong@Passw0rd`:

```text
mssql+pymssql://sa:YourStrong%40Passw0rd@sqlserver:1433/AdventureWorks2019
```

URI usando `pyodbc`:

```text
mssql+pyodbc://sa:SUA_SENHA@sqlserver:1433/AdventureWorks2019?driver=ODBC+Driver+18+for+SQL+Server&TrustServerCertificate=yes
```

### DBeaver local para SQL Server

Use quando o DBeaver estiver rodando na sua própria máquina.

```text
Host: localhost
Porta: 1433
Database: AdventureWorks2019
Username: lab_reader
Password: valor de SQLSERVER_READONLY_PASSWORD
```

URL JDBC local:

```text
jdbc:sqlserver://localhost:1433;databaseName=AdventureWorks2019;trustServerCertificate=true
```

## Acessando o SQL Server pelo DBeaver

Como a porta `1433` está publicada no host, ferramentas instaladas na sua máquina, como DBeaver, Power BI ou scripts locais, podem acessar o SQL Server usando `localhost`.

Configuração no DBeaver:

| Campo | Valor |
| --- | --- |
| Driver | SQL Server |
| Host | `localhost` |
| Porta | `1433` |
| Database | `AdventureWorks2019` |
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
jdbc:sqlserver://localhost:1433;databaseName=AdventureWorks2019;trustServerCertificate=true
```

## Portas

| Porta local | Serviço | Uso |
| --- | --- | --- |
| `1433` | SQL Server | Conexão externa com a base `AdventureWorks2019`. |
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
Database: AdventureWorks2019
```

Para JDBC:

```text
jdbc:sqlserver://0.tcp.ngrok.io:12345;databaseName=AdventureWorks2019;encrypt=true;trustServerCertificate=true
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
- nova restauração da base `AdventureWorks2019`;
- recriação do usuário administrador do Superset.

## Troubleshooting

### O SQL Server não fica saudável

Verifique os logs:

```bash
docker compose logs -f sqlserver
```

Possíveis causas:

- `MSSQL_SA_PASSWORD` fraca ou ausente.
- Arquivo `backup/AdventureWorks2019.bak` ausente. Descompacte `backup/AdventureWorks2019.zip` dentro da pasta `backup` para gerar o `.bak`.
- Falha no restore por arquivo corrompido ou incompatível.
- Pouca memória disponível para o container do SQL Server.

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
- Se a base `AdventureWorks2019` aparece em `sys.databases`.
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
3. O script do SQL Server verifica se `AdventureWorks2019` existe.
4. Se não existir, restaura o banco usando `backup/AdventureWorks2019.bak`.
5. O PostgreSQL sobe para armazenar metadados do Superset.
6. O Redis sobe para cache.
7. O Superset aplica migrações, cria o admin, inicializa permissões e inicia a interface web.
8. Opcionalmente, o ngrok cria um túnel HTTP/HTTPS para o Superset.
9. Se `NGROK_CONFIG` apontar para `ngrok-with-sqlserver.yaml`, o ngrok também tenta criar um túnel TCP para o SQL Server.

Com isso, o ambiente fica pronto para estudo de SQL, modelagem analítica, exploração de dados e criação de dashboards com Apache Superset.
