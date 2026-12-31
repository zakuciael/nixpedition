{
  # Trimmed GET /commits/7dad89c10778f0b6a40e0c41761cac94d839fba4/pulls
  # on GitHub REST 2026-03-10. No merged or merge_commit_sha fields.
  perSystem =
    { pkgs, ... }:
    {
      checks.terranix-merged-pr =
        pkgs.runCommand "terranix-merged-pr" { nativeBuildInputs = [ pkgs.jq ]; }
          ''
            verify() {
              jq -e --arg repo zakuciael/nixpedition --argjson expected "$1" -f ${./merged.jq} "$2"
            }
            merged=${./fixtures/merged.json}
            verify null "$merged" | jq -e '.number == 90'
            verify 90 "$merged"
            if verify 89 "$merged"; then exit 1; fi
            for change in '.[0].merged_at = null' '.[0].head.repo.full_name = "fork/nixpedition"' '. + .'; do
              jq "$change" "$merged" > invalid
              if verify null invalid; then exit 1; fi
            done
            touch "$out"
          '';
    };

  # A native squash merge contributes one commit per PR. Walk back from
  # the push tip to the original main SHA. Only the tip is applied.
  hci-effects.terranix.apply.verify = /* bash */ ''
    reject() {
      echo "Terranix verification failed. $1" >&2
      exit 1
    }

    mergedPR() {
      api "repos/$repo/commits/$commit/pulls" |
        jq -e --arg repo "$repo" --argjson expected "$1" -f ${./merged.jq} > "$planDir/pr" ||
        reject "Expected one matching merged PR for $commit."
    }

    commit=$rev
    mergedPR null
    pr=$(jq -er .number "$planDir/pr")
    dest="$planDir/top"
    loadPlan "$pr" "$dest" ||
      reject "Missing or invalid plan for #$pr. Merge the full stack and use its top PR's plan."

    # A previous standalone PR or stack tip may now sit below a new PR,
    # even with the same head SHA. Never consume its old plan on a partial merge.
    stack=$(jq -r '.number // 0' "$dest/stack")
    if [[ $stack == 0 ]]; then
      api "repos/$repo/pulls/$pr" | jq -e '.stack == null' >/dev/null ||
        reject "PR #$pr joined a stack after planning."
    else
      api "repos/$repo/stacks/$stack" |
        jq -e --argjson id "$stack" --slurpfile saved "$dest/stack" '
          ($saved[0].layers | map(.number)) as $expected |
          .number == $id and .base.ref == "main" and .open == false and
          all(.pull_requests[]; .state == "closed") and
          ([.pull_requests[] | select(.merged_at != null) | .number]
            | .[-($expected | length):] == $expected)' >/dev/null ||
        reject "Stack #$stack was only partially merged or its tip changed."
    fi

    count=$(jq -er '.layers | length' "$dest/stack")
    mapfile -t trees < "$dest/trees"
    [[ $count -gt 0 && $count -eq ''${#trees[@]} ]] || reject "Incomplete stack manifest."
    for ((i=count-1; i>=0; i--)); do
      number=$(jq -er --argjson i "$i" '.layers[$i].number' "$dest/stack")
      if (( i < count-1 )); then mergedPR "$number"; fi
      jq -e --argjson i "$i" --slurpfile stack "$dest/stack" --slurpfile comment "$dest/comment.json" '
        .head.sha == $stack[0].layers[$i].head and $comment[0].updated_at < .merged_at
      ' "$planDir/pr" >/dev/null || reject "PR #$number or its review changed before merge."
      test "$(git rev-parse "$commit^{tree}")" = "''${trees[i]}" ||
        reject "The merged tree differs from the reviewed tree for #$number."
      commit=$(git show -s --format=%P "$commit") || reject "Cannot read the parent of #$number."
      [[ -n $commit && $commit != *" "* ]] || reject "Expected a squash commit for #$number."
    done
    jq -e '.base.ref == "main"' "$planDir/pr" >/dev/null || reject "The stack did not target main."
    test "$commit" = "$(cat "$dest/base")" || reject "The squash parent differs from the reviewed main revision."
  '';
}
