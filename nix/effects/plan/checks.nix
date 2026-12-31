{
  perSystem =
    { pkgs, ... }:
    {
      checks.terranix-plan-review = pkgs.runCommand "terranix-plan-review" { } ''
        render() {
          ${pkgs.python3}/bin/python -I -B ${./renderer} --head fixture "$@"
        }
        # The provider decides sensitivity, including on removed values and nested collections.
        render > comment <<'JSON'
        {
          "format_version": "1.2", "errored": false, "planned_values": {},
          "resource_changes": [{
            "type":"terraform_data","name":"example","address":"terraform_data.example[\"dynamic.key\"]",
            "change":{
              "actions":["update"],
              "before":{"input":{"tags":{"role":"web"},"removed":"private-old","ttl":120},
                        "output":{"visible":"public","key":"private-nested"}},
              "after":{"input":{"tags":{"role":"api","nullable":null},"api_token":"public-label","ttl":300}},
              "before_sensitive":{"input":{"removed":true},"output":{"key":true}},
              "after_unknown":{"output":true}
            }
          },{
            "type":"aws_instance","name":"api","address":"aws_instance.api",
            "change":{"actions":["delete","create"],"before":{"size":1},"after":{"size":2,"rules":[{"id":"private-id"}]},
                      "after_sensitive":{"rules":[true]},"replace_paths":[["size"]]}
          },{
            "type":"terraform_data","name":"new","address":"terraform_data.new",
            "previous_address":"terraform_data.old[\"legacy.key\"]",
            "change":{"actions":["no-op"],"before":{"name":"private-move"},"after":{"name":"private-move"},
                      "before_sensitive":{"name":true}}
          }],
          "output_changes":{"token":{"actions":["create"],"after":"public-name"},
                            "result":{"actions":["create"],"after":"private-output","after_sensitive":true}}
        }
        JSON
        grep -F 'terraform_data.example["dynamic.key"]' comment
        grep -F 'terraform_data.old["legacy.key"]' comment
        grep -F '0 to create · 1 to update · 1 to replace · 0 to delete' comment
        test "$(grep -Fxc '<details open>' comment)" = 1
        grep -A1 -Fx '<details open>' comment | grep -F 'In-place updates (1)'
        grep -F 'No new resources will be created.' comment
        grep -F 'Replacements (1)</strong> · ⚠️ Possible downtime' comment
        grep -F '1 -> 2  # forces replacement' comment
        grep -F '"web" -> "api"' comment
        grep -F '120 -> 300' comment
        grep -E '\+ nullable += null' comment
        grep -F 'public-label' comment
        grep -F 'public-name' comment
        grep -F '"visible": "public"' comment
        if grep -Fq 'private-' comment; then exit 1; fi
        render <<'JSON' | grep -F 'No global infrastructure changes'
        {"format_version":"1.2","errored":false,"planned_values":{},
         "resource_changes":[{"change":{"actions":["no-op"]}}],"output_changes":{"x":{"actions":["no-op"]}}}
        JSON
        # Use the actual CLI transcript. Ensure that no second filter changes its contents.
        export HOME="$TMPDIR" CHECKPOINT_DISABLE=1
        tofu=${pkgs.lib.getExe pkgs.opentofu}
        cat > main.tf.json <<'JSON'
        {"resource":{"terraform_data":{"demo":{"input":{
          "apiKey":"public-example","nested":["''${sensitive(\"private-masked\")}"]
        }}}}}
        JSON
        "$tofu" init -input=false >/dev/null
        "$tofu" plan -input=false -out=plan >/dev/null
        "$tofu" show -no-color plan > cli
        "$tofu" show -json plan | render --cli cli > rendered
        grep -E '\+ apiKey += "public-example"' rendered
        grep -F '(sensitive value)' rendered
        if grep -Fq 'private-' rendered; then exit 1; fi
        sed -n '/Terraform output<\/strong>/,$p' rendered | sed '1,3d; /^```$/,$d' > captured
        cmp cli captured
        touch "$out"
      '';
    };
}
