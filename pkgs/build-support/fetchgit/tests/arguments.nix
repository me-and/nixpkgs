{
  fetchgit,
  lib,
  emptyFile,
}:
let
  url = "git@example.invalid:path/project.tar.git/";
  mk = args: fetchgit ({ inherit url; } // args);
  check = expected: expr: { inherit expected expr; };
  rejects = args: check false (builtins.tryEval (mk args).drvPath).success;

  revision =
    args: expectedName: expectedRev:
    check {
      name = expectedName;
      rev = expectedRev;
    } (lib.getAttrs [ "name" "rev" ] (mk args));

  # Compare output paths, not drvPaths: different spellings of the same hash
  # need not give the same builder environment.
  sri = "sha256-W2+PFEuAAnqd+XPjepU5VkcEw3nvwu/MbCGuITlY5sI=";
  hex = "5b6f8f144b80027a9df973e37a9539564704c379efc2efcc6c21ae213958e6c2";
  sameOutput = args: check (mk { hash = sri; }).outPath (mk args).outPath;
  fakeOutput = args: check (mk { hash = lib.fakeHash; }).outPath (mk args).outPath;

  # Columns are leaveDotGit = null, false, true. A null result means the
  # combination is rejected. In particular, rootDir rejects *explicit* true
  # but not an implicit true from fetchTags or deepClone.
  dotGitRow =
    args: expected:
    check expected (
      map
        (
          leaveDotGit:
          let
            drv = mk (args // { inherit leaveDotGit; });
            result = builtins.tryEval (builtins.seq drv.drvPath drv.leaveDotGit);
          in
          if result.success then result.value else null
        )
        [
          null
          false
          true
        ]
    );

  base = mk { rev = "abcdef01"; };
  overridden = base.overrideAttrs {
    revCustom = null;
    tag = "deadbeef";
    rootDir = "overridden";
    hash = "sha256:${hex}";
    postCheckout = "overridden hook";
  };
  forwarded = mk {
    tag = "v1";
    derivationArgs = {
      extraArgument = "forwarded";
      preferLocalBuild = true;
      env = {
        EXTRA = "additional";
        NIX_PREFETCH_GIT_CHECKOUT_HOOK = "lower precedence";
      };
    };
    postCheckout = "higher precedence";
    preferLocalBuild = false;
    netrcImpureEnvVars = [ "FETCHGIT_TEST_AUTH" ];
    allowedRequisites = [ ];
    meta.description = "from caller";
    passthru.extraPassthru = 123;
  };

  tests = {
    testHead = revision { } "project" "HEAD";
    testExplicitNulls = revision {
      rev = null;
      tag = null;
    } "project" "HEAD";
    testEmptyRev = revision { rev = ""; } "project-" "";
    testHexRev = revision { rev = "123456789abcdef"; } "project-1234567" "123456789abcdef";
    testShortHex = revision { rev = "abc"; } "project-abc" "abc";
    testUppercaseRev = revision { rev = "ABCDEF12"; } "project" "ABCDEF12";
    testHexTag = revision { tag = "deadbeef"; } "project-deadbee" "refs/tags/deadbeef";
    testQualifiedTag = revision { tag = "refs/tags/v1"; } "project" "refs/tags/refs/tags/v1";
    testRootName = revision {
      rev = "abc";
      rootDir = ".hidden/a b";
    } "project-hidden-a-b" "abc";
    testExplicitName = revision {
      name = "custom";
      tag = "abc";
      rootDir = "sub";
    } "custom" "refs/tags/abc";
    testGetRevWithTag = check "refs/tags/" (fetchgit.getRevWithTag { tag = ""; });
    testRevAndTag = rejects {
      rev = "";
      tag = "v1";
    };

    testHashMissing = fakeOutput { };
    testEmptyHash = fakeOutput { hash = ""; };
    testEmptySha256 = fakeOutput { sha256 = ""; };
    testEmptyOutputHash = fakeOutput {
      outputHash = "";
      outputHashAlgo = "sha256";
    };
    testLegacyHex = sameOutput { sha256 = hex; };
    testLegacyBase32 = sameOutput { sha256 = "1hp6b0wj3bi1dk6fzhpgg71h8isn76apmqvkz6fpl0l09ca8yvsv"; };
    testLegacySRI = sameOutput { sha256 = sri; };
    testAlgoPrefixed = sameOutput { hash = "sha256:${hex}"; };
    testOutputHash = sameOutput {
      outputHash = hex;
      outputHashAlgo = "sha256";
    };
    testConflictingHashes = rejects {
      hash = sri;
      sha256 = sri;
    };
    testOverrideHash =
      check
        (mk {
          name = overridden.name;
          hash = sri;
        }).outPath
        overridden.outPath;

    testSparseDefaults =
      check
        [
          [ ]
          false
        ]
        [ base.sparseCheckout base.nonConeMode ];
    testOverrideSparseDefaults =
      check
        [
          [ "overridden" ]
          true
        ]
        [
          overridden.sparseCheckout
          overridden.nonConeMode
        ];
    testStringSparseCheckout = rejects { sparseCheckout = "a\nb"; };
    testEmptyNonCone = rejects {
      nonConeMode = true;
      sparseCheckout = [ ];
    };
    testEmptyRootSparse = rejects {
      rootDir = "dir";
      sparseCheckout = [ ];
    };
    testDotGitShallow = dotGitRow { } [
      false
      false
      true
    ];
    testDotGitDeep = dotGitRow { deepClone = true; } [
      true
      false
      true
    ];
    testDotGitTags = dotGitRow { fetchTags = true; } [
      true
      null
      true
    ];
    testDotGitDeepTags =
      dotGitRow
        {
          deepClone = true;
          fetchTags = true;
        }
        [
          true
          null
          true
        ];
    testDotGitRoot = dotGitRow { rootDir = "dir"; } [
      false
      false
      null
    ];
    testDotGitDeepRoot =
      dotGitRow
        {
          rootDir = "dir";
          deepClone = true;
        }
        [
          true
          false
          null
        ];
    testDotGitTagsRoot =
      dotGitRow
        {
          rootDir = "dir";
          fetchTags = true;
        }
        [
          true
          null
          null
        ];
    testDotGitDeepTagsRoot =
      dotGitRow
        {
          rootDir = "dir";
          deepClone = true;
          fetchTags = true;
        }
        [
          true
          null
          null
        ];
    testDefaultDotGit = check false base.leaveDotGit;

    testOverrideArguments = check "project-123" (base.override { rev = "123"; }).name;
    # override re-applies argument defaults; overrideAttrs changes the result
    # without re-applying defaults that depended on the original arguments.
    testOverrideDeepClone = check true (base.override { deepClone = true; }).leaveDotGit;
    testOverrideAttrsDeepClone = check false (base.overrideAttrs { deepClone = true; }).leaveDotGit;
    # Name follows the final tag, but the rootDir suffix and the PURL revision
    # still use the original function arguments, not overrideAttrs.
    testOverrideRevision =
      check
        [ "refs/tags/deadbeef" "project-deadbee" ]
        [ overridden.rev overridden.name ];
    testOverridePurl = check "project-deadbee?vcs_url=${url}@abcdef01" overridden.meta.identifiers.purlParts.spec;
    testOverrideHook = check "overridden hook" overridden.env.NIX_PREFETCH_GIT_CHECKOUT_HOOK;
    testDerivationArgs =
      check
        [ "forwarded" false "additional" "higher precedence" ]
        [
          forwarded.extraArgument
          forwarded.preferLocalBuild
          forwarded.env.EXTRA
          forwarded.env.NIX_PREFETCH_GIT_CHECKOUT_HOOK
        ];
    testAllowedRequisites =
      check
        [
          { }
          { allowedRequisites = [ ]; }
        ]
        [ base.outputChecks.out forwarded.outputChecks.out ];
    testImpureEnvVars = check true (
      lib.all (v: builtins.elem v forwarded.impureEnvVars) (
        lib.fetchers.proxyImpureEnvVars
        ++ [
          "FETCHGIT_TEST_AUTH"
          "GIT_PROXY_COMMAND"
          "NIX_GIT_SSL_CAINFO"
          "SOCKS_SERVER"
          "FETCHGIT_HTTP_PROXIES"
        ]
      )
    );
    testMetadata =
      check
        [ "from caller" "generic" "project?vcs_url=${url}@v1" ]
        [
          forwarded.meta.description
          forwarded.meta.identifiers.purlParts.type
          forwarded.meta.identifiers.purlParts.spec
        ];
    testMetadataOverride =
      check "custom"
        (mk { meta.identifiers.purlParts.spec = "custom"; }).meta.identifiers.purlParts.spec;
    testPassthru = check [ url 123 ] [ forwarded.gitRepoUrl forwarded.extraPassthru ];
    testPassthruOverride = check "other" (mk { passthru.gitRepoUrl = "other"; }).gitRepoUrl;
  };
  failures = lib.runTests tests;
in
assert lib.assertMsg (failures == [ ])
  "fetchgit argument tests failed: ${lib.generators.toPretty { } failures}";
emptyFile
