{
  fetchgit,
  git-lfs,
  gitMinimal,
  lib,
  runCommand,
  testers,
}:
# Offline fixtures and helpers shared by the local fetchgit tests.
let
  # file:// (unlike a local-path clone) exercises Git's shallow fetch protocol.
  # All refs, including HEAD and tags not on the fetched tip, are under our control.
  repos =
    runCommand "fetchgit-test-repositories"
      {
        nativeBuildInputs = [
          gitMinimal
          git-lfs
        ];
      }
      ''
        export HOME=$TMPDIR GIT_CONFIG_NOSYSTEM=1
        git config --global user.name Fixture
        git config --global user.email fixture@example.invalid
        export GIT_AUTHOR_DATE='2001-02-03T04:05:06Z' GIT_COMMITTER_DATE='2001-02-03T04:05:06Z'
        export GIT_DEFAULT_HASH=sha1
        mkdir "$out"
        git init -b main project
        cd project
        mkdir -p 'src/two words' doc
        echo first > version
        echo hidden > 'src/two words/.hidden'
        echo executable > 'src/two words/tool'
        chmod +x 'src/two words/tool'
        ln -s tool 'src/two words/link'
        echo sibling > src/other
        echo manual > doc/manual
        git add . && git commit -m first
        git tag -a release -m release
        git tag deadbeef
        echo second > version
        git commit -am second
        git branch release

        git switch -c lfs
        git lfs install --local
        git lfs track payload
        echo 'large file contents' > payload
        git add .gitattributes payload && git commit -m lfs
        git switch main

        git init -b main ../leaf
        echo leaf > ../leaf/value
        git -C ../leaf add . && git -C ../leaf commit -m leaf
        git init -b main ../middle
        git -C ../middle -c protocol.file.allow=always submodule add ../leaf inner
        git -C ../middle commit -m middle
        git switch -c modules
        git -c protocol.file.allow=always submodule add ../middle outer
        git commit -m modules

        git switch main
        cd ..
        # Publish bare repositories, not timestamped working-tree indexes.
        for repo in project middle leaf; do
          git clone --bare --no-hardlinks "$repo" "$out/$repo"
          git --git-dir="$out/$repo" remote remove origin
        done
        cp -R project/.git/lfs "$out/project/lfs"
        git --git-dir="$out/project" config uploadpack.allowFilter true
        git clone --bare --no-hardlinks project "$out/no-head.git"
        git --git-dir="$out/no-head.git" remote remove origin
        git --git-dir="$out/no-head.git" symbolic-ref HEAD refs/heads/missing
      '';

  argsFor =
    name: args:
    {
      name = "fetchgit-test-${name}";
      url = "file://${repos}/project";
    }
    // args;
  fetch = name: args: testers.invalidateFetcherByDrvHash fetchgit (argsFor name args);
  failureWithCode =
    expectedBuilderExitCode: name: args: message:
    testers.testBuildFailure' {
      # The failure tester produces a log, not the fixed-output checkout.
      drv = (fetchgit (argsFor name args)).overrideAttrs { outputHash = null; };
      inherit expectedBuilderExitCode;
      expectedBuilderLogEntries = [ message ];
    };
  failure = failureWithCode 1;

  # These cases yield identical working trees by different checkout paths.
  mainHash = "sha256-W2+PFEuAAnqd+XPjepU5VkcEw3nvwu/MbCGuITlY5sI=";
  firstHash = "sha256-aO6vK5TLlbVfbP3hB6S4L8A6cujYL6oyZqtf9izAfsM=";
  subtreeHash = "sha256-UODzD/6mbaMDHGc3W3HtxD47OnfftTHyQQC/zzKCBfY=";
in
{
  inherit
    repos
    argsFor
    fetch
    failure
    failureWithCode
    mainHash
    firstHash
    subtreeHash
    ;
}
