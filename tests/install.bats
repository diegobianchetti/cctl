#!/usr/bin/env bats
# tests/install.bats — testes para commands/install.sh (bootstrap ACME,
# selecao de vhost nginx conforme SSL_MODE, e _install_set_ssl_paths)
#
# Isolamento: nenhum comando externo real e chamado — docker e sudo sao
# sempre mockados via bin/ temporario no PATH. Nenhum container, porta ou
# config real do host e tocado.

bats_require_minimum_version 1.5.0

setup() {
    load 'helpers/common'
    load_bats_libs
    setup_mock_bin
    source_lib colors.sh log.sh core.sh env.sh network.sh compose.sh nginx.sh vhost.sh ssl.sh inventory.sh
    # shellcheck source=/dev/null
    source "${CCTL_ROOT}/commands/install.sh"

    WORKDIR="$(make_tmp_workdir)"
    cd "${WORKDIR}" || return 1

    # Inventario isolado dentro do WORKDIR — F2.4: _install_write_instance_file
    # chama inventory_mark_installed depois de gravar .cctl-instance.
    export CCTL_INVENTORY_DIR="${WORKDIR}/inventory"
    export NGINX_CONTAINER_NAME="nginx-proxy"

    export NGINX_VHOSTS_DIR="${WORKDIR}/vhosts"
    mkdir -p "${NGINX_VHOSTS_DIR}"
    mkdir -p nginx

    # sudo mockado: registra chamada e executa o comando real por baixo
    mock_sudo_passthrough
    # range de rede deterministico, sem rotas do host (o pre-flight do install
    # confere o range)
    setup_network_env
    # docker sempre sucesso (nginx -t / -s reload / inspect / network ls)
    mock_cmd docker 'exit 0'
}

teardown() {
    [[ -n "${WORKDIR:-}" && -d "${WORKDIR}" ]] && chmod -R 777 "${WORKDIR}" 2>/dev/null || true
    teardown_mock_bin
    [[ -n "${WORKDIR:-}" && -d "${WORKDIR}" ]] && rm -rf "${WORKDIR}"
    true
}

# ============================================================
# _install_bootstrap_letsencrypt_http_vhost
# ============================================================

@test "_install_bootstrap_letsencrypt_http_vhost: cria vhost isolado em .acme-bootstrap.conf com rota ACME" {
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"
    echo "CONTEUDO-HTTPS-FINAL-NAO-TOCAR" > ./nginx/site.conf

    run _install_bootstrap_letsencrypt_http_vhost
    assert_success

    # o vhost aplicado no nginx-proxy contem a rota do desafio ACME
    grep -q "acme-challenge" "${NGINX_VHOSTS_DIR}/app.conf"
    grep -q "listen 80" "${NGINX_VHOSTS_DIR}/app.conf"
}

@test "_install_bootstrap_letsencrypt_http_vhost: NUNCA sobrescreve ./nginx/site.conf" {
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"
    echo "CONTEUDO-HTTPS-FINAL-NAO-TOCAR" > ./nginx/site.conf

    run _install_bootstrap_letsencrypt_http_vhost
    assert_success

    [[ "$(cat ./nginx/site.conf)" == "CONTEUDO-HTTPS-FINAL-NAO-TOCAR" ]]
    run ! grep -q "CONTEUDO-HTTPS-FINAL-NAO-TOCAR" "${NGINX_VHOSTS_DIR}/app.conf"
}

@test "_install_bootstrap_letsencrypt_http_vhost: remove o vhost temporario ao final" {
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"

    run _install_bootstrap_letsencrypt_http_vhost
    assert_success

    [[ ! -f ./nginx/.acme-bootstrap.conf ]]
}

@test "_install_bootstrap_letsencrypt_http_vhost: vhost final aplicado depois e o HTTPS (nao o bootstrap)" {
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"

    run _install_bootstrap_letsencrypt_http_vhost
    assert_success
    grep -q "acme-challenge" "${NGINX_VHOSTS_DIR}/app.conf"

    # simula o passo seguinte do fluxo real: _install_nginx aplica o vhost
    # HTTPS final (./nginx/site.conf), sobrescrevendo o bootstrap no proxy
    cat > ./nginx/site.conf <<'EOF'
server {
    listen 443 ssl;
    server_name app.example.com;
    ssl_certificate     /etc/letsencrypt/live/app.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/app.example.com/privkey.pem;
}
EOF
    export HOST_NGINX=true
    export SSL_MODE=letsencrypt
    export HOST_SSL=true

    run _install_nginx
    assert_success

    grep -q "listen 443 ssl" "${NGINX_VHOSTS_DIR}/app.conf"
    run ! grep -q "acme-challenge" "${NGINX_VHOSTS_DIR}/app.conf"
}

# ============================================================
# _install_nginx — selecao de vhost conforme SSL_MODE
# ============================================================

@test "_install_nginx: SSL_MODE=none com site-nossl.conf.template renderiza o nossl para site.conf" {
    export HOST_NGINX=true
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"
    export SSL_MODE=none

    echo "DOMAIN_NAME=app.example.com" > .env
    cat > ./nginx/site-nossl.conf.template <<'EOF'
server {
    listen 80;
    server_name {{DOMAIN_NAME}};
}
EOF
    echo "CONTEUDO-ANTIGO-DEVE-SER-SUBSTITUIDO" > ./nginx/site.conf

    run _install_nginx
    assert_success

    grep -q "server_name app.example.com" ./nginx/site.conf
    run ! grep -q "CONTEUDO-ANTIGO-DEVE-SER-SUBSTITUIDO" ./nginx/site.conf
    grep -q "app.example.com" "${NGINX_VHOSTS_DIR}/app.conf"
}

@test "_install_nginx: SSL_MODE=none sem site-nossl.conf.template limpa diretivas ssl_certificate vazias" {
    export HOST_NGINX=true
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"
    export SSL_MODE=none

    cat > ./nginx/site.conf <<'EOF'
server {
    listen 443 ssl;
    server_name app.example.com;
    ssl_certificate     ;
    ssl_certificate_key ;
}
EOF

    run _install_nginx
    assert_success

    run ! grep -q "ssl_certificate" ./nginx/site.conf
    grep -q "server_name app.example.com" ./nginx/site.conf
    # vhost aplicado no proxy tambem reflete a limpeza
    run ! grep -q "ssl_certificate" "${NGINX_VHOSTS_DIR}/app.conf"
}

@test "_install_nginx: retorna 1 quando nginx_enable_site falha" {
    export HOST_NGINX=true
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"
    export SSL_MODE=letsencrypt
    export HOST_SSL=true
    # diretorio de vhosts inexistente -> nginx_enable_site retorna 1
    export NGINX_VHOSTS_DIR="${WORKDIR}/vhosts-inexistente"

    echo "server { listen 443 ssl; }" > ./nginx/site.conf

    run _install_nginx
    assert_failure
}

# ============================================================
# Rede do projeto no install (_install_ensure_network / _install_connect_proxy)
# ============================================================

@test "_install_ensure_network: cria <projeto>_net e grava CCTL_PROJECT_NETWORK/COMPOSE_PROJECT_SUBNET no .env" {
    export COMPOSE_PROJECT_NAME="app" DOMAIN_NAME="app.example.com"
    unset ENV_FILE CCTL_PROJECT_NETWORK COMPOSE_PROJECT_SUBNET
    : > .env
    mock_docker_netsim "${WORKDIR}/docker_calls.log"

    run _install_ensure_network < /dev/null
    assert_success
    netsim_has_network "app_net"
    grep -q "^CCTL_PROJECT_NETWORK=app_net$" .env
    grep -q "^COMPOSE_PROJECT_SUBNET=10.240.0.0/24$" .env
}

@test "_install_connect_proxy: liga o proxy a CCTL_PROJECT_NETWORK com alias = DOMAIN_NAME" {
    export COMPOSE_PROJECT_NAME="app" DOMAIN_NAME="app.example.com" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"

    run _install_connect_proxy
    assert_success
    grep -q "network connect --alias app.example.com app_net nginx-proxy" "${WORKDIR}/docker_calls.log"
    netsim_is_connected "app_net"
}

@test "_install_connect_proxy: sem CCTL_PROJECT_NETWORK avisa e nao procura rede por nome" {
    export COMPOSE_PROJECT_NAME="app" DOMAIN_NAME="app.example.com"
    unset CCTL_PROJECT_NETWORK
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24"

    run _install_connect_proxy
    assert_success
    assert_output --partial "CCTL_PROJECT_NETWORK nao definido"
    run ! grep -q "network connect" "${WORKDIR}/docker_calls.log"
}

@test "_install_nginx: conecta o proxy a rede do projeto (CCTL_PROJECT_NETWORK) antes de publicar o vhost" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"
    echo "VHOST" > ./nginx/site.conf

    run _install_nginx
    assert_success
    netsim_is_connected "app_net"
}

@test "_install_nginx: conexao recusada com vhost sem alvos falha e nao publica" {
    # O bootstrap ACME tambem nao tem `set $target`; a politica aprovada aceita
    # esse vhost. A barreira aqui e exclusivamente a conexao obrigatoria do
    # proxy, que sem o retorno explicito seria ignorada pelo contexto `||`.
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"
    netsim_fail_connect "app_net"
    printf 'server { listen 80; server_name app.example.com; }\n' > ./nginx/site.conf

    run _install_nginx
    assert_failure
    assert_output --partial "Nao foi possivel conectar"
    [[ ! -e "${NGINX_VHOSTS_DIR}/app.conf" ]]
    run ! netsim_is_connected "app_net"
}

# ============================================================
# _install_set_ssl_paths
# ============================================================

@test "_install_set_ssl_paths: modo letsencrypt seta SSL_CERT_PATH/SSL_KEY_PATH no .env" {
    touch .env
    export DOMAIN_NAME="app.example.com"
    export SSL_MODE=letsencrypt

    run _install_set_ssl_paths
    assert_success

    grep -q "^SSL_CERT_PATH=/etc/letsencrypt/live/app.example.com/fullchain.pem$" .env
    grep -q "^SSL_KEY_PATH=/etc/letsencrypt/live/app.example.com/privkey.pem$" .env
}

@test "_install_set_ssl_paths: modo manual/self-signed aponta para /etc/letsencrypt (sem 'live')" {
    touch .env
    export DOMAIN_NAME="app.example.com"
    export SSL_MODE=manual

    run _install_set_ssl_paths
    assert_success

    grep -q "^SSL_CERT_PATH=/etc/letsencrypt/app.example.com/fullchain.pem$" .env
    grep -q "^SSL_KEY_PATH=/etc/letsencrypt/app.example.com/privkey.pem$" .env
}

@test "_install_set_ssl_paths: modo none seta paths vazios" {
    touch .env
    export DOMAIN_NAME="app.example.com"
    export SSL_MODE=none

    run _install_set_ssl_paths
    assert_success

    grep -qE "^SSL_CERT_PATH=$" .env
    grep -qE "^SSL_KEY_PATH=$" .env
}

@test "_install_set_ssl_paths: primeira escrita SSL falha, nao tenta segunda nem exporta" {
    touch .env
    export DOMAIN_NAME="app.example.com"
    export SSL_MODE=letsencrypt
    unset SSL_CERT_PATH SSL_KEY_PATH
    env_set_var() { echo "$1" >> "${WORKDIR}/env_set.calls"; return 1; }

    local rc
    if _install_set_ssl_paths; then return 1; else rc=$?; fi
    [[ ${rc} -eq 1 ]]
    local calls
    calls="$(<"${WORKDIR}/env_set.calls")"
    [[ "${calls}" == "SSL_CERT_PATH" ]]
    [[ -z "${SSL_CERT_PATH:-}" && -z "${SSL_KEY_PATH:-}" ]]
}

# ============================================================
# _install_write_instance_file (F2.4: registro no inventario)
# ============================================================

@test "_install_write_instance_file: grava .cctl-instance E registra installed no inventario" {
    export PROJECT_TYPE="moodle"
    export CLIENT_NAME="acme"
    export DOMAIN_NAME="acme.example.com"
    export COMPOSE_PROJECT_NAME="acme"
    export CCTL_VERSION="0.1.0"

    run _install_write_instance_file
    assert_success

    [[ -f ./.cctl-instance ]]
    [[ -f "${CCTL_INVENTORY_DIR}/acme.tsv" ]]
    run grep -q $'STATUS\tinstalled' "${CCTL_INVENTORY_DIR}/acme.tsv"
    assert_success
    run grep -q $'INSTANCE_DIR\t'"${WORKDIR}" "${CCTL_INVENTORY_DIR}/acme.tsv"
    assert_success
}

@test "_install_write_instance_file: registra a rede e a faixa do projeto no inventario (adocao sem registro previo)" {
    export PROJECT_TYPE="moodle" CLIENT_NAME="acme" DOMAIN_NAME="acme.example.com"
    export COMPOSE_PROJECT_NAME="acme" CCTL_VERSION="0.1.0"
    export CCTL_PROJECT_NETWORK="acme_net" COMPOSE_PROJECT_SUBNET="10.240.2.0/24"

    run _install_write_instance_file
    assert_success

    run grep $'NETWORK\tacme_net' "${CCTL_INVENTORY_DIR}/acme.tsv"
    assert_success
    run grep $'SUBNET\t10.240.2.0/24' "${CCTL_INVENTORY_DIR}/acme.tsv"
    assert_success
}

@test "_install_write_instance_file: adota instancia sem registro prepared previo (instalacao fora do cctl init)" {
    export PROJECT_TYPE="moodle"
    export CLIENT_NAME="acme"
    export DOMAIN_NAME="acme.example.com"
    export COMPOSE_PROJECT_NAME="acme"
    export CCTL_VERSION="0.1.0"

    [[ ! -f "${CCTL_INVENTORY_DIR}/acme.tsv" ]]

    run _install_write_instance_file
    assert_success
    [[ -f "${CCTL_INVENTORY_DIR}/acme.tsv" ]]
}

@test "_install_write_instance_file: falha no registro de inventario NAO impede .cctl-instance de ser gravado" {
    export PROJECT_TYPE="moodle"
    export CLIENT_NAME="acme"
    export DOMAIN_NAME="acme.example.com"
    export COMPOSE_PROJECT_NAME="acme"
    export CCTL_VERSION="0.1.0"

    # Colisao deliberada: "acme" ja registrado em outro instance_dir existente.
    local collision_dir="${WORKDIR}/outro/caminho/acme"
    mkdir -p "${CCTL_INVENTORY_DIR}" "${collision_dir}"
    cat > "${CCTL_INVENTORY_DIR}/acme.tsv" <<EOF
PROJECT_NAME	acme
PROJECT_TYPE	moodle
CLIENT_NAME	acme
DOMAIN_NAME	acme.example.com
INSTANCE_DIR	${collision_dir}
STATUS	installed
CREATED_AT	2026-01-01T00:00:00-03:00
UPDATED_AT	2026-01-01T00:00:00-03:00
EOF

    run _install_write_instance_file
    assert_success
    assert_output --partial "falhou o registro"
    [[ -f ./.cctl-instance ]]

    # o registro antigo (colisao) nao foi sobrescrito
    run grep -q "${collision_dir}" "${CCTL_INVENTORY_DIR}/acme.tsv"
    assert_success
}

# ============================================================
# cmd_install — pre-flight de sudo antes do pull (passos 7-8)
# ============================================================

_stub_install_steps_before_preflight() {
    source_lib validate.sh
    echo "PROJECT_TYPE=x" > project.conf
    passwords_generate_all() { :; }
    _install_ensure_network() { return 0; }
    _install_set_ssl_paths() { return 0; }
    env_render_all_templates() { :; }
    env_load() { :; }
    unset DOMAIN_NAME
    compose_pull() { echo "pull-chamado" >> "${WORKDIR}/pull.flag"; return 1; }
}

@test "cmd_install: sudo falhando no pre-flight -> rc 1 e compose_pull NAO e chamado" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 1; }

    run cmd_install < /dev/null
    assert_failure
    assert_output --partial "precisa de sudo"
    [[ ! -e "${WORKDIR}/pull.flag" ]]
}

@test "cmd_install: sudo ok no pre-flight -> chega ao compose_pull (controle do teste anterior)" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }

    run cmd_install < /dev/null
    # compose_pull stub retorna 1 para parar o install logo ali
    assert_failure
    [[ -s "${WORKDIR}/pull.flag" ]]
}

@test "cmd_install: pre-flight falhando -> a rede NAO e criada (o pre-flight vem antes)" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 1; }
    _install_ensure_network() { echo "rede-criada" >> "${WORKDIR}/rede.flag"; return 0; }

    run cmd_install < /dev/null
    assert_failure
    [[ ! -e "${WORKDIR}/rede.flag" ]]
    [[ ! -e ./.cctl-install-incomplete ]]
}

@test "cmd_install: a rede e criada DEPOIS do pre-flight e ANTES do pull/up" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }
    _install_ensure_network() { echo "rede" >> "${WORKDIR}/ordem.log"; return 0; }
    compose_pull() { echo "pull" >> "${WORKDIR}/ordem.log"; return 1; }

    run cmd_install < /dev/null
    assert_failure
    [[ "$(cat "${WORKDIR}/ordem.log")" == $'rede\npull' ]]
}

@test "cmd_install: falha ao criar a rede -> rc != 0 e compose_pull NAO e chamado" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }
    _install_ensure_network() { return 1; }

    run cmd_install < /dev/null
    assert_failure
    [[ ! -e "${WORKDIR}/pull.flag" ]]
}

@test "cmd_install: range de rede publico no cctl.conf -> pre-flight falha antes de criar a rede" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }
    export CCTL_NETWORK_RANGE="172.32.0.0/16"
    _install_ensure_network() { echo "rede-criada" >> "${WORKDIR}/rede.flag"; return 0; }

    run cmd_install < /dev/null
    assert_failure
    assert_output --partial "nao e privado"
    [[ ! -e "${WORKDIR}/rede.flag" ]]
}

# ============================================================
# _install_ssl / _install_nginx — SSL decidido so por HOST_SSL + SSL_MODE
# ============================================================

@test "_install_ssl: MOODLE_SSL=false NAO impede a emissao quando HOST_SSL=true e SSL_MODE=self-signed" {
    export HOST_SSL=true SSL_MODE=self-signed MOODLE_SSL=false HOST_NGINX=false
    export DOMAIN_NAME="app.example.com"
    ssl_issue() { echo "ssl_issue:$1" >> "${WORKDIR}/issue.log"; }

    run _install_ssl
    assert_success
    [[ "$(cat "${WORKDIR}/issue.log")" == "ssl_issue:app.example.com" ]]
}

@test "_install_ssl: SSL_MODE=none nao emite certificado" {
    export HOST_SSL=true SSL_MODE=none MOODLE_SSL=true HOST_NGINX=false
    export DOMAIN_NAME="app.example.com"
    ssl_issue() { echo "ssl_issue:$1" >> "${WORKDIR}/issue.log"; }

    run _install_ssl
    assert_success
    [[ ! -e "${WORKDIR}/issue.log" ]]
}

# T7 — bootstrap ACME so com ausencia CONFIRMADA (rc 1) do certificado
_t7_install_ssl_le() {
    export HOST_SSL=true SSL_MODE=letsencrypt HOST_NGINX=true
    export DOMAIN_NAME="app.example.com"
    ssl_issue() { echo "ssl_issue:$1" >> "${WORKDIR}/issue.log"; }
    _install_bootstrap_letsencrypt_http_vhost() { echo bootstrap >> "${WORKDIR}/bootstrap.log"; }
}

@test "_install_ssl: letsencrypt com certificado presente (rc 0) nao publica o bootstrap ACME" {
    _t7_install_ssl_le
    ssl_cert_exists() { return 0; }
    run _install_ssl
    assert_success
    [[ ! -e "${WORKDIR}/bootstrap.log" ]]
    [[ -e "${WORKDIR}/issue.log" ]]
}

@test "_install_ssl: letsencrypt com ausencia confirmada (rc 1) publica o bootstrap ACME" {
    _t7_install_ssl_le
    ssl_cert_exists() { return 1; }
    run _install_ssl
    assert_success
    [[ "$(cat "${WORKDIR}/bootstrap.log")" == "bootstrap" ]]
}

@test "_install_ssl: letsencrypt com consulta que nao executou (rc 2) NAO publica o bootstrap e avisa" {
    _t7_install_ssl_le
    ssl_cert_exists() { return 2; }
    run _install_ssl
    assert_success
    [[ ! -e "${WORKDIR}/bootstrap.log" ]]
    assert_output --partial "estado desconhecido"
    [[ -e "${WORKDIR}/issue.log" ]]
}

@test "_install_ssl: letsencrypt com live/ protegido e sudo negado (ssl_cert_exists real) NAO publica o bootstrap" {
    [[ "${EUID}" -eq 0 ]] && skip "root ignora permissoes de diretorio"
    _t7_install_ssl_le
    export LETSENCRYPT_DIR="${WORKDIR}/le" LETSENCRYPT_LIVE_DIR="${WORKDIR}/le/live"
    mkdir -p "${LETSENCRYPT_LIVE_DIR}/app.example.com"
    : > "${LETSENCRYPT_LIVE_DIR}/app.example.com/fullchain.pem"
    chmod 000 "${LETSENCRYPT_LIVE_DIR}"
    mock_sudo_deny

    run _install_ssl
    chmod 755 "${LETSENCRYPT_LIVE_DIR}"

    assert_success
    [[ ! -e "${WORKDIR}/bootstrap.log" ]]
    assert_output --partial "estado desconhecido"
}

@test "_install_ssl: HOST_SSL=false nao emite certificado" {
    export HOST_SSL=false SSL_MODE=self-signed HOST_NGINX=false
    export DOMAIN_NAME="app.example.com"
    ssl_issue() { echo "ssl_issue:$1" >> "${WORKDIR}/issue.log"; }

    run _install_ssl
    assert_success
    [[ ! -e "${WORKDIR}/issue.log" ]]
}

@test "_install_nginx: MOODLE_SSL=false com HOST_SSL=true e SSL_MODE=self-signed NAO usa o vhost HTTP-only" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed MOODLE_SSL=false
    export DOMAIN_NAME="app.example.com"
    export COMPOSE_PROJECT_NAME="app"

    echo "VHOST-HTTPS-FINAL" > ./nginx/site.conf
    echo "VHOST-HTTP-ONLY {{DOMAIN_NAME}}" > ./nginx/site-nossl.conf.template

    run _install_nginx
    assert_success

    grep -q "VHOST-HTTPS-FINAL" ./nginx/site.conf
    grep -q "VHOST-HTTPS-FINAL" "${NGINX_VHOSTS_DIR}/app.conf"
    run ! grep -q "VHOST-HTTP-ONLY" "${NGINX_VHOSTS_DIR}/app.conf"
}

# ============================================================
# _install_post_hook — erro do hook interrompe o install
# ============================================================

@test "_install_post_hook: hook que sai com 1 -> rc 1, erro com o rc e sem mensagem de sucesso" {
    mkdir -p scripts
    printf '#!/bin/bash\necho hook-rodou > hook.ran\nexit 1\n' > scripts/hook.sh
    export HOOK_POST_INSTALL="hook.sh"

    run _install_post_hook
    assert_failure
    assert_output --partial "Hook post-install falhou (rc=1)"
    refute_output --partial "Hook post-install executado"
    [[ -s hook.ran ]]
}

@test "_install_post_hook: hook que sai com 0 -> rc 0" {
    mkdir -p scripts
    printf '#!/bin/bash\necho hook-rodou > hook.ran\nexit 0\n' > scripts/hook.sh
    export HOOK_POST_INSTALL="hook.sh"

    run _install_post_hook
    assert_success
    assert_output --partial "Hook post-install executado"
    [[ -s hook.ran ]]
}

@test "_install_post_hook: hook ausente -> rc 0 com aviso (nao interrompe)" {
    export HOOK_POST_INSTALL="nao-existe.sh"

    run _install_post_hook
    assert_success
    assert_output --partial "Hook post-install nao encontrado"
}

# ============================================================
# _install_cron — falha do cron_install propaga
# ============================================================

@test "_install_cron: cron_install falhando -> rc 1" {
    export HOST_CRON=true
    cron_install() { return 1; }
    run _install_cron
    assert_failure
}

# ============================================================
# cmd_install — falha de cron/hook interrompe e NAO grava .cctl-instance
# ============================================================

_stub_install_steps_after_preflight() {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }
    compose_pull() { return 0; }
    _install_build_if_needed() { :; }
    compose_up() { :; }
    _install_ssl() { :; }
    _install_nginx() { return 0; }
}

@test "cmd_install: hook post-install falhando -> rc != 0 e .cctl-instance NAO e gravado" {
    _stub_install_steps_after_preflight
    mkdir -p scripts
    printf '#!/bin/bash\nexit 1\n' > scripts/hook.sh
    export HOOK_POST_INSTALL="hook.sh" HOST_CRON=false

    run cmd_install < /dev/null
    assert_failure
    assert_output --partial "Hook post-install falhou"
    [[ ! -e ./.cctl-instance ]]
    _assert_install_failed_step hook
}

@test "cmd_install: cron falhando -> rc != 0, hook NAO roda e .cctl-instance NAO e gravado" {
    _stub_install_steps_after_preflight
    mkdir -p scripts
    printf '#!/bin/bash\necho rodou > hook.ran\n' > scripts/hook.sh
    export HOOK_POST_INSTALL="hook.sh" HOST_CRON=true
    cron_install() { return 1; }

    run cmd_install < /dev/null
    assert_failure
    [[ ! -e ./.cctl-instance ]]
    [[ ! -e hook.ran ]]
    _assert_install_failed_step cron
}

@test "cmd_install: cron e hook ok -> rc 0 e .cctl-instance gravado (controle)" {
    _stub_install_steps_after_preflight
    mkdir -p scripts
    printf '#!/bin/bash\nexit 0\n' > scripts/hook.sh
    export HOOK_POST_INSTALL="hook.sh" HOST_CRON=true
    export PROJECT_TYPE=x CLIENT_NAME=c DOMAIN_NAME=app.example.com COMPOSE_PROJECT_NAME=app CCTL_VERSION=0
    cron_install() { return 0; }

    run cmd_install < /dev/null
    assert_success
    [[ -e ./.cctl-instance ]]
}

_assert_install_failed_step() {
    [[ -s ./.cctl-install-incomplete ]]
    (
        unset STARTED_AT LAST_STEP FAILED_STEP
        source ./.cctl-install-incomplete
        [[ -n ${STARTED_AT:-} && ${LAST_STEP:-} == "$1" && ${FAILED_STEP:-} == "$1" ]]
    )
}

@test "cmd_install: marcador existe antes da rede e some apos gravar a instancia" {
    _stub_install_steps_after_preflight
    export PROJECT_TYPE=x CLIENT_NAME=c DOMAIN_NAME=app.example.com COMPOSE_PROJECT_NAME=app CCTL_VERSION=0
    _install_ensure_network() { cp ./.cctl-install-incomplete rede.marker; }

    run cmd_install < /dev/null
    assert_success
    [[ -s rede.marker && -s ./.cctl-instance && ! -e ./.cctl-install-incomplete ]]
    (
        unset STARTED_AT CCTL_VERSION LAST_STEP FAILED_STEP
        source ./rede.marker
        [[ -n ${STARTED_AT:-} && ${CCTL_VERSION:-} == 0 && ${LAST_STEP:-} == rede && -z ${FAILED_STEP:-} ]]
    )
}

@test "cmd_install: marcador que nao pode ser gravado impede a rede" {
    _stub_install_steps_after_preflight
    export CCTL_VERSION=0
    mkdir ./.cctl-install-incomplete
    _install_ensure_network() { touch rede.flag; return 1; }

    run cmd_install < /dev/null
    assert_failure 1
    assert_output --partial "Nao foi possivel gravar o marcador"
    [[ ! -e rede.flag && ! -e ./.cctl-instance ]]
}

@test "cmd_install: falha nginx registra nginx como etapa que falhou" {
    _stub_install_steps_after_preflight
    export HOST_NGINX=true CCTL_VERSION=0
    _install_nginx() { return 1; }

    run cmd_install < /dev/null
    assert_failure 1
    [[ ! -e ./.cctl-instance ]]
    _assert_install_failed_step nginx
}

@test "cmd_install: errexit no compose up grava a etapa e preserva o rc" {
    touch project.conf
    export CCTL_VERSION=0
    run bash -euo pipefail -c '
        source "${CCTL_ROOT}/lib/colors.sh"
        source "${CCTL_ROOT}/lib/log.sh"
        source "${CCTL_ROOT}/commands/install.sh"
        passwords_generate_all() { :; }
        validate_preflight_install() { :; }
        _install_ensure_network() { :; }
        _install_set_ssl_paths() { :; }
        env_render_all_templates() { :; }
        env_load() { :; }
        compose_pull() { :; }
        _install_build_if_needed() { :; }
        compose_up() { return 47; }
        cmd_install
    '
    assert_failure 47
    [[ ! -e ./.cctl-instance ]]
    _assert_install_failed_step up
}

@test "cmd_install: rc original sobrevive a falha ao gravar o diagnostico no trap (A-1)" {
    touch project.conf
    export CCTL_VERSION=0
    run bash -euo pipefail -c '
        source "${CCTL_ROOT}/lib/colors.sh"
        source "${CCTL_ROOT}/lib/log.sh"
        source "${CCTL_ROOT}/commands/install.sh"
        passwords_generate_all() { :; }
        validate_preflight_install() { :; }
        _install_ensure_network() { :; }
        _install_set_ssl_paths() { :; }
        env_render_all_templates() { :; }
        env_load() { :; }
        compose_pull() { :; }
        _install_build_if_needed() { :; }
        # A gravacao normal da etapa funciona; so a do trap (com FAILED_STEP) falha.
        _install_write_progress() { [[ -z "${3:-}" ]] || return 1; printf "LAST_STEP=%s\n" "$2" > ./.cctl-install-incomplete; }
        compose_up() { return 47; }
        cmd_install
    '
    assert_failure 47
    [[ ! -e ./.cctl-instance ]]
    grep -qx 'LAST_STEP=up' ./.cctl-install-incomplete
}

@test "cmd_install: falha ao publicar a instancia registra a etapa instancia (A-2)" {
    _stub_install_steps_after_preflight
    export CCTL_VERSION=0
    _install_write_instance_file() { return 1; }

    run cmd_install < /dev/null
    assert_failure 1
    [[ ! -e ./.cctl-instance ]]
    _assert_install_failed_step instancia
}

@test "cmd_install: retomada roda todas as etapas e conclui a instalacao" {
    _stub_install_steps_after_preflight
    export PROJECT_TYPE=x CLIENT_NAME=c DOMAIN_NAME=app.example.com COMPOSE_PROJECT_NAME=app CCTL_VERSION=0
    inventory_mark_prepared app x c app.example.com "$PWD"
    printf 'STARTED_AT="inicio-original"\nCCTL_VERSION="0"\nLAST_STEP="cron"\nFAILED_STEP="cron"\n' > ./.cctl-install-incomplete
    passwords_generate_all() { echo senhas >> fluxo; }
    validate_preflight_install() { echo preflight >> fluxo; }
    _install_ensure_network() { echo rede >> fluxo; cp ./.cctl-install-incomplete rede.marker; }
    env_render_all_templates() { echo templates >> fluxo; }
    env_load() { echo env >> fluxo; }
    compose_pull() { echo pull >> fluxo; }
    _install_build_if_needed() { echo build >> fluxo; }
    compose_up() { echo up >> fluxo; }
    _install_ssl() { echo ssl >> fluxo; }
    _install_nginx() { echo nginx >> fluxo; }
    _install_cron() { echo cron >> fluxo; }
    _install_post_hook() { echo hook >> fluxo; }

    run cmd_install < /dev/null
    assert_success
    assert_output --partial "Retomando instalacao incompleta (etapa que falhou: cron)"
    [[ -s ./.cctl-instance && ! -e ./.cctl-install-incomplete ]]
    [[ "$(<fluxo)" == $'senhas\npreflight\nrede\ntemplates\nenv\npull\nbuild\nup\nssl\nnginx\ncron\nhook' ]]
    (
        unset STARTED_AT
        source ./rede.marker
        [[ "${STARTED_AT:-}" == inicio-original ]]
    )
    inventory_read app
    [[ "${INV_STATUS}" == installed ]]
}

# ============================================================
# Alvo do vhost: <container>.<rede> (render, publicacao e conferencia)
# ============================================================

# Vhost minimo com um alvo, no formato dos templates.
_write_site_conf_target() {
    printf 'server {\n\tlocation / {\n\t\tset $target %s;\n\t\tproxy_pass https://$target;\n\t}\n}\n' "$1" > ./nginx/site.conf
}

@test "render dos vhosts dos templates: o alvo sai <projeto>-<servico>.<rede> (moodle ssl, moodle nossl, dspace)" {
    cat > .env <<'EOF'
COMPOSE_PROJECT_NAME=acme
CCTL_PROJECT_NETWORK=acme_net
DOMAIN_NAME=acme.example.com
SSL_CERT_PATH=/c.pem
SSL_KEY_PATH=/k.pem
EOF
    unset ENV_FILE
    export COMPOSE_PROJECT_NAME="acme"
    env_render_template "${CCTL_ROOT}/templates/moodle/nginx/site.conf.template" out-moodle.conf
    env_render_template "${CCTL_ROOT}/templates/moodle/nginx/site-nossl.conf.template" out-nossl.conf
    env_render_template "${CCTL_ROOT}/templates/dspace/nginx/site.conf.template" out-dspace.conf

    grep -q 'set \$target acme-moodle-app.acme_net:443;' out-moodle.conf
    grep -q 'set \$target acme-moodle-app.acme_net:80;' out-nossl.conf
    grep -q 'set \$target acme-dspace.acme_net:8080;' out-dspace.conf
    grep -q 'set \$target acme-dspace-angular.acme_net:4000;' out-dspace.conf

    # nenhum alvo curto sobra e o validador de publicacao aceita os tres
    run grep -E 'set \$target [a-z-]+:' out-moodle.conf out-nossl.conf out-dspace.conf
    assert_failure
    run vhost_validate_targets out-moodle.conf acme_net
    assert_success
    run vhost_validate_targets out-dspace.conf acme_net
    assert_success
}

@test "a rede gravada no .env pelo passo da rede ja vale no render do vhost (ordem do install)" {
    export COMPOSE_PROJECT_NAME="acme" DOMAIN_NAME="acme.example.com"
    unset ENV_FILE CCTL_PROJECT_NETWORK COMPOSE_PROJECT_SUBNET
    printf 'COMPOSE_PROJECT_NAME=acme\nCCTL_PROJECT_NETWORK=\nCOMPOSE_PROJECT_SUBNET=\n' > .env
    mock_docker_netsim "${WORKDIR}/docker_calls.log"

    network_provision_for_install < /dev/null
    env_render_template "${CCTL_ROOT}/templates/moodle/nginx/site-nossl.conf.template" out.conf
    grep -q 'set \$target acme-moodle-app.acme_net:80;' out.conf
}

@test "cmd_install: o passo da rede roda ANTES de renderizar os templates" {
    _stub_install_steps_before_preflight
    core_sudo_check() { return 0; }
    _install_ensure_network() { echo "rede" >> "${WORKDIR}/ordem.log"; return 0; }
    env_render_all_templates() { echo "render" >> "${WORKDIR}/ordem.log"; }

    run cmd_install < /dev/null
    [[ "$(head -n2 "${WORKDIR}/ordem.log")" == $'rede\nrender' ]]
}

@test "_install_nginx: CCTL_PROJECT_NETWORK vazio com vhost que tem alvo -> falha e o vhost NAO e publicado" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app"
    unset CCTL_PROJECT_NETWORK
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    _write_site_conf_target "app-moodle-app.:443"

    run _install_nginx
    assert_failure
    assert_output --partial "CCTL_PROJECT_NETWORK esta vazio"
    [[ ! -e "${NGINX_VHOSTS_DIR}/app.conf" ]]
    run ! grep -q "nginx -t" "${WORKDIR}/docker_calls.log"
}

@test "_install_nginx: alvo com nome curto -> falha e o vhost NAO e publicado" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    _write_site_conf_target "moodle-app:443"

    run _install_nginx
    assert_failure
    assert_output --partial "nao esta no formato"
    [[ ! -e "${NGINX_VHOSTS_DIR}/app.conf" ]]
}

@test "_install_nginx: alvo resolve para o container deste projeto -> publica e passa na conferencia" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"
    netsim_add_container "app-moodle-app" "app_net" "10.240.0.5"
    _write_site_conf_target "app-moodle-app.app_net:443"

    run _install_nginx
    assert_success
    grep -q 'set \$target app-moodle-app.app_net:443;' "${NGINX_VHOSTS_DIR}/app.conf"
    grep -q "getent ahostsv4 app-moodle-app.app_net" "${WORKDIR}/docker_calls.log"
}

@test "_install_nginx: alvo resolve para OUTRO IP -> rc 1 com a causa (o install falha)" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"
    netsim_add_container "app-moodle-app" "app_net" "10.240.0.5"
    netsim_resolve_override "app-moodle-app.app_net" "10.240.7.7"
    _write_site_conf_target "app-moodle-app.app_net:443"

    run _install_nginx
    assert_failure
    assert_output --partial "resolve para 10.240.7.7"
    assert_output --partial "10.240.0.5"
}

@test "_install_nginx: alvo nao resolve -> rc 1" {
    export HOST_NGINX=true HOST_SSL=true SSL_MODE=self-signed
    export DOMAIN_NAME="app.example.com" COMPOSE_PROJECT_NAME="app" CCTL_PROJECT_NETWORK="app_net"
    mock_docker_netsim "${WORKDIR}/docker_calls.log"
    netsim_add_network "app_net" "app" "10.240.0.0/24" "app.example.com"
    netsim_add_container "app-moodle-app" "app_net" "10.240.0.5"
    netsim_resolve_override "app-moodle-app.app_net" "none"
    _write_site_conf_target "app-moodle-app.app_net:443"

    run _install_nginx
    assert_failure
    assert_output --partial "NAO resolve"
}
