{
  description = "nix-cleaner: visual analysis of Nix store size, GC roots and closures";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      ...
    }:
    let
      binaryInfo =
        if builtins.pathExists ./binary-url.json then
          builtins.fromJSON (builtins.readFile ./binary-url.json)
        else
          null;

      desktopPostInstall =
        if builtins.pathExists ./nix-cleaner.desktop then
          ''
            install -Dm644 ${./nix-cleaner.desktop} "$out/share/applications/nix-cleaner.desktop"
          ''
        else
          "";

      mkBinary =
        {
          system,
          tag ? (
            if binaryInfo == null then throw "nix-cleaner: binary-url.json is missing" else binaryInfo.latest
          ),
          package ? "nix-cleaner",
        }:
        let
          release =
            if binaryInfo == null then
              throw "nix-cleaner: binary-url.json is missing"
            else
              binaryInfo.releases.${tag}
                or (throw "nix-cleaner: release '${tag}' is not recorded in binary-url.json");
          packageInfo =
            release.packages.${package}
              or (throw "nix-cleaner: package '${package}' is not recorded in release '${tag}'");
          pkgs = import nixpkgs { inherit system; };
        in
        pkgs.callPackage ./nix/binary.nix {
          name = package;
          program = packageInfo.program or package;
          inherit (packageInfo) file;
          info = {
            inherit (binaryInfo) repo system;
            inherit (release) tag version;
            inherit (packageInfo) url hash;
          };
          postInstall = desktopPostInstall;
        };
    in
    flake-utils.lib.eachSystem [ "x86_64-linux" "aarch64-linux" ] (
      system:
      let
        pkgs = import nixpkgs { inherit system; };
        inherit (pkgs) lib;

        nativeBuildInputs = with pkgs; [
          pkg-config
          wrapGAppsHook4
        ];

        buildInputs = with pkgs; [
          gtk4
          libadwaita
          glib
          adwaita-icon-theme
          hicolor-icon-theme
          gsettings-desktop-schemas
        ];

        runtimePath = lib.makeBinPath (
          with pkgs;
          [
            nix
            coreutils
          ]
        );

        nix-cleaner = pkgs.rustPlatform.buildRustPackage {
          pname = "nix-cleaner";
          version = "0.1.0";
          src = lib.cleanSource ./.;
          cargoLock.lockFile = ./Cargo.lock;

          nativeBuildInputs = nativeBuildInputs ++ [ pkgs.makeWrapper ];
          inherit buildInputs;

          postInstall = ''
            install -Dm644 ${./nix-cleaner.desktop} \
              "$out/share/applications/nix-cleaner.desktop"

            # Only the gui is wrapped. The helper must stay a plain binary
            # because pkexec refuses to execute shell scripts.
            wrapProgram $out/bin/nix-cleaner \
              --prefix PATH : "${runtimePath}:/run/current-system/sw/bin"
          '';

          meta = with lib; {
            description = "Visual analysis of Nix store size, GC roots and closures";
            mainProgram = "nix-cleaner";
            license = licenses.gpl3Plus;
            platforms = platforms.linux;
          };
        };
      in
      {
        packages = {
          inherit nix-cleaner;
          default = nix-cleaner;
        }
        // lib.optionalAttrs (binaryInfo != null && binaryInfo.system == system) {
          nix-cleaner-binary = mkBinary { inherit system; };
        };

        apps.default = {
          type = "app";
          program = "${nix-cleaner}/bin/nix-cleaner";
        };

        apps.ci = {
          type = "app";
          program = "${
            pkgs.writeShellApplication {
              name = "ci";
              runtimeInputs = [ pkgs.nix ];
              text = ''
                exec nix flake check "$@"
              '';
            }
          }/bin/ci";
        };

        checks.tests = nix-cleaner.overrideAttrs (_: {
          doCheck = true;
        });

        checks.gui = nix-cleaner.overrideAttrs (old: {
          doCheck = true;
          nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.xvfb-run ];
          preCheck = (old.preCheck or "") + ''
            export XDG_RUNTIME_DIR="$(mktemp -d)"
          '';
          checkPhase = ''
            runHook preCheck
            xvfb-run -a cargo test --release --locked -- --include-ignored
            runHook postCheck
          '';
        });

        checks.default = pkgs.runCommand "check-default" { } ''
          echo ${self.packages.${system}.default} >/dev/null
          echo ${self.checks.${system}.tests} >/dev/null
          echo ${self.checks.${system}.gui} >/dev/null
          touch $out
        '';

        checks.hydra-jobs =
          assert lib.assertMsg (
            builtins.attrNames self.hydraJobs == [ "x86_64-linux" ]
          ) "hydraJobs must expose only x86_64-linux";
          assert lib.assertMsg (
            self.hydraJobs.x86_64-linux ? full
          ) "hydraJobs.x86_64-linux must include a full build";
          pkgs.runCommand "check-hydra-jobs" { } "touch $out";

        devShells.default = pkgs.mkShell {
          nativeBuildInputs =
            nativeBuildInputs
            ++ (with pkgs; [
              cargo
              rustc
              rustfmt
              clippy
              rust-analyzer
              mold
            ]);

          buildInputs =
            buildInputs
            ++ (with pkgs; [
              nix
              nixd
              nixfmt
            ]);

          RUST_SRC_PATH = pkgs.rustPlatform.rustLibSrc;
          RUSTFLAGS = "-C link-arg=-fuse-ld=mold";
          CARGO_TARGET_DIR = "target";
          XDG_DATA_DIRS = lib.makeSearchPath "share" [
            pkgs.adwaita-icon-theme
            pkgs.hicolor-icon-theme
            pkgs.gsettings-desktop-schemas
            pkgs.gtk4
          ];
        };
      }
    )
    // {
      hydraJobs = {
        x86_64-linux =
          nixpkgs.lib.filterAttrs (_: nixpkgs.lib.isDerivation) (self.packages.x86_64-linux or { })
          // {
            full = self.packages.x86_64-linux.default;
            checks = self.checks.x86_64-linux;
          };
      };
      lib.mkBinary = mkBinary;
      nixosModules.default = import ./modules/nixos.nix self;
      nixosModules.nix-cleaner = import ./modules/nixos.nix self;
    };
}
