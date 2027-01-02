# On main, /commits/{sha}/pulls identifies the PR that introduced the commit.
# The tip establishes the PR number. Each parent must match the saved prefix.
select(type == "array" and length == 1) | .[0]
| select((.number | type == "number" and . > 0 and floor == .)
         and ($expected == null or .number == $expected)
         and (.merged_at | type == "string" and length > 0)
         and .head.repo.full_name == $repo
         and (.head.sha | test("^[0-9a-f]{40}$")))
