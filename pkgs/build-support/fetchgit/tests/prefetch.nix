{
  callPackage,
  fetchgit,
  gitMinimal,
  jq,
  lib,
  nix,
  nix-prefetch-git,
  nix-prefetch-scripts,
  runCommand,
}:
# Tests for the standalone nix-prefetch-git command, which is used directly
# by many tools as well as by fetchgit's builder.  Where the current behaviour
# is surprising, these tests pin it so that changes are deliberate.
let
  inherit (callPackage ./common.nix { inherit fetchgit; })
    repos
    fetch
    mainHash
    firstHash
    subtreeHash
    ;

  mainBase32 = "1hp6b0wj3bi1dk6fzhpgg71h8isn76apmqvkz6fpl0l09ca8yvsv";
  mainBase16 = "5b6f8f144b80027a9df973e37a9539564704c379efc2efcc6c21ae213958e6c2";
  mainCommit = "1b1ead0d3bcbf0debe2c28d6e4c526dce0f45953";
  firstCommit = "3637ba5d756d3fbef057b0a4214329caf4f5e8d1";
  releaseTagObject = "06661a868b4919046d3282f5fa8b85da32150b33";
  subtreeObject = "c65fcc843b3e7391fed2765799e451a3dad30e3e";
  versionBlob = "e019be006cf33489e2d0177a3837a2384eddebc5";
  modulesCommit = "d02e8d1f44e4f5a88e1ebba62e9f25d774059e89";

  # Shared with fetchgit parity fetches below.
  leaveDotGitHash = "sha256-Mw2ePU4kXvFxDFcCFi2DwtNCYbXGpD1enPP7358jznU=";
  deepLeaveDotGitHash = "sha256-jWzPD19M8iIfhsDSqWcakbTlgXe3p3UOV7by52TKdOo=";
  submodulesHash = "sha256-S6uwneJiYWhXvx87qppdZcgALuPRPRCDiRHgBu5T38o=";
  submodulesLeaveDotGitHash = "sha256-N5+0mwpk33e4SSt2xhFZZOdil7uXezwaptE3yJC/OlU=";

  # Each test runs nix-prefetch-git against a private local store.
  #   prefetch ARGS...     quiet run against the fixture; prints JSON
  #   run ARGS...          any run; records stdout, stderr and $status
  #   expectStatus N       check $status from the last `run`
  #   stored JSON          path of the result in the private store
  script =
    name: text:
    runCommand "nix-prefetch-git-test-${name}"
      {
        nativeBuildInputs = [
          gitMinimal
          jq
          nix
          nix-prefetch-git
        ];
      }
      ''
            root=$(mktemp -d)
            export NIX_REMOTE="local?root=$root"
            repos=${repos}
            url=file://${repos}/project

            prefetch() { nix-prefetch-git --quiet "$url" "$@"; }
            run() {
              status=0
              nix-prefetch-git "$@" > stdout 2> stderr || status=$?
            }
            expectStatus() {
              if [[ $status != "$1" ]]; then
                echo "expected exit status $1, got $status" >&2
                cat stderr >&2
                exit 1
              fi
            }
            stored() { echo "$root$(jq -r .path <<< "$1")"; }
            inStore() {
          local matches=("$root"/nix/store/$1)
          test -e "''${matches[0]}"
        }
            writableCopy() {
              cp -R "$repos/$1" "$2"
              chmod -R u+w "$2"
            }

            ${text}

            touch "$out"
      '';
in
lib.recurseIntoAttrs {
  usage = script "usage" ''
    for args in "" "-h" "--help" "--quiet" "--rev HEAD"; do
      run $args
      expectStatus 1
      grep -F 'syntax: nix-prefetch-git [options] [URL [REVISION [EXPECTED-HASH]]]' stderr
      test ! -s stdout
    done

    # A fourth positional argument exits without any message.
    run "$url" HEAD ${mainBase32} extra
    expectStatus 1
    test ! -s stdout
    test ! -s stderr
  '';

  argument-parsing = script "argument-parsing" ''
    # Positional arguments and --url/--rev share variables; the last one wins.
    json=$(nix-prefetch-git --quiet --url file:///nonexistent "$url")
    jq -e '.url == "'"$url"'"' <<< "$json"
    run --quiet "$url" --url file:///nonexistent
    expectStatus 1
    grep -F 'Unable to checkout HEAD from file:///nonexistent.' stderr
    prefetch HEAD --rev ${firstCommit} | jq -e '.rev == "${firstCommit}"'
    nix-prefetch-git --quiet --rev ${firstCommit} "$url" HEAD | jq -e '.rev == "${mainCommit}"'

    # Positional arguments are counted separately from --url, so the first
    # one replaces the URL and the expected hash becomes the revision.
    run --quiet --url "$url" HEAD ${mainBase32}
    expectStatus 1
    grep -F 'Unable to checkout refs/tags/${mainBase32} from HEAD.' stderr

    # An option missing its value at the end is silently ignored.
    prefetch --rev | jq -e '.rev == "${mainCommit}"'
    prefetch --name | jq -e '.path | endswith("-project")'

    # Unknown options are positional arguments, so this is a tag lookup.
    run --quiet "$url" --bogus
    expectStatus 1
    grep -F 'Unable to checkout refs/tags/--bogus from' stderr

    # --hash selects the algorithm; it is not an expected hash.
    prefetch --hash sha1 | jq -e '.hash == "sha1-30UP/OVM0ZXBSLpdY3+RLzDUiL4="'

    # --out is only used with --builder.
    json=$(prefetch --out "$TMPDIR/unused")
    test ! -e "$TMPDIR/unused"
    test -d "$(stored "$json")"

    # Later flags win over earlier ones and over the environment.
    prefetch --deepClone --no-deepClone | jq -e '.deepClone == false'
    prefetch --no-deepClone --deepClone | jq -e '.deepClone == true'
    NIX_PREFETCH_GIT_DEEP_CLONE=0 prefetch | jq -e '.deepClone == true'
    NIX_PREFETCH_GIT_DEEP_CLONE=1 prefetch --no-deepClone | jq -e '.deepClone == false'

    # There is no option to undo --leave-dotGit or the other boolean flags.
    run --quiet "$url" --leave-dotGit --no-leave-dotGit
    expectStatus 1
    grep -F 'Unable to checkout refs/tags/--no-leave-dotGit from' stderr

    # Arguments are quoted safely, so spaces survive.
    prefetch --root-dir 'src/two words' | jq -e '.rootDir == "src/two words" and .hash == "${subtreeHash}"'
  '';

  revisions = script "revisions" ''
    check() {
      local rev=$1 expected=$2 hash=$3
      json=$(prefetch "$rev")
      jq -e --arg rev "$expected" --arg hash "$hash" '.rev == $rev and .hash == $hash' <<< "$json"
    }

    check HEAD ${mainCommit} ${mainHash}
    check refs/heads/main ${mainCommit} ${mainHash}
    check refs/heads/release ${mainCommit} ${mainHash}
    check ${mainCommit} ${mainCommit} ${mainHash}
    check ${firstCommit} ${firstCommit} ${firstHash}

    # Abbreviated hashes fail the shallow fetch and then succeed after the
    # deep-fetch fallback.
    check 1b1ead0 ${mainCommit} ${mainHash}
    run --quiet "$url" 1b1ead0
    expectStatus 0
    # The fallback's diagnostics are hidden by --quiet.
    test ! -s stderr
    run "$url" 1b1ead0
    grep -F "ERROR: \`git fetch' failed." stderr

    # A hash suffix matches the advertised refs by substring.
    check 0f45953 ${mainCommit} ${mainHash}

    # Ref names match the advertised refs by prefix.
    check refs/heads/rel ${mainCommit} ${mainHash}

    # Tags: the reported revision is the annotated tag object, even when the
    # requested ref only prefixes the tag name.
    check release ${releaseTagObject} ${firstHash}
    check refs/tags/release ${releaseTagObject} ${firstHash}
    check refs/tags/rel ${releaseTagObject} ${firstHash}
    # ... except when .git is kept, when it is the commit.
    prefetch refs/tags/release --leave-dotGit | jq -e '.rev == "${firstCommit}"'

    # A tree is checked out through a synthetic commit, and has no date.
    json=$(prefetch ${subtreeObject})
    jq -e '.rev == "${subtreeObject}" and .date == "" and .hash == "${subtreeHash}"' <<< "$json"

    # Unqualified non-hex names are always treated as tags.
    for rev in main v1 ${lib.toUpper mainCommit}; do
      run --quiet "$url" "$rev"
      expectStatus 1
      grep -F "Unable to checkout refs/tags/$rev from" stderr
    done

    # Hexadecimal tag names are treated as commit hashes.
    run --quiet "$url" deadbeef
    expectStatus 1
    grep -F 'Unable to checkout deadbeef from' stderr

    run --quiet "$url" ${versionBlob}
    expectStatus 1
    grep -Fx 'Unrecognized git object type: blob' stderr

    run --quiet file://${repos}/no-head.git
    expectStatus 1
    grep -F 'Unable to checkout HEAD from' stderr
  '';

  names = script "names" ''
    name() { prefetch "$@" | jq -r .path | cut -d- -f2-; }

    test "$(name)" = project
    test "$(name HEAD)" = project
    test "$(name refs/heads/main)" = project
    test "$(name ${mainCommit})" = project-1b1ead0
    test "$(name 1b1ead0)" = project-1b1ead0
    # Any lowercase alphanumeric revision is shortened, not only hashes.
    test "$(name release)" = project-release
    test "$(name refs/tags/release)" = project

    test "$(name --root-dir src)" = project-src
    test "$(name --root-dir ./src/)" = project--src-
    test "$(name --root-dir 'src/two words/')" = project-src-two-words-
    test "$(name ${firstCommit} --root-dir src)" = project-src
    test "$(name --root-dir src --name custom)" = custom
    test "$(name ${mainCommit} --name custom)" = custom

    # A trailing .git and a trailing slash are removed, and only the second
    # colon-separated field of the base name is kept.
    writableCopy project "$TMPDIR/a:b:c.git"
    test "$(nix-prefetch-git --quiet "file://$TMPDIR/a:b:c.git/" | jq -r .path | cut -d- -f2-)" = b

    # Store path names are not sanitised.
    writableCopy project "$TMPDIR/x^y"
    run --quiet "file://$TMPDIR/x^y"
    expectStatus 1
    grep -F "maybe try again with \`nix-prefetch-git --no-add-path <...>' ?" stderr
  '';

  hashes = script "hashes" ''
    json=$(prefetch)
    jq -e 'keys_unsorted | index("sha256") == 4' <<< "$json"
    jq -e '.sha256 == "${mainBase32}" and .hash == "${mainHash}"' <<< "$json"

    prefetch --hash md5 | jq -e '.md5 == "5jbqmmc6n60lq357pj71b3akbx" and .hash == "md5-fU01VjjynjIwBcYaVitesg=="'
    prefetch --hash sha1 | jq -e '.sha1 == "ps4d8c1gj5zn6pds930rblacwpy0yifz"'
    NIX_HASH_ALGO=sha512 prefetch | jq -e '.hash | startswith("sha512-")'
    NIX_HASH_ALGO=sha512 prefetch --hash sha1 | jq -e 'has("sha1")'

    # An unknown algorithm is only noticed after cloning.
    run --quiet "$url" --hash bogus
    expectStatus 1
    grep -F "unknown hash algorithm 'bogus'" stderr
    grep -F 'Switched to a new branch' stderr

    # When the expected path is not yet valid, the expected hash is compared
    # as a string with the computed base-32 hash, after the result has been
    # added to the store, so correct SRI and hex hashes are reported as
    # mismatches.  (Compare the cached case below.)
    prefetch HEAD ${mainBase32} --name base32 | jq -e '.sha256 == "${mainBase32}"'
    for hash in ${mainHash} ${mainBase16} 0000000000000000000000000000000000000000000000000000; do
      run --quiet "$url" HEAD "$hash" --name "mismatch-''${hash:0:4}"
      expectStatus 1
      grep -F "hash mismatch for URL \`$url'. Got \`${mainBase32}'; expected \`$hash'." stderr
      inStore "*-mismatch-''${hash:0:4}"
    done

    # Malformed expected hashes are rejected before cloning.
    run --quiet "$url" HEAD 0123
    expectStatus 1
    grep -F "hash '0123' has wrong length for hash algorithm 'sha256'" stderr
    if grep -F 'Initialized empty Git repository' stderr; then exit 1; fi

    # When the expected path is already valid, any hash format Nix accepts
    # succeeds: nothing is fetched (so the URL need not exist), the revision
    # and date are empty, and the expected hash is echoed back in whichever
    # format it was given.
    prefetch HEAD ${mainBase32} --name cached > /dev/null
    for hash in ${mainBase32} ${mainHash} ${mainBase16}; do
      json=$(nix-prefetch-git --quiet file:///nonexistent HEAD "$hash" --name cached)
      jq -e --arg hash "$hash" '.rev == "" and .date == "" and .sha256 == $hash and .hash == "${mainHash}"' <<< "$json"
    done

    # This includes the default name, once anything has fetched it.
    prefetch > /dev/null
    json=$(prefetch HEAD ${mainHash})
    jq -e '.rev == "" and .sha256 == "${mainHash}"' <<< "$json"
  '';

  output = script "output" ''
    run "$url" release
    expectStatus 0
    test "$(jq -c 'keys_unsorted' stdout)" = '["url","rev","date","path","sha256","hash","fetchLFS","fetchSubmodules","deepClone","fetchTags","leaveDotGit","rootDir"]'
    jq -e '.date == "2001-02-03T04:05:06Z" and .rootDir == ""' stdout
    jq -e '[.fetchLFS, .fetchSubmodules, .deepClone, .fetchTags, .leaveDotGit] == [false, false, false, false, false]' stdout
    path=$(jq -r .path stdout)
    tail -n6 stderr > summary
    diff -u summary - <<EOF

    git revision is ${releaseTagObject}
    path is $path
    git human-readable version is release
    Commit date is 2001-02-03 04:05:06 +0000
    hash is 1hvyq0ngcpxbcqralbyqx1r3mh1gp2j0gqgxdigvb5fbjhmszvk8
    EOF

    run "$url"
    grep -Fx 'git human-readable version is -- none --' stderr

    # Flags are reported as booleans.
    json=$(prefetch --deepClone --leave-dotGit --fetch-tags --root-dir src)
    jq -e '[.fetchLFS, .fetchSubmodules, .deepClone, .fetchTags, .leaveDotGit, .rootDir] == [false, false, true, true, true, "src"]' <<< "$json"

    # --quiet discards stderr on success, but replays it on failure.
    run --quiet "$url"
    test ! -s stderr
    run --quiet "$url" nonexistent
    expectStatus 1
    grep -F 'Initialized empty Git repository' stderr
    test ! -s stdout

    # PRINT_PATH appends the path when non-empty, including "0".
    output=$(PRINT_PATH=0 prefetch)
    test "$(tail -n1 <<< "$output")" = "$(head -n-1 <<< "$output" | jq -r .path)"
    test "$(PRINT_PATH= prefetch | tail -n1)" = "}"

    # --no-add-path reports the path that would have been added.
    run "$url" --no-add-path --name not-added
    expectStatus 0
    grep -F "the path for \`$url' has NOT been added to the store" stderr
    test "$(jq -r .path stdout)" = "$(jq -r .path <<< "$(prefetch --name not-added)")"

    # JSON escaping handles backslashes and quotes, but matches the literal
    # strings "^H", "^L", "^M" and three spaces, not control characters.
    weird="$TMPDIR/q\"b\\s^Hb^Lf^Mr   t"
    cp -R "$repos/project" "$weird"
    json=$(nix-prefetch-git --quiet "file://$weird" --name escaped)
    test "$(jq -r .url <<< "$json")" = "file://$TMPDIR/q\"b\\s"$'\b'b$'\f'f$'\r'r$'\t't
  '';

  clone-options = script "clone-options" ''
    git() { command git -C "$dir" "$@"; }
    fetched() { json=$(prefetch "$@"); dir=$(stored "$json"); }

    fetched
    test ! -e "$dir/.git"

    # Shallow with .git: no tags, default branch name.
    fetched --leave-dotGit
    jq -e '.hash == "${leaveDotGitHash}"' <<< "$json"
    test "$(git rev-parse --is-shallow-repository)" = true
    test "$(git symbolic-ref HEAD)" = refs/heads/fetchgit
    test -z "$(git tag)"
    test -z "$(git branch -r)"

    fetched --leave-dotGit --branch-name foo
    test "$(git symbolic-ref HEAD)" = refs/heads/foo
    jq -e '.hash == "sha256-HGGiGIPWzTumW18I0N0nySMJUvJKk5aLKNjQ1ly4BFU="' <<< "$json"
    NIX_PREFETCH_GIT_BRANCH_NAME=env prefetch --leave-dotGit --branch-name arg > out.json
    test "$(command git -C "$(stored "$(cat out.json)")" symbolic-ref HEAD)" = refs/heads/arg

    # Unlike fetchgit, a deep clone does not imply keeping .git.
    fetched --deepClone
    jq -e '.hash == "${mainHash}" and .leaveDotGit == false' <<< "$json"

    fetched --deepClone --leave-dotGit
    jq -e '.hash == "${deepLeaveDotGitHash}"' <<< "$json"
    test "$(git rev-parse --is-shallow-repository)" = false
    test "$(git rev-list --count HEAD)" = 2
    test "$(git tag | tr '\n' ' ')" = 'deadbeef release '
    test "$(git branch -a)" = '* fetchgit'

    # Tags without .git are only observable from the checkout hook.
    prefetch --fetch-tags | jq -e '.hash == "${mainHash}"'
    prefetch --deepClone --fetch-tags | jq -e '.hash == "${mainHash}"'
    fetched --fetch-tags --leave-dotGit
    jq -e '.hash == "sha256-lgbYA9APXecTmAHNlF2gNEtPgOSV45KDIRbELkXz1as="' <<< "$json"
    test "$(git tag | tr '\n' ' ')" = 'deadbeef release '
    # Tags are present but unreachable through the shallow history.
    test "$(git rev-parse --is-shallow-repository)" = true
    if git describe --tags; then exit 1; fi

    fetched refs/tags/release --leave-dotGit
    jq -e '.hash == "sha256-oRCnoGFbgjVSFGV1w0sfBoctM+VqtLPHAxpBXBccvCg="' <<< "$json"
    test -z "$(git tag)"

    # Sparse checkouts; patterns are newline-separated.
    files() { (cd "$dir" && find . -mindepth 1 | sort | tr '\n' ' '); }
    fetched --sparse-checkout src
    test "$(files)" = './src ./src/other ./src/two words ./src/two words/.hidden ./src/two words/link ./src/two words/tool ./version '
    jq -e '.hash == "sha256-AG0Hq18ycYyQGp7AHGTduN4lC//GdwkyL753lSeEC0M="' <<< "$json"
    fetched --sparse-checkout /doc/ --non-cone-mode
    test "$(files)" = './doc ./doc/manual '
    jq -e '.hash == "sha256-vL1gmqLYQ86ca3rXtI6Q+o268jFZvDTUlCfW6PriwG8="' <<< "$json"
    prefetch --sparse-checkout "$(printf 'doc\nsrc/two words')" | jq -e '.hash == "${mainHash}"'
    prefetch --non-cone-mode | jq -e '.hash == "${mainHash}"'
    # The partial clone's missing blobs break the deterministic repack.
    run --quiet "$url" --sparse-checkout doc --leave-dotGit
    expectStatus 128
    grep -F 'fatal: unable to read' stderr

    # rootDir moves the subdirectory out of the clone, leaving .git behind.
    fetched --root-dir src --leave-dotGit
    test "$(files)" = './other ./two words ./two words/.hidden ./two words/link ./two words/tool '
    jq -e '.hash == "sha256-vEaFmB0o29vzwUV/noAJip3GRvYw629+EmiUSDa29Fs=" and .leaveDotGit' <<< "$json"
    prefetch --root-dir ./src/ | jq -e '.hash == "sha256-vEaFmB0o29vzwUV/noAJip3GRvYw629+EmiUSDa29Fs="'
    run --quiet "$url" --root-dir missing
    expectStatus 1
    grep -F "mv: cannot stat" stderr
  '';

  submodules-and-lfs = script "submodules-and-lfs" ''
    export GIT_ALLOW_PROTOCOL=file
    json=$(prefetch refs/heads/modules)
    jq -e '.hash == "sha256-ugcenZcZbwti0vKtDIEiqbpdRAtRGOfnY9/2Ghv7NV8=" and .rev == "${modulesCommit}"' <<< "$json"
    test -z "$(ls -A "$(stored "$json")/outer")"

    json=$(prefetch refs/heads/modules --fetch-submodules)
    jq -e '.hash == "${submodulesHash}" and .fetchSubmodules' <<< "$json"
    grep -Fx leaf "$(stored "$json")/outer/inner/value"
    prefetch refs/heads/modules --fetch-submodules --deepClone | jq -e '.hash == "${submodulesHash}"'
    json=$(prefetch refs/heads/modules --fetch-submodules --leave-dotGit)
    jq -e '.hash == "${submodulesLeaveDotGitHash}"' <<< "$json"
    test -f "$(stored "$json")/outer/inner/.git"

    json=$(prefetch refs/heads/lfs)
    jq -e '.hash == "sha256-WltQYPSIYdRy8tKT/tBvkN3H5p5cvNDOx6+z39lZCHk=" and .fetchLFS == false' <<< "$json"
    grep -F 'version https://git-lfs.github.com/spec/v1' "$(stored "$json")/payload"

    # git-lfs's file adapter needs an origin owned by the current user.
    writableCopy project "$TMPDIR/origin"
    json=$(nix-prefetch-git --quiet "file://$TMPDIR/origin" refs/heads/lfs --fetch-lfs)
    jq -e '.hash == "sha256-74mk4kjqyDtQU3kEHjA0hHlr5rdp1hwE0WjSRPjfqyA=" and .fetchLFS' <<< "$json"
    grep -Fx 'large file contents' "$(stored "$json")/payload"
  '';

  checkout-hook = script "checkout-hook" ''
    hook() {
      # The hook is evaluated in the script's shell, sharing its variables.
      export NIX_PREFETCH_GIT_CHECKOUT_HOOK='
        {
          echo "dir=''${dir#"$TMPDIR"/}"
          echo "rev=$rev fullRev=$fullRev human=$humanReadableRev"
          echo "date=$commitDate strict=$commitDateStrict8601"
          echo "branch=$branchName name=$storePathName hashType=$hashType"
          echo "flags=$deepClone/$leaveDotGit/$fetchTags/$rootDir"
          echo "describe=$(git -C "$dir" describe --tags 2>/dev/null || echo none)"
          echo "files=$(ls -A "$dir" | tr "\n" " ")"
        } > "$TMPDIR/hook.log"
      '
      json=$(prefetch "$@")
    }
    expectHook() { grep -Fx -- "$1" "$TMPDIR/hook.log"; }

    hook
    expectHook "rev=HEAD fullRev=${mainCommit} human=-- none --"
    expectHook "date=2001-02-03 04:05:06 +0000 strict=2001-02-03T04:05:06Z"
    expectHook "branch=fetchgit name=project hashType=sha256"
    expectHook "files=.git doc src version "
    grep -E '^dir=git-checkout-tmp-.{8}/clone$' "$TMPDIR/hook.log"

    hook release --branch-name b --name n --hash sha1
    expectHook "rev=release fullRev=${releaseTagObject} human=release"
    expectHook "branch=b name=n hashType=sha1"
    expectHook "describe=release"

    # With .git kept, the tag ref is not recreated locally.
    hook refs/tags/release --leave-dotGit
    expectHook "rev=refs/tags/release fullRev=${firstCommit} human=-- none --"
    expectHook "describe=none"

    hook --fetch-tags
    expectHook "flags=//true/"
    expectHook "describe=none"
    hook --deepClone --fetch-tags
    expectHook "flags=true//true/"
    expectHook "rev=HEAD fullRev=${mainCommit} human=release-1-g1b1ead0"

    # The hook runs on the whole clone, before rootDir is extracted.
    hook --root-dir src
    expectHook "files=.git doc src version "
    expectHook "flags=///src"

    hook ${subtreeObject}
    expectHook "date= strict="
    expectHook "files=.git .hidden link tool "

    # Hook output on stdout is mixed into the JSON, even with --quiet.
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='echo hook output'
    output=$(prefetch)
    test "$(head -n1 <<< "$output")" = 'hook output'
    tail -n+2 <<< "$output" | jq -e '.hash == "${mainHash}"'

    # The hook can change the result and the script's own state.
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='echo hi > "$dir/added"; rm "$dir/version"'
    json=$(prefetch)
    jq -e '.hash == "sha256-CqD9fhc+V/Z6K62WxObxOAud1EmCCzt3FpDlry+rfXc="' <<< "$json"
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='leaveDotGit=true'
    json=$(prefetch)
    jq -e '.hash == "${leaveDotGitHash}" and .leaveDotGit' <<< "$json"
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='fullRev=fake commitDateStrict8601=never'
    prefetch | jq -e '.rev == "fake" and .date == "never"'

    # Failures abort under `set -e`, and `exit` sets the status.
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='false; echo unreachable'
    run --quiet "$url"
    expectStatus 1
    if grep -F unreachable stdout stderr; then exit 1; fi
    export NIX_PREFETCH_GIT_CHECKOUT_HOOK='exit 7'
    run --quiet "$url"
    expectStatus 7
  '';

  builder-mode = script "builder-mode" ''
    # --rev and --out are mandatory.
    run --builder --url "$url" --out "$TMPDIR/norev"
    expectStatus 1
    grep -F 'syntax: nix-prefetch-git' stderr
    out= run --builder --url "$url" --rev HEAD
    expectStatus 1
    # Without --out, the output path is taken from $out.
    out=$TMPDIR/from-env run --builder --url "$url" --rev HEAD
    expectStatus 0
    test -f "$TMPDIR/from-env/version"
    run --builder "$url" HEAD --out "$TMPDIR/positional"
    expectStatus 0

    # The checkout goes directly to --out; nothing is printed, hashed or added
    # to the store, so --name, --hash, --no-add-path and the expected hash are
    # ignored.
    run --builder --url "$url" --rev HEAD --out "$TMPDIR/b" --name n --hash bogus --no-add-path
    expectStatus 0
    test ! -s stdout
    test "$(nix-hash --type sha256 --sri "$TMPDIR/b")" = ${mainHash}
    test ! -e "$root/nix/store" || test -z "$(ls "$root/nix/store" | grep -v '^\.links$')"
    run --builder "$url" HEAD 0000000000000000000000000000000000000000000000000000 --out "$TMPDIR/b2"
    expectStatus 0

    # Progress is shown when fetching.
    grep -F 'remote: Enumerating objects' stderr

    # --out may already exist.
    mkdir "$TMPDIR/existing"
    run --builder --url "$url" --rev HEAD --out "$TMPDIR/existing"
    expectStatus 0

    run --builder --url "$url" --rev HEAD --out "$TMPDIR/sub" --root-dir 'src/two words'
    test "$(nix-hash --type sha256 --sri "$TMPDIR/sub")" = ${subtreeHash}

    run --builder --url "$url" --rev HEAD --out "$TMPDIR/dotgit" --leave-dotGit
    test "$(nix-hash --type sha256 --sri "$TMPDIR/dotgit")" = ${leaveDotGitHash}

    # The checkout hook sees the final location as $dir.
    NIX_PREFETCH_GIT_CHECKOUT_HOOK='echo "dir=$dir out=$out"' \
      run --builder --url "$url" --rev HEAD --out "$TMPDIR/hooked"
    grep -Fx "dir=$TMPDIR/hooked out=$TMPDIR/hooked" stdout

    # --quiet still applies.
    run --builder --quiet --url "$url" --rev HEAD --out "$TMPDIR/quiet"
    test ! -s stderr

    # Builder mode does not need Nix, but other modes do.
    bin=$(dirname "$(command -v nix-prefetch-git)")
    PATH=$bin run --builder --url "$url" --rev HEAD --out "$TMPDIR/no-nix"
    expectStatus 0
    PATH=$bin run --quiet "$url"
    expectStatus 127
    grep -F 'nix-hash: command not found' stderr

    # TopGit branches are only considered outside builder mode.
    git init -q -b main "$TMPDIR/topgit"
    touch "$TMPDIR/topgit/.topdeps"
    git -C "$TMPDIR/topgit" add .topdeps
    git -C "$TMPDIR/topgit" -c user.name=a -c user.email=a@b.invalid commit -qm topgit
    run "file://$TMPDIR/topgit"
    expectStatus 0
    grep -Fx 'WARNING: would populate TopGit branches but TopGit is not available' stderr
    run --builder --url "file://$TMPDIR/topgit" --rev HEAD --out "$TMPDIR/topgit-out"
    if grep -F TopGit stderr; then exit 1; fi
  '';

  environment = script "environment" ''
    # Uninitialised script variables can be set from the environment.
    json=$(noAddPath=1 prefetch --name leaked-no-add-path)
    if inStore '*-leaked-no-add-path'; then exit 1; fi
    symbolicName=leaked-name prefetch | jq -e '.path | endswith("-leaked-name")'
    rootDir=src prefetch | jq -e '.rootDir == "src" and (.path | endswith("-project-src"))'
    sparse=$(prefetch --sparse-checkout doc | jq -r .hash)
    test "$sparse" != ${mainHash}
    sparseCheckout=doc prefetch | jq -e --arg hash "$sparse" '.hash == $hash'
    QUIET=1 nix-prefetch-git "$url" > /dev/null 2> stderr
    test ! -s stderr
    # An inherited finalPath skips the fetch and prints no JSON.
    finalPath=/nix/store/elsewhere nix-prefetch-git "$url" > stdout 2> stderr
    test ! -s stdout
    grep -Fx 'path is /nix/store/elsewhere' stderr

    # Initialised variables are not inherited.
    json=$(builder=1 fetchLFS=1 deepClone=1 leaveDotGit=1 fetchTags=1 fetchSubmodules=1 expHash=x prefetch)
    jq -e '[.fetchLFS, .fetchSubmodules, .deepClone, .fetchTags, .leaveDotGit] == [false, false, false, false, false]' <<< "$json"

    hook() {
      export NIX_PREFETCH_GIT_CHECKOUT_HOOK='
        {
          echo "home=$HOME"
          echo "netrc=$(readlink "$HOME/.netrc")"
          echo "xdg=''${XDG_CONFIG_HOME-unset} nosystem=$GIT_CONFIG_NOSYSTEM global=''${GIT_CONFIG_GLOBAL-unset}"
          echo "count=$GIT_CONFIG_COUNT first=$GIT_CONFIG_KEY_0 last=$GIT_CONFIG_KEY_3"
          echo "proxies=$(git config --global --get-regexp "^http\..*proxy$" | tr "\n" ";")"
          echo "cainfo=''${GIT_SSL_CAINFO-unset} exported=$(printenv GIT_SSL_CAINFO || echo no)"
        } > "$TMPDIR/hook.log"
      '
      json=$(prefetch "$@")
    }
    expectHook() { grep -Fx -- "$1" "$TMPDIR/hook.log"; }
    unset NIX_SSL_CERT_FILE

    # The wrapper fixes HOME, so ~/.netrc is never the caller's.
    HOME=$TMPDIR XDG_CONFIG_HOME=$TMPDIR GIT_CONFIG_NOSYSTEM= hook
    grep -E "^home=$TMPDIR/nix-prefetch-git-tmp-home-.{10}$" "$TMPDIR/hook.log"
    expectHook "netrc=/homeless-shelter/.netrc"
    expectHook "xdg=unset nosystem=1 global=unset"
    expectHook "count=3 first=maintenance.auto last="
    NETRC=/run/netrc hook
    expectHook "netrc=/run/netrc"

    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=a.b GIT_CONFIG_VALUE_0=c hook
    expectHook "count=4 first=a.b last=gc.autoDetach"

    hook
    expectHook "cainfo= exported=no"
    NIX_GIT_SSL_CAINFO=/ca1 NIX_SSL_CERT_FILE=/ca2 hook
    expectHook "cainfo=/ca1 exported=no"
    NIX_SSL_CERT_FILE=/ca2 GIT_SSL_CAINFO=/ca0 hook
    expectHook "cainfo=/ca2 exported=/ca2"
    GIT_SSL_CAINFO=/ca0 hook
    expectHook "cainfo= exported="

    # Only complete URL/proxy pairs are used.
    http_proxy=http://p:1 FETCHGIT_HTTP_PROXIES='https://a http://pa:1 https://b' hook
    expectHook "proxies=http.proxy http://p:1;http.https://a.proxy http://pa:1;"

    # Git configuration: the caller's ~/.gitconfig, XDG and system files are
    # ignored, but GIT_CONFIG_GLOBAL and GIT_CONFIG_* are honoured.
    config="[url \"$repos/\"]
      insteadOf = gopher://example.invalid/"
    printf '%s\n' "$config" > "$TMPDIR/.gitconfig"
    mkdir -p "$TMPDIR/git"
    printf '%s\n' "$config" > "$TMPDIR/git/config"
    for setting in HOME=$TMPDIR XDG_CONFIG_HOME=$TMPDIR GIT_CONFIG_SYSTEM=$TMPDIR/.gitconfig; do
      status=0
      env "$setting" nix-prefetch-git --quiet gopher://example.invalid/project 2> stderr || status=$?
      expectStatus 1
    done
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.$repos/.insteadOf" GIT_CONFIG_VALUE_0=gopher://example.invalid/ \
      nix-prefetch-git --quiet gopher://example.invalid/project | jq -e '.hash == "${mainHash}"'

    # http_proxy is written into the caller's global configuration file.
    cp "$TMPDIR/.gitconfig" "$TMPDIR/global"
    GIT_CONFIG_GLOBAL=$TMPDIR/global http_proxy=http://proxy.invalid:3128 \
      nix-prefetch-git --quiet gopher://example.invalid/project | jq -e '.hash == "${mainHash}"'
    test "$(git config --file "$TMPDIR/global" http.proxy)" = http://proxy.invalid:3128

    # If that file can't be written, http_proxy is ignored, but per-URL
    # proxies are fatal.
    GIT_CONFIG_GLOBAL=/nonexistent/config http_proxy=http://p:1 prefetch > /dev/null
    status=0
    GIT_CONFIG_GLOBAL=/nonexistent/config FETCHGIT_HTTP_PROXIES='https://a http://p:1' \
      nix-prefetch-git --quiet "$url" > /dev/null 2> stderr || status=$?
    expectStatus 255
    grep -F 'could not lock config file /nonexistent/config' stderr
  '';

  # Temporary files are removed on success and failure.
  cleanup = script "cleanup" ''
    export TMPDIR=$(mktemp -d)
    prefetch > /dev/null
    prefetch --root-dir src > /dev/null
    run --quiet "$url" nonexistent
    expectStatus 1
    prefetch --leave-dotGit > /dev/null
    test -z "$(ls -A "$TMPDIR")"
  '';

  # The same script is shipped in nix-prefetch-scripts.
  nix-prefetch-scripts =
    runCommand "nix-prefetch-scripts-git-test"
      {
        nativeBuildInputs = [
          jq
          nix
        ];
      }
      ''
        export NIX_REMOTE="local?root=$(mktemp -d)"
        ${nix-prefetch-scripts}/bin/nix-prefetch-git --quiet file://${repos}/project \
          | jq -e '.hash == "${mainHash}"'
        touch "$out"
      '';

  # fetchgit and nix-prefetch-git must agree, including when .git is kept.
  fetchgit-leave-dotgit = fetch "prefetch-parity-leave-dotgit" {
    leaveDotGit = true;
    hash = leaveDotGitHash;
  };
  fetchgit-deep-clone = fetch "prefetch-parity-deep-clone" {
    deepClone = true;
    hash = deepLeaveDotGitHash;
  };
  fetchgit-submodules-leave-dotgit = fetch "prefetch-parity-submodules" {
    rev = "refs/heads/modules";
    leaveDotGit = true;
    preFetch = "export GIT_ALLOW_PROTOCOL=file";
    hash = submodulesLeaveDotGitHash;
  };
}
