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

if git merge-base --is-ancestor "$source" "$base"; then
    if [[ $mode == publish ]]; then exit 1; fi
    if [[ $GITHUB_EVENT_NAME == schedule ]]; then
        echo 'Already up to date.' >> "$GITHUB_STEP_SUMMARY"
        exit 0
    fi
    candidate=$base
else
    # Conflicts fail before a ref or any working file is changed.
    if ! git merge-tree --write-tree "$base" "$source" > "$RUNNER_TEMP/merge.txt"; then
        cat "$RUNNER_TEMP/merge.txt" >&2
        echo 'Merge conflicts require review. The fork is unchanged.' >> "$GITHUB_STEP_SUMMARY"
        exit 1
    fi
    tree=$(head -n 1 "$RUNNER_TEMP/merge.txt")
    # Keep the fork's automation under local control. Never grant a source update
    # permission to alter workflows, the synchronizer or the update client.
    git read-tree "$tree"
    git restore --source="$base" --staged -- .github/workflows scripts/fork scripts/sync-upstream.ps1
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
