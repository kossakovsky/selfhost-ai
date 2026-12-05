# Tasks

Dagon farm tasks (`dagon-submit .claude/dagon.md`, first with `--dry-run`). A task is a `###` heading with `--type`,
one checkbox under it, details indented.

### S-01 Fix the placeholder check in 03_generate_secrets.sh (issue #152) --type task --mr

- [x] The installer fails on Ubuntu 26.04 in `scripts/03_generate_secrets.sh`: fix the "value starts with `${`" check, close issue #152 via a PR.
  Issue: https://github.com/kossakovsky/selfhost-ai/issues/152 (read `gh issue view 152 --repo
  kossakovsky/selfhost-ai`). Context: `CLAUDE.md` (repo rules, CHANGELOG, commits), `scripts/03_generate_secrets.sh`.

  To do:
  - line ~483: `! "${trimmed_value}" =~ ^\\$\\{` in `[[ … ]]` — a regex with escaping that newer bash (Ubuntu
    26.04) reads differently: the install fails. Replace it with a prefix check without a regex that behaves the
    same in every bash version: `[[ "${trimmed_value}" != '${'* ]]` (or an equivalent that is clearer in context);
  - reproduce before the fix and verify after — on Ubuntu 26.04's bash or `docker run --rm bash:5.3` (and on
    bash 3.2/5.2, whichever the machine has): the values `${X}`, `${INSTANCE_DOMAIN}`, `${SUBDOMAIN_WILDCARD_CERT}`,
    `plain`, `$plain`, empty — behave as intended (placeholders are skipped, ordinary values are kept);
  - find the same pattern (`=~ ^\\$` and similar escaping in `[[ =~ ]]` regexes) in the other `scripts/*.sh` and
    `openclaw/init.sh`; fix it the same way;
  - a `CHANGELOG.md` entry per the repo rules (the Fixed section, a link to issue #152);
  - in the PR description — `Fixes #152`;
  - don't run the installer or `make install` / `update` on the machine.

  How to check: `make lint`, `make test` are green; the check run on the values above under the bash version where
  the bug was.
  Done when: a PR into `main` is open (don't merge).
  Done: Replaced the broken `=~ ^\\$\\{` placeholder regex in 03_generate_secrets.sh with a glob prefix check (plus `[[:space:]]` and sed quote fixes), release 1.18.3, PR #154.
