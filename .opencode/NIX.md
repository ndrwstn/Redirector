# Redirector Nix / Home Manager usage (`dev`)

`dev` is the long-term integration source for local Nix and Home Manager use.
`pr/<topic>` branches are upstream-clean: they use the add-on ID from
`manifest.json` and the upstream version. On `dev`:

- `manifest.json` has a dev-only fourth version component (`3.5.4.1`) so Firefox
  treats rebuilt dev XPI packages as updates. Keep it ahead of upstream when
  syncing (upstream `X.Y.Z` → dev `X.Y.Z.1` or higher).
- `flake.nix` defaults the XPI add-on ID to the fork UUID
  `{f5b3c6db-d5f9-4ea0-ad74-313265f48ded}`.
- Everything under `.opencode/` is dev-only and must not be included in a
  `pr/<topic>` branch.

## Flake input

```nix
inputs.redirector = {
  url = "github:ndrwstn/Redirector/dev";
  inputs.nixpkgs.follows = "nixpkgs";
};
```

Build the package without Home Manager:

```sh
nix build github:ndrwstn/Redirector/dev#redirector-xpi
```

This produces `result/redirector.xpi` and the Home Manager extension layout at
`result/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}/<extid>.xpi`.
`nix flake check` validates the packaged XPI (manifest, required/forbidden files,
JS syntax, `web-ext lint`).

## Home Manager: module installs the XPI

```nix
imports = [ inputs.redirector.homeModules.default ];

programs.librewolf = {
  enable = true;
  # package = null;  # external browser -> profile install mode
  profiles.default = { id = 0; isDefault = true; };
};

redirector = {
  install = true;
  allowUnsigned = true;        # see signature caveat below
  browsers = [ "librewolf" ];  # optional; null = all enabled programs.firefox/librewolf
  # profiles.librewolf = [ "default" ];  # profile mode default
  # installMethod = "auto";              # auto | policy | profile

  managed.redirects = [ /* see below */ ];  # optional
};
```

Install methods:

- `auto` (default): `policy` if Home Manager wraps the browser
  (`programs.<browser>.package != null`), otherwise `profile`.
- `policy`: writes `programs.<browser>.policies.ExtensionSettings.<extid>` with
  `installation_mode = "force_installed"` and
  `install_url = "file://${package}/redirector.xpi"`. Requires a wrapped browser.
- `profile`: adds the XPI package to
  `programs.<browser>.profiles.<name>.extensions.packages` and adds low-priority
  (`lib.mkDefault`) profile defaults `extensions.autoDisableScopes = 14` and,
  with `allowUnsigned`, `xpinstall.signatures.required = false`. Explicit user
  settings win; if `programs.librewolf.settings` already sets either key, the
  per-profile default is skipped.

### `allowUnsigned` caveat

`allowUnsigned = true` disables add-on signature enforcement for the whole
browser (profile or policy install). This works with Nixpkgs LibreWolf and
`firefox-devedition`, whose builds do not enforce signatures at compile time.
Nixpkgs Firefox release builds enforce signatures in the binary, so the pref
has no effect there: use LibreWolf, `firefox-devedition`, or a signed XPI passed
through `redirector.package`.

## Home Manager: XPI from an existing policy overlay

If another policy/overlay installs the XPI, leave `install = false` and only
write managed rules:

```nix
redirector = {
  install = false;
  browsers = [ "librewolf" ];  # or omit to auto-detect enabled browsers
  managed = {
    redirects = [
      {
        description = "Example redirect";
        exampleUrl = "https://example.com/foo";
        includePattern = "^https://example\\.com/(.*)";
        redirectUrl = "https://other.example/$1";
        patternType = "R";  # "W" wildcard | "R" regular expression
      }
    ];
  };
};
```

In this mode the module only writes the native managed-storage manifest; it
does not touch profile extension packages, signature/scope prefs, or generate
its own policy entries. The target browser must still be enabled (or listed in
`browsers`). Set `redirector.extid` if the externally installed XPI has a
different add-on ID than `redirector.package.extid` (default: the fork UUID on
`dev`).

## Managed rule schema

`redirector.managed.redirects` entries:

| Field | Type | Default | Notes |
|---|---|---|---|
| `includePattern` | string | required | Wildcard or regular expression matched against request URLs |
| `redirectUrl` | string | required | Destination; `$1`, `$2`, … substitute captures |
| `description` | string | `""` | Shown in the settings page |
| `exampleUrl` | string | `""` | Optional; if set, the browser computes `exampleResult` |
| `exampleResult` | string | `""` | Computed in-browser from `exampleUrl` when available |
| `excludePattern` | string | `""` | Optional exclusion pattern |
| `patternDesc` | string | `""` | Optional hint |
| `patternType` | `"W"` \| `"R"` | `"W"` | Wildcard or regular expression |
| `processMatches` | enum | `"noProcessing"` | `noProcessing`, `urlEncode`, `urlDecode`, `doubleUrlDecode`, `base64decode` |
| `disabled` | bool | `false` | Disables the managed rule |
| `appliesTo` | list of request types | `[ "main_frame" ]` | `main_frame`, `sub_frame`, `stylesheet`, `font`, `script`, `image`, `imageset`, `media`, `object`, `object_subrequest`, `xmlhttprequest`, `history`, `other` |

Rules are serialized as `{ redirects = [ ... ]; }` in the managed-storage file:

- Linux:
  - Firefox: `~/.mozilla/managed-storage/<extid>.json`
  - LibreWolf: `~/.librewolf/managed-storage/<extid>.json`
- macOS:
  - Firefox: `~/Library/Application Support/Mozilla/ManagedStorage/<extid>.json`
  - LibreWolf: `~/Library/Application Support/LibreWolf/ManagedStorage/<extid>.json`

When Home Manager wraps the browser and `install = true`, the module also sets
`programs.<browser>.policies."3rdparty".Extensions.<extid>` to the same data.

Runtime behavior:

- Managed rules are read-only in the settings page and shown in a **Managed
  Redirects** section below the user's rules.
- Managed rules are evaluated before user rules; user rules remain editable.
- Managed rules are excluded from export and skipped when importing duplicates.
- Invalid managed regexes are logged and skipped without breaking valid rules.
- Managed-storage changes require a full browser restart.
