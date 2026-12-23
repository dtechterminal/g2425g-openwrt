# Working on the Nokia G-2425G

- This repository holds only the Nokia's own pages: README, install guide,
  release notes, issues and releases. The firmware is built from the parent,
  [DTTOS-wrt-main](https://github.com/dtechterminal/DTTOS-wrt-main). Code
  changes go there, and its `AGENTS.md` has the rules.
- **Never rename this repository.** Installed routers accept downloads from
  this address only.
- Release file names, `SHA256SUMS`, its signature and the `vYYYY.M.N` tags are
  what installed routers look for. They come from the parent's `ci/build.sh`.
- A parent change or a change to `device/` publishes a pre-release. Routers
  are offered it only after a router test, the owner's signature and
  `gh workflow run release.yml -f promote=<tag>`.
- Notes for a release, in plain words: `notes/releases/<tag>.md`, merged before
  that release is built. Without them the notes list the commit subjects.
- `main` takes pull requests only, so `parent.lock` here can be older than the
  one on the newest release tag. The tag's is the right one.
- No passwords, phone numbers, serial numbers, MAC or WAN addresses in git.
