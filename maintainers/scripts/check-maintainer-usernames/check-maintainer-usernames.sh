#!/usr/bin/env nix-shell
#! nix-shell -i bash --pure
#! nix-shell -p nix gh jq coreutils
# shellcheck shell=bash disable=SC2016
# shellcheck enable=check-extra-masked-returns,check-set-e-suppressed
# shellcheck enable=deprecate-which,require-double-brackets
# shellcheck enable=quote-safe-variables,add-default-case
# shellcheck enable=avoid-negated-conditions,useless-use-of-cat

set -euo pipefail -o noclobber

# Exit codes from sysexits.h
declare -ir EX_USAGE=64
declare -ir EX_UNAVAILABLE=69
declare -ir EX_PROTOCOL=76
declare -ir EX_NOPERM=77

usage () {
    cat <<'EOF'
check-maintainer-usernames - report missing/mismatched Nixpkgs maintainer info

Synopsis:
    check-maintainer-usernames [-h] [-l <libpath>] [-d]

Description:
    Produce a JSON report of every user in Nixpkgs' lib.maintainers where
    either the user is no longer a member of the NixOS org or where their
    username in lib.maintainers doesn't match their GitHub username.

    To use this script, you must be authenticated with `gh` using an account
    that is a member of the NixOS organisation.  This is necessary to be able
    to see private organisation members.

Options:
    -h, --help
        Print this help text.

    -p <path>, --nixpkgs=<path>
        Filesystem path to the Nixpkgs source directory.  If unspecified,
        the script will assume it's being run from the root of a Nixpkgs
        working directory, and fail otherwise.

    --json
        Output a json report of maintainer details rather than human-readable
        explanations.

    -d, --debug
        Don't delete the temporary directory to allow debugging.

    -x, --xtrace
        Turn on Bash's xtrace mode for script debugging purposes.

Exit status:
    0 if no problems were detected in the list of maintainers.
    1 if at least one maintainer has a problem.
    Higher numbers with an appropriate error message on stderr if the
    maintainer list couldn't be checked.
EOF
}

nixpkgs=.
debug=
json_output=
while (( $# > 0 )); do
    case "$1" in
        --help|-h)
            usage
            exit 0
            ;;

        -p|--nixpkgs)
            nixpkgs="$2"
            shift 2
            ;;
        --nixpkgs=*)
            nixpkgs="${1#--nixpkgs=}"
            shift
            ;;
        -p*)
            nixpkgs="${1#-p}"
            shift
            ;;

        --json)
            json_output=Yes
            shift
            ;;

        -d|--debug)
            debug=true
            shift
            ;;

        -x|--xtrace)
            set -x
            shift
            ;;

        # Reparse short options that didn't already match and which have more
        # than one character: `-abc` => `-a -bc`.  This will allow them to
        # match the code above or to fall through if they're not valid options.
        -??*)
            set -- "${1:0:2}" "-${1:2}" "${@:2}"
            ;;

        *)
            printf 'check-maintainer-usernames: unexpected argument: %q\n\n' "$1" >&2
            usage >&2
            exit "$EX_USAGE"
            ;;
    esac
done

if [[ ! -v BASH_SOURCE ]] || (( ${#BASH_SOURCE[*]} == 0 )); then
    printf 'check-maintainer-usernames: could not determine script directory\n' >&2
    exit "$EX_UNAVAILABLE"
elif [[ "${BASH_SOURCE[0]}" = */* ]]; then
    path="$(realpath "${BASH_SOURCE[0]}")"
    SCRIPT_DIR="${path%/*}"
else
    SCRIPT_DIR="$PWD"
fi

if gh api /user/memberships/orgs/NixOS >/dev/null 2>/dev/null; then
    :
else
    printf 'check-maintainer-usernames: gh is not logged in as a NixOS member\n' >&2
    printf '\n' >&2
    printf 'Run `gh auth status` to check you are logged in\n' >&2
    printf 'Run `gh auth login` if you are not already logged in\n' >&2
    printf 'Run `gh api /user/memberships/orgs/NixOS` to check org membership\n' >&2
    exit "$EX_NOPERM"
fi

# Set up NIX_PATH to use the provided Nixpkgs directory.
#
# Do this instead of just passing the path using `-I` to `nix-instantiate` or
# similar, because that would still allow finding a Nixpkgs directory using the
# existing NIX_PATH environment.  We want to make sure the user is explicit
# about the Nixpkgs directory they're running against, to avoid reporting
# problems that have been fixed since the user's registry or channel Nixpkgs
# was last updated.
#
# Filesystem path might be relative, so convert it to an absolute path for
# safety.  In particular this allows things like specifying the path as `.` in
# the root of a Nixpkgs working copy.
nixpkgs_path="$(realpath "$nixpkgs")"
export NIX_PATH="nixpkgs=$nixpkgs_path"

tmpdir="$(mktemp --directory --tmpdir check-maintainer-usernames."$$".XXXXX)"
if [[ -n "$debug" ]]; then
    trap 'printf "check-maintainer-usernames: leaving tmpdir %s\n" "$tmpdir" >&2' EXIT
else
    trap 'rm -rf -- "$tmpdir"' EXIT
fi

if nix-instantiate \
    --eval --raw \
    "$SCRIPT_DIR"/maintainers.nix \
    >"$tmpdir"/maintainers.json
then
    :
else
    rc="$?"
    printf 'check-maintainer-usernames: nix-instantiate returned %d\n' "$rc" >&2
    printf '\n' >&2
    printf 'Use `-p <path>` to specify the path to the root of a nixpkgs\n' >&2
    printf 'working directory, or run the script from the root of such a\n' >&2
    printf 'working directory.' >&2
    exit "$EX_UNAVAILABLE"
fi

if gh api --paginate /orgs/NixOS/members >"$tmpdir"/members.json; then
    :
else
    rc="$?"
    printf 'check-maintainer-usernames: GitHub API query failed: %d\n' "$rc" >&2
    exit "$EX_PROTOCOL"
fi

jq --from-file "$SCRIPT_DIR"/problems.jq \
        --slurpfile maintainers "$tmpdir"/maintainers.json \
        --compact-output \
        "$tmpdir"/members.json \
    >"$tmpdir"/problems.json

if [[ -n "$json_output" ]]; then
    cat "$tmpdir"/problems.json
else
    jq --from-file "$SCRIPT_DIR"/report.jq \
        --raw-output \
        "$tmpdir"/problems.json
fi

if [[ -s "$tmpdir"/problems.json ]]; then
    exit 1
else
    printf 'check-maintainer-usernames: no issues detected\n' >&2
    exit 0
fi

# vim: ft=bash et ts=4
