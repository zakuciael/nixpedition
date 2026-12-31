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
        # Both plans describe changes from the same state. Compare their
        # outcomes, including a reversion to the original value.
        for ttl in 120 300 600; do
          ${pkgs.jq}/bin/jq -n --argjson ttl "$ttl" '{
            format_version:"1.2", errored:false, planned_values:{},
            resource_changes:[{address:"cloudflare_dns_record.api",
              provider_name:"registry.opentofu.org/cloudflare/cloudflare",
              type:"cloudflare_dns_record", name:"api",
              change:{actions:[if $ttl == 120 then "no-op" else "update" end],
                before:{ttl:120}, after:{ttl:$ttl,content:"private-layer"},
                after_sensitive:{content:true}}}]
          }' > "$ttl.json"
        done
        for ttl in 120 600; do
          render --preview current --pr 8 --previous 7 --parent 300.json --cli cli < "$ttl.json" > layer
          grep -F "300 -> $ttl" layer
          grep -F 'Only #8, compared with #7' layer
          grep -F 'not saved for deployment' layer
          if grep -Eq 'private|Terraform output|Merging approves' layer; then exit 1; fi
        done
        # Refresh includes configuration-specific dependencies, imports and
        # data reads. Only a change to the original managed state blocks comparison.
        jq=${pkgs.jq}/bin/jq
        "$jq" '.terraform_version = "1.11.8" | .prior_state.values.root_module.resources =
          [{mode:"managed",address:"cloudflare_dns_record.api",values:{ttl:120}}]' 300.json > parent
        "$jq" '.terraform_version = "1.13.13" | .prior_state.values.root_module |= (
          .resources[0].depends_on = ["data.example"] |
          .resources += [{mode:"managed",address:"terraform_data.extra"}] |
          .child_modules = [{resources:[{mode:"data",address:"data.example"}]}]) |
          .resource_changes += [{address:"terraform_data.extra",name:"extra",type:"terraform_data",
            change:{actions:["no-op"],importing:{id:"private-id"},after:{}}}] |
          .output_changes.name = {actions:["create"],after:"private-output",after_sensitive:true}' parent > data
        render --preview current --pr 8 --previous 7 --parent parent < data > comparison
        grep -F '0 to create' comparison
        grep -F '1 to import' comparison
        if grep -Fq 'private-' comparison; then exit 1; fi
        "$jq" '.prior_state.values.root_module.resources[0].values.ttl = 600' data > drift
        if render --preview current --pr 8 --previous 7 --parent parent < drift; then exit 1; fi
        # A changed replacement is still a replacement. A pending data
        # read never creates or deletes a managed resource.
        "$jq" '.resource_changes[0].change.actions = ["delete","create"]' 300.json > replacing
        "$jq" '.resource_changes[0].change.after.ttl = 600 |
          .resource_changes += [{mode:"data",address:"data.example.info",type:"example",name:"info",
            change:{actions:["read"],after:{},after_unknown:{id:true}}}]' replacing > reading
        render --preview current --pr 8 --previous 7 --parent replacing < reading > continued
        grep -F '1 to replace' continued
        grep -F 'Data reads (1)' continued
        if grep -Fq 'Cancels the previous replacement' continued; then exit 1; fi
        render --preview current --pr 8 --previous 7 --parent reading < 120.json > reverted
        grep -F 'Cancels the previous replacement' reverted
        grep -F 'Deletions (0)' reverted
        touch "$out"
      '';
    };
}
