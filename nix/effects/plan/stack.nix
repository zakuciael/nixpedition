{
  hci-effects = { config, ... }: {
    terranix.plan.stack = /* bash */ ''
      preview=
      if [[ $NIXBOT_EVENT_KIND == comment ]]; then
        case ''${NIXBOT_COMMAND_ARGS:-} in
          full|current) preview=$NIXBOT_COMMAND_ARGS ;;
          *)
            # shellcheck disable=SC2016 # Literal Markdown code spans.
            echo 'Use `/plan full` for changes from `main` through this PR or `/plan current` for this PR alone.' |
              nixbot-pr-comment --replace-marker terranix-plan-help
            exit 0 ;;
        esac
      fi

      currentStack() {
        local id
        api "repos/$repo/pulls/$pr" > "$planDir/request" || return 1
        test "$(api "repos/$repo/git/ref/heads/main" --jq .object.sha)" = "$base" || return 1
        id=$(jq -er '.stack.number // 0' "$planDir/request") || return 1
        : > "$planDir/response"
        if [[ $id != 0 ]]; then
          api "repos/$repo/stacks/$id" > "$planDir/response" || return 1
        fi
        jq -ce --arg repo "$repo" --arg head "$head" --arg base "$base" \
          --argjson number "$pr" --arg preview "$preview" --slurpfile response "$planDir/response" \
          -f ${./stack.jq} "$planDir/request"
      }

      unavailable() {
        # Do not overwrite a newer revision's preview with a stale event.
        if [[ -n $preview ]] && jq -e --arg head "$head" '.state == "open" and .head.sha == $head' "$planDir/request" >/dev/null; then
          # shellcheck disable=SC2016 # Literal Markdown code spans.
          printf 'Terranix preview unavailable for `%.8s`. %s\n' "$head" "$1" |
            nixbot-pr-comment --replace-marker "terranix-preview-$preview"
        fi
        exit 1
      }

      checkPullRequest() {
        currentStack | cmp -s - "$planDir/stack" || unavailable "The stack changed. Retry the command."
      }

      currentStack > "$planDir/stack" || {
        if [[ -n $preview ]]; then unavailable "Check that this PR targets main or belongs to an up-to-date native stack on main."; fi
        jq -e '.stack == null and .base.ref != "main"' "$planDir/request" >/dev/null && exit 0
        exit 1
      }
      top=$(jq -er '.layers[-1].number' "$planDir/stack")
      # When a new PR joins the stack, the former tip may still have a
      # failed check. Its own event is not guaranteed to run again.
      if [[ $NIXBOT_EVENT_KIND != comment ]]; then
        while read -r number lower; do
          # The NixBot CLI only targets the event PR. Retire an existing
          # bot review on a former tip in place. Never create a lower comment.
          superseded=$(printf 'This plan is superseded. Review the full stack on #%s.\n\n<!-- nixbot:${config.terranix.marker} -->' "$top")
          planComments "$number" | jq -r --arg body "$superseded" '
            .[] | select(.body != $body) | .id | numbers' > "$planDir/obsolete"
          if [[ -s $planDir/obsolete ]]; then
            : > "$planDir/invalid"
            putStateFile "terranix-$number.age" "$planDir/invalid"
            while read -r id; do
              api --silent -X PATCH "repos/$repo/issues/comments/$id" -f body="$superseded"
            done < "$planDir/obsolete"
          fi
          api --silent -X POST "repos/$repo/check-runs" -f name=nixbot/terranix-plan \
            -f head_sha="$lower" -f status=completed -f conclusion=skipped \
            -f 'output[title]=Review the full stack plan' \
            -f "output[summary]=Merge the full stack through #$top. If this PR becomes the top, change a label to request a new plan."
        done < <(jq -r --argjson pr "$pr" --argjson top "$top" '
          .layers[:-1][] | select(.number == $pr or $pr == $top) | [.number,.head] | @tsv' "$planDir/stack")
      fi
      if [[ $top != "$pr" ]]; then exit 0; fi

      # Bind the ordered PR heads and their trees to one saved plan. A stack
      # whose branches have diverged cannot represent the cumulative checkout.
      previous=$base
      while read -r layer; do
        git merge-base --is-ancestor "$previous" "$layer" ||
          unavailable "Rebase the PR and its parent branches onto main, then retry."
        git rev-parse "$layer^{tree}"
        previous=$layer
      done < <(jq -r '.layers[].head' "$planDir/stack") > "$planDir/trees"
      test "$previous" = "$head"
    '';
  };
}
