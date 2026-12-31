# shellcheck shell=bash
# shellcheck disable=SC2034  # VIEW, POL, ENVV and TURNS are read by the scripts that source this file
# Shared by fix.sh and advice.sh: the guard prelude every headless run passes before it is spawned (docs/adr/0002,
# docs/adr/0003). Source it after bin/mqlib.sh with PROFILE, REPO and MQ_RUN set; it defines functions only.
#   guard_pr PR LOG_FN   the kill switch, a fork, an author outside the Policy's allow_logins (plus the owner), a PR
#                        that is not open. With GUARD_BOT=1 (a bot Fix run, mq bots) the author must be in bots.logins
#                        instead (default dependabot[bot]), and the owner is not enough. Sets VIEW (the PR's JSON) and POL (the Policy file). Returns 0 to go on,
#                        3 for the kill switch, 4 refused, 6 GitHub or the Policy could not be read. A refusal Blocks
#                        the PR. LOG_FN is called with the outcome word.
#   run_env NAME=VALUE...  sets ENVV: the allow-listed environment (HOME, PATH, locale, MQ_FIX_PASS_ENV) plus the
#                        pairs given. GH_TOKEN, GITHUB_TOKEN and their enterprise forms never pass.
#   turns_flag N         sets TURNS to (--max-turns N) when this claude has the flag, else to () with a note.

guard_pr() {
  local pr="$1" lg="$2" owner author
  if stop_all_set; then echo "the kill switch is on; no run for #$pr" >&2; "$lg" killed; return 3; fi
  VIEW="$(gh pr view "$pr" -R "$REPO" --json isCrossRepository,headRepositoryOwner,author,headRefName,headRefOid,isDraft,state 2>/dev/null)"
  jq -e . >/dev/null 2>&1 <<<"$VIEW" || { echo "could not read #$pr from GitHub" >&2; "$lg" github; return 6; }
  owner="${REPO%%/*}"
  # jq's // treats false as missing, so the boolean is read with no default: anything but false is a fork.
  if [ "$(jq -r .isCrossRepository <<<"$VIEW")" != false ] || { [ -n "$(vw .headRepositoryOwner.login)" ] && [ "$(vw .headRepositoryOwner.login)" != "$owner" ]; }; then
    write_inbox "$pr" blocked "#$pr comes from a fork ($(vw .headRepositoryOwner.login)); a Fix run never works on a fork's branch." \
      "(a) fix it by hand" "(b) close it"
    "$lg" refused-fork; return 4
  fi
  POL="$(policy_file)" || { echo "could not read the Policy on ${BASE_BRANCH:-main}" >&2; "$lg" policy; return 6; }
  author="$(vw .author.login)"
  if [ -n "${GUARD_BOT:-}" ]; then
    if ! "$SKILL/bin/mqpolicy" --file "$POL" list bots.logins --default 'dependabot[bot]' | grep -qxF -- "$author"; then
      write_inbox "$pr" blocked "#$pr is authored by $author, who is not in the Policy's bots.logins; a bot Fix run is refused." \
        "(a) fix it by hand" "(b) close it"
      "$lg" refused-author; return 4
    fi
  elif ! { "$SKILL/bin/mqpolicy" --file "$POL" list allow_logins --default ''; printf '%s\n' "$owner"; } | grep -qxF -- "$author"; then
    write_inbox "$pr" blocked "#$pr is authored by $author, who is not in the Policy's allow_logins; a Fix run is refused." \
      "(a) add the login to allow_logins on the base branch" "(b) fix it by hand"
    "$lg" refused-author; return 4
  fi
  [ "$(vw .state)" = OPEN ] || { echo "#$pr is $(vw .state)" >&2; "$lg" not-open; return 4; }
  return 0
}

vw() { jq -r "$1 // empty" <<<"$VIEW"; }

run_env() {
  local k
  ENVV=()
  for k in HOME PATH USER LOGNAME LANG LC_ALL LC_CTYPE TERM TMPDIR SHELL ${MQ_FIX_PASS_ENV:-}; do
    case "$k" in GH_TOKEN|GITHUB_TOKEN|GH_ENTERPRISE_TOKEN|GITHUB_ENTERPRISE_TOKEN) continue ;; esac
    [ -n "${!k+x}" ] && ENVV+=("$k=${!k}")
  done
  ENVV+=("$@")
}

turns_flag() {
  TURNS=()
  if claude --help 2>/dev/null | grep -q -- '--max-turns'; then TURNS=(--max-turns "$1")
  else echo "this claude has no --max-turns; the run is bounded by its budget and its wall clock" >&2; fi
}
