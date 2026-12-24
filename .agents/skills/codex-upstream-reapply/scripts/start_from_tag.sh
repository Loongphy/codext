#!/usr/bin/env bash
set -euo pipefail

print_usage() {
  cat <<'EOF'
start_from_tag.sh

Fetch tags, auto-select the latest stable Rust tag when --tag is omitted, generate a
re-implementation bundle from OLD_BRANCH, then create NEW_BRANCH from the selected tag.

Usage:
  start_from_tag.sh [options]

Options:
  --remote <remote>       Remote to fetch tags from (default: upstream)
  --tag-pattern <glob>    Only fetch/list tags matching this glob (default: rust-*)
  --tag <tag>             Selected tag (optional; default: latest stable rust-vX.Y.Z)
  --old-branch <name>     Old customization branch (default: current branch)
  --main-ref <ref>        Fork main ref used to validate OLD_BRANCH (default: origin/main)
  --new-branch <name>     New branch to create from tag (default: feat/<tag-name>)
  --old-base-tag <tag>    Explicit base tag for OLD_BRANCH (override base inference)
  --out <dir>             Bundle output directory (optional)
  --copy-all              Copy ALL changed files into bundle/old/
  --no-copy-docs          Do not copy changed Markdown docs into bundle/old/
  --allow-unsynced-old-branch
                          Skip OLD_BRANCH/main sync validation (not recommended)
  --no-fetch              Do not run git fetch (tags and main ref)
  -h, --help              Show help
EOF
}

die() {
  echo "[ERROR] $*" >&2
  exit 1
}

timestamp_utc() {
  date -u +"%Y%m%dT%H%M%SZ"
}

require_git_repo() {
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "Not inside a git repository."
}

ensure_no_in_progress_ops() {
  git rev-parse -q --verify REBASE_HEAD >/dev/null 2>&1 && die "Rebase in progress. Finish it first (git rebase --continue/--abort)."
  git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null 2>&1 && die "Cherry-pick in progress. Finish it first."
  git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && die "Merge in progress. Finish it first."
  return 0
}

list_tags() {
  git for-each-ref --sort=-creatordate \
    --format='%(creatordate:iso8601) %(refname:short) %(objectname:short)' \
    "refs/tags/${TAG_PATTERN}"
}

is_stable_rust_tag() {
  local tag_name="$1"
  [[ "${tag_name}" =~ ^rust-v[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

latest_stable_tag() {
  local tag_name=""

  while IFS= read -r tag_name; do
    if is_stable_rust_tag "${tag_name}"; then
      printf '%s\n' "${tag_name}"
      return 0
    fi
  done < <(git for-each-ref --sort=-v:refname --format='%(refname:short)' "refs/tags/${TAG_PATTERN}")

  return 1
}

tag_refspec() {
  printf 'refs/tags/%s:refs/tags/%s\n' "${TAG_PATTERN}" "${TAG_PATTERN}"
}

tag_matches_pattern() {
  local tag_name="$1"

  case "${tag_name}" in
    ${TAG_PATTERN})
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

copy_file_from_old_branch() {
  local old_branch="$1"
  local path="$2"

  if git cat-file -e "${old_branch}:${path}" 2>/dev/null; then
    mkdir -p "$(dirname "${path}")"
    git show "${old_branch}:${path}" > "${path}"
    git add "${path}"
    echo "[INFO] Copied ${path} from ${old_branch}"
  else
    echo "[WARN] ${path} not found in ${old_branch}; skipping."
  fi
}

copy_path_from_old_branch() {
  local old_branch="$1"
  local path="$2"

  if git cat-file -e "${old_branch}:${path}" 2>/dev/null; then
    git checkout "${old_branch}" -- "${path}"
    echo "[INFO] Copied ${path} from ${old_branch}"
  else
    echo "[WARN] ${path} not found in ${old_branch}; skipping."
  fi
}

copy_entry_from_old_branch() {
  local old_branch="$1"
  local path="$2"
  local object_type=""

  if ! object_type="$(git cat-file -t "${old_branch}:${path}" 2>/dev/null)"; then
    echo "[WARN] ${path} not found in ${old_branch}; skipping."
    return 0
  fi

  case "${object_type}" in
    blob)
      copy_file_from_old_branch "${old_branch}" "${path}"
      ;;
    tree)
      copy_path_from_old_branch "${old_branch}" "${path}"
      ;;
    *)
      echo "[WARN] Unsupported git object type for ${path}: ${object_type}; skipping."
      ;;
  esac
}

strip_existing_reapply_guardrails() {
  local path="$1"

  awk '
    $0 == "<!-- codex-upstream-reapply:start -->" {
      skip_marked = 1
      next
    }
    $0 == "<!-- codex-upstream-reapply:end -->" {
      skip_marked = 0
      next
    }
    skip_marked {
      next
    }
    /^## Temporary Reapply Guardrails \(`/ {
      skip_legacy = 1
      next
    }
    skip_legacy && /^## / {
      skip_legacy = 0
    }
    skip_legacy {
      next
    }
    {
      print
    }
  ' "${path}"
}

refresh_reapply_guardrails() {
  local tag_name="$1"
  local agents_path="AGENTS.md"
  local tmp_file=""
  local block=""
  local first_line=""

  block="$(cat <<EOF
<!-- codex-upstream-reapply:start -->
## Temporary Reapply Guardrails (\`${tag_name}\`)

- Current work on this branch is an upstream reapply / re-implementation for \`${tag_name}\`.
- Only implementation code and necessary docs may change for this task. Tests are ignored: do not run, add, or modify test files or snapshots, and implementation changes do not need to keep test code compiling or passing — leave any resulting test breakage as-is.
- Do not run lint / format / auto-fix commands for this reapply, including \`cargo fmt\`, \`just fmt\`, \`cargo clippy\`, \`cargo clippy --fix\`, and \`just fix\`.
- Acceptance for this reapply is limited to the \`codex-upstream-reapply\` skill criteria, including \`cd codex-rs && CARGO_INCREMENTAL=0 CARGO_PROFILE_DEV_DEBUG=0 cargo build -p codex-cli\` (minimal-disk build).
- After each update, commit and push the same change to both the current \`origin\` branch and \`origin/main\`.
<!-- codex-upstream-reapply:end -->
EOF
)"

  tmp_file="$(mktemp)"
  if [[ -f "${agents_path}" ]]; then
    strip_existing_reapply_guardrails "${agents_path}" > "${tmp_file}"
  else
    : > "${tmp_file}"
  fi

  if [[ -s "${tmp_file}" ]]; then
    IFS= read -r first_line < "${tmp_file}" || true
    if [[ "${first_line}" == \#* ]]; then
      {
        printf '%s\n\n%s\n\n' "${first_line}" "${block}"
        tail -n +2 "${tmp_file}"
      } > "${agents_path}"
    else
      {
        printf '%s\n\n' "${block}"
        cat "${tmp_file}"
      } > "${agents_path}"
    fi
  else
    {
      printf '# Rust/codex-rs\n\n%s\n' "${block}"
    } > "${agents_path}"
  fi

  rm -f "${tmp_file}"
  git add "${agents_path}"
  echo "[INFO] Refreshed AGENTS.md reapply guardrails for ${tag_name}"
}

update_readme_build_badge() {
  local tag_name="$1"
  local readme_path="README.md"
  local tmp_file=""

  [[ -f "${readme_path}" ]] || return 0

  # Remove the Codex build badge line entirely
  tmp_file="$(mktemp)"
  perl -0pe 's|!\[Codex build\]\(https://img\.shields\.io/static/v1\?label=codex%20build&message=[^&)]*&color=2ea043\)\n*||g' \
    "${readme_path}" > "${tmp_file}"

  if cmp -s "${readme_path}" "${tmp_file}"; then
    rm -f "${tmp_file}"
    return 0
  fi

  mv "${tmp_file}" "${readme_path}"
  git add "${readme_path}"
  echo "[INFO] Removed README.md build badge"
}

path_exists_in_ref() {
  local ref="$1"
  local path="$2"
  git cat-file -e "${ref}:${path}" 2>/dev/null
}

matches_release_carry_over_path() {
  local path="$1"

  case "${path}" in
    .github/workflows/rust-release.yml)
      return 0
      ;;
    .github/scripts/install-musl-build-tools.sh)
      return 0
      ;;
    .github/scripts/rusty_v8_bazel.py)
      return 0
      ;;
    codex-cli/package.json)
      return 0
      ;;
    codex-cli/bin/codex.js)
      return 0
      ;;
    codex-cli/bin/rg)
      return 0
      ;;
    codex-cli/scripts/build_npm_package.py)
      return 0
      ;;
    codex-cli/scripts/install_native_deps.py)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

remove_path_from_new_branch() {
  local path="$1"

  if git ls-files --error-unmatch -- "${path}" >/dev/null 2>&1; then
    git rm -r -f -- "${path}" >/dev/null
    echo "[INFO] Removed ${path} to match OLD_BRANCH deletion"
  elif [[ -e "${path}" || -L "${path}" ]]; then
    rm -rf -- "${path}"
    echo "[INFO] Removed untracked ${path} to match OLD_BRANCH deletion"
  else
    echo "[INFO] ${path} already absent; deletion already matches OLD_BRANCH"
  fi
}

apply_release_carry_over_changes() {
  local base_commit="$1"
  local old_branch="$2"
  local status=""
  local path=""
  local old_path=""
  local new_path=""
  local matched=0

  while IFS= read -r -d '' status; do
    case "${status}" in
      R*|C*)
        IFS= read -r -d '' old_path || die "Malformed diff stream for ${status}"
        IFS= read -r -d '' new_path || die "Malformed diff stream for ${status}"

        if ! matches_release_carry_over_path "${old_path}" && ! matches_release_carry_over_path "${new_path}"; then
          continue
        fi

        matched=1
        if [[ "${status}" == R* && "${old_path}" != "${new_path}" ]]; then
          remove_path_from_new_branch "${old_path}"
        fi

        if path_exists_in_ref "${old_branch}" "${new_path}"; then
          copy_entry_from_old_branch "${old_branch}" "${new_path}"
        else
          remove_path_from_new_branch "${new_path}"
        fi
        ;;
      *)
        IFS= read -r -d '' path || die "Malformed diff stream for ${status}"

        if ! matches_release_carry_over_path "${path}"; then
          continue
        fi

        matched=1
        if path_exists_in_ref "${old_branch}" "${path}"; then
          copy_entry_from_old_branch "${old_branch}" "${path}"
        else
          remove_path_from_new_branch "${path}"
        fi
        ;;
    esac
  done < <(git diff --name-status -z --find-renames "${base_commit}..${old_branch}")

  if [[ "${matched}" == "0" ]]; then
    echo "[INFO] No npm/release/CI carry-over changes detected from ${old_branch}"
  fi
}

carry_over_commit_message() {
  local old_branch="$1"
  printf 'chore: copy reapply carry-over files from %s\n' "${old_branch}"
}

resolve_carry_over_base_commit() {
  if [[ -n "${OLD_BASE_TAG}" ]]; then
    git rev-parse "${OLD_BASE_TAG}^{commit}"
    return 0
  fi

  git merge-base "${TAG}" "${OLD_BRANCH}" 2>/dev/null || die "Unable to compute merge-base between ${TAG} and ${OLD_BRANCH}. Pass --old-base-tag."
}

readonly REAPPLY_COPY_PATHS=(
  "AGENTS.md"
  "README.md"
  "CHANGED.md"
  ".agents/skills"
)

readonly REQUIRED_NPM_RELEASE_COPY_PATHS=(
  ".github/scripts/install-musl-build-tools.sh"
  ".github/scripts/rusty_v8_bazel.py"
  "codex-cli/package.json"
  "codex-cli/bin/codex.js"
  "codex-cli/bin/rg"
  "codex-cli/scripts/build_npm_package.py"
  "codex-cli/scripts/install_native_deps.py"
)

readonly NPM_RELEASE_SKILL_REF=".agents/skills/codex-upstream-reapply/references/npm-release.md"

validate_old_branch_is_synced_with_main() {
  local old_branch="$1"
  local main_ref="${MAIN_REF}"
  local behind=""
  local ahead=""

  if [[ "${ALLOW_UNSYNCED_OLD_BRANCH}" == "1" ]]; then
    echo "[WARN] Skipping OLD_BRANCH sync validation with ${main_ref} (--allow-unsynced-old-branch)."
    return 0
  fi

  if [[ -z "${main_ref}" ]] || ! git rev-parse --verify --quiet "${main_ref}^{commit}" >/dev/null; then
    die "Missing MAIN_REF '${main_ref}'; fetch it first (for example: git fetch origin main) or pass --main-ref <ref>."
  fi

  if git merge-base --is-ancestor "${main_ref}" "${old_branch}" \
    || git diff --quiet "${main_ref}" "${old_branch}"; then
    if [[ "${old_branch}" != "${main_ref}" ]]; then
      ahead="$(git rev-list --count "${main_ref}..${old_branch}")"
      if [[ "${ahead}" != "0" ]]; then
        echo "[WARN] ${old_branch} has ${ahead} commit(s) not in ${main_ref}; make sure those old-branch changes are intentional."
      fi
    fi
    return 0
  fi

  behind="$(git rev-list --count "${old_branch}..${main_ref}")"
  ahead="$(git rev-list --count "${main_ref}..${old_branch}")"
  die "OLD_BRANCH ${old_branch} is not synced with ${main_ref} (behind=${behind}, ahead=${ahead}). Sync ${old_branch} with ${main_ref} first, or pass --old-branch ${main_ref} (or --allow-unsynced-old-branch to override intentionally)."
}

has_npm_release_reapply() {
  local old_branch="$1"
  path_exists_in_ref "${old_branch}" "${NPM_RELEASE_SKILL_REF}"
}

apply_required_npm_release_carry_over() {
  local old_branch="$1"
  local required_workflow=".github/workflows/rust-release.yml"
  local workflow_path=""
  local path=""

  path_exists_in_ref "${old_branch}" "${required_workflow}" \
    || die "OLD_BRANCH has ${NPM_RELEASE_SKILL_REF} but is missing ${required_workflow}"

  echo "[INFO] Applying mandatory npm-release carry-over from ${old_branch}..."
  copy_entry_from_old_branch "${old_branch}" "${required_workflow}"

  while IFS= read -r workflow_path; do
    [[ -n "${workflow_path}" ]] || continue
    [[ "${workflow_path}" == "${required_workflow}" ]] && continue
    remove_path_from_new_branch "${workflow_path}"
  done < <(git ls-files '.github/workflows/*')

  for path in "${REQUIRED_NPM_RELEASE_COPY_PATHS[@]}"; do
    copy_entry_from_old_branch "${old_branch}" "${path}"
  done
}

REMOTE="upstream"
TAG_PATTERN="rust-*"
TAG=""
OLD_BRANCH=""
MAIN_REF="origin/main"
NEW_BRANCH=""
OLD_BASE_TAG=""
OUT_DIR=""
COPY_ALL=0
COPY_DOCS=1
NO_FETCH=0
AUTO_NEW_BRANCH=0
ALLOW_UNSYNCED_OLD_BRANCH=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --remote)
      REMOTE="${2:-}"
      shift 2
      ;;
    --tag)
      TAG="${2:-}"
      shift 2
      ;;
    --tag-pattern)
      TAG_PATTERN="${2:-}"
      shift 2
      ;;
    --old-branch)
      OLD_BRANCH="${2:-}"
      shift 2
      ;;
    --main-ref)
      MAIN_REF="${2:-}"
      shift 2
      ;;
    --new-branch)
      NEW_BRANCH="${2:-}"
      shift 2
      ;;
    --old-base-tag)
      OLD_BASE_TAG="${2:-}"
      shift 2
      ;;
    --out)
      OUT_DIR="${2:-}"
      shift 2
      ;;
    --copy-all)
      COPY_ALL=1
      shift
      ;;
    --no-copy-docs)
      COPY_DOCS=0
      shift
      ;;
    --allow-unsynced-old-branch)
      ALLOW_UNSYNCED_OLD_BRANCH=1
      shift
      ;;
    --no-fetch)
      NO_FETCH=1
      shift
      ;;
    -h|--help)
      print_usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1 (use --help)"
      ;;
  esac
done

require_git_repo
ensure_no_in_progress_ops

if [[ "${NO_FETCH}" != "1" ]]; then
  echo "[INFO] Fetching tags matching ${TAG_PATTERN} from ${REMOTE} (best-effort)..."
  if ! git fetch "${REMOTE}" "$(tag_refspec)" --prune; then
    echo "[WARN] git fetch failed; continuing with local refs."
  fi

  if [[ "${MAIN_REF}" == */* ]]; then
    main_remote="${MAIN_REF%%/*}"
    main_branch="${MAIN_REF#*/}"
    if git remote get-url "${main_remote}" >/dev/null 2>&1; then
      echo "[INFO] Fetching ${main_branch} from ${main_remote} for OLD_BRANCH sync validation..."
      if ! git fetch "${main_remote}" "${main_branch}"; then
        die "Unable to fetch ${MAIN_REF}. Check your network/remotes, or pass --no-fetch / --allow-unsynced-old-branch intentionally."
      fi
    else
      echo "[WARN] Remote '${main_remote}' not found; using existing ref ${MAIN_REF} for sync validation."
    fi
  fi
fi

if [[ -z "${OLD_BRANCH}" ]]; then
  OLD_BRANCH="$(git rev-parse --abbrev-ref HEAD)"
fi

[[ -n "${OLD_BRANCH}" ]] || die "--old-branch resolved to empty"
[[ "${OLD_BRANCH}" != "HEAD" ]] || die "Detached HEAD; pass --old-branch <name>."

validate_old_branch_is_synced_with_main "${OLD_BRANCH}"

if [[ -z "${TAG}" ]]; then
  if ! TAG="$(latest_stable_tag)"; then
    echo "[INFO] Available tags matching ${TAG_PATTERN} (newest first):"
    list_tags | head -n 50
    die "No stable Rust release tag found under ${TAG_PATTERN}. Pass --tag explicitly."
  fi
  echo "[INFO] Auto-selected latest stable Rust tag: ${TAG}"
fi

tag_name="${TAG#refs/tags/}"
tag_matches_pattern "${tag_name}" || die "Selected tag ${TAG} does not match --tag-pattern ${TAG_PATTERN}"
git show-ref --verify --quiet "refs/tags/${tag_name}" || die "Tag not found: ${TAG}. If it exists upstream but was filtered out, retry with --tag-pattern <glob>."

if [[ -z "${NEW_BRANCH}" ]]; then
  NEW_BRANCH="feat/${tag_name}"
  AUTO_NEW_BRANCH=1
fi

if [[ "${AUTO_NEW_BRANCH}" == "1" ]]; then
  if [[ "${OLD_BRANCH}" == "${tag_name}" || "${OLD_BRANCH}" == "${NEW_BRANCH}" ]]; then
    echo "[OK] Current branch ${OLD_BRANCH} already matches the latest stable tag ${tag_name}; nothing to do."
    exit 0
  fi
fi

if [[ "${NEW_BRANCH}" == "${OLD_BRANCH}" ]]; then
  die "--new-branch must differ from --old-branch"
fi

if git show-ref --verify --quiet "refs/heads/${NEW_BRANCH}"; then
  die "Branch already exists: ${NEW_BRANCH}"
fi

if [[ "$(git rev-parse --abbrev-ref HEAD)" == "${OLD_BRANCH}" ]]; then
  if [[ -n "$(git status --porcelain)" ]]; then
    die "Working tree is dirty on ${OLD_BRANCH}. Commit or stash first."
  fi
fi

if [[ -z "${OUT_DIR}" ]]; then
  repo_root="$(git rev-parse --show-toplevel)"
  repo_name="$(basename "${repo_root}")"
  ts="$(timestamp_utc)"
  tag_dir="${TAG//\//-}"
  OUT_DIR="/tmp/codex-upstream-reapply/${repo_name}/${OLD_BRANCH}/${tag_dir}/${ts}"
fi

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bundle_script="${script_dir}/prepare_reimplementation_bundle.sh"

bundle_args=(--old-branch "${OLD_BRANCH}" --base-ref "${TAG}" --remote "${REMOTE}" --out "${OUT_DIR}")
bundle_args+=(--tag-pattern "${TAG_PATTERN}")
if [[ -n "${OLD_BASE_TAG}" ]]; then
  bundle_args+=(--old-base-tag "${OLD_BASE_TAG}")
fi
if [[ "${COPY_ALL}" == "1" ]]; then
  bundle_args+=(--copy-all)
fi
if [[ "${COPY_DOCS}" != "1" ]]; then
  bundle_args+=(--no-copy-docs)
fi
if [[ "${NO_FETCH}" == "1" ]]; then
  bundle_args+=(--no-fetch)
fi

echo "[INFO] Creating re-implementation bundle..."
"${bundle_script}" "${bundle_args[@]}"

carry_over_base_commit="$(resolve_carry_over_base_commit)"

echo "[INFO] Creating new branch ${NEW_BRANCH} from tag ${TAG}..."
git switch -c "${NEW_BRANCH}" "${TAG}"

echo "[INFO] Copying fixed carry-over files from ${OLD_BRANCH}..."
for path in "${REAPPLY_COPY_PATHS[@]}"; do
  copy_entry_from_old_branch "${OLD_BRANCH}" "${path}"
done
refresh_reapply_guardrails "${tag_name}"
update_readme_build_badge "${tag_name}"

if has_npm_release_reapply "${OLD_BRANCH}"; then
  apply_required_npm_release_carry_over "${OLD_BRANCH}"
fi

echo "[INFO] Replaying npm/release/CI carry-over changes from git diff..."
apply_release_carry_over_changes "${carry_over_base_commit}" "${OLD_BRANCH}"

if ! git diff --cached --quiet; then
  carry_over_commit_msg="$(carry_over_commit_message "${OLD_BRANCH}")"
  if git commit -m "${carry_over_commit_msg}"; then
    echo "[OK] Committed reapply carry-over file copy"
  else
    echo "[WARN] Unable to commit copied carry-over files (git user.name/user.email?)."
    echo "[WARN] Commit manually with: git commit -m \"${carry_over_commit_msg}\""
  fi
fi

if has_npm_release_reapply "${OLD_BRANCH}"; then
  echo "[INFO] Release CI sync is deferred until npm/release work is complete."
  echo "[INFO] Before the final commit/push, read references/release-ci-sync.md."
fi

echo "[OK] New branch created: ${NEW_BRANCH}"
echo "[OK] Bundle: ${OUT_DIR}"
echo
echo "Next:"
echo "  - Read intent docs in ${OUT_DIR}/old/"
echo "  - Use: git show ${OLD_BRANCH}:path/to/file"
echo "  - Re-implement changes on ${NEW_BRANCH}"
