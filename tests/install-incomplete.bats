#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
    load 'helpers/common'
    load_bats_libs
    setup_mock_bin
    source_lib colors.sh log.sh core.sh inventory.sh
    WORKDIR="${BATS_TEST_TMPDIR}"
    export CCTL_BASE_DIR="${WORKDIR}/host"
    export CCTL_INVENTORY_DIR="${CCTL_BASE_DIR}/inventory"
    export CRON_DIR="${CCTL_BASE_DIR}/cron" LOGROTATE_DIR="${CCTL_BASE_DIR}/logrotate"
    export NGINX_VHOSTS_DIR="${CCTL_BASE_DIR}/vhosts"
    INSTANCE_DIR="${WORKDIR}/projeto"
    mkdir -p "${INSTANCE_DIR}/cron" "${CRON_DIR}" "${LOGROTATE_DIR}" "${NGINX_VHOSTS_DIR}"
    cd "${INSTANCE_DIR}"
    printf 'PROJECT_TYPE=moodle\nCLIENT_NAME=app\nDOMAIN_NAME=app.example.com\n' > project.conf
    printf 'COMPOSE_PROJECT_NAME=app\n' > .env
    printf 'STARTED_AT="2026-11-14T08:00:00+00:00"\nCCTL_VERSION="0"\nLAST_STEP="nginx"\nFAILED_STEP="cron"\n' > .cctl-install-incomplete
    touch cron/backup.cron "${CRON_DIR}/backup-app" "${LOGROTATE_DIR}/rotate-apache-logs-app"
    inventory_mark_prepared app moodle app app.example.com "${INSTANCE_DIR}"
    mock_sudo_passthrough
    mock_cmd docker 'if [[ "$1" == compose && "$*" == *" -p app ps "* ]]; then echo mock-container-app; fi; exit 0'
}

teardown() { teardown_mock_bin; }

@test "contexto: instance prevalece sobre marcador de install" {
    touch .cctl-instance
    core_detect_context
    [[ "${CCTL_CONTEXT}" == instance ]]
}

@test "contexto: project.conf e marcador definem incomplete" {
    core_detect_context
    [[ "${CCTL_CONTEXT}" == incomplete ]]
}

@test "contexto: project.conf sem marcador continua project" {
    rm -f ./.cctl-install-incomplete
    core_detect_context
    [[ "${CCTL_CONTEXT}" == project ]]
}

@test "contexto: sem projeto nem instancia continua template ou unknown" {
    cd "${WORKDIR}"
    core_detect_context
    [[ "${CCTL_CONTEXT}" == template ]]
    CCTL_ROOT="${WORKDIR}"
    core_detect_context
    [[ "${CCTL_CONTEXT}" == unknown ]]
}

@test "contexto incomplete: permite apenas comandos de diagnostico, retomada e limpeza" {
    core_detect_context
    for cmd in install status ps logs down destroy clear-all help paths list; do
        run core_check_command_context "$cmd"
        assert_success
    done
    for cmd in up rollout proxy ssl init restart; do
        run core_check_command_context "$cmd"
        assert_failure 1
        assert_output --partial 'Instalacao incompleta (etapa cron) — conclua com cctl install ou desfaca com cctl destroy'
    done
}

@test "status em incomplete: mostra etapa, inicio e containers sem .cctl-instance" {
    run "${CCTL_ROOT}/cctl" status
    assert_success
    assert_output --partial 'Instalacao incompleta — etapa: cron, iniciada em: 2026-11-14T08:00:00+00:00'
    assert_output --partial 'mock-container-app'
    [[ ! -e ./.cctl-instance ]]
}

@test "destroy em incomplete: teardown completo remove diretorio e inventario" {
    run "${CCTL_ROOT}/cctl" destroy <<< app
    assert_success
    [[ ! -e "${INSTANCE_DIR}" && ! -e "${CCTL_INVENTORY_DIR}/app.tsv" ]]
    [[ ! -e "${CRON_DIR}/backup-app" && ! -e "${LOGROTATE_DIR}/rotate-apache-logs-app" ]]
}

_fail_volume_list() {
    mock_cmd docker 'if [[ "$1 $2" == "volume ls" ]]; then exit 1; fi; exit 0'
}

@test "destroy em incomplete: teardown que aborta preserva marcador e inventario" {
    _fail_volume_list
    run "${CCTL_ROOT}/cctl" destroy <<< app
    assert_failure 1
    assert_output --partial 'Destroy interrompido: o teardown nao terminou'
    [[ -s ./.cctl-install-incomplete && -s "${CCTL_INVENTORY_DIR}/app.tsv" ]]
}

@test "clear-all em incomplete: teardown completo volta a project e mantem inventario" {
    run "${CCTL_ROOT}/cctl" clear-all <<< app
    assert_success
    [[ ! -e ./.cctl-install-incomplete && ! -e "${CRON_DIR}/backup-app" ]]
    [[ ! -e "${LOGROTATE_DIR}/rotate-apache-logs-app" ]]
    core_detect_context
    [[ "${CCTL_CONTEXT}" == project ]]
    inventory_read app
    [[ "${INV_STATUS}" == prepared ]]
}

@test "clear-all em incomplete: teardown que aborta preserva marcador" {
    _fail_volume_list
    run "${CCTL_ROOT}/cctl" clear-all <<< app
    assert_failure 1
    assert_output --partial 'nao foi removido completamente'
    [[ -s ./.cctl-install-incomplete && -s "${CCTL_INVENTORY_DIR}/app.tsv" ]]
}
