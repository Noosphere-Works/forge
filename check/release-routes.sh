# shellcheck shell=bash
# Checks that `release.yml` and the per-piece workflows agree with the route
# table in `plan`'s script: a route `plan` writes that `release.yml` does not
# declare as an output and call is dropped by GitHub without an error, so
# that piece would go unreleased in a green run.
#
# For each route in the table: `plan` declares the output `<route>` from its
# step's output of that name; a caller job `<route>` needs `plan`, runs only
# when that output is not `[]`, takes its matrix from it and calls
# `release-piece-<route>.yml`; and that workflow exists and holds exactly
# `build`, the route's jobs and `publish`. And the reverse: every output of
# `plan` but `releases`, every job but `plan`, and every
# `release-piece-*.yml` is a route in the table.
#
# Usage: release-routes.sh <the .github directory>. Needs yq (yq-go) and jq.
set -euo pipefail

github=$1
release=$github/workflows/release.yml
problems=

problem() {
    problems+="- $1"$'\n'
}

# The table: the one `routes='<json>'` line in `plan`'s script.
script=$(yq -r '.jobs.plan.steps[] | select(.id == "plan") | .run' "$release")
lines=$(grep -c "^ *routes='" <<< "$script" || true)
if [ "$lines" != 1 ]; then
    echo "release.yml: plan's script holds $lines route tables (routes='<json>'), not one" >&2
    exit 1
fi
routes=$(sed -n "s/^ *routes='\(.*\)'\$/\1/p" <<< "$script")
jq -e 'type == "object" and length > 0 and all(.[]; type == "array")' <<< "$routes" > /dev/null || {
    echo "release.yml: plan's route table is not an object of job lists: $routes" >&2
    exit 1
}

# `release.yml` as JSON, its YAML anchors expanded.
workflow=$(yq -o=json 'explode(.)' "$release")

for route in $(jq -r 'keys[]' <<< "$routes"); do
    file=release-piece-$route.yml

    output=$(jq -r --arg route "$route" '.jobs.plan.outputs[$route] // empty' <<< "$workflow")
    if [ -z "$output" ]; then
        problem "route $route: plan declares no output $route"
    elif [ "$output" != "\${{ steps.plan.outputs.$route }}" ]; then
        problem "route $route: plan's output $route is $output, not \${{ steps.plan.outputs.$route }}"
    fi

    caller=$(jq -c --arg route "$route" '.jobs[$route] // empty' <<< "$workflow")
    if [ -z "$caller" ]; then
        problem "route $route: release.yml has no caller job $route"
    else
        expect() {
            local field=$1 want=$2 got
            got=$(jq -r "$field // empty" <<< "$caller")
            [ "$got" = "$want" ] || problem "route $route: caller job $route has $field '$got', not '$want'"
        }
        expect .uses "./.github/workflows/$file"
        expect .needs plan
        expect .if "needs.plan.outputs.$route != '[]'"
        expect .strategy.matrix.tag "\${{ fromJSON(needs.plan.outputs.$route) }}"
    fi

    if [ ! -f "$github/workflows/$file" ]; then
        problem "route $route: $file does not exist"
    else
        want=$(jq -c --arg route "$route" '["build"] + .[$route] + ["publish"] | sort' <<< "$routes")
        got=$(yq -o=json '.jobs | keys' "$github/workflows/$file" | jq -c sort)
        [ "$want" = "$got" ] || problem "route $route: $file holds the jobs $got, not $want"
    fi
done

# The reverse: nothing routes outside the table.
for output in $(jq -r '.jobs.plan.outputs | keys[] | select(. != "releases")' <<< "$workflow"); do
    jq -e --arg output "$output" 'has($output)' <<< "$routes" > /dev/null ||
        problem "plan's output $output is no route in the table"
done
for job in $(jq -r '.jobs | keys[] | select(. != "plan")' <<< "$workflow"); do
    jq -e --arg job "$job" 'has($job)' <<< "$routes" > /dev/null ||
        problem "release.yml's job $job is no route in the table"
done
for path in "$github"/workflows/release-piece-*.yml; do
    [ -e "$path" ] || continue
    route=${path##*/release-piece-}
    route=${route%.yml}
    jq -e --arg route "$route" 'has($route)' <<< "$routes" > /dev/null ||
        problem "${path##*/} is no route in the table"
done

if [ -n "$problems" ]; then
    echo "release.yml's routes disagree:" >&2
    printf '%s' "$problems" >&2
    exit 1
fi
echo "routes agree: $(jq -r 'keys | join(", ")' <<< "$routes")"
