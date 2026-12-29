#!/usr/bin/env bash
#
# 验收入口：在 web 容器里执行
#
#   docker compose exec web bash /verifier/run.sh
#
# 步骤：
#   1. 校验 /verifier/spec 下每个文件的 sha256 与 SHA256SUMS 一致，且文件清单完全一致；
#   2. RAILS_ENV=test 重建测试库并跑 db:migrate（跑完还原 /app/db/schema.rb，不改动工作区文件）；
#   3. 把 spec 拷进容器内新建的临时目录，cd 过去，只加载自带的 spec_helper 跑 bundle exec rspec；
#   4. 退出码就是 rspec 的退出码，并打印一行 PASS / FAIL。

set -u -o pipefail

VERIFIER_DIR="/verifier"
SPEC_DIR="${VERIFIER_DIR}/spec"
APP_DIR="/app"
SCHEMA_FILE="${APP_DIR}/db/schema.rb"

# 固定顺序：先普通 example（事务包裹并回滚），最后并发 example（清库）。
SPEC_FILES=(
  "spec/stock_transfer_spec.rb"
  "spec/pages_spec.rb"
  "spec/regression_spec.rb"
  "spec/concurrency_spec.rb"
)

WORKDIR="$(mktemp -d /tmp/verifier-run.XXXXXX)" || {
  echo "[verifier] 无法创建临时目录"
  echo "VERIFIER RESULT: FAIL"
  exit 2
}

SCHEMA_BACKUP="${WORKDIR}/schema.rb.backup"
SCHEMA_EXISTED=0
if [ -f "${SCHEMA_FILE}" ]; then
  SCHEMA_EXISTED=1
  cp -p "${SCHEMA_FILE}" "${SCHEMA_BACKUP}"
fi

restore_schema() {
  if [ "${SCHEMA_EXISTED}" -eq 1 ]; then
    if ! cmp -s "${SCHEMA_BACKUP}" "${SCHEMA_FILE}" || [ "${SCHEMA_FILE}" -nt "${SCHEMA_BACKUP}" ]; then
      cp -p "${SCHEMA_BACKUP}" "${SCHEMA_FILE}"
      echo "[verifier] 已还原 ${SCHEMA_FILE}"
    fi
  elif [ -f "${SCHEMA_FILE}" ]; then
    rm -f "${SCHEMA_FILE}"
  fi
}

cleanup() {
  local status=$?
  restore_schema
  rm -rf "${WORKDIR}"
  exit "${status}"
}
trap cleanup EXIT

say() {
  printf '[verifier] %s\n' "$*"
}

# ---- 1. 校验可信副本 --------------------------------------------------------

verify_manifest() {
  local sums="${SPEC_DIR}/SHA256SUMS"
  if [ ! -f "${sums}" ]; then
    say "缺少 ${sums}"
    return 1
  fi

  if ! ( cd "${SPEC_DIR}" && sha256sum --strict --quiet -c SHA256SUMS ); then
    say "sha256 校验失败：${SPEC_DIR} 下的文件与 SHA256SUMS 不一致"
    return 1
  fi

  local expected actual links
  expected="$(awk '{ sub(/^\*/, "", $2); print $2 }' "${sums}" | LC_ALL=C sort)"
  actual="$(cd "${SPEC_DIR}" && find . -mindepth 1 -type f ! -name 'SHA256SUMS' -printf '%P\n' | LC_ALL=C sort)"
  if [ "${expected}" != "${actual}" ]; then
    say "spec 文件清单与 SHA256SUMS 不一致（多一个、少一个都算失败）"
    say "  SHA256SUMS 列出："
    printf '%s\n' "${expected}" | sed 's/^/    /'
    say "  实际文件："
    printf '%s\n' "${actual}" | sed 's/^/    /'
    return 1
  fi

  links="$(cd "${SPEC_DIR}" && find . -mindepth 1 -type l -printf '%P\n')"
  if [ -n "${links}" ]; then
    say "spec 目录里不允许符号链接："
    printf '%s\n' "${links}" | sed 's/^/    /'
    return 1
  fi

  say "sha256 校验通过（$(printf '%s\n' "${actual}" | wc -l | tr -d ' ') 个文件）"
  return 0
}

# ---- 2. 准备测试库 ----------------------------------------------------------

prepare_database() {
  cd "${APP_DIR}" || return 1

  # 不依赖 bin/rails 的执行位：直接用 ruby 跑脚本。
  local rails=(ruby bin/rails)
  local log="${WORKDIR}/db-prepare.log"
  say "准备测试库：RAILS_ENV=test ${rails[*]} db:drop db:create db:migrate"
  if ! RAILS_ENV=test DISABLE_DATABASE_ENVIRONMENT_CHECK=1 SCHEMA="${WORKDIR}/schema.rb" \
       "${rails[@]}" db:drop db:create db:migrate > "${log}" 2>&1; then
    say "测试库准备失败（db:drop db:create db:migrate）"
    tail -n 40 "${log}"
    return 1
  fi
  tail -n 3 "${log}" | sed 's/^/    /'
  return 0
}

# ---- 3. 跑 spec -------------------------------------------------------------

run_specs() {
  mkdir -p "${WORKDIR}/spec" || return 1
  cp -R "${SPEC_DIR}/." "${WORKDIR}/spec/" || return 1
  : > "${WORKDIR}/rspec-options" || return 1
  cd "${WORKDIR}" || return 1

  unset RSPEC_OPTS
  say "运行：BUNDLE_GEMFILE=${APP_DIR}/Gemfile RAILS_ENV=test bundle exec rspec（工作目录 ${WORKDIR}）"
  BUNDLE_GEMFILE="${APP_DIR}/Gemfile" RAILS_ENV=test \
    bundle exec rspec \
      --options "${WORKDIR}/rspec-options" \
      --order defined \
      --no-color \
      "${SPEC_FILES[@]}"
  return $?
}

# ---- 主流程 -----------------------------------------------------------------

if ! verify_manifest; then
  echo "VERIFIER RESULT: FAIL"
  exit 2
fi

if ! prepare_database; then
  echo "VERIFIER RESULT: FAIL"
  exit 3
fi

run_specs
rspec_status=$?

if [ "${rspec_status}" -eq 0 ]; then
  echo "VERIFIER RESULT: PASS"
else
  echo "VERIFIER RESULT: FAIL (rspec exit code ${rspec_status})"
fi

exit "${rspec_status}"
