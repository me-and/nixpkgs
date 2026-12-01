{
  callPackage,
  fetchgit,
  jq,
  lib,
}:
let
  inherit (callPackage ./common.nix { inherit fetchgit; })
    repos
    fetch
    failure
    mainHash
    firstHash
    subtreeHash
    ;
in
lib.mapAttrs fetch {
  head = {
    hash = mainHash;
  };
  commit-without-remote-head = {
    url = "file://${repos}/no-head.git";
    rev = "1b1ead0d3bcbf0debe2c28d6e4c526dce0f45953";
    hash = "sha512-WasiJct2KfSTro9PAUlpvk4Fpvnwr9jxPKAYMKvQwfIh8/mt4I8vOCT0Bx2lOVOCalTSfSTqkRjwM1F3ZOVmLw==";
  };
  qualified-branch = {
    rev = "refs/heads/release";
    hash = mainHash;
  };
  unqualified-tag = {
    rev = "release";
    hash = firstHash;
  };
  hexadecimal-tag = {
    tag = "deadbeef";
    hash = firstHash;
  };
  tag-hook = {
    tag = "release";
    branchName = "custom/branch";
    nativeBuildInputs = [ jq ];
    derivationArgs.env.TEST_VALUE = "from env";
    netrcPhase = ''echo "machine example.invalid login fixture" > netrc'';
    preFetch = ''
      test ! -e "$out"
      test -f "$NETRC"
      export MARKER=$(jq -nr --arg v "$TEST_VALUE" '$v')
    '';
    postCheckout = ''
      test "$(cat "$HOME/.netrc")" = 'machine example.invalid login fixture'
      test "$MARKER" = 'from env'
      test "$(git -C "$out" branch --show-current)" = custom/branch
      test "$(git -C "$out" describe)" = release
      test "$(git -C "$out" rev-parse --is-shallow-repository)" = true
      echo checked > "$out/hook"
    '';
    postFetch = ''
      test ! -e "$out/.git"
      grep -Fx checked "$out/hook"
      echo postFetch >> "$out/hook"
    '';
    hash = "sha256-F5kwa+HEwKXzas8uIGypaNdSHAu+CEm0NJa8VxuvsMs=";
  };
  shallow-with-tags = {
    fetchTags = true;
    postFetch = ''
      test "$(git -C "$out" rev-parse --is-shallow-repository)" = true
      git -C "$out" show-ref --verify refs/tags/release
      rm -rf "$out/.git"
    '';
    hash = mainHash;
  };
  deep-without-dotgit = {
    deepClone = true;
    leaveDotGit = false;
    postCheckout = ''
      test "$(git -C "$out" rev-list --count HEAD)" = 2
      test -z "$(git -C "$out" tag -l)"
    '';
    hash = mainHash;
  };
  deep-with-tags = {
    deepClone = true;
    fetchTags = true;
    postFetch = ''
      test "$(git -C "$out" rev-list --count HEAD)" = 2
      test "$(git -C "$out" branch --show-current)" = fetchgit
      test -z "$(git -C "$out" remote)"
      git -C "$out" show-ref --verify refs/tags/deadbeef
      rm -rf "$out/.git"
    '';
    hash = mainHash;
  };
  per-url-proxies = {
    preFetch = ''
      export FETCHGIT_HTTP_PROXIES="https://one.invalid http://proxy1.invalid https://two.invalid http://proxy2.invalid"
    '';
    postCheckout = ''
      test "$(git -C "$out" config --get-urlmatch http.proxy https://one.invalid/repo)" = http://proxy1.invalid
      test "$(git -C "$out" config --get-urlmatch http.proxy https://two.invalid/repo)" = http://proxy2.invalid
    '';
    hash = mainHash;
  };
  prefetch-checkout-hook = {
    preFetch = ''
      export NIX_PREFETCH_GIT_CHECKOUT_HOOK='git -C "$out" show HEAD^:version > "$out/version"'
    '';
    postCheckout = "exit 1";
    deepClone = true;
    leaveDotGit = false;
    hash = firstHash;
  };
  root-with-space = {
    rootDir = "src/two words";
    # With rootDir, checkout happens in a temporary clone. $out is only
    # populated after postCheckout, but before postFetch.
    postCheckout = ''test ! -e "$out"'';
    postFetch = ''test -f "$out/.hidden"'';
    hash = subtreeHash;
  };
  root-with-cone = {
    rootDir = "src/two words";
    sparseCheckout = [
      "src"
      "doc"
    ];
    nonConeMode = false;
    postFetch = ''test -x "$out/tool" && test -L "$out/link"'';
    hash = subtreeHash;
  };
  root-file = {
    rootDir = "src/other";
    hash = "sha256-vERNjTzql0PrcdG+VLAlpmawwBO9t26BAoI9v0aNFUQ=";
  };
  root-with-implicit-dotgit = {
    rootDir = "src/two words";
    deepClone = true;
    sparseCheckout = [ ];
    nonConeMode = false;
    hash = subtreeHash;
  };
  tree-object = {
    # The tree object for 'src/two words', rather than a commit or ref.
    rev = "c65fcc843b3e7391fed2765799e451a3dad30e3e";
    hash = subtreeHash;
  };
  sparse-exclusion = {
    sparseCheckout = [
      "/src/"
      "!/src/other"
      "/version"
    ];
    nonConeMode = true;
    hash = "sha256-npQjdLqPiJENM9cSLZvWrNHB2oHHQSeSN8jTttUEkRk=";
  };
  nested-submodules = {
    rev = "refs/heads/modules";
    preFetch = "export GIT_ALLOW_PROTOCOL=file";
    postCheckout = ''test -f "$out/outer/inner/.git"'';
    hash = "sha256-S6uwneJiYWhXvx87qppdZcgALuPRPRCDiRHgBu5T38o=";
  };
  no-submodules = {
    rev = "refs/heads/modules";
    fetchSubmodules = false;
    hash = "sha256-ugcenZcZbwti0vKtDIEiqbpdRAtRGOfnY9/2Ghv7NV8=";
  };
  lfs-pointer = {
    rev = "refs/heads/lfs";
    hash = "sha256-WltQYPSIYdRy8tKT/tBvkN3H5p5cvNDOx6+z39lZCHk=";
  };
  lfs-contents = {
    rev = "refs/heads/lfs";
    fetchLFS = true;
    # git-lfs's file adapter needs an origin owned by the build user.
    preFetch = ''
      cp -R ${repos}/project "$TMPDIR/origin"
      url="file://$TMPDIR/origin"
    '';
    postFetch = ''grep -Fx "large file contents" "$out/payload"'';
    hash = "sha256-74mk4kjqyDtQU3kEHjA0hHlr5rdp1hwE0WjSRPjfqyA=";
  };
}
// {
  # A bare non-hex rev names a tag, even when a branch with that name exists.
  bare-branch = failure "bare-branch" { rev = "main"; } "refs/tags/main";
  blob-object = failure "blob-object" {
    rev = "e019be006cf33489e2d0177a3837a2384eddebc5";
  } "Unrecognized git object type: blob";
  missing-root = failure "missing-root" { rootDir = "nosuchdir"; } "nosuchdir";
  excluded-root = failure "excluded-root" {
    rootDir = "src/two words";
    sparseCheckout = [ "/doc/" ];
  } "src/two words";
  checkout-hook-failure = failure "checkout-hook-failure" {
    postCheckout = "echo 'failing checkout hook' >&2; exit 1";
  } "failing checkout hook";
  postfetch-hook-failure = failure "postfetch-hook-failure" {
    postFetch = "echo 'failing postFetch hook' >&2; exit 1";
  } "failing postFetch hook";
}
