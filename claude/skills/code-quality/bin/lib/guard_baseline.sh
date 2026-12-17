# Vom Hauptskript im Projektverzeichnis geladen.

measure_baseline() {
    BASELINE_REASON=""
    BASELINE_COMMIT=""
    BASELINE_PROJECT=""
    BASELINE_WORK="$(mktemp -d)" || return 1
    BASELINE_WORK="$(realpath -e -- "$BASELINE_WORK")" || return 1
    if ! BASELINE_COMMIT="$(git rev-parse --verify --quiet --end-of-options "$BASELINE_REF^{commit}" 2>/dev/null)"; then
        BASELINE_REASON="Basis-Ref nicht als Commit auflösbar"
        return 0
    fi

    local checkout="$BASELINE_WORK/checkout" project_relative diff_commit code
    local -a args=(--quiet --no-color --base "")
    if [ -n "$BASE_REF" ]; then
        if ! diff_commit="$(git rev-parse --verify --quiet --end-of-options "$BASE_REF^{commit}")"; then
            BASELINE_REASON="Diff-Basis für Vergleichslauf nicht auflösbar"
            return 0
        fi
        args[3]="$diff_commit"
    fi
    [ "$RUN_EXPENSIVE" -eq 0 ] || args+=(--full)
    [ -z "$ONLY_CHECKS" ] || args+=(--only "$ONLY_CHECKS")
    [ -z "$CHECK_TIMEOUT" ] || args+=(--timeout "$CHECK_TIMEOUT")
    args+=(--expensive-timeout "$EXPENSIVE_TIMEOUT")

    project_relative="$(git rev-parse --show-prefix)" || return 1
    BASELINE_PROJECT="$checkout${project_relative:+/${project_relative%/}}"
    if [[ -e .ai/guard-profile.yml || -L .ai/guard-profile.yml ]]; then
        if ! cp -L -- .ai/guard-profile.yml "$BASELINE_WORK/profile.yml"; then
            BASELINE_REASON="Projektprofil für Vergleich nicht lesbar"
            return 0
        fi
    fi
    (
        export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0
        # Der private Checkout braucht nur Lesezugriff auf die Git-Objekte.
        git clone --quiet --shared --no-checkout -- "$GIT_ROOT" "$checkout" &&
        (
            unset $(git rev-parse --local-env-vars)
            git -C "$checkout" -c core.hooksPath=/dev/null checkout --quiet --detach "$BASELINE_COMMIT" || exit 2
            # Aus einem historischen Symlink darf kein Bericht außerhalb
            # des temporären Checkouts geschrieben werden.
            [[ -d "$BASELINE_PROJECT" && "$(realpath -e -- "$BASELINE_PROJECT")/" == "$BASELINE_PROJECT"/ ]] || exit 2
            [[ ! -L "$checkout/docs" && ! -L "$BASELINE_PROJECT/docs" &&
               ! -e "$checkout/docs/.guard" && ! -L "$checkout/docs/.guard" &&
               ! -e "$BASELINE_PROJECT/docs/.guard" && ! -L "$BASELINE_PROJECT/docs/.guard" ]] || exit 2
            unset GUARD_WEB_URL DOCKER_CONTEXT COMPOSE_FILE COMPOSE_ENV_FILES
            export GUARD_BASELINE_CHECKOUT=1 GUARD_PROFILE_OVERRIDE="$BASELINE_WORK/profile.yml"
            export COMPOSE_PROJECT_NAME=guard-baseline DOCKER_HOST="unix://$BASELINE_WORK/docker.sock"
            export GUARD_DOCKER=false
            exec "$SCRIPT_DIR/code-guard" --project "$BASELINE_PROJECT" "${args[@]}"
        )
    ) > "$BASELINE_WORK/measurement.log" 2>&1
    code=$?
    if [[ "$code" -gt 1 || ! -s "$BASELINE_PROJECT/docs/.guard/results.json" ]]; then
        BASELINE_REASON="Basis-Checkout oder Guard-Lauf fehlgeschlagen (Exit $code)"
    fi
}

compare_baseline() {
    local output="$BASELINE_WORK/results.json"
    BASELINE_STATUS="$(python3 "$SCRIPT_DIR/lib/guard_baseline.py" \
        "$RESULTS_OUTPUT_TMP" "$LOG_DIR" "$BASELINE_PROJECT" "$BASELINE_REF" \
        "$BASELINE_COMMIT" "$BASELINE_REASON" "$output")" || return 1
    BASELINE_COUNTS="$(jq -er '.baseline.counts |
        "\(.new) neu, \(.worsened) verschärft, \(.existing) schon in der Basis, \(.resolved) behoben, \(.uncompared) ohne Vergleich"' \
        "$output")" || return 1
    cat "$output" > "$RESULTS_OUTPUT_TMP"
}
