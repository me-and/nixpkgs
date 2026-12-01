{
  callPackage,
  fetchgit,
  jq,
  lib,
  nix,
  nix-prefetch-git,
  runCommand,
  writeText,
}:
# Behaviour that depends on environment variables read by builder.sh and
# nix-prefetch-git, typically set from a preFetch hook, and on how those
# variables interact with fetchgit arguments.
let
  inherit (callPackage ./common.nix { inherit fetchgit; })
    repos
    fetch
    failure
    failureWithCode
    mainHash
    firstHash
    subtreeHash
    ;

  # Only reachable through a URL rewrite in Git configuration.
  unreachableUrl = "https://example.invalid/project";
  gitConfig =
    marker:
    writeText "gitconfig-${marker}" ''
      [url "file://${repos}/project"]
      	insteadOf = ${unreachableUrl}
      [fetchgit]
      	marker = ${marker}
    '';
in
lib.mapAttrs fetch {
  # Any non-empty value enables deep cloning, even "0", and the deepClone
  # argument cannot turn it off again.
  deep-clone-variable = {
    deepClone = false;
    preFetch = "export NIX_PREFETCH_GIT_DEEP_CLONE=0";
    postCheckout = ''test "$(git -C "$out" rev-list --count HEAD)" = 2'';
    hash = mainHash;
  };
  # Only the exact value 1 keeps .git, overriding leaveDotGit = false.
  leave-dotgit-variable = {
    leaveDotGit = false;
    preFetch = "export NIX_PREFETCH_GIT_LEAVE_DOT_GIT=1";
    postFetch = ''
      test "$(git -C "$out" rev-parse --is-shallow-repository)" = true
      rm -r "$out/.git"
    '';
    hash = mainHash;
  };
  leave-dotgit-variable-not-one = {
    preFetch = "export NIX_PREFETCH_GIT_LEAVE_DOT_GIT=true";
    postFetch = ''test ! -e "$out/.git"'';
    hash = mainHash;
  };
  branch-name-variable = {
    preFetch = "export NIX_PREFETCH_GIT_BRANCH_NAME=from-environment";
    postCheckout = ''test "$(git -C "$out" branch --show-current)" = from-environment'';
    hash = mainHash;
  };
  branch-name-argument-wins = {
    branchName = "from-argument";
    preFetch = "export NIX_PREFETCH_GIT_BRANCH_NAME=from-environment";
    postCheckout = ''test "$(git -C "$out" branch --show-current)" = from-argument'';
    hash = mainHash;
  };
  # preFetch runs in the builder's shell, so it can replace arguments.
  prefetch-overrides-arguments = {
    preFetch = ''
      rev=refs/tags/release
      branchName=from-prefetch
    '';
    postCheckout = ''test "$(git -C "$out" branch --show-current)" = from-prefetch'';
    hash = firstHash;
  };

  # The checkout hook is evaluated inside nix-prefetch-git and can read its
  # variables. For an annotated tag, fullRev is the tag object, not the commit.
  checkout-hook-variables = {
    tag = "release";
    postCheckout = ''
      test "$dir" = "$out"
      test "$fullRev" = 06661a868b4919046d3282f5fa8b85da32150b33
      test "$humanReadableRev" = release
      test "$commitDateStrict8601" = 2001-02-03T04:05:06Z
    '';
    hash = firstHash;
  };
  checkout-hook-variables-root = {
    rootDir = "src/two words";
    postCheckout = ''
      test "$dir" != "$out"
      test -f "$dir/src/two words/.hidden"
      test "$fullRev" = 1b1ead0d3bcbf0debe2c28d6e4c526dce0f45953
      test "$humanReadableRev" = '-- none --'
    '';
    hash = subtreeHash;
  };

  # HOME is replaced and XDG and system configuration are ignored, but the
  # replacement HOME's .netrc links to the .netrc of the HOME set by preFetch.
  ambient-configuration-ignored = {
    preFetch = ''
      mkdir -p "$TMPDIR/home" "$TMPDIR/xdg/git"
      printf '[fetchgit]\n\tmarker = home\n' > "$TMPDIR/home/.gitconfig"
      printf '[fetchgit]\n\tmarker = xdg\n' > "$TMPDIR/xdg/git/config"
      printf '[fetchgit]\n\tmarker = system\n' > "$TMPDIR/system"
      echo 'machine example.invalid' > "$TMPDIR/home/.netrc"
      export HOME="$TMPDIR/home" XDG_CONFIG_HOME="$TMPDIR/xdg" GIT_CONFIG_SYSTEM="$TMPDIR/system"
    '';
    postCheckout = ''
      test "$HOME" != "$TMPDIR/home"
      test -z "''${XDG_CONFIG_HOME+set}"
      test "$GIT_CONFIG_NOSYSTEM" = 1
      test -z "$(git -C "$out" config --get-all fetchgit.marker)"
      test "$(cat "$HOME/.netrc")" = 'machine example.invalid'
    '';
    hash = mainHash;
  };
  # NETRC set by preFetch takes precedence over the one from netrcPhase.
  netrc-variable = {
    netrcPhase = "echo 'machine from-phase' > netrc";
    preFetch = ''
      echo 'machine from-prefetch' > "$TMPDIR/netrc"
      export NETRC="$TMPDIR/netrc"
    '';
    postCheckout = ''test "$(cat "$HOME/.netrc")" = 'machine from-prefetch' '';
    hash = mainHash;
  };

  git-config-global-variable = {
    url = unreachableUrl;
    preFetch = "export GIT_CONFIG_GLOBAL=${gitConfig "environment"}";
    postCheckout = ''test "$(git -C "$out" config fetchgit.marker)" = environment'';
    hash = mainHash;
  };
  git-config-file-wins = {
    url = unreachableUrl;
    gitConfigFile = gitConfig "argument";
    preFetch = "export GIT_CONFIG_GLOBAL=${gitConfig "environment"}";
    postCheckout = ''test "$(git -C "$out" config fetchgit.marker)" = argument'';
    hash = mainHash;
  };
  # Entries are appended to the caller's GIT_CONFIG_* list, not replacing it.
  git-config-count-variable = {
    url = unreachableUrl;
    preFetch = ''
      export GIT_CONFIG_COUNT=1
      export GIT_CONFIG_KEY_0=url.file://${repos}/project.insteadOf
      export GIT_CONFIG_VALUE_0=${unreachableUrl}
    '';
    postCheckout = ''
      test "$GIT_CONFIG_COUNT" -gt 1
      test "$(git -C "$out" config gc.auto)" = 0
      test "$(git -C "$out" config maintenance.auto)" = false
    '';
    hash = mainHash;
  };

  proxy-variables = {
    preFetch = ''
      export http_proxy=http://default.invalid
      # Backslash escapes are honoured, and an unpaired trailing URL is ignored.
      export FETCHGIT_HTTP_PROXIES='https://a.invalid/with\ space http://a.invalid https://unpaired.invalid'
    '';
    postCheckout = ''
      test "$(git config --global http.proxy)" = http://default.invalid
      test "$(git config --global 'http.https://a.invalid/with space.proxy')" = http://a.invalid
      test "$(git config --global --get-regexp '^http\.' | wc -l)" = 2
    '';
    hash = mainHash;
  };
  # http_proxy cannot be written to a read-only gitConfigFile, and is
  # silently dropped (contrast proxies-with-git-config-file below).
  proxy-with-git-config-file = {
    gitConfigFile = gitConfig "argument";
    preFetch = "export http_proxy=http://default.invalid";
    postCheckout = ''test -z "$(git config --global --get http.proxy)"'';
    hash = mainHash;
  };

  # The CA bundle is assigned to GIT_SSL_CAINFO without exporting it, so Git
  # only sees it if GIT_SSL_CAINFO was already in the environment, in which case
  # the caller's value is replaced.
  ssl-cainfo-not-exported = {
    preFetch = "export NIX_GIT_SSL_CAINFO=/custom/ca";
    postCheckout = ''
      test "$GIT_SSL_CAINFO" = /custom/ca
      if printenv GIT_SSL_CAINFO; then exit 1; fi
    '';
    hash = mainHash;
  };
  ssl-cainfo-replaced = {
    preFetch = "export GIT_SSL_CAINFO=/caller/ca";
    postCheckout = ''test "$(printenv GIT_SSL_CAINFO)" = "$NIX_SSL_CERT_FILE"'';
    hash = mainHash;
  };
  ssl-cainfo-nix-git-preferred = {
    preFetch = "export GIT_SSL_CAINFO=/caller/ca NIX_GIT_SSL_CAINFO=/custom/ca";
    postCheckout = ''test "$(printenv GIT_SSL_CAINFO)" = /custom/ca'';
    hash = mainHash;
  };

  reftable = {
    preFetch = "export GIT_DEFAULT_REF_FORMAT=reftable";
    postCheckout = ''test "$(git -C "$out" rev-parse --show-ref-format)" = reftable'';
    hash = mainHash;
  };
}
// {
  # Git exits 4 when it cannot write configuration.
  proxies-with-git-config-file = failureWithCode 4 "proxies-with-git-config-file" {
    gitConfigFile = gitConfig "argument";
    preFetch = "export FETCHGIT_HTTP_PROXIES='https://a.invalid http://a.invalid'";
  } "could not write config file";
  # EX_DATAERR
  reftable-leave-dotgit = failureWithCode 65 "reftable-leave-dotgit" {
    leaveDotGit = true;
    preFetch = "export GIT_DEFAULT_REF_FORMAT=reftable";
  } "cannot make a reftable-based Git repository deterministic";
  sha256-object-format = failure "sha256-object-format" {
    preFetch = "export GIT_DEFAULT_HASH=sha256";
  } "mismatched algorithms";

  # The standalone command has environment defaults that flags override.
  prefetch-command =
    runCommand "nix-prefetch-git-environment"
      {
        nativeBuildInputs = [
          jq
          nix
          nix-prefetch-git
        ];
      }
      ''
        root=$(mktemp -d)
        export NIX_REMOTE="local?root=$root"
        prefetch() { nix-prefetch-git --quiet file://${repos}/project "$@"; }

        json=$(prefetch)
        jq -e '.hash == "${mainHash}" and has("sha256")' <<< "$json"

        json=$(NIX_HASH_ALGO=sha512 prefetch)
        jq -e '.hash | startswith("sha512-")' <<< "$json"
        jq -e 'has("sha512") and (has("sha256") | not)' <<< "$json"
        NIX_HASH_ALGO=sha512 prefetch --hash sha256 | jq -e '.hash == "${mainHash}"'

        output=$(PRINT_PATH=1 prefetch)
        test "$(tail -n1 <<< "$output")" = "$(head -n-1 <<< "$output" | jq -r .path)"

        NIX_PREFETCH_GIT_DEEP_CLONE=1 prefetch | jq -e .deepClone
        NIX_PREFETCH_GIT_DEEP_CLONE=1 prefetch --no-deepClone | jq -e '.deepClone | not'
        NIX_PREFETCH_GIT_LEAVE_DOT_GIT=true prefetch | jq -e '.leaveDotGit | not'

        json=$(NIX_PREFETCH_GIT_LEAVE_DOT_GIT=1 NIX_PREFETCH_GIT_BRANCH_NAME=env prefetch)
        jq -e .leaveDotGit <<< "$json"
        grep -Fx 'ref: refs/heads/env' "$root$(jq -r .path <<< "$json")/.git/HEAD"

        json=$(NIX_PREFETCH_GIT_CHECKOUT_HOOK='echo hooked > "$dir/hooked"' prefetch)
        grep -Fx hooked "$root$(jq -r .path <<< "$json")/hooked"

        touch "$out"
      '';
}
