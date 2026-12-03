#!/bin/sh
# Roda os testes no servidor da disciplina sem mexer no que está no ar.
#   sh ops/servidor/testar.sh            todos: terminal e web
#   sh ops/servidor/testar.sh terminal   só o programa de terminal (segundos)
#   sh ops/servidor/testar.sh web        só a interface web (alguns minutos)
#
# Terminal: os testes e o autoteste do modelo de risco rodam dentro da
# própria imagem do menu (trab02_2026_2_12621cbs200_terminal:1.0), num
# container à parte, só leitura e apagado no fim. O menu no ar não muda.
#
# Web: os testes rodam num container do Python com o código desta pasta
# (montado só para leitura) e um PostgreSQL temporário, apagados no fim; a
# aplicação e o banco no ar não são tocados. Nenhuma rede é criada: num
# servidor compartilhado, as faixas de endereços do Docker podem estar
# esgotadas ("all predefined address pools have been fully subnetted").
# O banco roda sem rede (--network none), e o container dos testes entra no
# espaço de rede dele e o encontra em 127.0.0.1. As bibliotecas são
# instaladas antes, num container na rede padrão do Docker.
# As bibliotecas ficam no volume trab02_2026_2_12621cbs200_testes_venv, para
# a segunda vez ser rápida; para apagá-lo:
#   docker volume rm trab02_2026_2_12621cbs200_testes_venv
set -eu
cd "$(dirname "$0")/../.."
ID=trab02_2026_2_12621cbs200
QUAIS=${1:-todos}

# Cores do pytest e do unittest quando a saída é uma tela.
TTY=""
if [ -t 1 ]; then TTY="-t"; fi

testar_terminal() {
    TERMINAL="${ID}_testes_terminal"
    # Um container que tenha sobrado de uma execução interrompida.
    docker rm -f "$TERMINAL" >/dev/null 2>&1 || true
    echo "== Testes do programa de terminal, dentro da imagem do menu"
    # INVENTARIO_EM_CONTAINER vazio: os testes simulam o teclado e conferem
    # o programa fora do modo container; os que testam o modo container
    # ligam a variável eles mesmos.
    docker run --rm $TTY --name "$TERMINAL" --read-only --tmpfs /tmp \
        --cap-drop ALL --security-opt no-new-privileges \
        -e INVENTARIO_EM_CONTAINER= "${ID}_terminal:1.0" python testes.py
    echo
    echo "== Autoteste do modelo de risco (cenário de 3 equipamentos: 16, 24 e 18)"
    docker run --rm $TTY --name "$TERMINAL" --read-only --tmpfs /tmp \
        --cap-drop ALL --security-opt no-new-privileges \
        "${ID}_terminal:1.0" python risco.py
    echo
}

testar_web() {
    BANCO="${ID}_testes_db"
    INSTALAR="${ID}_testes_instalar"
    WEB="${ID}_testes_web"
    SENHA=somente-para-os-testes
    limpar() {
        docker rm -f "$INSTALAR" "$WEB" >/dev/null 2>&1 || true
        docker rm -f -v "$BANCO" >/dev/null 2>&1 || true
    }
    limpar
    trap limpar EXIT
    trap 'exit 130' INT TERM
    echo "== Testes da interface web, com um PostgreSQL temporário"
    # As versões do pytest e companhia são as do requirements-dev.txt.
    EXTRAS=$(grep -E '^(pytest|pytest-django|pytest-cov|PyYAML)==' \
        requirements-dev.txt | cut -d' ' -f1 | tr '\n' ' ')
    echo "Instalando as bibliotecas (na primeira vez leva alguns minutos)..."
    docker run --rm --name "$INSTALAR" \
        --read-only --tmpfs /tmp --cap-drop ALL \
        --security-opt no-new-privileges \
        -v "$PWD:/src:ro" -w /src -v "${ID}_testes_venv:/venv" \
        -e PIP_CACHE_DIR=/tmp/pip -e PYTHONDONTWRITEBYTECODE=1 \
        python:3.12-slim sh -c "
            set -e
            [ -x /venv/bin/python ] || python -m venv /venv
            /venv/bin/pip install -q --disable-pip-version-check \
                --root-user-action=ignore -r requirements-web.txt $EXTRAS
        "
    docker run -d --name "$BANCO" --network none \
        -e POSTGRES_DB=sentinel -e POSTGRES_USER=sentinel \
        -e POSTGRES_PASSWORD="$SENHA" postgres:17-bookworm >/dev/null
    tentativa=0
    until docker exec "$BANCO" pg_isready -q -h 127.0.0.1 -U sentinel; do
        tentativa=$((tentativa + 1))
        if [ "$tentativa" -gt 60 ]; then
            echo "O PostgreSQL temporario nao ficou pronto." >&2
            exit 1
        fi
        sleep 1
    done
    docker run --rm $TTY --name "$WEB" --network "container:$BANCO" \
        --read-only --tmpfs /tmp --cap-drop ALL \
        --security-opt no-new-privileges \
        -v "$PWD:/src:ro" -w /src -v "${ID}_testes_venv:/venv" \
        -e PYTHONDONTWRITEBYTECODE=1 -e COVERAGE_FILE=/tmp/.coverage \
        -e DJANGO_DEBUG=1 \
        -e DJANGO_SECRET_KEY=somente-para-os-testes-0123456789-abcdefghijklmnopqrstuvwxyz \
        -e POSTGRES_HOST=127.0.0.1 -e POSTGRES_DB=sentinel \
        -e POSTGRES_USER=sentinel -e POSTGRES_PASSWORD="$SENHA" \
        python:3.12-slim \
        /venv/bin/pytest -p no:cacheprovider --cov=inventory --cov=academic
}

case "$QUAIS" in
    todos) testar_terminal; testar_web ;;
    terminal) testar_terminal ;;
    web) testar_web ;;
    *)
        echo "Uso: sh ops/servidor/testar.sh [todos|terminal|web]" >&2
        exit 2
        ;;
esac
echo
echo "Testes terminados (trab02_2026_2_12621cbs200)."
