#!/bin/sh
# Publica o Dropwith desktop, auto-contido (nao exige .NET instalado).
#   ./publish.sh            -> win-x64 e osx-arm64
#   ./publish.sh win-x86    -> so o alvo indicado
# Resultado em desktop/publish/<alvo>/:
#   Windows -> Dropwith.exe (ficheiro unico)
#   macOS   -> Dropwith.app
set -eu
cd "$(dirname "$0")"
targets="${*:-win-x64 osx-arm64}"
version=$(sed -n 's:.*<Version>\(.*\)</Version>.*:\1:p' Dropwith.Desktop/Dropwith.Desktop.csproj)
for rid in $targets; do
  echo "==> $rid"
  out="publish/$rid"
  rm -rf "$out"
  dotnet publish Dropwith.Desktop/Dropwith.Desktop.csproj \
    -c Release -r "$rid" --self-contained true \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true \
    -p:DebugType=embedded \
    -o "$out" -nologo -v q
  rm -f "$out"/*.pdb
  case "$rid" in
    osx-*)
      # O macOS so mostra icone e nome a aplicacoes dentro de um .app.
      app="$out/Dropwith.app"
      mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
      mv "$out/Dropwith" "$app/Contents/MacOS/Dropwith"
      iconutil -c icns Dropwith.Desktop/Assets/dropwith.iconset \
        -o "$app/Contents/Resources/dropwith.icns"
      cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DropWith</string>
  <key>CFBundleDisplayName</key><string>DropWith</string>
  <key>CFBundleIdentifier</key><string>com.aptrue.dropwith</string>
  <key>CFBundleExecutable</key><string>Dropwith</string>
  <key>CFBundleIconFile</key><string>dropwith</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key>
  <string>O Dropwith procura outros dispositivos na rede local para trocar ficheiros.</string>
</dict>
</plist>
PLIST
      # Assinatura local (sem certificado): o suficiente para correr neste Mac.
      codesign --force --deep -s - "$app" 2>/dev/null || true
      ;;
  esac
  ls -lh "$out"
done
