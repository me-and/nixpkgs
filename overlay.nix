final: prev:
let
  inherit (final) lib;

  makeRelevantSrc =
    src:
    if
      builtins.isPath (src.fetcher or null)
      && lib.hasSuffix "/pkgs/build-support/fetchgit/nix-prefetch-git" (toString src.fetcher)
    then
      src
    else
      # Maybe this is something like `applyPatches`, which isn't fetchgit but
      # might have its own `src` attr that is applied to fetchgit.
      packageToSrcs src;

  packageToSrcs =
    pkg:
    let
      srcs =
        if pkg ? srcs then
          pkg.srcs
        else if pkg ? src then
          [ pkg.src ]
        else
          [ ];
      relevantSrcs = builtins.filter (x: x != null) (map makeRelevantSrc srcs);
    in
    if builtins.length relevantSrcs == 0 then
      null
    else if builtins.length relevantSrcs == 1 then
      builtins.head relevantSrcs
    else
      prev.linkFarm "${pkg.pname or pkg.name}-srcs" (
        lib.listToAttrs (
          lib.imap (n: s: {
            name = toString n;
            value = s;
          }) relevantSrcs
        )
      );

  recurse =
    input:
    if lib.isDerivation input then
      packageToSrcs input
    else if lib.isAttrs input && input.recurseForDerivations or false then
      lib.recurseIntoAttrs (lib.mapAttrs (n: v: recurse v) input)
    else if lib.isList input then
      map recurse input
    else
      { };
in
{
  srcsForTesting = lib.recurseIntoAttrs (lib.mapAttrs (_: recurse) prev);
}
