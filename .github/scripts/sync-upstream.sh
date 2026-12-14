#!/usr/bin/env bash
# Creates the branch `<latest upstream tag>-1`: the upstream release, with the
# changes pkgr needs applied on top. Does nothing when the branch exists.
#
# The files under .github/pkgr replace or add to the upstream ones; the Python
# block below edits upstream files in place and fails if upstream moved the
# code it expects, so a broken sync never gets pushed.

set -euo pipefail

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/heroku/heroku-buildpack-python.git}"
PUSH_CHANGES="${PUSH_CHANGES:-1}"
SOURCE_REF="${SOURCE_REF:-HEAD}"

git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

if git remote get-url upstream >/dev/null 2>&1; then
  git remote set-url upstream "$UPSTREAM_URL"
else
  git remote add upstream "$UPSTREAM_URL"
fi

latest_tag="${UPSTREAM_TAG:-$(
  git ls-remote --refs --tags upstream 'v*' \
    | awk -F/ '{print $NF}' \
    | sort -V \
    | tail -n 1
)}"

if [[ -z "$latest_tag" ]]; then
  echo "Could not determine the latest upstream v* tag."
  exit 1
fi

branch_name="${latest_tag}-1"

if git ls-remote --exit-code --heads origin "$branch_name" >/dev/null 2>&1; then
  echo "Branch ${branch_name} already exists on origin."
  exit 0
fi

git fetch --force upstream "refs/tags/${latest_tag}:refs/tags/${latest_tag}"

source_commit="$(git rev-parse "$SOURCE_REF")"
git checkout -B "$branch_name" "$source_commit"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
git archive "refs/tags/${latest_tag}" | tar -x -C "$tmpdir"
rsync -a --delete --exclude='.git' --exclude='.github' "$tmpdir"/ ./

git add -A
git commit -m "Sync upstream ${latest_tag} without workflow changes"

cp -R .github/pkgr/. ./

python3 <<'PY'
import re
import sys
from pathlib import Path


def replace(path: str, pattern: str, repl: str, *, description: str, flags: int = 0) -> None:
    file_path = Path(path)
    if not file_path.exists():
        sys.exit(f"Missing expected patch target: {path}")
    content = file_path.read_text()
    updated, count = re.subn(pattern, repl, content, count=1, flags=flags)
    if count != 1:
        sys.exit(f"Could not apply patch ({description}) to {path}")
    file_path.write_text(updated)


# pkgr targets are not Heroku stacks.
replace(
    "bin/compile",
    r'^checks::ensure_supported_stack "\$\{STACK:\?[^\n]*\n',
    'STACK="${STACK:-pkgr}"\n',
    description="stack check",
    flags=re.MULTILINE,
)

# The runtime comes from the pkgr image's compiler, not from Heroku's S3 bucket.
replace(
    "lib/python.sh",
    r'(?ms)^\t\t# Calculating the Ubuntu version from the stack name.*?^\t\tif ! \{\n.*?^\t\t\}; then\n',
    '\t\tlocal python_url="the pkgr toolchain compiler"\n'
    '\n'
    '\t\tlocal error_log\n'
    '\t\terror_log=$(mktemp)\n'
    '\n'
    '\t\t# shellcheck disable=SC2310 # This function is invoked in an \'if\' condition so set -e will be disabled.\n'
    '\t\tif ! {\n'
    '\t\t\t"${BUILDPACK_DIR}/bin/download-python-runtime" \\\n'
    '\t\t\t\t"python-${python_full_version}" \\\n'
    '\t\t\t\t"${install_dir}" \\\n'
    '\t\t\t\t/app/.heroku/python \\\n'
    '\t\t\t\t|& tee "${error_log}" \\\n'
    '\t\t\t\t|& output::indent\n'
    '\t\t}; then\n',
    description="python runtime download",
)

# NLTK corpora are not packaged.
replace(
    "bin/compile",
    r'^"\$\{BUILDPACK_DIR\}/bin/steps/nltk"\n',
    '# pkgr: skipped\n',
    description="nltk step",
    flags=re.MULTILINE,
)

# The package is installed at its final path: nothing to symlink or rewrite at boot.
replace(
    "bin/compile",
    r'(?ms)^cat <<EOT >>"\$\{PROFILE_PATH\}"\nif \[\[ \\\$HOME != "/app" \]\]; then\n.*?^EOT\n',
    '',
    description="runtime /app symlink",
)
replace(
    "bin/compile",
    r'(?ms)^\tcat <<-EOT >>"\$\{PROFILE_PATH\}"\n\t\tfind \.heroku/python/lib/python\*/site-packages/[^\n]*\n\tEOT\n',
    '',
    description="runtime editable path rewrite",
)
PY

git add -A
git commit -m "Apply pkgr patches"

if [[ "$PUSH_CHANGES" == "1" ]]; then
  git push origin "HEAD:refs/heads/${branch_name}"
else
  echo "Skipping push because PUSH_CHANGES=${PUSH_CHANGES}."
fi
