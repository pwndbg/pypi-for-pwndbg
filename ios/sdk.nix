# iPhoneOS SDK (headers and .tbd stubs) from theos/sdks, so iOS builds don't need Xcode.
# Built for the build platform; it's just files.
{
  fetchurl,
  runCommand,
  version ? "16.5",
}:
runCommand "iPhoneOS${version}.sdk"
  {
    src = fetchurl {
      url = "https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS${version}.sdk.tar.xz";
      hash =
        {
          "16.5" = "sha256-Xg/T8BJmzOTOAS1KmbOOtWV4/KQNCe3IHNg97pWCAvs=";
        }
        .${version};
    };
    passthru = { inherit version; };
  }
  ''
    mkdir $out
    tar -xf $src -C $out --strip-components=1
  ''
