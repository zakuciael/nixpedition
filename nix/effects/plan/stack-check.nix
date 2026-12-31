{
  # GitHub REST 2026-03-10, stack 93 and PR 92. Stack entries omit repo.full_name.
  perSystem =
    { pkgs, ... }:
    {
      checks.terranix-stack = pkgs.runCommand "terranix-stack" { nativeBuildInputs = [ pkgs.jq ]; } ''
        request=${./fixtures/pr.json}
        stack() {
          jq -ce --arg repo zakuciael/nixpedition --argjson number "$(jq -r .number "$request")" \
            --arg head "$(jq -r .head.sha "$request")" --arg base "$(jq -r .stack.base.sha "$request")" \
            --arg preview "$2" --slurpfile response "$1" -f ${./stack.jq} "$request"
        }
        response=${./fixtures/stack.json}
        stack "$response" "" | jq -e '.layers | map(.number) == [91,92]'
        jq --slurpfile response "$response" '. + $response[0].pull_requests[0]' "$request" > lower
        request=lower
        stack "$response" "" | jq -e '.layers[-1].number == 92'
        stack "$response" full | jq -e '.layers | map(.number) == [91]'
        jq '.pull_requests[0].head.repo.url += "-fork"' ${./fixtures/stack.json} > fork
        if stack fork ""; then exit 1; fi
        touch "$out"
      '';
    };
}
