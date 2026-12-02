
ai_review_ci_schema_version := "1"
ai_review_ci_profile := "sage"
ai_review_ci_ref := "main"
ai_review_ci_release_channel := "main"
ai_review_ci_workflow_template_version := "1"
ai_review_ci_local_delegation := "global-justfile"
ai_review_ci_default_branch := "main"
[private]
default:
    @just --list

[private]
test-commit:
    @just -f ~/ai-review-ci/justfiles/sage.just -d . test-commit

[private]
architecture-boundary:
    #!/usr/bin/env bash
    set +e
    PYTHONPATH=src uvx --python 3.14 --from 'import-linter==2.15' lint-imports --config pyproject.toml
    import_status=$?
    uvx --from 'ast-grep-cli==0.45.0' ast-grep scan --config .ast-grep/architecture.yml --error src tests/kernel
    ast_status=$?
    if [ "$import_status" -ne 0 ] || [ "$ast_status" -ne 0 ]; then exit 1; fi

[private]
architecture:
    uv run --no-project --python 3.14 --with pyyaml python scripts/rule_coverage.py
    uv run --no-project --python 3.14 --with pyyaml python scripts/architecture_regressions.py
    just architecture-boundary

[private]
plan-state:
    bash scripts/plan_state.sh

[private]
generate-stubs:
    #!/usr/bin/env bash
    set -euo pipefail
    sage_bin="${SAGE_BIN:?SAGE_BIN must name the Sage executable}"
    ruff_config="${HOME}/ai-review-ci/tool-configs/ruff-global.toml"
    projector_python="$(uv run --no-sync --group dev python -c 'import sys; print(sys.executable)')"
    PATH="$(dirname "$projector_python"):$PATH" "$sage_bin" -c "from pathlib import Path; from sage_categories.kernel.stub_generator import _generate_stubs; _generate_stubs('sage_categories', Path('src/sage_categories'), Path('$ruff_config'))"
    mapfile -t stubs < <(find src/sage_categories -type f -name '*.pyi' -print | sort)
    test "${#stubs[@]}" -gt 0
    uvx --from ruff ruff check "${stubs[@]}"
    uvx --from ruff ruff format --check --config "$ruff_config" "${stubs[@]}"
    uvx --from ruff ruff check --config "$ruff_config" "${stubs[@]}"

[private]
test-push: plan-state architecture
    @just -f ~/ai-review-ci/justfiles/sage.just -d . test-push

[private]
test-ci:
    @just -f ~/ai-review-ci/justfiles/sage.just -d . test-ci


[private]
ci-provision-sage:
    #!/usr/bin/env bash
    set -euo pipefail
    workspace="$(pwd -P)"
    qc_infra="${HOME}/ai-review-ci"
    qc_cache="${HOME}/.cache/quality-control"
    test -d "${qc_infra}"
    install -d "${qc_cache}"
    mounts=(-v "${workspace}:${workspace}" -v "${qc_infra}:${qc_infra}" -v "${qc_cache}:${qc_cache}" -v /tmp:/tmp)
    if [ -n "${RUNNER_TEMP:-}" ] && [ "${RUNNER_TEMP#/tmp/}" = "${RUNNER_TEMP}" ]; then
        mounts+=(-v "${RUNNER_TEMP}:${RUNNER_TEMP}")
    fi
    docker run --detach --name sage-env "${mounts[@]}" --workdir "${workspace}" \
        ghcr.io/dzackgarza/sage:develop sleep infinity
    sage_dir=/usr/local/sage-env
    sudo install -d "${sage_dir}"
    for tool in sage sage-preparse; do
        printf '%s\n' \
            '#!/usr/bin/env bash' \
            "exec docker exec -i -w \"\$(pwd -P)\" sage-env /sage/.venv/bin/${tool} \"\$@\"" \
            | sudo tee "${sage_dir}/${tool}" >/dev/null
        sudo chmod +x "${sage_dir}/${tool}"
    done
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        'set -euo pipefail' \
        'if [ "$#" -gt 0 ] && [ "$1" = "/usr/local/sage-env/sage-preparse" ]; then' \
        '    shift' \
        '    exec docker exec -i -e "MYPYPATH=${MYPYPATH:-}" -w "$(pwd -P)" sage-env /sage/.venv/bin/python /sage/.venv/bin/sage-preparse "$@"' \
        'fi' \
        'exec docker exec -i -e "MYPYPATH=${MYPYPATH:-}" -w "$(pwd -P)" sage-env /sage/.venv/bin/python "$@"' \
        | sudo tee "${sage_dir}/python" >/dev/null
    sudo chmod +x "${sage_dir}/python"
    sage_bin="${sage_dir}/sage"
    docker exec -i -w "${workspace}" sage-env /sage/.venv/bin/uv pip install \
        --python /sage/.venv/bin/python \
        --project "${workspace}" \
        --group dev \
        --editable "${workspace}"
    docker exec -i -w "${workspace}" sage-env gap -q -r --packagedirs "${workspace}/.gap/pkg" "${workspace}/.gap-packages.g"
    docker exec -i -w "${workspace}" sage-env /sage/.venv/bin/python -m juliapkg resolve
    "${sage_dir}/python" -m uv pip install --quiet coverage
    echo "SAGE_BIN=$sage_bin" >> "${GITHUB_ENV:-/dev/stdout}"
    "$sage_bin" -c "import sage_categories; print('sage_categories', sage_categories.version())"

[doc("Run one Sage test file or an exact case in that file.")]
test-file file case="":
    @just -f ~/ai-review-ci/justfiles/sage.just -d . test-file {{quote(file)}} {{quote(case)}}
