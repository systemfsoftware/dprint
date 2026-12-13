{
  description = "Source-built dprint, wrapped in a bubblewrap sandbox on Linux";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    tool-sandbox = {
      url = "github:systemfsoftware/tool-sandbox";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      rust-overlay,
      tool-sandbox,
    }:
    let
      lib = nixpkgs.lib;
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "x86_64-darwin"
        "aarch64-darwin"
      ];
      linuxSystems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      packagesFor =
        system:
        import nixpkgs {
          inherit system;
          overlays = [ (import rust-overlay) ];
        };
      forEachSystem = f: lib.genAttrs systems (system: f (packagesFor system));

      version = (lib.importTOML ./crates/dprint/Cargo.toml).package.version;

      jsonPlugin =
        pkgs:
        pkgs.fetchurl {
          url = "https://plugins.dprint.dev/json-0.26.0.wasm";
          sha256 = "sha256-mrzW60Oz0EZVZJCQwuetFJSNpqz+A3TLR8zZ6zxIkD0=";
        };

      mkDprint =
        pkgs:
        let
          toolchain = pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml;
          rustPlatform = pkgs.makeRustPlatform {
            cargo = toolchain;
            rustc = toolchain;
          };
        in
        rustPlatform.buildRustPackage {
          pname = "dprint";
          inherit version;
          src = lib.cleanSourceWith {
            src = ./.;
            filter =
              path: type:
              (type == "directory")
              || (builtins.elem (baseNameOf path) [
                "Cargo.toml"
                "Cargo.lock"
                "rust-toolchain.toml"
              ])
              || (builtins.match ".*/crates/.*" path != null)
              || (builtins.match ".*/.cargo/.*" path != null);
          };
          cargoLock.lockFile = ./Cargo.lock;
          nativeBuildInputs = [ pkgs.pkg-config ];
          buildInputs = [ pkgs.zstd ];
          buildAndTestSubdir = "crates/dprint";
          doCheck = false;
          preBuild = ''
            mkdir -p "$TMPDIR/home"
            export HOME="$TMPDIR/home"
          '';
          meta = with lib; {
            description = "Pluggable and configurable code formatting platform";
            homepage = "https://dprint.dev";
            license = licenses.mit;
            platforms = platforms.unix;
            mainProgram = "dprint";
          };
        };
    in
    {
      packages = forEachSystem (
        pkgs:
        let
          unwrapped = mkDprint pkgs;
          sandbox = import ./nix/sandbox.nix {
            inherit pkgs;
            delegationGate = tool-sandbox.lib.delegationGate pkgs;
          };
          sandboxed =
            if pkgs.stdenv.hostPlatform.isLinux then
              sandbox.mkSandbox {
                name = "dprint";
                binary = "${unwrapped}/bin/dprint";
              }
            else
              unwrapped;
        in
        {
          dprint = sandboxed;
          dprint-unwrapped = unwrapped;
          default = sandboxed;
        }
      );

      checks = lib.genAttrs linuxSystems (
        system:
        let
          pkgs = packagesFor system;
          sandbox = import ./nix/sandbox.nix {
            inherit pkgs;
            delegationGate = tool-sandbox.lib.delegationGate pkgs;
          };
          raw = pkgs.writeShellScriptBin "sandbox-probe" (builtins.readFile ./nix/sandbox-probe.sh);
        in
        {
          sandbox-probe-raw = raw;
          sandbox-probe = sandbox.mkSandbox {
            name = "sandbox-probe";
            binary = "${raw}/bin/sandbox-probe";
          };
          conformance-plugin = jsonPlugin pkgs;
          # The outer sandbox the conformance script runs the wrapper under to prove the stand-down and the fail-closed run.
          seccomp-deny-ns = tool-sandbox.lib.seccompDenyNs pkgs;
        }
      );

      devShells = lib.genAttrs linuxSystems (
        system:
        let
          pkgs = packagesFor system;
        in
        {
          default = pkgs.mkShell {
            packages = [
              (pkgs.rust-bin.fromRustupToolchainFile ./rust-toolchain.toml)
              pkgs.bubblewrap
              pkgs.git
            ];
          };
        }
      );
    };
}
