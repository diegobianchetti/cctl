#!/bin/bash
# commands/self-install.sh — Instala o comando e o autocomplete no host

cmd_self-install() {
    local force=false uninstall=false
    while (( $# )); do
        case "$1" in
            --force) force=true ;;
            --uninstall) uninstall=true ;;
            --help|-h)
                echo 'Uso: cctl self-install [--force | --uninstall]'
                echo '  --force       Substitui arquivo ou link existente no destino'
                echo '  --uninstall   Remove apenas os links para este clone'
                echo '  --help, -h    Exibe esta ajuda'
                return 0
                ;;
            *)
                msg_error "Opcao desconhecida: $1. Use 'cctl self-install --help'."
                return 1
                ;;
        esac
        shift
    done

    local -a links=("${CCTL_BIN_LINK}" "${CCTL_COMPLETION_LINK}")
    local -a sources=("${CCTL_ROOT}/cctl" "${CCTL_ROOT}/cctl-completion.bash")
    local i link parent

    # Verifica os dois destinos antes de alterar qualquer um deles.
    if ! ${uninstall} && ! ${force}; then
        for i in "${!links[@]}"; do
            link="${links[i]}"
            if [[ -e "${link}" || -L "${link}" ]] && ! _self_install_link_matches "${link}" "${sources[i]}"; then
                msg_error "$(_self_install_describe "${link}") ja existe. Use --force para substituir."
                return 1
            fi
        done
    fi

    for i in "${!links[@]}"; do
        link="${links[i]}"
        if ${uninstall}; then
            if _self_install_link_matches "${link}" "${sources[i]}"; then
                core_priv_run rm -f -- "${link}" || return 1
                msg_success "Removido: ${link}"
            elif [[ -e "${link}" || -L "${link}" ]]; then
                msg_warn "$(_self_install_describe "${link}") nao pertence a este clone; mantido."
            else
                msg_info "Nao instalado: ${link}"
            fi
        elif _self_install_link_matches "${link}" "${sources[i]}"; then
            msg_info "${link}: ja instalado"
        else
            if [[ "${link}" == "${CCTL_COMPLETION_LINK}" ]]; then
                parent="$(dirname -- "${link}")"
                [[ -d "${parent}" ]] || core_priv_run mkdir -p -- "${parent}" || return 1
            fi
            # -T evita criar um link dentro do destino se ele for um diretorio.
            core_priv_run ln -sfnT -- "${sources[i]}" "${link}" || return 1
            msg_success "Instalado: ${link}"
        fi
    done

    if [[ ! -f "${CCTL_BASH_COMPLETION_FILE}" ]]; then
        msg_warn 'O autocomplete so carrega em shells novos com bash-completion. Instale com: sudo apt-get install bash-completion'
    fi
}

_self_install_link_matches() {
    local resolved
    [[ -L "$1" ]] || return 1
    resolved="$(readlink -f -- "$1")" || return 1
    [[ "${resolved}" == "$2" ]]
}

_self_install_describe() {
    local link="$1"
    if [[ -L "${link}" ]]; then
        printf 'Link %s -> %s' "${link}" "$(readlink -- "${link}")"
    elif [[ -d "${link}" ]]; then
        printf 'Diretorio %s' "${link}"
    else
        printf 'Arquivo %s' "${link}"
    fi
}
