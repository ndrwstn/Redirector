{
  description = "Redirector browser extension packaged for Nix with a Home Manager module";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];

      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      manifest = nixpkgs.lib.importJSON ./manifest.json;
      version = manifest.version;
      # Dev-only fork ID for local/Nix builds. PR branches use the upstream ID
      # from manifest.json so they do not change the add-on identity.
      extensionId = "{f5b3c6db-d5f9-4ea0-ad74-313265f48ded}";

      extensionFiles = [
        ./manifest.json
        ./popup.html
        ./redirector.html
        ./help.html
        ./css
        ./js
        ./images
        ./LICENSE
      ];

      perSystem =
        pkgs:
        let
          lib = pkgs.lib;
          extid = extensionId;

          extensionSrc = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions extensionFiles;
          };

          redirector-xpi = pkgs.stdenvNoCC.mkDerivation {
            pname = "redirector-xpi";
            inherit version;
            src = extensionSrc;

            nativeBuildInputs = [ pkgs.python3 ];

            dontConfigure = true;

            buildPhase = ''
              runHook preBuild
              python3 ${./nix/build_xpi.py} . dist/redirector.xpi ${lib.escapeShellArg extid}
              runHook postBuild
            '';

            installPhase = ''
              runHook preInstall
              install -Dm644 dist/redirector.xpi $out/redirector.xpi
              # Layout expected by home-manager's profiles.<name>.extensions.packages.
              install -Dm644 dist/redirector.xpi \
                "$out/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}/${extid}.xpi"
              runHook postInstall
            '';

            passthru = {
              inherit extid;
              # home-manager reads `addonId` when checking extension permissions.
              addonId = extid;
            };

            meta = {
              description = "Redirector browser extension (Firefox/LibreWolf XPI)";
              homepage = "https://github.com/einaregilsson/Redirector";
              license = lib.licenses.mit;
              platforms = lib.platforms.all;
            };
          };
        in
        {
          packages = {
            inherit redirector-xpi;
            default = redirector-xpi;
          };

          checks = {
            # Validate the packaged XPI rather than the working tree: the Nix build
            # rewrites the add-on ID and must not ship dev or Nix files.
            xpi =
              pkgs.runCommand "redirector-xpi-check"
                {
                  nativeBuildInputs = [
                    pkgs.jq
                    pkgs.unzip
                    pkgs.nodejs_24
                    pkgs.web-ext
                  ];
                }
                ''
                  mkdir -p work
                  cd work
                  unzip -q ${redirector-xpi}/redirector.xpi

                  jq -e --arg version "${version}" --arg id "${extid}" '
                    .version == $version
                    and .manifest_version == 2
                    and .browser_specific_settings.gecko.id == $id
                    and (.applications == null)
                  ' manifest.json

                  for file in \
                    manifest.json \
                    popup.html \
                    redirector.html \
                    help.html \
                    js/background.js \
                    js/redirect.js \
                    js/redirectorpage.js \
                    css/redirector.css \
                    images/icon-light-theme-48.png
                  do
                    test -f "$file"
                  done

                  for forbidden in icon.html build.py nex-build.sh flake.nix flake.lock; do
                    if [ -e "$forbidden" ]; then
                      echo "unexpected file in XPI: $forbidden" >&2
                      exit 1
                    fi
                  done

                  for f in js/*.js; do
                    node --check "$f"
                  done

                  export HOME="$TMPDIR"
                  web-ext lint \
                    --source-dir . \
                    --artifacts-dir "$TMPDIR/artifacts" \
                    --no-input \
                    --no-config-discovery \
                    --self-hosted \
                    --output text \
                    --boring

                  touch $out
                '';
          };

          formatter = pkgs.nixfmt;
        };
    in
    {
      packages = forAllSystems (pkgs: (perSystem pkgs).packages);
      checks = forAllSystems (pkgs: (perSystem pkgs).checks);
      formatter = forAllSystems (pkgs: (perSystem pkgs).formatter);

      # Installs the extension into Home Manager managed Firefox/LibreWolf profiles,
      # and optionally writes declarative rules to managed storage.
      homeModules.default =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          cfg = config.redirector;
          defaultPackage = self.packages.${pkgs.stdenv.hostPlatform.system}.redirector-xpi;
          extid = cfg.extid;
          selectedBrowsers =
            if cfg.browsers != null then
              cfg.browsers
            else
              lib.filter (browser: config.programs.${browser}.enable) [
                "firefox"
                "librewolf"
              ];
          methodFor =
            browser:
            if cfg.installMethod != "auto" then
              cfg.installMethod
            else if config.programs.${browser}.package != null then
              "policy"
            else
              "profile";
          wrapped = browser: config.programs.${browser}.package != null;

          redirectRequestTypes = [
            "main_frame"
            "sub_frame"
            "stylesheet"
            "font"
            "script"
            "image"
            "imageset"
            "media"
            "object"
            "object_subrequest"
            "xmlhttprequest"
            "history"
            "other"
          ];

          managedPaths =
            if pkgs.stdenv.hostPlatform.isDarwin then
              {
                firefox = "Library/Application Support/Mozilla/ManagedStorage";
                librewolf = "Library/Application Support/LibreWolf/ManagedStorage";
              }
            else
              {
                firefox = ".mozilla/managed-storage";
                librewolf = ".librewolf/managed-storage";
              };

          hasLibrewolfGlobalSetting = key:
            (config.programs ? librewolf)
            && (config.programs.librewolf ? settings)
            && (builtins.hasAttr key config.programs.librewolf.settings);
          hasExplicitAutoDisableScopes = browser:
            browser == "librewolf" && hasLibrewolfGlobalSetting "extensions.autoDisableScopes";
          hasExplicitSignaturePref = browser:
            browser == "librewolf" && hasLibrewolfGlobalSetting "xpinstall.signatures.required";

          ruleToJson = rule: {
            inherit (rule)
              description
              exampleUrl
              exampleResult
              includePattern
              excludePattern
              patternDesc
              redirectUrl
              patternType
              processMatches
              disabled
              appliesTo
              ;
          };

          managedData =
            if cfg.managed == null then
              { }
            else
              { redirects = map ruleToJson cfg.managed.redirects; };

          managedManifest = builtins.toJSON {
            name = extid;
            description = "Redirector managed rules";
            type = "storage";
            data = managedData;
          };
        in
        {
          options.redirector = {
            install = lib.mkEnableOption "the Redirector extension for Firefox/LibreWolf";

            package = lib.mkOption {
              type = lib.types.package;
              default = defaultPackage;
              defaultText = lib.literalExpression "self.packages.\${system}.redirector-xpi";
              description = ''
                XPI package to install. Override with a signed build when
                allowUnsigned is false or when targeting nixpkgs Firefox release.
                The package must expose passthru.extid/addonId and use the same
                layout: the XPI at $out/redirector.xpi and under
                $out/share/mozilla/extensions/.
              '';
            };

            extid = lib.mkOption {
              type = lib.types.str;
              default = cfg.package.extid or (throw "redirector.package must provide passthru.extid");
              defaultText = lib.literalExpression "redirector.package.extid";
              description = ''
                Gecko add-on ID used for policy keys and managed-storage
                filenames. Defaults to redirector.package.extid. Override this
                when installing an XPI with a different ID outside this module
                (for example, an upstream AMO build).
              '';
            };

            allowUnsigned = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = ''
                Disable the browser's add-on signature requirement so the unsigned
                XPI from this flake loads. This applies to the whole browser, not
                only Redirector; prefer a signed XPI for shared or production use.
                Nixpkgs firefox release builds enforce signatures at compile time,
                so this option only works with LibreWolf, firefox-devedition, or
                another build compiled without MOZ_REQUIRE_SIGNING.
              '';
            };

            browsers = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.listOf (
                  lib.types.enum [
                    "firefox"
                    "librewolf"
                  ]
                )
              );
              default = null;
              example = [ "librewolf" ];
              description = ''
                Browsers to configure. null detects every enabled
                programs.firefox / programs.librewolf.
              '';
            };

            profiles = {
              firefox = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ "default" ];
                description = "Firefox profiles that receive the extension in profile mode.";
              };
              librewolf = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ "default" ];
                description = "LibreWolf profiles that receive the extension in profile mode.";
              };
            };

            installMethod = lib.mkOption {
              type = lib.types.enum [
                "auto"
                "policy"
                "profile"
              ];
              default = "auto";
              description = ''
                How the extension is installed.
                - policy: enterprise policy ExtensionSettings (force_installed, the XPI from
                  the Nix store). Needs Home Manager to wrap the browser (programs.<browser>.package != null).
                - profile: the XPI in each profile's extensions directory, with
                  extensions.autoDisableScopes = 14 so only profile scope is enabled without asking.
                - auto: policy when Home Manager wraps the browser, else profile.
              '';
            };

            managed = lib.mkOption {
              type = lib.types.nullOr (
                lib.types.submodule {
                  options.redirects = lib.mkOption {
                    type = lib.types.listOf (
                      lib.types.submodule {
                        options = {
                          description = lib.mkOption {
                            type = lib.types.str;
                            default = "";
                            description = "Short description shown for the redirect.";
                          };

                          exampleUrl = lib.mkOption {
                            type = lib.types.str;
                            default = "";
                            description = "Example URL shown in the settings page.";
                          };

                          exampleResult = lib.mkOption {
                            type = lib.types.str;
                            default = "";
                            description = "Expected result for exampleUrl, shown in the settings page.";
                          };

                          includePattern = lib.mkOption {
                            type = lib.types.str;
                            description = "Wildcard or regular expression matched against request URLs.";
                          };

                          excludePattern = lib.mkOption {
                            type = lib.types.str;
                            default = "";
                            description = "Optional pattern that excludes matching URLs.";
                          };

                          patternDesc = lib.mkOption {
                            type = lib.types.str;
                            default = "";
                            description = "Optional hint shown for the pattern.";
                          };

                          redirectUrl = lib.mkOption {
                            type = lib.types.str;
                            description = "Destination URL; $1, $2, ... refer to pattern captures.";
                          };

                          patternType = lib.mkOption {
                            type = lib.types.enum [
                              "W"
                              "R"
                            ];
                            default = "W";
                            description = "Pattern type: W (wildcard) or R (regular expression).";
                          };

                          processMatches = lib.mkOption {
                            type = lib.types.enum [
                              "noProcessing"
                              "urlEncode"
                              "urlDecode"
                              "doubleUrlDecode"
                              "base64decode"
                            ];
                            default = "noProcessing";
                            description = "Processing applied to captured matches before substitution.";
                          };

                          disabled = lib.mkOption {
                            type = lib.types.bool;
                            default = false;
                            description = "Whether the managed rule is disabled.";
                          };

                          appliesTo = lib.mkOption {
                            type = lib.types.listOf (lib.types.enum redirectRequestTypes);
                            default = [ "main_frame" ];
                            description = "Request types the rule applies to.";
                          };
                        };
                      }
                    );
                    default = [ ];
                    description = "Rules written to managed storage, evaluated before user rules.";
                  };
                }
              );
              default = null;
              example = lib.literalExpression ''
                {
                  redirects = [
                    {
                      description = "Example redirect";
                      exampleUrl = "https://example.com/foo";
                      includePattern = "^https://example\\.com/(.*)";
                      redirectUrl = "https://other.example/$1";
                      patternType = "R";
                    }
                  ];
                }
              '';
              description = ''
                Read-only rules written to managed storage (storage.managed) for
                each selected browser. Works with or without redirector.install:
                when the XPI is installed by another policy overlay, leave
                install = false and set extid if its ID differs from package.extid.
                Changes take effect after a full browser restart. Rules with
                invalid regular expressions are ignored by the extension at runtime.
              '';
            };
          };

          config = lib.mkMerge [
            (lib.mkIf (cfg.install || cfg.managed != null) {
              assertions = [
                {
                  assertion = selectedBrowsers != [ ];
                  message = "redirector.install or redirector.managed requires at least one enabled browser (programs.firefox.enable or programs.librewolf.enable), or set redirector.browsers.";
                }
              ]
              ++ lib.concatMap (browser: [
                {
                  assertion = config.programs.${browser}.enable;
                  message = "redirector.browsers includes ${browser}, but programs.${browser}.enable is false.";
                }
              ]) selectedBrowsers;
            })
            (lib.mkIf cfg.install {
              assertions = lib.concatMap (browser: [
                {
                  assertion = methodFor browser != "policy" || wrapped browser;
                  message = "redirector.installMethod = \"policy\" requires Home Manager to wrap ${browser} (programs.${browser}.package != null).";
                }
              ]) selectedBrowsers;

              warnings =
                lib.optional cfg.allowUnsigned "Redirector: allowUnsigned = true disables add-on signature checks for the whole browser; prefer a signed XPI."
                ++
                  lib.optional (cfg.allowUnsigned && builtins.elem "firefox" selectedBrowsers)
                    "Redirector: allowUnsigned = true has no effect on nixpkgs Firefox release builds (signature enforcement is compiled in); use LibreWolf, firefox-devedition, or a signed XPI."
                ++
                  lib.optional (!cfg.allowUnsigned && cfg.package.drvPath == defaultPackage.drvPath)
                    "Redirector: allowUnsigned = false but the default XPI is unsigned; set allowUnsigned = true or provide a signed redirector.package.";

              programs = lib.genAttrs selectedBrowsers (browser: {
                profiles = lib.genAttrs cfg.profiles.${browser} (_: {
                  settings = lib.mkMerge [
                    (lib.mkIf (cfg.allowUnsigned && !(hasExplicitSignaturePref browser)) {
                      "xpinstall.signatures.required" = lib.mkDefault false;
                    })
                    (lib.mkIf (
                      (methodFor browser == "profile") && !(hasExplicitAutoDisableScopes browser)
                    ) {
                      "extensions.autoDisableScopes" = lib.mkDefault 14;
                    })
                  ];
                  extensions.packages = lib.mkIf (methodFor browser == "profile") [ cfg.package ];
                });
                policies = lib.mkMerge [
                  (lib.mkIf (methodFor browser == "policy") {
                    ExtensionSettings.${extid} = {
                      installation_mode = "force_installed";
                      install_url = "file://${cfg.package}/redirector.xpi";
                    };
                  })
                  (lib.mkIf (cfg.managed != null && wrapped browser) {
                    "3rdparty".Extensions.${extid} = managedData;
                  })
                ];
              });
            })
            (lib.mkIf (cfg.managed != null) {
              home.file = lib.listToAttrs (
                map (
                  browser:
                  lib.nameValuePair "${managedPaths.${browser}}/${extid}.json" {
                    text = managedManifest;
                  }
                ) selectedBrowsers
              );
            })
          ];
        };
    };
}
