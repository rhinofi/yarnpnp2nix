{
  description = "yarnpnp2nix";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs?rev=e8be7818e19ada32105a8af937a6a473b38167ca";
    treefmt-nix.url = "github:numtide/treefmt-nix";
    treefmt-nix.inputs.nixpkgs.follows = "nixpkgs";
    utils.url = "github:numtide/flake-utils";
    hercules-ci-effects.url = "github:hercules-ci/hercules-ci-effects";
    flake-compat = {
      url = "github:nixos/flake-compat";
      flake = false;
    };
  };

  outputs =
    {
      nixpkgs,
      utils,
      treefmt-nix,
      hercules-ci-effects,
      self,
      ...
    }:
    let
      overlay =
        final: prev:
        let
          node26Override = {
            nodejs = final.nodejs_26;
          };
          yarnpnp2nixBuildDynamically = final.yarnpnp2nixBuildDynamically or false;
          yarnBerry = final.callPackage ./yarn.nix node26Override;
          yarn-plugin-yarnpnp2nix = final.callPackage ./yarnPlugin.nix (
            node26Override
            // {
              inherit yarnpnp2nixBuildDynamically;
            }
          );
        in
        {
          inherit yarnBerry yarn-plugin-yarnpnp2nix;
          yarn-plugin-yarnpnp2nix-dynamic = final.callPackage ./yarnPlugin.nix (
            node26Override
            // {
              yarnpnp2nixBuildDynamically = true;
            }
          );
          yarnpnp2nixLib = import ./lib/mkYarnPackage.nix {
            defaultPkgs = final // node26Override;
            lib = final.lib;
            nixPlugin = final.yarn-plugin-yarnpnp2nix or yarn-plugin-yarnpnp2nix;
          };
        };
    in
    (utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs {
          inherit system;
          overlays = [ overlay ];
        };
        inherit (pkgs) lib;
        treefmt-eval = (import treefmt-nix).evalModule pkgs {
          programs.nixfmt.enable = true;
          # programs.nixfmt.srict = true;
          programs.dprint.enable = true;
          programs.dprint = {
            includes = lib.mkForce [
              "**/*.ts"
            ];
          };
          programs.dprint.settings = {
            plugins = [
              "https://plugins.dprint.dev/typescript-0.94.0.wasm"
            ];
            indentWidth = 2;
            lineWidth = 100;
            incremental = true;
            useTabs = false;
            typescript = {
              "arrowFunction.useParentheses" = "preferNone";
              "binaryExpression.linePerExpression" = true;
              "enumDeclaration.memberSpacing" = "newLine";
              "jsx.quoteStyle" = "preferSingle";
              lineWidth = 80;
              "memberExpression.linePerExpression" = true;
              nextControlFlowPosition = "sameLine";
              quoteProps = "asNeeded";
              quoteStyle = "preferSingle";
              semiColons = "asi";
            };
          };
          settings.formatter = {
            nixfmt = {
              excludes = [
                "**/yarn-manifest.nix"
              ];
              includes = lib.mkForce [
                "*.nix"
              ];
            };
            dprint = {
              includes = lib.mkForce [
                "*.ts"
              ];
            };
          };
          settings.global = {
            on-unmatched = "info";
            excludes = [
              "**/.git*"
              "**/.pnp.*"
              "*.js"
              "*.json"
              "*.md"
              "*.sh"
              "*.txt"
              "*.yml"
              "*/.yarn/*"
              ".envrc"
              "LICENSE"
              "package.json"
              "test/workspace/*"
              "yarn-manifest.nix"
            ];
          };
        };
        treefmt-package = treefmt-eval.config.build.wrapper;
      in
      {
        formatter = treefmt-package;
        packages = rec {
          treefmt = treefmt-package;
          default = pkgs.yarn-plugin-yarnpnp2nix-dynamic;
          yarn-plugin = pkgs.yarn-plugin-yarnpnp2nix;
          yarnBerry = pkgs.yarnBerry;
          yarnpnp2nix-test = pkgs.writeShellApplication {
            name = "yarnpnp2nix-test";
            runtimeInputs = [ pkgs.jq ];
            text = builtins.readFile ./runTests.sh;
          };
          yarnpnp2nix-plugin-upgrade-deps = pkgs.writeShellApplication {
            name = "yarnpnp2nix-plugin-upgrade-deps";
            runtimeInputs = [ yarnBerry ];
            text = ''
              cd plugin
              yarn up -E @yarnpkg/cli @yarnpkg/core @yarnpkg/fslib @yarnpkg/libzip @yarnpkg/plugin-file @yarnpkg/plugin-pnp @yarnpkg/pnp @yarnpkg/builder
            '';
          };
          rebuild-plugin = pkgs.writeShellApplication {
            name = "rebuild-plugin";
            text =
              let
                git = lib.getExe pkgs.git;
              in
              ''
                result=$(nix build --no-link --print-out-paths)
                echo "built plugin: $result"
                cp "$result" plugin.js
                if ! git diff --quiet plugin.js; then
                  ${git} add plugin.js
                  ${git} commit -m "Update plugin.js"
                else
                  echo "No changes in plugin.js"
                fi
              '';
          };

          tests = {
            patch =
              let
                yarnManifest = import ./tests/patch/yarn-manifest.nix;
                workspace = pkgs.yarnpnp2nixLib.mkYarnPackagesFromManifest {
                  inherit yarnManifest;
                };
                unpatchedBson = workspace."bson@npm:6.10.1";
                patchedBsonKey = "bson@patch:bson@npm%3A6.10.1#~/.yarn/patches/bson-npm-6.10.1-ce7e3d7ed8.patch::version=6.10.1&hash=5415a2";
                patchedBson = workspace.${patchedBsonKey};
                three = workspace."three@workspace:packages/three";
              in
              assert !(patchedBson.manifest.shouldBeUnplugged or false);
              assert lib.hasSuffix ".zip" "${patchedBson.package}";
              pkgs.runCommand "test-patch"
                {
                  nativeBuildInputs = [
                    pkgs.jq
                    pkgs.nodejs
                    pkgs.yarnBerry
                  ];
                }
                ''
                  result=$(${three}/bin/three)
                  echo result: $result

                  if [[ $result != true ]]; then
                    echo "expected true, got: $result"
                    exit 1
                  fi

                  description=$(NODE_OPTIONS="--require ${three}/.pnp.cjs" node -e '
                    const fs = require("node:fs");
                    console.log(JSON.parse(fs.readFileSync("${patchedBson.package}/node_modules/bson/package.json", "utf8")).description);
                  ')
                  echo "patched description: $description"
                  if [[ "$description" != "A bson parser for node.js and the browser (patched)" ]]; then
                    echo "expected patched description, got: $description"
                    exit 1
                  fi

                  export HOME="$TMPDIR/home"
                  mkdir -p "$HOME"
                  export YARN_PLUGINS="${pkgs.yarn-plugin-yarnpnp2nix}"
                  export YARN_ENABLE_GLOBAL_CACHE=false
                  export YARN_ENABLE_MIRROR=false
                  export YARN_ENABLE_NETWORK=false
                  export YARN_COMPRESSION_LEVEL=0
                  export YARN_CHECKSUM_BEHAVIOR=update

                  work="$TMPDIR/work"
                  cp -r ${./tests/patch} "$work"
                  chmod -R u+w "$work"
                  mkdir -p "$work/.yarn/cache"
                  cp ${unpatchedBson.package} "$work/.yarn/cache/bson-npm-6.10.1-ce7e3d7ed8-10c0.zip"
                  cp ${patchedBson.package} "$work/.yarn/cache/bson-patch-57604a837f-10c0.zip"

                  pushd "$work"

                  # 1. Default install keeps locally patched JS package zipped (shouldBeUnplugged omitted)
                  yarn install --mode=skip-build
                  diff -u ${./tests/patch/yarn-manifest.nix} yarn-manifest.nix

                  # 2. Explicit dependenciesMeta.unplugged = true unplugs the patched package
                  jq '.dependenciesMeta = { "bson@6.10.1": { "unplugged": true } }' package.json > package.json.tmp
                  mv package.json.tmp package.json
                  yarn install --mode=skip-build
                  if ! grep -q 'shouldBeUnplugged = true;' <(sed -n '/"bson@patch:/,/^    };/p' yarn-manifest.nix); then
                    echo "expected bson@patch to have shouldBeUnplugged = true when dependenciesMeta.unplugged = true"
                    exit 1
                  fi

                  # 3. A patch adding install scripts / preferUnplugged unplugs by default, including with virtual peers
                  cat > .yarnrc.yml <<'EOF'
                  packageExtensions:
                    "bson@*":
                      peerDependencies:
                        two: "*"
                  EOF
                  cat > .yarn/patches/bson-npm-6.10.1-ce7e3d7ed8.patch <<'EOF'
                  diff --git a/package.json b/package.json
                  index cd41027ae388b0e28fd6098d1b107d3a4dc04e4c..bdc54f680f95553b7c8ce9808a7a87f3293d7d3d 100644
                  --- a/package.json
                  +++ b/package.json
                  @@ -1,6 +1,7 @@
                   {
                     "name": "bson",
                  -  "description": "A bson parser for node.js and the browser",
                  +  "description": "A bson parser for node.js and the browser (patched)",
                  +  "preferUnplugged": true,
                     "keywords": [
                       "mongodb",
                       "bson",
                  EOF
                  jq 'del(.dependenciesMeta)' package.json > package.json.tmp
                  mv package.json.tmp package.json
                  yarn install --mode=skip-build
                  if ! grep -q '"bson@virtual:.*#patch:bson@' yarn-manifest.nix; then
                    echo "expected virtual patched bson entry in yarn-manifest.nix"
                    exit 1
                  fi
                  if ! grep -q 'shouldBeUnplugged = true;' <(sed -n '/"bson@patch:/,/^    };/p' yarn-manifest.nix); then
                    echo "expected bson@patch with preferUnplugged to have shouldBeUnplugged = true"
                    exit 1
                  fi

                  # 4. Explicit dependenciesMeta.unplugged = false overrides unplugging and keeps outputHash
                  jq '.dependenciesMeta = { "bson@6.10.1": { "unplugged": false } }' package.json > package.json.tmp
                  mv package.json.tmp package.json
                  yarn install --mode=skip-build
                  if grep -q 'shouldBeUnplugged = true;' <(sed -n '/"bson@patch:/,/^    };/p' yarn-manifest.nix); then
                    echo "expected bson@patch to omit shouldBeUnplugged when dependenciesMeta.unplugged = false"
                    exit 1
                  fi
                  if ! grep -q 'outputHash = "' <(sed -n '/"bson@patch:/,/^    };/p' yarn-manifest.nix); then
                    echo "expected bson@patch to retain outputHash when dependenciesMeta.unplugged = false"
                    exit 1
                  fi

                  popd
                  echo ok > $out
                '';
          };
        };
        treefmt-config = treefmt-eval.config;
        devShells = {
          default = pkgs.mkShell {
            packages = with pkgs; [
              nodejs
              yarnBerry
              nixfmt
              treefmt-package
              hci
            ];
          };
          tests-patch = pkgs.mkShell {
            packages = with pkgs; [
              nodejs
              yarnBerry
            ];
            shellHook = ''
              export YARN_PLUGINS=${pkgs.yarn-plugin-yarnpnp2nix};
            '';
          };
        };
        lib = pkgs.yarnpnp2nixLib;
      }
    ))
    // {
      overlays.default = overlay;
      herculesCI.ciSystems = [ "x86_64-linux" ];
      effects = {
        runTests =
          let
            pkgs = import nixpkgs {
              system = "x86_64-linux";
              overlays = [ overlay ];
            };
            effectLib = hercules-ci-effects.lib.withPkgs pkgs;
          in
          effectLib.mkEffect {
            effectScript = pkgs.lib.getExe self.packages.x86_64-linux.yarnpnp2nix-test;
            inputs = with pkgs; [ nixVersions.nix_2_26 ];
            env.NIX_CONFIG = "extra-experimental-features = nix-command flakes";
            env.ROOT = "${self}";
          };
      };
    };
}
