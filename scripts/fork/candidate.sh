#!/usr/bin/env bash
# The build and the write job reproduce the same object without sharing credentials.
set -euo pipefail

mode=${1:?expected plan or publish}
base=$(git rev-parse HEAD)
git fetch --quiet --no-tags https://github.com/HuhDept/WinRust.git refs/heads/main
source=$(git rev-parse FETCH_HEAD)
if [[ $mode == publish && "$source" != "$EXPECTED_SOURCE" ]]; then
    # Upstream may have advanced during the Windows build. Use just the tested parent.
    git merge-base --is-ancestor "$EXPECTED_SOURCE" "$source"
    source=$EXPECTED_SOURCE
fi

protected=(.github/workflows scripts/fork scripts/sync-upstream.ps1)
if [[ -n ${RESOLUTION:-} ]]; then
    # Validate in BOTH jobs. The write job never executes candidate code.
    [[ $GITHUB_EVENT_NAME == workflow_dispatch && $GITHUB_ACTOR == Xopoko ]]
    [[ $RESOLUTION =~ ^[0-9a-f]{40}$ ]]
    git fetch --quiet --no-tags origin "refs/heads/sync-review/$RESOLUTION"
    candidate=$(git rev-parse FETCH_HEAD)
    [[ $candidate == "$RESOLUTION" ]]
    read -r first second extra <<< "$(git show -s --format=%P "$candidate")"
    [[ $first == "$base" && -n $second && -z $extra ]]
    # It is OK if upstream advanced while the conflict was being resolved.
    git merge-base --is-ancestor "$second" "$source"
    if git merge-base --is-ancestor "$second" "$base"; then
        echo 'This source revision was already merged.' >&2
        exit 1
    fi
    source=$second
    git diff --exit-code --name-only "$base" "$candidate" -- "${protected[@]}"
    # Reject newly introduced conflict markers regardless of upstream whitespace.
    git -c core.whitespace=-blank-at-eol,-blank-at-eof,-space-before-tab diff --check "$base" "$candidate"
elif git merge-base --is-ancestor "$source" "$base"; then
    if [[ $mode == publish ]]; then exit 1; fi
    if [[ $GITHUB_EVENT_NAME == schedule ]] ||
        { [[ $GITHUB_EVENT_NAME == push && ${PUSH_BASE:-} =~ ^[0-9a-f]{40}$ ]] &&
          git diff --quiet "$PUSH_BASE" "$base" -- . ':(exclude).github/workflows' ':(exclude)scripts/fork' ':(exclude)docs'; }; then
        echo 'Already up to date.' >> "$GITHUB_STEP_SUMMARY"
        exit 0
    fi
    candidate=$base
else
    # Conflicts fail before a ref or any working file is changed.
    if git merge-tree --write-tree "$base" "$source" > "$RUNNER_TEMP/merge.txt"; then
        tree=$(head -n 1 "$RUNNER_TEMP/merge.txt")
    else
        result=$?
        # Only exit 1 denotes actual conflicts. Do not signal a repair on Git or network errors.
        if [[ $result == 1 ]]; then
            echo "::error title=Upstream merge conflict::$base $source"
            echo 'Merge conflicts require review. The fork is unchanged.' >> "$GITHUB_STEP_SUMMARY"
        fi
        cat "$RUNNER_TEMP/merge.txt" >&2
        exit "$result"
    fi
    # Keep the fork's automation under local control. Never grant a source update
    # permission to alter workflows, the synchronizer or the update client.
    git read-tree "$tree"
    git restore --source="$base" --staged -- "${protected[@]}"
    tree=$(git write-tree)
    export GIT_AUTHOR_NAME=Xopoko GIT_COMMITTER_NAME=Xopoko
    export GIT_AUTHOR_EMAIL=Xopoko@users.noreply.github.com GIT_COMMITTER_EMAIL=Xopoko@users.noreply.github.com
    export GIT_AUTHOR_DATE="$MERGE_DATE" GIT_COMMITTER_DATE="$MERGE_DATE"
    candidate=$(git commit-tree "$tree" -p "$base" -p "$source" -m "Merge HuhDept/WinRust at ${source:0:12}")
fi

case $mode in
    plan)
        git archive --format=tar --output="$RUNNER_TEMP/source.tar" "$candidate" -- . ':(exclude)tests/moderation'
        printf 'candidate=%s\nsource=%s\n' "$candidate" "$source" >> "$GITHUB_OUTPUT"
        echo "Build $candidate from $base and $source" >> "$GITHUB_STEP_SUMMARY"
        ;;
    publish)
        [[ $candidate == "$EXPECTED_COMMIT" && $candidate != "$base" ]]
        [[ $(git ls-remote origin refs/heads/main | cut -f1) == "$base" ]]
        git push origin "$candidate:refs/heads/main"
        ;;
    *) exit 2 ;;
esac
