{ self, ... }:
{
  # Terranix rebuilds the attribute sets when it serializes the configuration.
  # Keep the original module definitions available for diagnostic lookups.
  # _meta is excluded from config.tf.json and the provider lock.
  flake.terranixModules.sourceLocations =
    { lib, options, ... }:
    let
      root = "${self.outPath}/";

      # Follow only the requested JSON path. Integer components index lists,
      # which the module system concatenates in definition order.
      descend =
        { path, candidates }:
        key:
        let
          next = path ++ [ key ];
          children =
            if builtins.isInt key then
              let
                items =
                  candidates
                  |> lib.concatMap (
                    parent:
                    if builtins.isList parent.value then map (value: parent // { inherit value; }) parent.value else [ ]
                  );
              in
              lib.optional (key >= 0 && key < builtins.length items) (builtins.elemAt items key)
            else
              candidates
              |> builtins.filter (parent: builtins.isAttrs parent.value && parent.value ? ${key})
              |> map (
                parent:
                let
                  pos = builtins.unsafeGetAttrPos key parent.value;
                in
                {
                  value = parent.value.${key};
                  location =
                    if pos != null && lib.hasPrefix root pos.file then
                      pos
                      // {
                        file = lib.removePrefix root pos.file;
                        path = next;
                      }
                    else
                      parent.location;
                }
              );
        in
        {
          path = next;
          candidates = children;
        };

      # A definition can generate several attributes, and multiple definitions
      # can contribute to one object. Return the actual path of each declaration
      # so callers can distinguish an enclosing declaration from an exact match.
      sourceLocations =
        path:
        let
          section = builtins.head path;
          definitions = options.${section}.definitionsWithLocations or [ ];
          initial = {
            path = [ section ];
            candidates = map (d: {
              inherit (d) value;
              location = null;
            }) definitions;
          };
        in
        if path == [ ] then
          [ ]
        else
          (lib.foldl' descend initial (builtins.tail path)).candidates
          |> map (candidate: candidate.location)
          |> builtins.filter (location: location != null)
          |> lib.unique;

      # Walk the final JSON structure so paths match the provider diagnostics.
      # Return only paths and declaration positions, never configuration values.
      collect =
        path: value:
        let
          positions = sourceLocations path;
          child = key: collect (path ++ [ key ]);
          children =
            if builtins.isAttrs value then
              builtins.attrNames value |> lib.concatMap (key: child key value.${key})
            else if builtins.isList value then
              value |> lib.imap0 child |> lib.concatLists
            else
              [ ];
        in
        lib.optional (positions != [ ]) { inherit path positions; } ++ children;
    in
    {
      _meta = {
        inherit sourceLocations;
        collectSourceLocations = collect [ ];
      };
    };
}
