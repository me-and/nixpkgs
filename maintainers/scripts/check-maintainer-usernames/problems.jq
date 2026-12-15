map({id, login})
| INDEX(.[]; .id) as $members
| $maintainers[0][]
| $members[.githubId | tostring] as $membership
| .orgMember = ($membership != null)
| .githubReal = $membership.login
| .handleMatches = (
    .orgMember
    and .github != null
    and .githubReal != null
    and (.github | ascii_downcase) == (.githubReal | ascii_downcase)
  )
| select((.orgMember and .handleMatches) | not)
