{ pkgs }:
pkgs.stdenv.mkDerivation {
  name = "raylib-5.5";

  src = pkgs.fetchFromGitHub {
    owner = "raysan5";
    repo = "raylib";
    rev = "c1ab645ca298a2801097931d1079b10ff7eb9df8";
    sha256 = "sha256-J99i4z4JF7d6mJNuJIB0rHNDhXJ5AEkG0eBvvuBLHrY=";
  };

  nativeBuildInputs = with pkgs; [
    libGL
    libX11.dev
    libXcursor
    libXi
    libXinerama
    libXrandr
    libxft
  ];

  raylib_pkg = pkgs.writeText "raylib.pc" ''
    exec_prefix=''${prefix}
    includedir=''${prefix}/include
    libdir=''${exec_prefix}/lib

    Name: raylib
    Description: A simple and easy-to-use library to enjoy videogames programming
    URL: https://github.com/raysan5/raylib
    Version: 5.5.0
    Cflags: -I''${includedir}
    Libs: -L''${libdir} -lraylib
  '';

  installPhase = # bash
    ''
      cd src
      make PLATFORM=PLATFORM_DESKTOP
      mkdir -p $out/include
      mkdir -p $out/lib
      # Header files
      cp raylib.h $out/include/
      cp raymath.h $out/include/
      cp rlgl.h $out/include/
      # Static lib
      cp libraylib.a $out/lib/
      # Setup the .pc file in these two steps so we can set `prefix=$out`
      echo "prefix=$out" > $out/raylib.pc
      cat $raylib_pkg >> $out/raylib.pc
    '';
}
