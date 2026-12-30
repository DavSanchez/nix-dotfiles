{
  lib,
  stdenvNoCC,
  fetchurl,
  undmg,
}:

stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "stablebar";
  version = "0.22.0";

  __structuredAttrs = true;
  strictDeps = true;

  src = fetchurl {
    name = "StableBar.dmg";
    url = "https://github.com/stablebox/StableBar/releases/download/v${finalAttrs.version}/StableBar.dmg";
    hash = "sha256-zWXH+ysLEflPI/Mql5uo0WQ0gxhoGa2tmoGdBOGrNVw=";
  };

  dontPatch = true;
  dontConfigure = true;
  dontBuild = true;
  dontFixup = true;

  sourceRoot = ".";
  nativeBuildInputs = [ undmg ];

  installPhase = ''
    runHook preInstall
    mkdir -p "$out/Applications"
    cp -R StableBar.app "$out/Applications/"
    runHook postInstall
  '';

  meta = {
    description = "Native, configurable menu bar";
    homepage = "https://stablebar.app/";
    changelog = "https://github.com/stablebox/StableBar/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.mit;
    maintainers = with lib.maintainers; [ davsanchez ];
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "aarch64-darwin" ];
  };
})
