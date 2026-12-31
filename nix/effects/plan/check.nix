{
  # Event effects do not report a status. Only a trusted, current PR can
  # start a check. Keep it pending until both state and comment are durable.
  hci-effects.terranix.plan.check = /* bash */ ''
    finishPlanCheck() {
      api --silent -X PATCH "repos/$repo/check-runs/$checkId" \
        -f status=completed -f conclusion="$1" \
        -f 'output[title]=Global Terranix plan' -f "output[summary]=$2"
    }

    failPlanCheck() {
      rm -rf "$planDir"
      finishPlanCheck failure "Planning failed for #$pr. Review the job and rerun the plan before merging." ||
        echo "Could not report the failed Terranix check." >&2
      exit 1
    }

    startPlanCheck() {
      checkId=$(api -X POST "repos/$repo/check-runs" -f name=nixbot/terranix-plan \
        -f head_sha="$head" -f status=in_progress | jq -er '.id | numbers | select(. > 0)')
      trap failPlanCheck EXIT
    }
  '';
}
