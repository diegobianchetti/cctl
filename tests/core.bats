#!/usr/bin/env bats
# tests/core.bats — testes para lib/core.sh (deteccao de contexto, dispatch, manifest)

setup() {
    load 'helpers/common'
    load_bats_libs
    source_lib colors.sh log.sh core.sh

    WORKDIR="$(make_tmp_workdir)"
    cd "${WORKDIR}" || return 1
}

teardown() {
    [[ -n "${WORKDIR:-}" && -d "${WORKDIR}" ]] && rm -rf "${WORKDIR}"
    true
}

# --- core_detect_context -------------------------------------------------

@test "core_detect_context: instance quando .cctl-instance existe" {
    touch .cctl-instance
    core_detect_context
    assert_equal "${CCTL_CONTEXT}" "instance"
    assert_equal "${CCTL_INSTANCE_DIR}" "${WORKDIR}"
}

@test "core_detect_context: project quando so project.conf existe" {
    touch project.conf
    core_detect_context
    assert_equal "${CCTL_CONTEXT}" "project"
}

@test "core_detect_context: instance tem prioridade sobre project" {
    touch project.conf .cctl-instance
    core_detect_context
    assert_equal "${CCTL_CONTEXT}" "instance"
}

@test "core_detect_context: template quando CCTL_ROOT/templates existe e nada mais" {
    export CCTL_ROOT="${WORKDIR}/fakeroot"
    mkdir -p "${CCTL_ROOT}/templates"
    core_detect_context
    assert_equal "${CCTL_CONTEXT}" "template"
}

@test "core_detect_context: unknown fora de qualquer contexto valido" {
    export CCTL_ROOT="${WORKDIR}/fakeroot-sem-templates"
    mkdir -p "${CCTL_ROOT}"
    core_detect_context
    assert_equal "${CCTL_CONTEXT}" "unknown"
}

# --- core_check_command_context ------------------------------------------

@test "core_check_command_context: instance permite qualquer comando" {
    CCTL_CONTEXT="instance"
    run core_check_command_context "backup"
    assert_success
}

@test "core_check_command_context: template so permite init e help" {
    CCTL_CONTEXT="template"
    run core_check_command_context "init"
    assert_success
    run core_check_command_context "up"
    assert_failure
}

@test "core_check_command_context: paths permitido em contexto template" {
    CCTL_CONTEXT="template"
    run core_check_command_context "paths"
    assert_success
}

@test "core_check_command_context: list permitido em contexto template (F2.4 — le so o inventario)" {
    CCTL_CONTEXT="template"
    run core_check_command_context "list"
    assert_success
}

@test "core_check_command_context: project so permite install e help" {
    CCTL_CONTEXT="project"
    run core_check_command_context "install"
    assert_success
    run core_check_command_context "backup"
    assert_failure
}

@test "core_check_command_context: paths permitido em contexto project" {
    CCTL_CONTEXT="project"
    run core_check_command_context "paths"
    assert_success
}

@test "core_check_command_context: list permitido em contexto project (F2.4 — le so o inventario)" {
    CCTL_CONTEXT="project"
    run core_check_command_context "list"
    assert_success
}

@test "core_check_command_context: unknown so permite init e help" {
    CCTL_CONTEXT="unknown"
    run core_check_command_context "help"
    assert_success
    run core_check_command_context "backup"
    assert_failure
}

@test "core_check_command_context: paths permitido em contexto unknown" {
    CCTL_CONTEXT="unknown"
    run core_check_command_context "paths"
    assert_success
}

@test "core_check_command_context: list permitido em contexto unknown (F2.4 — le so o inventario)" {
    CCTL_CONTEXT="unknown"
    run core_check_command_context "list"
    assert_success
}

# --- core_load_manifest ---------------------------------------------------

@test "core_load_manifest: carrega project.conf quando contexto e instance" {
    cat > project.conf <<'EOF'
PROJECT_TYPE="moodle"
COMPOSE_PROJECT_NAME="moodle-acme"
EOF
    CCTL_CONTEXT="instance"
    core_load_manifest
    assert_equal "${PROJECT_TYPE}" "moodle"
    assert_equal "${COMPOSE_PROJECT_NAME}" "moodle-acme"
}

@test "core_load_manifest: nao carrega nada quando contexto e template" {
    cat > project.conf <<'EOF'
PROJECT_TYPE="moodle"
EOF
    CCTL_CONTEXT="template"
    unset PROJECT_TYPE
    core_load_manifest
    assert_equal "${PROJECT_TYPE:-}" ""
}

# --- core_parse_global_args ------------------------------------------------

@test "core_parse_global_args: sem argumentos usa 'help' como comando" {
    core_parse_global_args
    assert_equal "${CCTL_COMMAND}" "help"
}

@test "core_parse_global_args: primeiro argumento nao-flag vira o subcomando" {
    core_parse_global_args up --foo bar
    assert_equal "${CCTL_COMMAND}" "up"
    assert_equal "${CCTL_ARGS[0]}" "--foo"
    assert_equal "${CCTL_ARGS[1]}" "bar"
}

@test "core_parse_global_args: --help forca comando help" {
    core_parse_global_args --help
    assert_equal "${CCTL_COMMAND}" "help"
}

# --- core_priv_run -------------------------------------------------------

@test "core_priv_run ln: pai gravavel cria symlink sem sudo" {
    setup_mock_bin
    mock_sudo_deny "${WORKDIR}/sudo.log"
    touch "${WORKDIR}/alvo"
    run core_priv_run ln -sfn -- "${WORKDIR}/alvo" "${WORKDIR}/link"
    assert_success
    assert_equal "$(readlink "${WORKDIR}/link")" "${WORKDIR}/alvo"
    [[ ! -s "${WORKDIR}/sudo.log" ]]
    teardown_mock_bin
}

@test "core_priv_run ln: pai nao gravavel escala para sudo" {
    [[ "${EUID}" -eq 0 ]] && skip "Executando como root"
    setup_mock_bin
    mock_sudo_deny "${WORKDIR}/sudo.log"
    mkdir -m 555 "${WORKDIR}/protegido"
    touch "${WORKDIR}/alvo"
    _core_stdin_is_tty() { return 1; }
    run core_priv_run ln -sfn -- "${WORKDIR}/alvo" "${WORKDIR}/protegido/link"
    assert_failure 1
    run cat "${WORKDIR}/sudo.log"
    assert_output "sudo-called: -n ln -sfn -- ${WORKDIR}/alvo ${WORKDIR}/protegido/link"
    [[ ! -L "${WORKDIR}/protegido/link" ]]
    teardown_mock_bin
}

# --- core_sudo_check -----------------------------------------------------

@test "core_sudo_check: sem terminal usa 'sudo -n true' (nunca pede senha) e propaga sucesso" {
    setup_mock_bin
    mock_sudo_passthrough "${BATS_TEST_TMPDIR}/sudo.log"
    run core_sudo_check < /dev/null
    assert_success
    run cat "${BATS_TEST_TMPDIR}/sudo.log"
    assert_output "sudo-called: -n true"
    teardown_mock_bin
}

@test "core_sudo_check: sem terminal e sudo exigindo senha -> rc != 0" {
    setup_mock_bin
    mock_sudo_deny "${BATS_TEST_TMPDIR}/sudo.log"
    run core_sudo_check < /dev/null
    assert_failure
    run cat "${BATS_TEST_TMPDIR}/sudo.log"
    assert_output "sudo-called: -n true"
    teardown_mock_bin
}

@test "core_sudo_check: como root (EUID 0 real, via user namespace) retorna 0 sem chamar sudo" {
    command -v unshare >/dev/null || skip "unshare indisponivel"
    unshare -Ur true 2>/dev/null || skip "user namespace nao permitido neste host"
    setup_mock_bin
    mock_sudo_deny "${BATS_TEST_TMPDIR}/sudo.log"
    run unshare -Ur bash -c 'source "$1/lib/core.sh"; core_sudo_check' _ "${CCTL_ROOT}" < /dev/null
    assert_success
    [[ ! -s "${BATS_TEST_TMPDIR}/sudo.log" ]]
    teardown_mock_bin
}

@test "core_load_manifest: project.conf antigo com SUBNET_RANGE/SUBNET_PREFIX_LEN -> aviso de que agora quem manda e o cctl.conf" {
    export CCTL_CONTEXT="project"
    export CCTL_NETWORK_RANGE="10.240.0.0/16" CCTL_NETWORK_PREFIX="24"
    cat > project.conf <<'EOF'
PROJECT_TYPE="moodle"
SUBNET_RANGE="172.32.0.0/16"
SUBNET_PREFIX_LEN=24
EOF
    run core_load_manifest
    assert_success
    assert_output --partial "SUBNET_RANGE/SUBNET_PREFIX_LEN"
    assert_output --partial "ignorado"
    assert_output --partial "CCTL_NETWORK_RANGE=10.240.0.0/16"
}

@test "core_load_manifest: project.conf sem SUBNET_RANGE nao avisa nada sobre rede" {
    export CCTL_CONTEXT="project"
    unset SUBNET_RANGE SUBNET_PREFIX_LEN
    echo 'PROJECT_TYPE="moodle"' > project.conf
    run core_load_manifest
    assert_success
    refute_output --partial "SUBNET_RANGE"
}
