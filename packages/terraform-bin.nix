# packages/terraform-bin.nix -- https://www.terraform.io/
#
# Binary Terraform package pinned to a reviewed stable upstream release.
# This avoids building Terraform from source and keeps macOS/Linux installs
# aligned with the release binaries HashiCorp publishes.

{
  lib,
  stdenv,
  fetchurl,
  unzip,
}:

let
  version = "1.17.3";

  platform =
    {
      x86_64-linux = {
        name = "linux_amd64";
        hash = "sha256-wCDaPiuearFIQRkDS/5CM6orFmn8EOJFXt3tAgzNBRA=";
      };
      aarch64-linux = {
        name = "linux_arm64";
        hash = "sha256-93bHm/2KucLd7zaiosJ7i0T5zQq1b35s4eOeWISphds=";
      };
      x86_64-darwin = {
        name = "darwin_amd64";
        hash = "sha256-9dxBX/k2iwhW88l8kBkb9HFfn5z8vW6cmSZRXNH58sQ=";
      };
      aarch64-darwin = {
        name = "darwin_arm64";
        hash = "sha256-HsgYaU9JBaAW802vEx6m6KBY0cj7Ax7KO2OhnR8i0YQ=";
      };
    }
    .${stdenv.hostPlatform.system}
      or (throw "Unsupported Terraform platform: ${stdenv.hostPlatform.system}");
in
stdenv.mkDerivation {
  pname = "terraform-bin";
  inherit version;

  src = fetchurl {
    url = "https://releases.hashicorp.com/terraform/${version}/terraform_${version}_${platform.name}.zip";
    inherit (platform) hash;
  };

  dontUnpack = true;
  nativeBuildInputs = [ unzip ];

  installPhase = ''
    runHook preInstall

    mkdir -p "$out/bin"

    terraform_member=""
    while IFS= read -r name; do
        case "$name" in
        terraform|*/terraform)
            terraform_member=$name
            break
            ;;
        esac
    done <<EOF
    $(unzip -Z1 "$src")
    EOF

    if [ -z "$terraform_member" ]; then
        echo "terraform binary not found in archive" >&2
        exit 1
    fi

    unzip -p "$src" "$terraform_member" > "$out/bin/terraform"
    chmod 755 "$out/bin/terraform"

    runHook postInstall
  '';

  meta = {
    description = "Tool for building, changing, and versioning infrastructure";
    homepage = "https://www.terraform.io/";
    license = lib.licenses.bsl11;
    mainProgram = "terraform";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "x86_64-darwin"
      "aarch64-darwin"
    ];
  };
}
