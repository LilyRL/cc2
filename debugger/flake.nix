{
  description = "Raylib development environment";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
  };

  outputs =
    { nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      raylib = import ./raylib.nix { inherit pkgs; };
    in
    {
      devShells."${system}".default = pkgs.mkShell {
        PKG_CONFIG_PATH = "${raylib}";
        packages = with pkgs; [
          raylib
          libGL
          libX11
          libX11.dev
          libXcursor
          libXi
          libXinerama
          libXrandr
          libXft
          pkg-config
          emscripten
        ];
      };
    };
}
