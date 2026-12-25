# Shared by the scripts that publish to this repository's GitHub releases: dist/publish-github.sh and
# tools/compiler-artifact.sh. Sourced after dist/lib.sh, not run. dist/README.md describes the releases.
# shellcheck shell=bash

# The repository whose releases these are. GitHub's runners set GITHUB_REPOSITORY.
github_repo=${SPOOL_GITHUB_REPO:-${GITHUB_REPOSITORY:-uxsoft/rattle}}
[[ $github_repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || die "'$github_repo' isn't <owner>/<repo>"
github_releases=https://github.com/$github_repo/releases

# Runs a gh command that changes something, or with SPOOL_GITHUB_DRY_RUN only prints it.
gh_do() {
  if [ -n "${SPOOL_GITHUB_DRY_RUN:-}" ]; then
    say "would run: gh $*"
  else
    gh "$@"
  fi
}

# Prints a line for each release: its tag, whether it is a draft and whether it is a prerelease. Drafts show
# only to those who may write to the repository.
release_list() {
  gh api --paginate "repos/$github_repo/releases?per_page=100" --jq '.[] | "\(.tag_name) \(.draft) \(.prerelease)"'
}

# release_state TAG: prints none, draft or published.
release_state() {
  local list
  list=$(release_list) || die "can't list the releases of $github_repo"
  awk -v tag="$1" '
    $1 == tag && $2 == "false" { state = "published" }
    $1 == tag && $2 == "true" && state == "" { state = "draft" }
    END { print state == "" ? "none" : state }' <<< "$list"
}

# drop_drafts TAG: deletes the drafts that an earlier run left under TAG. A draft has no tag in git yet, and
# nobody could download it.
drop_drafts() {
  local ids id
  ids=$(gh api --paginate "repos/$github_repo/releases?per_page=100" \
    --jq ".[] | select(.draft and .tag_name == \"$1\") | .id") || die "can't list the releases of $github_repo"
  for id in $ids; do
    say "deleting an unfinished draft of $1"
    gh_do api --method DELETE "repos/$github_repo/releases/$id"
  done
}

# fetch_url URL FILE: downloads URL. It returns 44 if there is no such file, and stops on any other failure.
fetch_url() {
  local code status=0
  code=$(curl --proto '=https' --proto-redir '=https' --retry 5 -sSL -o "$2" -w '%{http_code}' -- "$1") || status=$?
  [ "$status" = 0 ] || die "can't download $1 (curl: $status)"
  case $code in
    200) ;;
    404) rm -f "$2"; return 44 ;;
    *) die "can't download $1: HTTP $code" ;;
  esac
}
