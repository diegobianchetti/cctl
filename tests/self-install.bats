#!/usr/bin/env bats

setup() {
    load 'helpers/common'
    load_bats_libs
    source_lib colors.sh log.sh core.sh
    core_priv_run() {
        printf '%s\n' "$*" >> "${PRIV_LOG}"
        "$@"
    }
    REPO_ROOT="${CCTL_ROOT}"
    source "${REPO_ROOT}/cctl.conf"

    CCTL_ROOT="${BATS_TEST_TMPDIR}/clone"
    CCTL_BIN_LINK="${BATS_TEST_TMPDIR}/bin/cctl"
    CCTL_COMPLETION_LINK="${BATS_TEST_TMPDIR}/bash_completion.d/cctl"
    CCTL_BASH_COMPLETION_FILE="${BATS_TEST_TMPDIR}/bash_completion"
    PRIV_LOG="${BATS_TEST_TMPDIR}/priv.log"
    mkdir -p "${CCTL_ROOT}" "${BATS_TEST_TMPDIR}/bin"
    cp "${REPO_ROOT}/cctl" "${REPO_ROOT}/cctl-completion.bash" "${CCTL_ROOT}/"
    touch "${CCTL_BASH_COMPLETION_FILE}"

    mkdir "${CCTL_ROOT}/commands"
    ln -s "${REPO_ROOT}/commands/self-install.sh" "${CCTL_ROOT}/commands/"
    cd "${BATS_TEST_TMPDIR}" || return 1
}

# Isola a busca real via PATH; so readlink e os candidatos do teste ficam visiveis.
path_hint() {
    local path_bin="${BATS_TEST_TMPDIR}/bin"
    ln -s "$(command -v readlink)" "${path_bin}/readlink"
    # Injeta o resultado do predicado de TTY (0 = terminal).
    _core_stderr_is_tty() { return "${TTY_RC:-0}"; }
    PATH="${path_bin}" core_path_hint_needed "${CCTL_ROOT}/cctl" "$1"
}

@test "self-install: instala os dois symlinks via core_priv_run" {
    run core_dispatch self-install
    assert_success
    assert_equal "$(readlink "${CCTL_BIN_LINK}")" "${CCTL_ROOT}/cctl"
    assert_equal "$(readlink "${CCTL_COMPLETION_LINK}")" "${CCTL_ROOT}/cctl-completion.bash"
    run cat "${PRIV_LOG}"
    assert_output --partial "mkdir -p"
    assert_output --partial "ln -sfn"
    assert_output --partial "${CCTL_BIN_LINK}"
    assert_output --partial "${CCTL_COMPLETION_LINK}"
}

@test "self-install: segunda execucao e idempotente sem escrita privilegiada" {
    run core_dispatch self-install
    assert_success
    : > "${PRIV_LOG}"
    run core_dispatch self-install
    assert_success
    assert_output --partial "ja instalado"
    [[ ! -s "${PRIV_LOG}" ]]
    assert_equal "$(readlink "${CCTL_BIN_LINK}")" "${CCTL_ROOT}/cctl"
    assert_equal "$(readlink "${CCTL_COMPLETION_LINK}")" "${CCTL_ROOT}/cctl-completion.bash"
}

@test "self-install: recusa arquivo comum e preserva o conteudo" {
    printf 'original\n' > "${CCTL_BIN_LINK}"
    run core_dispatch self-install
    assert_failure 1
    assert_output --partial "${CCTL_BIN_LINK}"
    assert_output --partial "existe"
    [[ ! -L "${CCTL_BIN_LINK}" && ! -s "${PRIV_LOG}" ]]
    run cat "${CCTL_BIN_LINK}"
    assert_output "original"
}

@test "self-install: --force substitui arquivo comum" {
    printf 'original\n' > "${CCTL_BIN_LINK}"
    run core_dispatch self-install --force
    assert_success
    assert_equal "$(readlink "${CCTL_BIN_LINK}")" "${CCTL_ROOT}/cctl"
}

@test "self-install: recusa link para outro clone e mostra seu alvo" {
    local outro="${BATS_TEST_TMPDIR}/outro-clone/cctl-completion.bash"
    mkdir -p "${BATS_TEST_TMPDIR}/outro-clone" "${BATS_TEST_TMPDIR}/bash_completion.d"
    touch "${outro}"
    ln -s "${outro}" "${CCTL_COMPLETION_LINK}"
    run core_dispatch self-install
    assert_failure 1
    assert_output --partial "${CCTL_COMPLETION_LINK}"
    assert_output --partial "${outro}"
    assert_equal "$(readlink "${CCTL_COMPLETION_LINK}")" "${outro}"
    [[ ! -L "${CCTL_BIN_LINK}" && ! -s "${PRIV_LOG}" ]]
}

@test "self-install: --uninstall remove o link local e preserva o alheio" {
    local outro="${BATS_TEST_TMPDIR}/outro-clone/cctl-completion.bash"
    mkdir -p "${BATS_TEST_TMPDIR}/bash_completion.d"
    ln -s "${CCTL_ROOT}/cctl" "${CCTL_BIN_LINK}"
    ln -s "${outro}" "${CCTL_COMPLETION_LINK}"
    run core_dispatch self-install --uninstall
    assert_success
    assert_output --partial "${CCTL_COMPLETION_LINK}"
    [[ ! -e "${CCTL_BIN_LINK}" && ! -L "${CCTL_BIN_LINK}" ]]
    assert_equal "$(readlink "${CCTL_COMPLETION_LINK}")" "${outro}"
    : > "${PRIV_LOG}"
    run core_dispatch self-install --uninstall
    assert_success
    [[ ! -s "${PRIV_LOG}" ]]
    assert_equal "$(readlink "${CCTL_COMPLETION_LINK}")" "${outro}"
}

@test "self-install: avisa se bash-completion estiver ausente" {
    CCTL_BASH_COMPLETION_FILE="${BATS_TEST_TMPDIR}/ausente"
    run core_dispatch self-install
    assert_success
    assert_output --partial "sudo apt-get install bash-completion"
    assert_output --partial "shells novos"
}

@test "self-install: permitido em todos os contextos" {
    local ctx
    for ctx in template project incomplete instance unknown; do
        CCTL_CONTEXT="${ctx}"
        run core_check_command_context self-install
        assert_success
    done
}

@test "self-install: ajuda e completion incluem o comando e as flags" {
    local flag
    run "${REPO_ROOT}/cctl" help
    assert_success
    assert_output --partial 'self-install'
    for flag in --force --uninstall --help; do
        assert_output --partial "${flag}"
    done
    run core_dispatch self-install --help
    assert_success
    for flag in --force --uninstall --help; do
        assert_output --partial "${flag}"
    done
    [[ ! -s "${PRIV_LOG}" ]]
    source "${REPO_ROOT}/cctl-completion.bash"
    COMP_WORDS=(cctl self-)
    COMP_CWORD=1
    _cctl_completions
    assert_equal "${COMPREPLY[*]}" 'self-install'
    for flag in --force --uninstall --help; do
        COMP_WORDS=(cctl self-install "${flag}")
        COMP_CWORD=2
        _cctl_completions
        assert_equal "${COMPREPLY[*]}" "${flag}"
    done
}

@test "core_path_hint_needed: mesmo clone no PATH dispensa dica" {
    ln -s "${CCTL_ROOT}/cctl" "${CCTL_BIN_LINK}"
    run path_hint paths
    assert_failure 1
}

@test "core_path_hint_needed: cctl ausente do PATH pede dica" {
    run path_hint paths
    assert_success
}

@test "core_path_hint_needed: outro clone no PATH pede dica" {
    cp "${REPO_ROOT}/cctl" "${CCTL_BIN_LINK}"
    run path_hint paths
    assert_success
}

@test "core_path_hint_needed: self-install dispensa dica" {
    run path_hint self-install
    assert_failure 1
}

@test "core_path_hint_needed: sem stderr TTY dispensa dica" {
    TTY_RC=1 run path_hint paths
    assert_failure 1
}

@test "core_path_hint_needed: help dispensa dica" {
    run path_hint help
    assert_failure 1
}

@test "core_completion_hint_needed: contexto template sem completion pede dica" {
    CCTL_CONTEXT=template
    unset CCTL_COMPLETION_LOADED
    run core_completion_hint_needed paths
    assert_success
}

@test "core_completion_hint_needed: self-install dispensa dica" {
    CCTL_CONTEXT=template
    unset CCTL_COMPLETION_LOADED
    run core_completion_hint_needed self-install
    assert_failure 1
}

@test "core_completion_hint_needed: completion carregada dispensa dica" {
    CCTL_CONTEXT=template
    CCTL_COMPLETION_LOADED=1
    run core_completion_hint_needed paths
    assert_failure 1
}

@test "core_completion_hint_needed: fora do contexto template dispensa dica" {
    unset CCTL_COMPLETION_LOADED
    CCTL_CONTEXT=instance
    run core_completion_hint_needed paths
    assert_failure 1
}

@test "cctl self-install no contexto template nao imprime a dica de autocomplete" {
    ln -s "${REPO_ROOT}/lib" "${CCTL_ROOT}/lib"
    ln -s "${REPO_ROOT}/templates" "${CCTL_ROOT}/templates"
    cp "${REPO_ROOT}/cctl.conf" "${CCTL_ROOT}/"
    ln -s "${REPO_ROOT}/commands/help.sh" "${CCTL_ROOT}/commands/"
    unset CCTL_COMPLETION_LOADED
    run env CCTL_BIN_LINK="${CCTL_BIN_LINK}" CCTL_COMPLETION_LINK="${CCTL_COMPLETION_LINK}" \
        CCTL_BASH_COMPLETION_FILE="${CCTL_BASH_COMPLETION_FILE}" \
        bash "${CCTL_ROOT}/cctl" self-install --help
    assert_success
    refute_output --partial "Autocomplete nao ativo"
    run bash "${CCTL_ROOT}/cctl" help
    assert_output --partial "Autocomplete nao ativo"
}
