# Guia de criação de templates — cctl

Um template descreve como implantar uma aplicação específica (Moodle, DSpace,
GitLab, Nextcloud, etc.) usando Docker Compose. O cctl copia o template para um
diretório standalone durante o `init` e usa o `project.conf` como manifest
durante o `install`.

## Estrutura de um template

```
templates/<nome>/
  project.conf              # manifest do projeto (obrigatório)
  docker/
    docker-compose.yaml     # serviços, redes, volumes (obrigatório)
    .env.template           # variáveis da instância, com _PLACEHOLDERS_ (obrigatório)
  nginx/
    site.conf.template      # vhost com SSL (opcional, recomendado)
    site-nossl.conf.template # vhost HTTP-only para lab/dev (opcional)
  cron/
    *.cron.template         # entradas cron para instalação no host (opcional)
  scripts/
    post-install.sh         # executado ao final do cctl install (opcional)
  custom-config/            # arquivos de configuração montados via volume (opcional)
```

## Arquivo obrigatório: `project.conf`

O `project.conf` é um script Bash sourceable. Declara tudo que o cctl precisa
saber para instalar e operar o projeto.

```bash
#!/bin/bash
# project.conf — Manifest para cctl

PROJECT_TYPE="gitlab"   # deve ser igual ao nome do diretório em templates/

# Preenchidos pelo cctl init (não editar manualmente)
CLIENT_NAME="_CLIENT_NAME_"
DOMAIN_NAME="_DOMAIN_NAME_"
COMPOSE_PROJECT_NAME="_COMPOSE_PROJECT_NAME_"

# Paths relativos à raiz da instância
ENV_FILE="docker/.env"
ENV_TEMPLATE="docker/.env.template"

# Compose files (ordem importa se usar override)
COMPOSE_FILES=("docker/docker-compose.yaml")

# Templates renderizados durante cctl install (src:dst)
# Placeholders: {{VARIAVEL}} substituídos pelos valores do .env
TEMPLATE_FILES=(
    "nginx/site.conf.template:nginx/site.conf"
    "nginx/site-nossl.conf.template:nginx/site-nossl.conf"
    "cron/gitlab-backup.cron.template:cron/gitlab-backup.cron"
)

# Senhas geradas automaticamente durante cctl install
# Substituem _VARNAME_ no .env
AUTO_PASSWORD_VARS=("GITLAB_ROOT_PASSWORD" "POSTGRES_PASSWORD")

# Variáveis obrigatórias (validadas antes do deploy)
REQUIRED_VARS=("GITLAB_ROOT_PASSWORD" "DOMAIN_NAME" "COMPOSE_PROJECT_NAME")

# Nginx reverse proxy no host
HOST_NGINX=true
HOST_SSL=true
SSL_MODE="letsencrypt"
CERTBOT_EMAIL=""

# Cron no host
HOST_CRON=true

# Banco de dados (para db-check-config e db-update-config)
DB_SERVICE="gitlab-db"
DB_TYPE="postgresql"

# Serviços acessíveis via cctl connect <serviço>
CONNECTABLE_SERVICES=("gitlab" "gitlab-db")

# Backup
BACKUP_DIR="./backups"
BACKUP_RETENTION=3

# Hook executado ao final do cctl install (relativo a scripts/)
HOOK_POST_INSTALL="post-install.sh"
```

### Referência de variáveis do `project.conf`

| Variável | Tipo | Obrigatória | Descrição |
|----------|------|-------------|-----------|
| `PROJECT_TYPE` | string | sim | Identificador do template. Deve ser igual ao nome do diretório. |
| `CLIENT_NAME` | string | sim | Nome do cliente/instância. Preenchido pelo `cctl init`. |
| `DOMAIN_NAME` | string | sim | Domínio da instância. Preenchido pelo `cctl init`. |
| `COMPOSE_PROJECT_NAME` | string | sim | Prefixo dos recursos Docker. Preenchido pelo `cctl init`. |
| `ENV_FILE` | path | não | Path do `.env` relativo à raiz. Default: `docker/.env` |
| `ENV_TEMPLATE` | path | não | Path do `.env.template`. Default: `docker/.env.template` |
| `COMPOSE_FILES` | array | sim | Lista de compose files na ordem de carregamento. |
| `TEMPLATE_FILES` | array | não | Pares `src:dst` renderizados durante `install`. |
| `AUTO_PASSWORD_VARS` | array | não | Variáveis de senha geradas automaticamente. |
| `REQUIRED_VARS` | array | não | Variáveis validadas antes do deploy. |
| `HOST_NGINX` | bool | não | Habilita vhost nginx no host. Default: `false` |
| `HOST_SSL` | bool | não | Habilita certificado SSL via Certbot. Default: `false` |
| `SSL_MODE` | string | não | Modo SSL: `letsencrypt` ou `manual`. Default: `letsencrypt` |
| `CERTBOT_EMAIL` | string | não | Email para notificações do Let's Encrypt. |
| `HOST_CRON` | bool | não | Instala entradas cron no host. Default: `false` |
| `DB_SERVICE` | string | não | Nome do serviço de banco de dados no compose. |
| `DB_TYPE` | string | não | Tipo de banco: `postgresql` ou `mysql`. |
| `DB_CUSTOM_CONFIG` | path | não | Path do arquivo de config customizado do banco. |
| `DB_CONFIG_PATH` | path | não | Destino do arquivo dentro do container do banco. |
| `CONNECTABLE_SERVICES` | array | não | Serviços disponíveis em `cctl connect`. |
| `BACKUP_DIR` | path | não | Diretório dos backups. Default: `./backups` |
| `BACKUP_RETENTION` | int | não | Dias de retenção dos backups. Default: `3` |
| `HOOK_POST_INSTALL` | string | não | Nome do script em `scripts/` executado pós-install. |
| `ROLLOUT_SERVICE` | string | não | Serviço alvo padrão de `cctl rollout bluegreen/rolling` (sobrescrito por `--service`). |

### `ROLLOUT_SERVICE` e a convenção de healthcheck

`ROLLOUT_SERVICE` é uma **string simples** (não array, diferente de
`CONNECTABLE_SERVICES`) — o rollout troca o tráfego de um serviço por vez.
Templates com um único serviço "de aplicação" (ex.: `moodle`) declaram esse
serviço diretamente. Templates com mais de um `set $target` no vhost (ex.:
`dspace`, que tem backend e frontend) devem declarar explicitamente qual dos
dois é o alvo padrão — o outro serviço continua acessível via `--service`.

O `cctl rollout` deriva porta e esquema (`http`/`https`) diretamente do vhost
renderizado (`set $target <container>.<rede>:<porta>;` + `proxy_pass <scheme>://$target;`),
então nenhuma variável adicional de porta é necessária no `project.conf`. Para
o healthcheck em modo `docker` funcionar automaticamente (`--health-mode auto`
detecta e usa esse modo), o serviço em `docker-compose.yaml` precisa declarar
`healthcheck:` — sem isso, o modo `auto` cai para sondas HTTP dentro da rede
do projeto (ver `docs/USAGE.md#rollout-bluegreen`).

## Arquivo obrigatório: `docker/.env.template`

Contém todas as variáveis do ambiente. Variáveis com `_PLACEHOLDER_` são
substituídas pelo `cctl init` ou `cctl install`.

```bash
#####################################################################
## configuracoes do projeto - configurado via cctl init/install    ##
#####################################################################
CLIENT_NAME=_CLIENT_NAME_
COMPOSE_PROJECT_NAME=_COMPOSE_PROJECT_NAME_
DOMAIN_NAME=_DOMAIN_NAME_
GITLAB_ROOT_PASSWORD=_GITLAB_ROOT_PASSWORD_
POSTGRES_PASSWORD=_POSTGRES_PASSWORD_
## preenchido pelo cctl install — não edite ##
CCTL_PROJECT_NETWORK=
COMPOSE_PROJECT_SUBNET=

##########################
## container gitlab      ##
##########################
GITLAB_IMAGE=gitlab/gitlab-ce
GITLAB_TAG=17.0.0-ce.0
GITLAB_HTTP_PORT=8080
GITLAB_HTTPS_PORT=8443
GITLAB_SSH_PORT=2222
GITLAB_MEMORY_LIMIT=4G
GITLAB_CPU_LIMIT=2

##########################
## container gitlab-db   ##
##########################
GITLAB_DB_IMAGE=postgres
GITLAB_DB_TAG=16-alpine
GITLAB_DB_MEMORY_LIMIT=1G
```

### Convenção de placeholders

| Contexto | Formato | Onde usar |
|----------|---------|-----------|
| `.env.template` e `project.conf` | `_NOME_` (underscores) | Variáveis substituídas por `cctl init` e `cctl install` |
| Templates nginx, cron e outros | `{{NOME}}` (double braces) | Arquivos em `TEMPLATE_FILES`, renderizados por `cctl install` |

O formato `_PLACEHOLDER_` evita conflito com variáveis de shell. O formato
`{{PLACEHOLDER}}` evita conflito com variáveis do nginx (`$host`, `$uri`) e
com outros sistemas de template.

## Contrato de rede do template

O template **não escolhe rede, range nem subnet**. Quem cria a rede do projeto
é o `cctl install` (antes do primeiro `docker compose up`), com uma faixa tirada
do range global do `cctl.conf`. O compose só a **usa**.

**O que o template declara:**

- no compose, uma rede de topo `external: true` com
  `name: ${CCTL_PROJECT_NETWORK}` — sem `driver`, `ipam` nem `subnet`:

  ```yaml
  networks:
    app-network:                     # o nome lógico é livre; os serviços usam este nome
      external: true
      name: ${CCTL_PROJECT_NETWORK}

  services:
    app:
      container_name: ${COMPOSE_PROJECT_NAME}-app
      networks:
        - app-network
  ```

- `container_name: ${COMPOSE_PROJECT_NAME}-<serviço>` em todo serviço que o
  nginx-proxy precisa alcançar (evita colisão de nomes entre instâncias);
- no vhost, `set $target {{COMPOSE_PROJECT_NAME}}-<serviço>.{{CCTL_PROJECT_NETWORK}}:<porta>;`
  — o nome do container qualificado pela rede, nunca o nome curto do serviço
  (ver "Arquivo opcional: `nginx/site.conf.template`");
- no `project.conf`, nada de `SUBNET_RANGE`/`SUBNET_PREFIX_LEN` (se ainda
  existirem, o cctl ignora e avisa que agora quem manda é o `cctl.conf`);
- no `docker/.env.template`, as duas variáveis vazias, com o aviso para não
  editar:

  ```bash
  ## preenchido pelo cctl install — não edite ##
  CCTL_PROJECT_NETWORK=
  COMPOSE_PROJECT_SUBNET=
  ```

Redes internas extras (ex.: `internal: true` para o banco) são permitidas, sem
subnet fixa; o nginx-proxy nunca entra nelas.

**O que o cctl fornece:**

- a rede `<projeto>_net`, criada antes do primeiro `up`, com os labels
  `io.cctl.managed`, `io.cctl.project` e `io.cctl.domain` (ela continua
  existindo no `cctl down`; só `clear-all`/`destroy` a apagam);
- no `.env`: `CCTL_PROJECT_NETWORK` (nome da rede) e `COMPOSE_PROJECT_SUBNET`
  (a faixa, **só para leitura** — útil quando o serviço precisa dela, como a
  lista de proxies confiáveis do DSpace:
  `proxies__P__trusted__P__ipranges: "${COMPOSE_PROJECT_SUBNET}"`);
- o nginx-proxy conectado à rede, com o domínio do projeto (`DOMAIN_NAME`)
  como alias.

**Rodando fora do cctl.** Por usar uma rede `external`, o template **não sobe com
`docker compose up` puro**: sem a rede, o compose falha com
`network ... declared as external, but could not be found`. Para testar um
template sem o cctl, crie a rede antes (o equivalente ao que o cctl faz):

```bash
docker network create --driver bridge --subnet 10.250.0.0/24 meu-teste_net
export CCTL_PROJECT_NETWORK=meu-teste_net COMPOSE_PROJECT_SUBNET=10.250.0.0/24
docker compose -f docker/docker-compose.yaml -p meu-teste up -d

# ao terminar
docker compose -f docker/docker-compose.yaml -p meu-teste down
docker network rm meu-teste_net
```

Use uma faixa que não colida com nenhuma rede ou rota da máquina.

## Arquivo opcional: `nginx/site.conf.template`

Vhost renderizado durante `cctl install` se `HOST_NGINX=true` e
`HOST_SSL=true`. Use `{{DOMAIN_NAME}}` e `{{COMPOSE_PROJECT_NAME}}` como
placeholders — ambos são substituídos a partir do `.env`.

Os caminhos `/etc/letsencrypt/...` abaixo são internos ao container
`nginx-proxy` (contrato de mount de `LETSENCRYPT_DIR:/etc/letsencrypt:rw`,
fixo — ver `cctl paths`) — não seguem `CCTL_BASE_DIR` nem mudam com ele. É o
único ponto de certificado: o certbot escreve em `live/<dominio>/...`; os
modos `manual`/`self-signed` escrevem direto em `<dominio>/...` (sem o
segmento `live`) — ver `ssl_get_cert_path`/`ssl_get_key_path` em
`lib/ssl.sh`.

```nginx
server {
    listen 80;
    server_name {{DOMAIN_NAME}};
    return 301 https://$host$request_uri;
}

server {
    listen 443 ssl;
    server_name {{DOMAIN_NAME}};

    ssl_certificate     /etc/letsencrypt/live/{{DOMAIN_NAME}}/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/{{DOMAIN_NAME}}/privkey.pem;

    location / {
        resolver 127.0.0.11;
        set $target {{COMPOSE_PROJECT_NAME}}-gitlab.{{CCTL_PROJECT_NETWORK}}:8080;
        proxy_pass http://$target;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

**O alvo do vhost é sempre
`{{COMPOSE_PROJECT_NAME}}-<serviço>.{{CCTL_PROJECT_NETWORK}}:<porta>`, nunca o
nome curto do serviço** (`gitlab:8080`). O motivo: o nginx-proxy está na rede de
todos os projetos, então com vários projetos no mesmo host o nome curto pode
cair no projeto errado e servir o site de outro cliente; o nome qualificado só
resolve dentro da rede deste projeto, e um erro vira 502 em vez do site alheio.
Exemplo pronto (o `<serviço>` é o `container_name` sem o prefixo do projeto):

```nginx
set $target {{COMPOSE_PROJECT_NAME}}-gitlab.{{CCTL_PROJECT_NETWORK}}:8080;
proxy_pass http://$target;
```

O `cctl install` confere isso: não publica um vhost cujo alvo esteja sem a rede
(ou com o nome curto) e, depois de publicar, testa de dentro do proxy que o alvo
resolve para o container deste projeto — senão o install falha dizendo qual alvo
e o que resolveu.

No WAF do `nginx-proxy`, `$block_uri_pattern` aplica todas as regras de URI,
`$block_uri_core` aplica todas menos a de extensão sensível, e
`$block_sensitive_file` aplica só a de extensão sensível. Use a regra completa
por padrão. Quando uma rota legítima precisa aceitar nomes que terminam em
`.key`, `.env` ou `.sql`, mantenha `$block_uri_core` e `$block_ip` no `server` e
aplique `$block_sensitive_file` nas demais rotas da aplicação. No template
`dspace`, apenas `/server/api/` recebe essa isenção entre as rotas da aplicação:
nomes de propriedades da API REST podem terminar em `.key`. Essa configuração
exige a imagem `nginx-proxy` **1.0.6 ou posterior**. Em imagens anteriores,
`nginx -t` falha por variável desconhecida e o cctl não publica o vhost.

## Arquivo opcional: `nginx/site-nossl.conf.template`

Vhost HTTP-only, usado quando o `project.conf` tem `SSL_MODE="none"` ou
`HOST_SSL=false`. Útil para ambientes de lab e desenvolvimento sem certificado
SSL real.

> **Nota para quem escreve um template:** o `cctl` decide sozinho só pelo
> `SSL_MODE` e pelo `HOST_SSL`; ele não lê variáveis do seu projeto. Se a
> aplicação precisa saber se está atrás de https (como o Moodle), exponha uma
> variável no `.env` do template (o Moodle usa `MOODLE_SSL`) e documente que ela
> tem de combinar com o `SSL_MODE`: sem certificado (`SSL_MODE="none"` ou
> `HOST_SSL=false`) a variável fica em `false`; com certificado, em `true`.

```nginx
server {
    listen 80;
    server_name {{DOMAIN_NAME}};

    location / {
        proxy_pass http://{{COMPOSE_PROJECT_NAME}}_gitlab_1:8080;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
```

## Arquivo opcional: `scripts/post-install.sh`

Executado ao final do `cctl install` se `HOOK_POST_INSTALL` estiver definido.
Roda no diretório da instância, num `bash` novo: não herda funções do `cctl`,
só as variáveis exportadas — as do `project.conf`, as do `.env` da instância e
`CCTL_ROOT`. Se precisar de funções do `cctl`, faça `source` das libs no próprio
script (o hook do template moodle faz isso).

> **Se o hook terminar com erro (código diferente de 0), o `cctl install`
> falha** e para ali. Faça o script sair com código 0 só quando tudo deu certo;
> se um passo for opcional, trate o erro dentro do script. O hook deve ser
> idempotente: ao retomar uma instalação incompleta, `cctl install` reexecuta
> o hook inteiro, inclusive se uma tentativa anterior já tiver feito parte
> do trabalho.

```bash
#!/bin/bash
# scripts/post-install.sh — Configurações pós-deploy

# Aguarda GitLab inicializar (pode demorar ~2 minutos)
echo "Aguardando GitLab inicializar..."
timeout 180 bash -c \
    "until docker exec ${COMPOSE_PROJECT_NAME}_gitlab_1 gitlab-rake gitlab:check SANITIZE=true &>/dev/null; do sleep 10; done" \
    || { echo "GitLab nao subiu a tempo" >&2; exit 1; }

echo "GitLab inicializado."
```

## Diretório opcional: `docker/custom/<serviço>/`

Convenção usada por `cctl build --custom <serviço>` para builds de imagem
próprios do projeto (fora do `build:` declarado no compose — ex: extensões,
pacotes extras, timezone, ou uma imagem que o template nem expõe via
compose). Cada serviço com build customizado tem seu próprio diretório,
usado como contexto de build:

```
docker/custom/<serviço>/
  Dockerfile      # obrigatório para o serviço ser buildável via --custom
  ...             # demais arquivos do contexto (scripts, configs, patches)
```

O nome do diretório é o nome do serviço passado em `--custom <serviço>` — não
precisa corresponder a um serviço do compose. Autores de template que
disponibilizam customização documentam aqui os serviços suportados e o que
cada `Dockerfile` espera do contexto. O diretório base é configurável via
`CUSTOM_BUILD_DIR` (default `docker/custom`), útil se o template já usa
`docker/` para outra convenção.

## Exemplo completo: template gitlab

### 1. Crie o diretório

```bash
cd cctl
mkdir -p templates/gitlab/docker
mkdir -p templates/gitlab/nginx
mkdir -p templates/gitlab/cron
mkdir -p templates/gitlab/scripts
```

### 2. Crie o `docker/docker-compose.yaml`

```yaml
services:
  gitlab:
    image: ${GITLAB_IMAGE}:${GITLAB_TAG}
    container_name: ${COMPOSE_PROJECT_NAME}-gitlab
    restart: unless-stopped
    environment:
      GITLAB_OMNIBUS_CONFIG: |
        external_url 'https://${DOMAIN_NAME}'
        gitlab_rails['db_adapter'] = 'postgresql'
        gitlab_rails['db_host'] = '${COMPOSE_PROJECT_NAME}-db'
        gitlab_rails['db_password'] = '${POSTGRES_PASSWORD}'
    ports:
      - "${GITLAB_SSH_PORT}:22"
    volumes:
      - gitlab-config:/etc/gitlab
      - gitlab-logs:/var/log/gitlab
      - gitlab-data:/var/opt/gitlab
    networks:
      - frontend
      - backend
    depends_on:
      gitlab-db:
        condition: service_healthy
    deploy:
      resources:
        limits:
          memory: ${GITLAB_MEMORY_LIMIT}
          cpus: "${GITLAB_CPU_LIMIT}"

  gitlab-db:
    image: ${GITLAB_DB_IMAGE}:${GITLAB_DB_TAG}
    container_name: ${COMPOSE_PROJECT_NAME}-db
    restart: unless-stopped
    environment:
      POSTGRES_DB: gitlabhq_production
      POSTGRES_USER: gitlab
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD}
    volumes:
      - gitlab-db-data:/var/lib/postgresql/data
    networks:
      - backend
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U gitlab -d gitlabhq_production"]
      interval: 10s
      timeout: 5s
      retries: 5
    deploy:
      resources:
        limits:
          memory: ${GITLAB_DB_MEMORY_LIMIT}

networks:
  frontend:                           # a rede do projeto, criada pelo cctl
    external: true
    name: ${CCTL_PROJECT_NETWORK}
  backend:                            # rede interna extra: permitida, sem subnet fixa
    name: ${COMPOSE_PROJECT_NAME}-backend
    internal: true

volumes:
  gitlab-config:
    name: ${COMPOSE_PROJECT_NAME}-config
  gitlab-logs:
    name: ${COMPOSE_PROJECT_NAME}-logs
  gitlab-data:
    name: ${COMPOSE_PROJECT_NAME}-data
  gitlab-db-data:
    name: ${COMPOSE_PROJECT_NAME}-db-data
```

### 3. Crie o `docker/.env.template`

(conforme exemplo na seção acima)

### 4. Crie o `nginx/site.conf.template` e `nginx/site-nossl.conf.template`

(conforme exemplos nas seções acima)

### 5. Crie o `project.conf`

(conforme exemplo na seção acima, com `PROJECT_TYPE="gitlab"`)

### 6. Teste

```bash
./cctl init gitlab meu-gitlab --domain gitlab.acme.example.br --dest /tmp/meu-gitlab
ls /tmp/meu-gitlab/
cat /tmp/meu-gitlab/docker/.env
```

Esperado: `.env` com `CLIENT_NAME`, `COMPOSE_PROJECT_NAME` e `DOMAIN_NAME`
preenchidos; `_GITLAB_ROOT_PASSWORD_` e `_POSTGRES_PASSWORD_` intocados
(serão gerados pelo `cctl install`).

## Dicas

- **Nomes de serviço no compose**: use `${COMPOSE_PROJECT_NAME}-<serviço>` como
  `container_name` para evitar colisão entre instâncias no mesmo servidor.
- **Rede `internal: true`**: marque redes que não precisam de saída para a
  internet (banco de dados, cache) — protege por design, não por convenção.
- **`depends_on condition: service_healthy`**: use em toda a cadeia para garantir
  ordem de inicialização — `condition: service_started` não verifica se o serviço
  está pronto, só que o container iniciou.
- **Senhas**: nunca coloque senhas fixas no template. Liste a variável em
  `AUTO_PASSWORD_VARS` e use `_VARNAME_` como placeholder no `.env.template`.
- **Tags de imagem**: nunca use `latest`. Defina a tag no `.env.template` para
  que upgrades sejam decisões explícitas, não surpresas.
