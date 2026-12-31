# The direct base of an upper PR is another branch. Only GitHub's native
# stack can establish the trunk. Ignore layers that have already landed.
def local_head:
  .head.repo.url == ("https://api.github.com/repos/" + $repo) and (.head.sha | test("^[0-9a-f]{40}$")) and
  (.number | type == "number" and . > 0 and floor == .);

. as $pr
| select(.state == "open" and local_head and .head.sha == $head and .number == $number)
| if .stack == null then
    select(.base.ref == "main" and .base.sha == $base) | [.]
  else
    select(.stack.base.ref == "main" and .stack.base.sha == $base)
    | $response[0] | select(.open and .number == $pr.stack.number and .base.ref == "main")
    | [.pull_requests[] | select(.state == "open")]
    | select(all(.[]; local_head) and (unique_by(.number) | length) == length and
             (unique_by(.head.sha) | length) == length)
    | (map(.number) | index($number)) as $i
    | select($i != null and .[$i].head.sha == $head and
             .[$i].base.ref == $pr.base.ref and .[$i].base.sha == $pr.base.sha)
    | if $preview == "" then . else .[:$i+1] end
  end
| . as $layers
| select(all(range(0; (map(.number) | index($number)) + 1); . as $i |
    $layers[$i].base.sha == (if $i == 0 then $base else $layers[$i-1].head.sha end) and
    $layers[$i].base.ref == (if $i == 0 then "main" else $layers[$i-1].head.ref end)))
| {number: $pr.stack.number, layers: map({number, head: .head.sha})}
