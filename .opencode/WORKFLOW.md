# Redirector fork workflow

## Remotes and branches

- `origin` = `git@github.com:ndrwstn/Redirector.git` — this fork, the only push target.
- `upstream` = `https://github.com/einaregilsson/Redirector.git` — canonical parent repository, read-only. Never push to `upstream`; all outbound changes go there as pull requests.
- `master` mirrors `upstream/master` and tracks it. Do not commit on `master`.
- `dev` is the local integration branch, created from `upstream/master`. Once published by an approved push, its copy is `origin/dev`.
- `feat/<topic>` branches are made from updated `upstream/master` and integrated into `dev`.
- `pr/<topic>` branches are clean branches from `upstream/master` containing only the commits for one upstream pull request.

`remote.pushDefault` is `origin`, but pushes are intentional: publish `dev` or a feature/PR branch only when approved, and only to `origin`. Do not add a push URL for `upstream`.

## Syncing master from upstream

```sh
git fetch upstream
git switch master
git merge --ff-only upstream/master
```

`master` should only ever move forward to `upstream/master`. No local commits belong on `master`, and `origin/master` is left alone until a push is explicitly approved.

If upstream rewrites history and a fast-forward is impossible, verify there is no local work and that the trees match, then adopt upstream's history locally:

```sh
git switch master
git reset --hard upstream/master
```

Do not push that reset. Never force-push or push anything to `upstream`.

## Using dev

`dev` is an append-only integration branch. Keep merge commits on `dev`; do not rebase or force-push `dev` once it has been published, because its commits must retain stable SHAs.

Bring upstream changes into `dev`:

```sh
git fetch upstream
git switch dev
git merge --no-ff upstream/master
```

Publish local `dev` work when approved:

```sh
git push -u origin dev
```

The first approved push creates `origin/dev` and sets its upstream tracking. Subsequent updates use `git push origin dev`.

## Feature work

Start each feature branch from the latest upstream, not from `dev`:

```sh
git fetch upstream
git switch -c feat/<topic> upstream/master
```

Keep feature commits focused and independently reviewable. Push the feature branch to the fork and merge it into `dev` with a merge commit:

```sh
git push -u origin feat/<topic>
git switch dev
git merge --no-ff feat/<topic>
git push origin dev
```

## Upstream pull requests

Create a separate PR branch from `upstream/master` and cherry-pick only the commits intended for that PR:

```sh
git fetch upstream
git switch -c pr/<topic> upstream/master
git cherry-pick <commits...>
```

Validate, then publish when approved:

```sh
git push -u origin pr/<topic>
```

Open the PR with base `einaregilsson/Redirector:master` and head `ndrwstn:pr/<topic>`. `gh` is optional; the GitHub web UI can open the same PR.

PR branches must not include `dev`-only files such as `.opencode/`, unrelated local changes, or merge commits from `dev`. Upstream documentation (`README.md` and the rest of upstream's files) is canonical and stays unchanged unless a PR is intentionally updating it upstream.

## Validation

This repository has no checked-in automated test suite or lint configuration. Run the available checks before committing or publishing:

```sh
git diff --check
jq empty manifest.json
```

When the tools are installed, also check the build script and JavaScript syntax, and optionally exercise packaging (which writes gitignored artifacts under `build/`):

```sh
python3 -m py_compile build.py
for f in js/*.js; do node --check "$f"; done
python3 build.py
```

Load the extension in a browser to verify runtime behavior when needed.

## Nix flake and dev-only settings

`dev` is the long-term integration source for local Nix/Home Manager use. Its `flake.nix` builds the XPI with the fork add-on ID (`{f5b3c6db-d5f9-4ea0-ad74-313265f48ded}`); `pr/<topic>` builds with the upstream ID from `manifest.json`. Keep the fork ID commit out of PR branches; when merging a PR into `dev`, preserve this dev-only difference. `dev` also carries `.opencode/`, which PR branches must never include.

`dev` also carries its own fourth version component in `manifest.json` (currently `3.5.4.1`) so Firefox treats dev builds as updates over the upstream version. Keep it ahead of upstream when syncing: when upstream's version is `X.Y.Z`, dev should be `X.Y.Z.1` (or higher, if the same upstream version has already been used on dev). Do not carry the dev version bump into PR branches.

See `NIX.md` in this directory for flake, Home Manager, and managed-rule usage.
