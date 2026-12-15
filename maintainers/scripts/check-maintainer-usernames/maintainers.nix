let
  lib = import <nixpkgs/lib>;
in
lib.pipe lib.maintainers [
  (builtins.mapAttrs (n: v: v // { attrName = n; }))
  builtins.attrValues
  builtins.toJSON
]
