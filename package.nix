{
  lib,
  rustPlatform,
  fetchFromGitHub,
  fetchurl,
  ffmpeg-headless,
  makeWrapper,
  pkg-config,
  onnxruntime,
  pipewire,
  libGL,
  libxkbcommon,
  wayland,
  libX11,
  libXcursor,
  libXi,
  libXrandr,
  libxcb,
}:

let
  model8 = fetchurl {
    url = "https://huggingface.co/Ceva-IP/DPDFNet/resolve/main/onnx/dpdfnet8_48khz_hr.onnx?download=true";
    hash = "sha256-ezr7smCgj+mvPRbjvamSlxvh5+lR0d7nwtI19cQ/VjE=";
  };
  model2 = fetchurl {
    url = "https://huggingface.co/Ceva-IP/DPDFNet/resolve/main/onnx/dpdfnet2_48khz_hr.onnx?download=true";
    hash = "sha256-fwV1pc7Auk/9j4vWV+BtAH5MzdlV12+quSK50ykdwUs=";
  };
  guiLibs = [
    libGL
    libxkbcommon
    wayland
    libX11
    libXcursor
    libXi
    libXrandr
    libxcb
  ];
in
rustPlatform.buildRustPackage rec {
  pname = "hushmic";
  version = "1.1.0";

  src = fetchFromGitHub {
    owner = "Fovty";
    repo = "hushmic";
    tag = "v${version}";
    hash = "sha256-x8hNIhFYbFU3AGD2gwN8XJGIvYNSXF+mfpYNIkJHjJ8=";
  };

  cargoHash = "sha256-Vt/+Xe6WwvVEWkUNLYCz6R0hpZhbJHFsaRWTTLHUH3c=";

  nativeBuildInputs = [
    makeWrapper
    pkg-config
  ];
  buildInputs = [ onnxruntime ] ++ guiLibs;
  nativeCheckInputs = [ ffmpeg-headless ];

  HUSHMIC_BUILD_MODEL = "${placeholder "out"}/share/hushmic/models/dpdfnet8_48khz_hr.onnx";
  HUSHMIC_BUILD_DYLIB = "${onnxruntime}/lib/libonnxruntime.so";

  # The integration tests put stand-in PipeWire tools first on PATH and then
  # /usr/bin:/bin for everything else (env, mv, sleep, ...). The Nix build
  # sandbox has neither directory, so point them at the build's own tools.
  postPatch = ''
    for f in $(grep -rl ':/usr/bin:/bin' crates/hushmic/tests); do
      substituteInPlace "$f" --replace-fail ':/usr/bin:/bin' ":$PATH"
    done
    # The usage-error tests pass /etc/hostname as an --out that is a file, not
    # a folder. The sandbox has no /etc/hostname; /bin/sh is a file it has.
    substituteInPlace crates/hushmic/src/files/cli.rs crates/hushmic/tests/files_cli.rs \
      --replace-fail '"/etc/hostname"' '"/bin/sh"'

    # "Start on login" and `hushmic service install` record the running
    # binary, or the profile symlink that resolves to it so the entry survives
    # upgrades. wrapProgram makes that binary .hushmic-wrapped, which no
    # profile links to: record the wrapper beside it instead.
    substituteInPlace crates/hushmic/src/autostart.rs --replace-fail \
      '.map(|p| nix_profile_alias(&p)' \
      '.map(|p| p.with_file_name("hushmic")).map(|p| nix_profile_alias(&p)'
  '';

  # Upstream does not track the WAV clips in tests/fixtures/files/ (only the
  # other formats are committed), so the tests that read them fail with
  # NotFound. Rebuild them from the committed FLAC sources with the same
  # bit-exact ffmpeg commands as upstream's scripts/make-file-fixtures.sh.
  preCheck = ''
    mkdir -p "$out/share/hushmic/models"
    ln -s ${model8} "$out/share/hushmic/models/dpdfnet8_48khz_hr.onnx"

    (
      cd tests/fixtures
      ff() { ffmpeg -nostdin -v error -y "$@"; }
      bx="-fflags +bitexact -flags:a +bitexact -map_metadata -1"
      m48=files/master_48k_mono.wav
      m44=files/master_44k_stereo.wav
      [ -e "$m48" ] || ff -ss 1 -t 1 -i noisy_public_48k.flac $bx -c:a pcm_s16le "$m48"
      [ -e "$m44" ] || ff -ss 1 -t 1 -i noisy_public_48k.flac -ss 1 -t 1 -i noisy_cafe_48k.flac \
        -filter_complex "[0:a][1:a]join=inputs=2:channel_layout=stereo,aresample=44100" \
        $bx -c:a pcm_s16le "$m44"
      [ -e files/wav_48k_streamed.wav ] ||
        ff -i "$m48" $bx -c:a pcm_s16le -f wav - > files/wav_48k_streamed.wav
      if [ ! -e files/wav_48k_cut.wav ]; then
        ff -stream_loop 2 -i "$m48" $bx -c:a pcm_s16le long.wav
        size=$(stat -c %s long.wav)
        head -c $((size * 4 / 10)) long.wav > files/wav_48k_cut.wav
        rm long.wav
      fi
    )
  '';

  checkFlags = [
    # Copies /bin/sh, deletes the copy and re-execs it through
    # /proc/self/exe, which does not work in the Nix build sandbox.
    "--skip=selfexe::tests::a_replaced_binary_still_starts_through_proc_self_exe"
  ];

  postInstall = ''
    install -Dm644 "$(find target -path '*/release/libdpdfnet_ladspa.so' -print -quit)" \
      "$out/lib/ladspa/libdpdfnet_ladspa.so"
    rm -f "$out/lib/libdpdfnet_ladspa.so"
    rm -f "$out/share/hushmic/models/dpdfnet8_48khz_hr.onnx"
    install -Dm644 ${model8} "$out/share/hushmic/models/dpdfnet8_48khz_hr.onnx"
    install -Dm644 ${model2} "$out/share/hushmic/models/dpdfnet2_48khz_hr.onnx"
    install -Dm644 packaging/hushmic.desktop "$out/share/applications/hushmic.desktop"
    install -Dm644 packaging/hushmic-256.png "$out/share/icons/hicolor/256x256/apps/hushmic.png"

    # Branded tray STATUS icons: the SNI tray requests these by theme name
    # (hushmic-tray / -off / -error) in the hicolor "status" context. Without
    # them the tray falls back to the app logo and never switches state.
    for size in 16x16 22x22 24x24 32x32 48x48 64x64 128x128 256x256; do
      for icon in hushmic-tray hushmic-tray-off hushmic-tray-error; do
        install -Dm644 "packaging/tray/hicolor/$size/status/$icon.png" \
          "$out/share/icons/hicolor/$size/status/$icon.png"
      done
    done

    wrapProgram "$out/bin/hushmic" \
      --prefix PATH : ${lib.makeBinPath [ pipewire ]} \
      --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath guiLibs} \
      --set HUSHMIC_PLUGIN_SO "$out/lib/ladspa/libdpdfnet_ladspa.so" \
      --set HUSHMIC_MODEL_DIR "$out/share/hushmic/models" \
      --set ORT_DYLIB_PATH "${onnxruntime}/lib/libonnxruntime.so" \
      --set HUSHMIC_TRAY_THEME_DIR "$out/share/icons";
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    export HOME="$TMPDIR/autostart-home" USER=nixbld
    mkdir -p "$HOME"
    ln -s "$out" "$HOME/.nix-profile"
    "$out/bin/hushmic" config set autostart true
    grep -F "\"$HOME/.nix-profile/bin/hushmic\" --tray" "$HOME/.config/autostart/hushmic.desktop"
    # Writes the unit, then fails to reload it: the sandbox has no systemd.
    "$out/bin/hushmic" service install || true
    grep -F "ExecStart=\"$HOME/.nix-profile/bin/hushmic\" --headless" "$HOME/.config/systemd/user/hushmic.service"

    runHook postInstallCheck
  '';

  meta = {
    description = "Real-time microphone noise suppression as a virtual mic";
    homepage = "https://github.com/Fovty/hushmic";
    license = with lib.licenses; [
      mit
      asl20
    ];
    mainProgram = "hushmic";
    platforms = [ "x86_64-linux" ];
  };
}
