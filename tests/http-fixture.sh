# HTTP-Fixtures gehören der Testshell. Startfunktionen direkt aufrufen,
# damit ihre PIDs im EXIT-Trap derselben Shell verfügbar bleiben.

fixture_server_cleanup() {
    trap '' HUP INT TERM
    local pid
    for pid in "${fixture_server_pids[@]}"; do
        kill -TERM "$pid" 2>/dev/null || true
    done
    for pid in "${fixture_server_pids[@]}"; do
        wait "$pid" 2>/dev/null || true
    done
    if [[ -n "$fixture_server_tmpdir" ]]; then
        rm -rf -- "$fixture_server_tmpdir"
    fi
}

fixture_server_interrupt() {
    # Trifft das Signal zwischen Start und PID-Erfassung ein, erst danach beenden.
    if (( fixture_server_starting )); then
        fixture_server_signal="$1"
    else
        exit "$1"
    fi
}

fixture_server_setup() {
    fixture_server_pids=()
    fixture_server_tmpdir="${1:-}"
    fixture_server_starting=0
    fixture_server_signal=0
    trap fixture_server_cleanup EXIT
    trap 'fixture_server_interrupt 129' HUP
    trap 'fixture_server_interrupt 130' INT
    trap 'fixture_server_interrupt 143' TERM
}

fixture_server_start() {
    local fd_path fd
    fixture_server_starting=1
    (
        # Die Testshell behält ihre Sperren. Nur der Server startet ohne fremde FDs.
        for fd_path in /dev/fd/[0-9]*; do
            fd="${fd_path##*/}"
            if (( fd > 2 )); then
                exec {fd}>&-
            fi
        done
        exec "$@"
    ) &
    fixture_server_pids+=("$!")
    fixture_server_starting=0
    if (( fixture_server_signal )); then
        exit "$fixture_server_signal"
    fi
}

free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

wait_port() {
    local port="$1" i
    for ((i = 0; i < 50; i++)); do
        if python3 -c 'import socket, sys; s=socket.socket(); s.settimeout(0.2); sys.exit(s.connect_ex(("127.0.0.1", int(sys.argv[1]))) != 0)' "$port"; then
            return 0
        fi
        sleep 0.1
    done
    echo "FEHLER: Fixture-Server auf Port $port antwortet nicht" >&2
    return 1
}

start_http_fixture() {
    port="$(free_port)"
    fixture_server_start python3 -m http.server "$port" --bind 127.0.0.1 --directory "$1" >/dev/null 2>&1
    wait_port "$port"
}
