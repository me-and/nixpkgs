"lib.maintainers.\(.attrName): "
+ if .github == null
  then "no GitHub username"
  elif .githubId == null
  then "no GitHub user ID"
  elif .orgMember | not
  then "not a member of the NixOS org"
  elif .handleMatches | not
  then "username mismatch \(.github) vs \(.githubReal)"
  else "unexpected error"
  end
