{ pkgs ? import <nixpkgs> { } }:
let
  python = pkgs.python313.withPackages (ps: [ ps.pip ]);
  libs = pkgs.lib.makeLibraryPath [
    pkgs.stdenv.cc.cc.lib
    pkgs.libpulseaudio
    pkgs.rnnoise
    pkgs.zlib
  ];
in
pkgs.writeShellScriptBin "python" ''
  export LD_LIBRARY_PATH="${libs}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
  export PYTHONPATH="$HOME/.local/share/clearvoice/packages''${PYTHONPATH:+:$PYTHONPATH}"
  exec ${python}/bin/python3 "$@"
''
