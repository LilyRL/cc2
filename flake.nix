{
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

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
    in
    {
      devShells = forAllSystems (
        pkgs:
        let
          dvuiLibs =
            with pkgs;
            lib.optionals stdenv.hostPlatform.isLinux [
              libGLX
              libx11
              libxcursor
              libxext
              libxfixes
              libxi
              libxinerama
              libxrandr
              libxrender
              udev
              wayland
              vulkan-loader
              alsa-lib
              libusb1
              libdecor
              libxkbcommon
              dbus
            ];
        in
        {
          default = pkgs.mkShell {
            buildInputs = dvuiLibs ++ [
              pkgs.zig
              pkgs.zls
              pkgs.pkg-config
            ];

            shellHook = ''
              export LD_LIBRARY_PATH="${pkgs.lib.makeLibraryPath dvuiLibs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
            '';
          };
        }
      );
    };
}
