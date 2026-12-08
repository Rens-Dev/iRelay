# Security policy

iRelay gives an AI assistant access to people's files, so security reports matter a lot.

## Reporting a vulnerability

Please **don't open a public issue**. Report it privately through
[GitHub's private vulnerability reporting](https://github.com/Rens-Dev/irelay/security/advisories/new).

Include what you found, how to reproduce it, and what an attacker could do with it. I aim to answer within a week.

## In scope

- Reaching files outside iCloud Drive or outside the app folders a user allowed (path traversal, symlinks)
- Linking Claude to a Mac without the code shown on that Mac
- Reaching another user's Mac, or using a Mac after it was unlinked
- Getting around the rate limits in a way that enables brute force
- Leaking device secrets, OAuth tokens or file contents

## Out of scope

- Someone who already controls the user's Mac or Claude account
- Denial of service through volume alone
- Self-hosted deployments with changed security settings
