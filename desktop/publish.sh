#!/bin/sh
# Publica o Dropwith desktop, auto-contido (nao exige .NET instalado).
#   ./publish.sh            -> win-x64 e osx-arm64
#   ./publish.sh win-x86    -> so o alvo indicado
# Resultado: desktop/publish/<alvo>/  (no Windows, um unico Dropwith.exe)
set -eu
cd "$(dirname "$0")"
targets="${*:-win-x64 osx-arm64}"
for rid in $targets; do
  echo "==> $rid"
  rm -rf "publish/$rid"
  dotnet publish Dropwith.Desktop/Dropwith.Desktop.csproj \
    -c Release -r "$rid" --self-contained true \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true \
    -p:DebugType=embedded \
    -o "publish/$rid" -nologo -v q
  rm -f "publish/$rid"/*.pdb
  ls -lh "publish/$rid"
done
