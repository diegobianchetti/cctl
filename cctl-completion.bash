#!/bin/bash
# cctl-completion.bash — Autocomplete bash para o cctl
# shellcheck disable=SC2207  # COMPREPLY=( $(compgen -W ...) ) é o padrão idiomático de bash completion
#
# Instalacao global (com o pacote bash-completion): ./cctl self-install
# Alternativa (sessao atual ou no ~/.bashrc):
#   source /caminho/do/repo/cctl-completion.bash

_cctl_completions() {
    local cur prev
    cur="${COMP_WORDS[COMP_CWORD]}"
    prev="${COMP_WORDS[COMP_CWORD-1]}"

    # Todos os subcomandos
    local all_commands="init install self-install up down start stop restart ps logs status
                        network volumes config connect build update backup list
                        db-check-config db-update-config clear-volumes clear-all
                        destroy proxy ssl rollout paths help"

    # Opcoes globais
    local global_opts="--version --help --verbose -v -h"

    # Primeiro token apos cctl (ou ./cctl)
    local command=""
    local i
    for (( i=1; i < COMP_CWORD; i++ )); do
        local word="${COMP_WORDS[i]}"
        if [[ "${word}" != -* ]]; then
            command="${word}"
            break
        fi
    done

    # Completa subcomandos e opcoes globais
    if [[ -z "${command}" ]]; then
        COMPREPLY=( $(compgen -W "${all_commands} ${global_opts}" -- "${cur}") )
        return 0
    fi

    # Completa argumentos especificos por subcomando
    case "${command}" in
        self-install)
            COMPREPLY=( $(compgen -W "--force --uninstall --help -h" -- "${cur}") )
            ;;

        init)
            # Conta argumentos posicionais ja informados (ignora flags)
            local pos_count=0
            local i
            for (( i=1; i < COMP_CWORD; i++ )); do
                [[ "${COMP_WORDS[i]}" != --* ]] && (( pos_count++ )) || true
            done

            case "${prev}" in
                --domain|--dest)
                    COMPREPLY=()
                    ;;
                *)
                    if (( pos_count == 0 )); then
                        # Primeiro posicional: tipo de template
                        local cctl_root
                        cctl_root="$(dirname "$(readlink -f "${COMP_WORDS[0]}")" 2>/dev/null)"
                        local templates=""
                        if [[ -d "${cctl_root}/templates" ]]; then
                            templates="$(ls -1 "${cctl_root}/templates/" 2>/dev/null | tr '\n' ' ')"
                        else
                            templates="dspace moodle"
                        fi
                        COMPREPLY=( $(compgen -W "${templates}" -- "${cur}") )
                    elif (( pos_count == 1 )); then
                        # Segundo posicional: nome do projeto (sem sugestoes)
                        COMPREPLY=()
                    else
                        COMPREPLY=( $(compgen -W "--domain --dest" -- "${cur}") )
                    fi
                    ;;
            esac
            ;;

        logs)
            # Sugere servicos do CONNECTABLE_SERVICES se project.conf existir
            local services
            services=$(_cctl_get_services)
            # -N: atalho para --tail N (ex: -50, -100, -200)
            local log_opts="-f -50 -100 -200 --tail --no-color"
            if [[ -n "${services}" ]]; then
                COMPREPLY=( $(compgen -W "${services} ${log_opts}" -- "${cur}") )
            else
                COMPREPLY=( $(compgen -W "${log_opts}" -- "${cur}") )
            fi
            ;;

        connect)
            local services
            services=$(_cctl_get_services)
            if [[ -n "${services}" ]]; then
                COMPREPLY=( $(compgen -W "${services}" -- "${cur}") )
            fi
            ;;

        backup)
            COMPREPLY=( $(compgen -W "--no-db --no-volumes" -- "${cur}") )
            ;;

        clear-volumes|clear-all|destroy)
            # Sem sugestoes (operacoes destrutivas pedem confirmacao)
            COMPREPLY=()
            ;;

        proxy)
            # Subacoes do proxy nativo (disponivel em qualquer contexto)
            local pos_count=0
            local i
            for (( i=1; i < COMP_CWORD; i++ )); do
                [[ "${COMP_WORDS[i]}" != -* ]] && (( pos_count++ )) || true
            done

            if (( pos_count == 1 )); then
                COMPREPLY=( $(compgen -W "up down reload test logs status" -- "${cur}") )
            elif [[ "${prev}" == "logs" ]]; then
                COMPREPLY=( $(compgen -W "-f --tail" -- "${cur}") )
            else
                COMPREPLY=()
            fi
            ;;

        ssl)
            # Acoes do subcomando ssl (status/issue/renew)
            local pos_count=0
            local i
            for (( i=1; i < COMP_CWORD; i++ )); do
                [[ "${COMP_WORDS[i]}" != -* ]] && (( pos_count++ )) || true
            done

            if (( pos_count == 1 )); then
                COMPREPLY=( $(compgen -W "status issue renew help" -- "${cur}") )
            else
                COMPREPLY=()
            fi
            ;;

        rollout)
            # Acao (bluegreen/rolling/status/help) + flags conforme a acao
            local pos_count=0
            local i
            for (( i=1; i < COMP_CWORD; i++ )); do
                [[ "${COMP_WORDS[i]}" != -* ]] && (( pos_count++ )) || true
            done

            local rollout_action=""
            for (( i=1; i < COMP_CWORD; i++ )); do
                if [[ "${COMP_WORDS[i]}" != -* ]]; then
                    rollout_action="${COMP_WORDS[i]}"
                    break
                fi
            done

            if (( pos_count == 1 )); then
                COMPREPLY=( $(compgen -W "bluegreen rolling status help" -- "${cur}") )
            else
                case "${prev}" in
                    --service|--image|--timeout|--health-path|--health-port|--drain)
                        COMPREPLY=()
                        ;;
                    --health-mode)
                        COMPREPLY=( $(compgen -W "auto docker http" -- "${cur}") )
                        ;;
                    *)
                        local rollout_opts="--service --image --health-mode --timeout --health-path --health-port"
                        if [[ "${rollout_action}" == "bluegreen" ]]; then
                            rollout_opts="${rollout_opts} --drain --keep-old"
                        fi
                        COMPREPLY=( $(compgen -W "${rollout_opts}" -- "${cur}") )
                        ;;
                esac
            fi
            ;;

        up|down|start|stop|restart|update)
            # Servicos opcionais
            local services
            services=$(_cctl_get_services)
            if [[ -n "${services}" ]]; then
                COMPREPLY=( $(compgen -W "${services}" -- "${cur}") )
            fi
            ;;

        build)
            # Servicos do compose + flags do ciclo de build/customizacao/push
            local services
            services=$(_cctl_get_services)
            local build_opts="--no-cache --pull -t --tag --custom --push --registry --help"
            case "${prev}" in
                --custom)
                    # Completa com os diretorios de servico existentes em
                    # CUSTOM_BUILD_DIR (default: docker/custom/<servico>/)
                    local custom_dir="${CUSTOM_BUILD_DIR:-docker/custom}"
                    local custom_services=""
                    if [[ -d "${custom_dir}" ]]; then
                        custom_services="$(cd "${custom_dir}" 2>/dev/null && ls -1d */ 2>/dev/null | sed 's#/$##' | tr '\n' ' ')"
                    fi
                    COMPREPLY=( $(compgen -W "${custom_services}" -- "${cur}") )
                    ;;
                -t|--tag|--registry)
                    COMPREPLY=()
                    ;;
                *)
                    COMPREPLY=( $(compgen -W "${services} ${build_opts}" -- "${cur}") )
                    ;;
            esac
            ;;

        *)
            COMPREPLY=()
            ;;
    esac

    return 0
}

# Retorna lista de servicos do project.conf atual (se disponivel)
_cctl_get_services() {
    local conf="./project.conf"
    if [[ ! -f "${conf}" ]]; then
        # Tenta encontrar no diretorio do script
        local cctl_root
        cctl_root="$(dirname "$(readlink -f "${COMP_WORDS[0]}")" 2>/dev/null)"
        conf="${cctl_root}/project.conf"
    fi

    if [[ -f "${conf}" ]]; then
        # Extrai CONNECTABLE_SERVICES do manifest
        local services
        services=$(bash -c "source '${conf}' 2>/dev/null; echo \"\${CONNECTABLE_SERVICES[*]:-}\"")
        echo "${services}"
    fi
}

# Registra o completion para cctl e ./cctl
complete -F _cctl_completions cctl
complete -F _cctl_completions ./cctl

# Sinaliza que o completion esta ativo (herdado por subprocessos via export)
export CCTL_COMPLETION_LOADED=1
