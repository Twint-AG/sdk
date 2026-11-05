#!/usr/bin/env bash
# Deletes renovate/* branches that are already merged and have no open merge
# request. Runs before Renovate in the scheduled renovate job.
#
# renovate/* is a protected branch pattern. GitLab rejects deleting protected
# branches over git ("You can only delete protected branches using the web
# interface"), which is how Renovate deletes branches, and the merge request's
# "delete source branch" does not remove them either. Merged branches therefore
# stay behind. When the next release of that dependency appears, Renovate finds
# the branch and reuses it, and an existing branch skips the minimumReleaseAge
# guard that only blocks branch *creation*. The result is a merge request for a
# release that is still in its cooldown, holding one of the prConcurrentLimit
# slots. The REST API may delete protected branches, so do it here.
#
# "merged" is relative to the default branch, which is the only base branch
# Renovate targets. GitLab does not report a branch as merged while its tip is
# the default branch's HEAD, which is exactly the state a fast-forward merge
# leaves behind, so such branches count as merged too. Set DRY_RUN to list the
# branches without deleting them.

set -euo pipefail

: "${CI_API_V4_URL:?must be set}"
: "${CI_PROJECT_ID:?must be set}"
: "${CI_DEFAULT_BRANCH:?must be set}"
: "${RENOVATE_TOKEN:?must be set}"

prefix='renovate/'
project_url="${CI_API_V4_URL}/projects/${CI_PROJECT_ID}"

api() {
    curl --fail --silent --show-error --header "PRIVATE-TOKEN: ${RENOVATE_TOKEN}" "$@"
}

uri() {
    jq --raw-output --null-input --arg value "$1" '$value | @uri'
}

head="$(api "${project_url}/repository/branches/$(uri "$CI_DEFAULT_BRANCH")" | jq --raw-output .commit.id)"

merged=()
page=1
while :; do
    response="$(api --get "${project_url}/repository/branches" \
        --data-urlencode "search=${prefix}" --data "per_page=100" --data "page=${page}")"
    while IFS= read -r branch; do
        [ -n "$branch" ] && merged+=("$branch")
    done < <(jq --raw-output --arg prefix "$prefix" --arg head "$head" \
        '.[] | select((.name | startswith($prefix)) and (.merged or .commit.id == $head)) | .name' <<<"$response")
    [ "$(jq length <<<"$response")" -lt 100 ] && break
    page=$((page + 1))
done

for branch in "${merged[@]}"; do
    open="$(api --get "${project_url}/merge_requests" \
        --data "state=opened" --data-urlencode "source_branch=${branch}" | jq length)"
    if [ "$open" -gt 0 ]; then
        echo "Keeping ${branch}: it has an open merge request"
        continue
    fi
    if [ -n "${DRY_RUN:-}" ]; then
        echo "Would delete merged branch ${branch}"
        continue
    fi
    echo "Deleting merged branch ${branch}"
    api --request DELETE "${project_url}/repository/branches/$(uri "$branch")"
done
